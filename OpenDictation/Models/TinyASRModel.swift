import CryptoKit
import Foundation
import zlib

/// TinyASR's reference app uses en-ru-uk for English dictation. Pin the
/// compressed model to a specific revision and verify its published LFS hash.
enum TinyASRModel {
    private static let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
    private static let sha256 = "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"

    static let english = LocalModel(
        id: UUID(),
        name: "tinyasr-en",
        displayName: "TinyASR (English)",
        size: "33 MB",
        downloadURL: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/models/en-ru-uk.tzf.gz",
        isMultilingual: false,
        description: "English dictation on this Mac. No language detection.",
        engine: .tinyASR
    )

    /// Verify the exact compressed bytes before extracting. Only publish a fully
    /// written model, so an interrupted install cannot appear in the picker.
    static func install(archive: URL, destination: URL) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == sha256, let input = gzopen(archive.path, "rb") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { gzclose(input) }

        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Data().write(to: temporary)
        let file = try FileHandle(forWritingTo: temporary)
        var buffer = Data(count: 128 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                gzread(input, bytes.baseAddress, UInt32(bytes.count))
            }
            guard count >= 0 else { throw CocoaError(.fileReadCorruptFile) }
            if count == 0 { break }
            try file.write(contentsOf: buffer.prefix(Int(count)))
        }
        try file.close()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}
