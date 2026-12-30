import AppKit
import AVFoundation
import Combine

/// Checks Accessibility at launch and requests Microphone access when recording.
@MainActor
final class PermissionsManager: ObservableObject {
    // MARK: - Published Properties
    
    @Published private(set) var isAccessibilityGranted: Bool = false
    @Published private(set) var isMicrophoneGranted: Bool = false
    
    /// Publishes when accessibility permissions have been updated.
    let accessibilityDidUpdate = PassthroughSubject<Void, Never>()
    
    // MARK: - Private Properties
    
    private var accessibilityObserver: Task<Void, Never>?
    private var pollingTask: Task<Void, Never>?
    
    // MARK: - Initialization
    
    init() {
        refreshPermissionStatus()
    }
    
    deinit {
        accessibilityObserver?.cancel()
        pollingTask?.cancel()
    }
    
    // MARK: - Public Methods
    
    /// Refreshes the current status of all permissions (no prompts).
    func refreshPermissionStatus() {
        isAccessibilityGranted = AXIsProcessTrusted()
        isMicrophoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    
    /// Starts observing permission changes via DistributedNotificationCenter.
    ///
    /// This listens for the `com.apple.accessibility.api` notification which fires
    /// when ANY app's accessibility permission changes in System Settings.
    /// Much more efficient than polling.
    func startObserving() {
        guard accessibilityObserver == nil else { return }
        
        accessibilityObserver = Task { [weak self] in
            let notificationName = Notification.Name("com.apple.accessibility.api")
            let notifications = DistributedNotificationCenter.default().notifications(named: notificationName)
            
            for await _ in notifications {
                // Notification fires before state updates - add small delay
                // (Pattern from Loop, Squirrel, MonitorControl)
                try? await Task.sleep(for: .milliseconds(250))
                
                await MainActor.run {
                    self?.refreshPermissionStatus()
                    self?.accessibilityDidUpdate.send()
                }
            }
        }
    }
    
    // MARK: - Launch-Time Permission Check
    
    /// Request access without revoking an existing grant. A failed trust check
    /// can mean a different build of the same bundle ID is already authorized.
    func checkAccessibilityOnLaunch() {
        // The system prompts only if untrusted. Approval arrives asynchronously.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        isAccessibilityGranted = AXIsProcessTrustedWithOptions(options)
        guard !isAccessibilityGranted else { return }

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        pollForAccessibilityPermission()
    }

    /// Polls until accessibility permission is granted.
    private func pollForAccessibilityPermission() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                // Check every 500ms (Pattern from Rectangle)
                try? await Task.sleep(for: .milliseconds(500))
                
                guard let self = self else { return }
                
                if await MainActor.run(body: { AXIsProcessTrusted() }) {
                    await MainActor.run {
                        self.isAccessibilityGranted = true
                        self.accessibilityDidUpdate.send()
                        self.pollingTask = nil
                    }
                    return
                }
            }
        }
    }
    
    // MARK: - Microphone Permission
    
    /// Requests Microphone permission asynchronously.
    ///
    /// Call this when the user actually tries to record, not on app launch.
    /// This follows Apple's guidance to request permissions in context.
    ///
    /// - Parameter completion: Called with `true` if granted, `false` if denied.
    func requestMicrophoneIfNeeded(completion: @escaping @MainActor (Bool) -> Void) {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        
        switch status {
        case .authorized:
            isMicrophoneGranted = true
            completion(true)
            
        case .notDetermined:
            // First time - show system prompt
            // Use DispatchQueue.main.async (traditional GCD pattern) instead of Task { @MainActor in }
            // for more reliable callback dispatch after permission grant
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.isMicrophoneGranted = granted
                    completion(granted)
                }
            }
            
        case .denied, .restricted:
            isMicrophoneGranted = false
            // Show alert with choice instead of auto-opening Settings (CodeLooper pattern)
            showMicrophonePermissionDeniedAlert()
            completion(false)
            
        @unknown default:
            isMicrophoneGranted = false
            completion(false)
        }
    }
    
    // MARK: - Private Methods
    
    /// Shows an alert when microphone permission is denied, with option to open Settings.
    /// Pattern from CodeLooper - gives user choice instead of auto-opening Settings every time.
    private func showMicrophonePermissionDeniedAlert() {
        let alert = NSAlert()
        alert.messageText = "Microphone Access Required"
        alert.informativeText = "Open Dictation needs microphone access to transcribe your speech. Please enable it in System Settings."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
