import Foundation
import XCTest
@testable import OpenDictation

@MainActor
final class TinyASRTests: XCTestCase {
    func testEnglishOnlyOptionAndAutomaticRecommendations() throws {
        let english = try XCTUnwrap(PredefinedModels.find(byName: "tinyasr-en"))
        XCTAssertEqual(PredefinedModels.all.filter { $0.engine == .tinyASR }.count, 1)
        XCTAssertEqual(english.filename, "tinyasr-en.tzf")
        XCTAssertEqual(english.pickerName, "TinyASR (English)")
        XCTAssertEqual(english.supportedLanguages, ["en": "English"])
        XCTAssertTrue(english.supportsLanguage("auto"))
        XCTAssertFalse(english.supportsLanguage("de"))
        XCTAssertEqual(URL(string: english.downloadURL)?.lastPathComponent, "en-ru-uk.tzf.gz")
        for tier in [PredefinedModels.ModelTier.tiny, .base, .large] {
            XCTAssertEqual(PredefinedModels.recommendedModel(forLanguage: "en", tier: tier).engine, .whisper)
        }
    }

    func testWordsJoinAcrossChunks() throws {
        var text = ""
        try TinyASRContext.appendWords(Data(#"[{"text":"Look"},{"text":"here."}]"#.utf8), to: &text)
        try TinyASRContext.appendWords(Data(#"[{"text":"Open"},{"text":"Dictation","join":true}]"#.utf8), to: &text)
        XCTAssertEqual(text, "Look here. OpenDictation")
        XCTAssertThrowsError(try TinyASRContext.appendWords(Data("invalid".utf8), to: &text))
    }

    func testFailedInstallDoesNotPublishModel() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent(TinyASRModel.english.filename)
        let archive = dir.appendingPathComponent("broken.gz")
        try Data("network error".utf8).write(to: archive)
        XCTAssertThrowsError(try TinyASRModel.install(archive: archive, destination: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertThrowsError(try TinyASRContext(modelURL: archive))
    }

    func testSelectionSurvivesRescanAndFallsBackWhenRemoved() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: "selectedLocalModel")
        let override = defaults.object(forKey: "isManualModelOverride")
        defer {
            defaults.set(previous, forKey: "selectedLocalModel")
            defaults.set(override, forKey: "isManualModelOverride")
        }
        let model = TinyASRModel.english
        let installed = dir.appendingPathComponent(model.filename)
        for name in [model.filename, "\(model.name).bin", "unknown.tzf", PredefinedModels.bundled.filename] {
            try Data("fixture".utf8).write(to: dir.appendingPathComponent(name))
        }
        let manager = ModelManager(modelsDirectory: dir)
        manager.isManualModelOverride = true
        manager.selectedModelName = model.name
        let restored = ModelManager(modelsDirectory: dir)
        await restored.checkAndUpgradeIfNeeded()
        XCTAssertEqual(restored.downloadedModels.count, 2)
        XCTAssertTrue(restored.isModelDownloaded(model.name))
        XCTAssertEqual(restored.selectedModel?.url.resolvingSymlinksInPath(), installed.resolvingSymlinksInPath())
        XCTAssertTrue(restored.isManualModelOverride)
        try FileManager.default.removeItem(at: installed)
        restored.loadDownloadedModels()
        restored.validateSelectedModelExists()
        XCTAssertEqual(restored.selectedModelName, PredefinedModels.bundled.name)
        XCTAssertFalse(restored.isManualModelOverride)
    }

    /// Opt in with a 16 kHz mono WAV containing the phrase "blue umbrella".
    /// Uses the same downloader, decoder and model switching as the app.
    func testSpokenDictation() async throws {
        guard let path = ProcessInfo.processInfo.environment["TINYASR_TEST_AUDIO"] else {
            throw XCTSkip("Provide TINYASR_TEST_AUDIO to download a pack and run a speech test.")
        }
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = URL(fileURLWithPath: path)
        let manager = ModelManager(modelsDirectory: dir)
        let model = TinyASRModel.english
        await manager.downloadModel(model)
        XCTAssertTrue(manager.downloadProgress.isEmpty)
        let installed = try XCTUnwrap(manager.downloadedModels.first { $0.name == model.name })
        let provider = LocalTranscriptionProvider.shared
        for language in ["en", "auto", "ja"] {
            let text = try await provider.transcribe(audioURL: audio, context: .prose, model: installed, language: language)
            print("TinyASR speech test (\(language)): \(text)")
            XCTAssertTrue(text.lowercased().contains("blue umbrella"), text)
        }
        let context = try TinyASRContext(modelURL: installed.url)
        let silence = [Float](repeating: 0, count: 32_000)
        XCTAssertEqual(try context.transcribe(samples: silence, context: .prose), "")
        XCTAssertThrowsError(try context.transcribe(samples: [], context: .prose))

        await manager.setupBundledModelIfNeeded()
        let whisper = try XCTUnwrap(manager.downloadedModels.first { $0.name == PredefinedModels.bundled.name })
        let old = try await provider.transcribe(audioURL: audio, context: .prose, model: whisper, language: "en")
        XCTAssertFalse(old.isEmpty)
        let again = try await provider.transcribe(audioURL: audio, context: .code, model: installed, language: "en")
        XCTAssertTrue(again.lowercased().contains("blue umbrella"), again)
        await provider.releaseContext()
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
