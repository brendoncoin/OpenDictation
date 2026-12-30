import AVFoundation
import Combine
import os.log

/// Errors that can occur during recording.
enum RecordingError: Error, LocalizedError {
    case microphonePermissionDenied
    case setupFailed(Error)
    case recordingFailed(Error)
    
    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone access required. Allow in System Settings."
        case .setupFailed(let error):
            return "Couldn't start recording: \(error.localizedDescription)"
        case .recordingFailed(let error):
            return "Recording stopped unexpectedly: \(error.localizedDescription)"
        }
    }
}

/// Service for recording audio using AVFoundation.
///
/// Records to a temporary WAV file (LinearPCM format) optimized for Whisper transcription.
/// Uses 16kHz mono audio which is the native format for Whisper models.
@MainActor
final class RecordingService: NSObject, ObservableObject {
    
    // MARK: - Singleton
    
    static let shared = RecordingService()
    static let useBuiltInMicrophoneDefaultsKey = "useBuiltInMicrophone"
    static let useBuiltInMicrophoneDefault = true
    
    // MARK: - Logger
    
    private let logger = Logger.app(category: "RecordingService")
    
    // MARK: - Published Properties
    
    /// Current audio level (0.0 to 1.0) for waveform visualization.
    @Published private(set) var audioLevel: Float = 0
    
    // MARK: - Constants
    
    private enum AudioMetering {
        /// Silence threshold in dB
        static let minDecibels: Float = -35.0
        /// Speech peak threshold in dB
        static let maxDecibels: Float = -20.0
        /// Exponent for amplitude curve (sqrt for natural feel)
        static let amplitudeExponent: Float = 0.5
        /// Boost factor to fill visual range for normal speech
        static let visualBoost: Float = 2.5
        /// Smoothing factor (0.8 = 80% new value, 20% old)
        static let smoothingFactor: Float = 0.8
    }
    
    // MARK: - Private Properties
    
    private var audioRecorder: AVAudioRecorder?
    private var builtInRecorder: BuiltInMicrophoneRecorder?
    private var levelTimer: Timer?
    private var recordingURL: URL?
    
    // MARK: - Initialization
    
    private override init() {
        super.init()
    }
    
    // MARK: - Public API
    
    /// Starts recording audio.
    ///
    /// - Throws: `RecordingError` if recording cannot start.
    func startRecording() throws {
        // Check microphone permission
        guard checkMicrophonePermission() else {
            logger.error("Microphone permission denied")
            throw RecordingError.microphonePermissionDenied
        }
        
        if audioRecorder != nil || builtInRecorder != nil {
            stopRecording()
            deleteRecording()
        }
        
        // Create temporary file URL - use .wav extension for LinearPCM
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = "dictation_\(UUID().uuidString).wav"
        let url = tempDir.appendingPathComponent(fileName)
        let useBuiltInMicrophone = UserDefaults.standard.object(forKey: Self.useBuiltInMicrophoneDefaultsKey) as? Bool
            ?? Self.useBuiltInMicrophoneDefault

        if useBuiltInMicrophone && BuiltInMicrophoneRecorder.isUsingBluetoothAirPods() {
            do {
                builtInRecorder = try BuiltInMicrophoneRecorder(url: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw RecordingError.setupFailed(error)
            }
        } else {
            try startSystemRecording(at: url)
        }

        recordingURL = url
        startLevelMetering()
        logger.info("Recording started: \(url.path)")
    }

    private func startSystemRecording(at url: URL) throws {
        // Recording settings - LinearPCM (WAV) at 16kHz mono
        // This is the native format for Whisper and most reliable across platforms
        // Reference: whisper.cpp uses exactly these settings
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,  // 16kHz is optimal for Whisper
            AVNumberOfChannelsKey: 1,   // Mono is sufficient for speech
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        
        // Create recorder
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.delegate = self
            recorder.isMeteringEnabled = true

            guard recorder.prepareToRecord() else {
                throw RecordingError.setupFailed(NSError(domain: "RecordingService", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to prepare recorder"]))
            }

            guard recorder.record() else {
                throw RecordingError.recordingFailed(NSError(
                    domain: "RecordingService", code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to start recording"]
                ))
            }
            audioRecorder = recorder
        } catch {
            try? FileManager.default.removeItem(at: url)
            if let recordingError = error as? RecordingError { throw recordingError }
            throw RecordingError.setupFailed(error)
        }
    }
    
    /// Stops recording and returns the URL to the recorded audio file.
    ///
    /// - Returns: URL to the recorded audio file, or nil if no recording.
    @discardableResult
    func stopRecording() -> URL? {
        stopLevelMetering()
        audioLevel = 0

        if let builtInRecorder {
            self.builtInRecorder = nil
            do {
                try builtInRecorder.stop()
            } catch {
                logger.error("Recording failed: \(error.localizedDescription)")
                deleteRecording()
                return nil
            }
        } else if let audioRecorder {
            audioRecorder.stop()
            self.audioRecorder = nil
        } else {
            return nil
        }
        
        let url = recordingURL
        
        if let url = url {
            logger.info("Recording stopped: \(url.path)")
        }
        
        return url
    }
    
    /// Deletes the recording file.
    func deleteRecording() {
        guard let url = recordingURL else { return }
        
        do {
            try FileManager.default.removeItem(at: url)
            logger.debug("Recording deleted")
        } catch {
            logger.warning("Failed to delete recording at \(url.path): \(error.localizedDescription)")
        }
        recordingURL = nil
    }
    
    // MARK: - Level Metering
    
    private func startLevelMetering() {
        // Update audio level at 60fps for responsive waveform (matches CADisplayLink)
        // Timer.scheduledTimer runs on main run loop, so we're on MainActor
        levelTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateAudioLevel()
            }
        }
    }
    
