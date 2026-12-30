import Foundation
import os.log

/// Serializes access to the selected local speech engine and caches one model at a time.
actor LocalTranscriptionProvider: TranscriptionProvider {
    
    // MARK: - Singleton
    
    static let shared = LocalTranscriptionProvider()
    
    // MARK: - Properties
    
    private let logger = Logger.app(category: "LocalTranscriptionProvider")
    
    private enum Engine {
        case whisper(WhisperContext)
        case tinyASR(TinyASRContext)
    }

    private var cached: (url: URL, engine: Engine)?

    private init() {}
    
    // MARK: - TranscriptionProvider
    
    /// Transcribes the audio file at the given URL using the selected local model.
    func transcribe(audioURL: URL, context: ContextProfile) async throws -> String {
        // Get selected model from ModelManager, with fallback to any available model
        let modelManager = await ModelManager.shared
        
        let selectedModel = await resolveAvailableModel(modelManager: modelManager)
        guard let selectedModel else {
            logger.error("No speech models available")
            throw WhisperError.modelNotFound
        }
        
        let language = UserDefaults.standard.string(forKey: "language") ?? "auto"
        return try await transcribe(audioURL: audioURL, context: context, model: selectedModel, language: language)
    }

    func transcribe(audioURL: URL, context: ContextProfile, model: DownloadedModel, language: String) async throws -> String {
        let samples: [Float]
        do {
            samples = try loadAudioSamples(from: audioURL)
        } catch {
            logger.error("Failed to load audio: \(error.localizedDescription)")
            throw WhisperError.audioLoadFailed
        }
        try Task.checkCancellation()
        let rawText: String
        switch try await engine(for: model) {
        case .tinyASR(let recognizer):
            rawText = try recognizer.transcribe(samples: samples, context: context)
        case .whisper(let recognizer):
            rawText = try await recognizer.transcribe(samples: samples, language: language, prompt: context.whisperPrompt)
        }
        return TranscriptionOutputFilter.filter(rawText)
    }

    // MARK: - Model Management

    private func engine(for model: DownloadedModel) async throws -> Engine {
        if let cached, cached.url == model.url { return cached.engine }
        releaseContext()
        logger.info("Loading model: \(model.name)")
        let engine: Engine
        if PredefinedModels.find(byName: model.name)?.engine == .tinyASR {
            engine = .tinyASR(try TinyASRContext(modelURL: model.url))
        } else {
            engine = .whisper(try await WhisperContext.createContext(path: model.url.path))
        }
        cached = (model.url, engine)
        return engine
    }

    /// Both engines free native resources on deinit. In-flight work keeps
    /// its own reference until it finishes, even if the selection changes.
    func releaseContext() {
        cached = nil
    }

    // MARK: - Model Resolution
    
    /// Resolves the model to use for transcription, with graceful fallback.
    /// Apple philosophy: always try to find a working model rather than failing.
    ///
    /// Priority:
    /// 1. Selected model (if downloaded)
    /// 2. Bundled model (ggml-tiny)
    /// 3. Any downloaded model
    /// 4. nil (no models available)
    private func resolveAvailableModel(modelManager: ModelManager) async -> DownloadedModel? {
        // First try: selected model
        if let selected = await modelManager.selectedModel {
            return selected
        }
        
        let downloadedModels = await modelManager.downloadedModels
        
        // Second try: bundled model
        let bundledName = PredefinedModels.bundled.name
        if let bundled = downloadedModels.first(where: { $0.name == bundledName }) {
            logger.info("Selected model not available, falling back to bundled: \(bundledName)")
            await MainActor.run {
                modelManager.selectedModelName = bundledName
            }
            return bundled
        }
        
        // Third try: any available model
        if let anyModel = downloadedModels.first {
            logger.info("Bundled model not available, falling back to: \(anyModel.name)")
            await MainActor.run {
                modelManager.selectedModelName = anyModel.name
            }
            return anyModel
        }
        
        // No models available
        logger.warning("No speech models available for transcription")
        return nil
    }
}
