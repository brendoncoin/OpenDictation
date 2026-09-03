import AppKit
import CoreGraphics
import os.log

/// Singleton service that watches the Fn (Globe) key globally using a CGEvent tap,
/// so dictation can run in push-to-talk mode: hold Fn to record, release to transcribe.
///
/// The tap only sees `flagsChanged` events and never consumes them, so the Fn key keeps
/// working for the system (brightness/volume keys, Fn-arrow navigation). Users who bind the
/// bare Fn press to a system action (Emoji picker, macOS Dictation) should set
/// System Settings › Keyboard › "Press 🌐 key to" → "Do Nothing" to avoid double actions.
///
/// Pattern mirrors `EscapeKeyMonitor` (app-lifetime CGEvent tap on the main run loop).
@MainActor
final class FnKeyMonitor {
    
    // MARK: - Singleton
    
    static let shared = FnKeyMonitor()
    
    // MARK: - Constants
    
    /// Virtual key code of the Fn / Globe key (kVK_Function).
    private static let fnKeyCode: Int64 = 63
    
    // MARK: - Properties
    
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let logger = Logger.app(category: "FnKeyMonitor")
    
    /// Whether monitoring is active
    private(set) var isMonitoring = false
    
    /// Tracks the last observed Fn state so repeated flagsChanged events do not re-fire callbacks.
    private var isFnHeld = false
    
    /// Called when the Fn key goes down. Set by AppDelegate.
    var onFnDown: (() -> Void)?
    
    /// Called when the Fn key is released. Set by AppDelegate.
    var onFnUp: (() -> Void)?
    
    /// Condition for whether push-to-talk is enabled. Evaluated on every Fn event.
    var isEnabled: (() -> Bool)?
    
    // MARK: - Initialization
    
    private init() {}
    
    // MARK: - Public Methods
    
    /// Starts monitoring Fn key state changes using a listen-only CGEvent tap.
    /// Safe to call multiple times.
    func start() {
        guard !isMonitoring else { return }
        
        let eventMask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        
        // Same tap type as EscapeKeyMonitor (requires Accessibility). The callback always
        // returns the event unchanged, so the Fn key keeps working for the system.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(self).toOpaque())
        ) else {
            logger.error("Failed to create Fn key CGEvent tap - missing Accessibility permissions?")
            return
        }
        
        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        
        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        
        CGEvent.tapEnable(tap: tap, enable: true)
        
        isMonitoring = true
        logger.info("Fn key monitoring started (CGEvent tap)")
    }
    
    /// Stops monitoring Fn key state changes.
    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isMonitoring = false
        isFnHeld = false
        logger.debug("Fn key monitoring stopped")
    }
    
    // MARK: - Private Methods
    
    /// C-style static callback required by CGEvent.tapCreate.
    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, cgEvent, userInfo in
        guard let userInfo = userInfo else {
            return Unmanaged.passUnretained(cgEvent)
        }
        
        let monitor = Unmanaged<FnKeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        
        // macOS disables a tap whose callback is slow or during secure input. Re-enable it.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = monitor.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(cgEvent)
        }
        
        guard type == .flagsChanged else {
            return Unmanaged.passUnretained(cgEvent)
        }
        
        // Only react to the Fn key itself, not to other modifiers.
        let keyCode = cgEvent.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == fnKeyCode else {
            return Unmanaged.passUnretained(cgEvent)
        }
        
        let isDown = cgEvent.flags.contains(.maskSecondaryFn)
        guard isDown != monitor.isFnHeld else {
            return Unmanaged.passUnretained(cgEvent)
        }
        monitor.isFnHeld = isDown
        
        guard monitor.isEnabled?() == true else {
            return Unmanaged.passUnretained(cgEvent)
        }
        
        monitor.logger.debug("Fn key \(isDown ? "pressed" : "released")")
        
        // Dispatch to main for Swift concurrency safety (same pattern as EscapeKeyMonitor).
        DispatchQueue.main.async {
            if isDown {
                monitor.onFnDown?()
            } else {
                monitor.onFnUp?()
            }
        }
        
        return Unmanaged.passUnretained(cgEvent)
    }
}

// MARK: - Settings Key

extension FnKeyMonitor {
    /// UserDefaults key for the push-to-talk toggle (shared with SettingsView via @AppStorage).
    static let pushToTalkDefaultsKey = "fnPushToTalk"
}