    private func stopLevelMetering() {
        levelTimer?.invalidate()
        levelTimer = nil
    }
    
    private func updateAudioLevel() {
        let averagePower: Float
        if let builtInRecorder {
            averagePower = builtInRecorder.averagePower
        } else if let audioRecorder, audioRecorder.isRecording {
            audioRecorder.updateMeters()
            averagePower = audioRecorder.averagePower(forChannel: 0)
        } else {
            audioLevel = 0
            return
        }
        
        if averagePower < AudioMetering.minDecibels {
            audioLevel = 0
            return
        }
        
        // Clamp to speech range
        let clampedPower = min(averagePower, AudioMetering.maxDecibels)
        
        // Apple formula: dB → amplitude → normalize → sqrt
        let amplitude = pow(10.0, 0.05 * clampedPower)
        let minAmplitude = pow(10.0, 0.05 * AudioMetering.minDecibels)
        let maxAmplitude = pow(10.0, 0.05 * AudioMetering.maxDecibels)
        let normalized = (amplitude - minAmplitude) / (maxAmplitude - minAmplitude)
        
        // Boost to fill visual range for normal speech
        let newLevel = min(pow(normalized, AudioMetering.amplitudeExponent) * AudioMetering.visualBoost, 1.0)
        
        // Light smoothing to reduce jitter
        let oldWeight = 1.0 - AudioMetering.smoothingFactor
        audioLevel = audioLevel * oldWeight + newLevel * AudioMetering.smoothingFactor
    }
    
    // MARK: - Permissions
    
    /// Checks if microphone permission is granted.
    ///
    /// This only checks status - it does not request permission.
    /// Permission should be requested during app setup via `PermissionsManager.requestMicrophone()`.
    private func checkMicrophonePermission() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
}

// MARK: - AVAudioRecorderDelegate
// Note: Delegate methods are nonisolated to satisfy protocol requirements.
// AVAudioRecorder calls these on the main thread by default.

extension RecordingService: AVAudioRecorderDelegate {
    
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag {
            MainActor.assumeIsolated {
                self.logger.warning("Recording finished unsuccessfully")
            }
        }
    }
    
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        if let error = error {
            MainActor.assumeIsolated {
                self.logger.error("Encoding error: \(error.localizedDescription)")
            }
        }
    }
}
