import AudioToolbox
import CoreAudio
import Foundation

/// Records from a specific Core Audio input without changing the system's default device.
final class BuiltInMicrophoneRecorder {
    private let queue: AudioQueueRef
    private let callbackQueue = DispatchQueue(label: "OpenDictation.builtInMicrophone")
    private let capture: Capture

    private enum SetupError: LocalizedError {
        case unavailable
        case audio(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "The Mac’s built-in microphone is unavailable. Turn off “Use Built-in Mic with AirPods” in Open Dictation settings to use the system input."
            case .audio(let operation, let status):
                return "\(operation) failed (Core Audio error \(status))."
            }
        }
    }

    init(url: URL) throws {
        let device = try Self.builtInMicrophone()
        var uid: Unmanaged<CFString>? = nil
        try Self.check(Self.read(device, kAudioDevicePropertyDeviceUID, into: &uid), "Reading microphone ID")
        guard let deviceUID = uid?.takeRetainedValue() else { throw SetupError.unavailable }

        var sampleRate: Float64 = 0
        try Self.check(Self.read(device, kAudioDevicePropertyNominalSampleRate, into: &sampleRate), "Reading microphone sample rate")
        guard sampleRate > 0 else { throw SetupError.unavailable }
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )

        let capture = try Capture(url: url, format: format)
        var input: AudioQueueRef?
        try Self.check(AudioQueueNewInputWithDispatchQueue(&input, &format, 0, callbackQueue) {
            queue, buffer, _, _, _ in
            capture.write(buffer)
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }, "Creating microphone queue")

        guard let input else { throw SetupError.unavailable }
        do {
            let routeStatus = withUnsafePointer(to: deviceUID) { uidPointer in
                AudioQueueSetProperty(input, kAudioQueueProperty_CurrentDevice, uidPointer,
                                      UInt32(MemoryLayout<CFString>.size))
            }
            try Self.check(routeStatus, "Selecting built-in microphone")
            var enableMetering: UInt32 = 1
            try Self.check(AudioQueueSetProperty(input, kAudioQueueProperty_EnableLevelMetering, &enableMetering,
                                                 UInt32(MemoryLayout<UInt32>.size)), "Enabling microphone metering")

            // Three 20 ms buffers keep the meter responsive and limit the unfilled tail on stop.
            let bufferSize = UInt32((sampleRate * 0.02).rounded(.up)) * format.mBytesPerFrame
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                try Self.check(AudioQueueAllocateBuffer(input, bufferSize, &buffer), "Allocating microphone buffer")
                guard let buffer else { throw SetupError.unavailable }
                try Self.check(AudioQueueEnqueueBuffer(input, buffer, 0, nil), "Enqueuing microphone buffer")
            }
            try Self.check(AudioQueueStart(input, nil), "Starting built-in microphone")
        } catch {
            AudioQueueDispose(input, true)
            throw error
        }

        queue = input
        self.capture = capture
    }

    var averagePower: Float {
        var meter = AudioQueueLevelMeterState()
        var size = UInt32(MemoryLayout.size(ofValue: meter))
        guard AudioQueueGetProperty(queue, kAudioQueueProperty_CurrentLevelMeterDB, &meter, &size) == noErr else {
            return -.infinity
        }
        return meter.mAveragePower
    }

    func stop() throws {
        let stopStatus = AudioQueueStop(queue, true)
        let disposeStatus = AudioQueueDispose(queue, true)
        let fileStatus = callbackQueue.sync { capture.finish() }
        try Self.check(stopStatus, "Stopping built-in microphone")
        try Self.check(disposeStatus, "Disposing microphone queue")
        try Self.check(fileStatus, "Finalizing recording")
    }

    static func isUsingBluetoothAirPods() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let activeRoutes = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice]
        return activeRoutes.contains { route in
            var device = AudioDeviceID(kAudioObjectUnknown)
            guard read(system, route, into: &device) == noErr, device != kAudioObjectUnknown else { return false }

            var transport: UInt32 = 0
            guard read(device, kAudioDevicePropertyTransportType, into: &transport) == noErr else { return false }
            guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else {
                return false
            }

            // Bluetooth input and output can be separate Core Audio devices.
            return [kAudioDevicePropertyModelUID, kAudioObjectPropertyName].contains { selector in
                var label: Unmanaged<CFString>? = nil
                guard read(device, selector, into: &label) == noErr,
                      let label = label?.takeRetainedValue() as String? else { return false }
                return label.localizedCaseInsensitiveContains("AirPods")
            }
        }
    }

    static func builtInMicrophone() throws -> AudioDeviceID {
        var address = property(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), "Listing audio devices")
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        try check(AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices), "Reading audio devices")

        for device in devices {
            var transport: UInt32 = 0
            guard read(device, kAudioDevicePropertyTransportType, into: &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBuiltIn else { continue }

            // A wired headset can also have built-in transport. The input source identifies
            // the internal microphone ('imic'), separately from the wired headset ('emic').
            var source: UInt32 = 0
            if read(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeInput, into: &source) == noErr {
                if source == 0x696D6963 { return device }
                continue
            }

            // Some Macs expose the dedicated internal device without a source selector.
            var uid: Unmanaged<CFString>? = nil
            if read(device, kAudioDevicePropertyDeviceUID, into: &uid) == noErr,
               uid?.takeRetainedValue() as String? == "BuiltInMicrophoneDevice" {
                return device
            }
        }
        throw SetupError.unavailable
    }

    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                into value: UnsafeMutablePointer<T>) -> OSStatus {
        var address = property(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, value)
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw SetupError.audio(operation, status) }
    }

    // File writes and finalization are serialized on the audio queue's callback queue.
    private final class Capture: @unchecked Sendable {
        private var file: ExtAudioFileRef?
        private var writeStatus = noErr
        private let bytesPerFrame: UInt32

        init(url: URL, format: AudioStreamBasicDescription) throws {
            bytesPerFrame = format.mBytesPerFrame
            var clientFormat = format
            var fileFormat = format
            fileFormat.mSampleRate = 16_000
            var audioFile: ExtAudioFileRef?
            try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &fileFormat, nil,
                                               AudioFileFlags.eraseFile.rawValue, &audioFile), "Opening recording file")
            guard let audioFile else { throw SetupError.unavailable }
            let status = ExtAudioFileSetProperty(audioFile, kExtAudioFileProperty_ClientDataFormat,
                                                 UInt32(MemoryLayout.size(ofValue: clientFormat)), &clientFormat)
            guard status == noErr else {
                ExtAudioFileDispose(audioFile)
                throw SetupError.audio("Configuring recording format", status)
            }
            file = audioFile
        }

        deinit {
            if let file { ExtAudioFileDispose(file) }
        }

        func write(_ buffer: AudioQueueBufferRef) {
            let data = buffer.pointee
            guard let file, writeStatus == noErr, data.mAudioDataByteSize > 0 else { return }
            var audio = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: data.mAudioDataByteSize, mData: data.mAudioData
            ))
            writeStatus = ExtAudioFileWrite(file, data.mAudioDataByteSize / bytesPerFrame, &audio)
        }

        func finish() -> OSStatus {
            guard let file else { return writeStatus }
            self.file = nil
            let status = ExtAudioFileDispose(file)
            return writeStatus == noErr ? status : writeStatus
        }
    }
}
