import CTinyASR
import Foundation

/// Owned by LocalTranscriptionProvider. Keep all native calls on that actor,
/// and create a fresh file decoder for each recording.
final class TinyASRContext {
    private let models: OpaquePointer

    init(modelURL: URL) throws {
        guard let vad = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx", subdirectory: "TinyASR") else {
            throw TinyASRError.missingResources
        }
        var error = [CChar](repeating: 0, count: 512)
        guard let loaded = tinyasr_load_file(modelURL.path, vad.path, &error, error.count) else {
            throw TinyASRError.engine(Self.decodeCString(error))
        }
        tinyasr_set_threads(loaded, 4)
        models = loaded
    }

    deinit {
        tinyasr_free(models)
    }

    func transcribe(samples: [Float], context: ContextProfile) throws -> String {
        guard !samples.isEmpty else { throw WhisperError.audioLoadFailed }
        // The language shared by Whisper and the cloud provider is deliberately
        // left untouched. This option always decodes English.
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, "en", 0, &error, error.count) else {
            throw TinyASRError.engine(Self.decodeCString(error))
        }
        defer { tinyasr_file_free(file) }
        if context == .code, let prompt = context.whisperPrompt {
            tinyasr_file_set_context(file, nil, prompt, nil, 0)
        }

        var text = ""
        func drain() throws {
            while let json = tinyasr_file_next(file) {
                try Task.checkCancellation()
                // The next native call invalidates the returned JSON.
                let data = Data(bytes: json, count: strlen(json))
                try Self.appendWords(data, to: &text)
            }
        }

        try samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { throw WhisperError.audioLoadFailed }
            let chunk = 16_000
            for offset in stride(from: 0, to: buffer.count, by: chunk) {
                try Task.checkCancellation()
                tinyasr_file_push(file, base + offset, min(chunk, buffer.count - offset))
                try drain()
            }
        }
        tinyasr_file_finish(file)
        try drain()
        return text
    }

    private static func decodeCString(_ bytes: [CChar]) -> String {
        String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    static func appendWords(_ data: Data, to text: inout String) throws {
        for word in try JSONDecoder().decode([Word].self, from: data) {
            if !text.isEmpty && word.join != true { text.append(" ") }
            text.append(word.text)
        }
    }
}

enum TinyASRError: LocalizedError {
    case missingResources
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .missingResources: return "TinyASR resources are missing or invalid. Reinstall OpenDictation."
        case .engine(let message): return "TinyASR: \(message)"
        }
    }
}
