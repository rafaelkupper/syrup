import FluidAudio
import Foundation

/// One loaded offline Core ML transcription session.
protocol OfflineSpeechSession: Sendable {
    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String
}

private struct LiveCohereSession: OfflineSpeechSession {
    let pipeline: CoherePipeline
    let models: CoherePipeline.LoadedModels

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
        try await pipeline.transcribeLong(
            audio: samples,
            models: models,
            language: CohereEngine.resolvedLanguage(for: languageCode)
        ).text
    }
}

private struct LiveSenseVoiceSession: OfflineSpeechSession {
    let manager: SenseVoiceManager

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
        try await manager.transcribe(audio: samples)
    }
}

private struct LiveParaformerSession: OfflineSpeechSession {
    let manager: ParaformerManager

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
        try await manager.transcribe(audio: samples)
    }
}

/// Shared lifecycle for offline FluidAudio engines: lazy load with 1-second warmup, serial decode, and unload.
actor OfflineSpeechEngine: ParakeetDecoding {
    typealias Loader = @Sendable (URL) async throws -> any OfflineSpeechSession

    private let loader: Loader
    private var session: (any OfflineSpeechSession)?

    init(loader: @escaping Loader) {
        FluidAudioLogging.silence()
        self.loader = loader
    }

    func load(from directory: URL) async throws {
        guard session == nil else { return }
        let loaded = try await loader(directory)
        _ = try await loaded.transcribe([Float](repeating: 0, count: 16_000), languageCode: "en")
        session = loaded
    }

    func unload() {
        session = nil
    }

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
        guard let session else { throw ParakeetError.notLoaded }
        return try await session.transcribe(samples, languageCode: languageCode)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Runs Cohere Transcribe 2.0 or 2.0 Nano locally on Apple Silicon via FluidAudio's Core ML pipeline.
enum CohereEngine {
    enum Model: Sendable {
        case transcribe2Nano
        case transcribe2

        var cohereModel: CohereAsrConfig.Model {
            switch self {
            case .transcribe2Nano: .transcribe2Nano
            case .transcribe2: .transcribe2
            }
        }

        var repo: Repo {
            cohereModel.repo
        }

        var folderName: String {
            switch self {
            case .transcribe2Nano: "cohere-transcribe-2.0-nano-q8"
            case .transcribe2: "cohere-transcribe-2.0-f16"
            }
        }
    }

    static let supportedLanguageCodes: Set<String> = Set(CohereAsrConfig.Language.allCases.map(\.rawValue))

    static func makeEngine(model: Model) -> OfflineSpeechEngine {
        OfflineSpeechEngine { directory in
            let loaded = try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: model.cohereModel
            )
            return LiveCohereSession(pipeline: CoherePipeline(), models: loaded)
        }
    }

    static func modelsExist(at directory: URL) -> Bool {
        ModelFiles.present([
            ModelNames.CohereTranscribe.encoderV3CompiledFile,
            ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
            ModelNames.CohereTranscribe.vocab,
        ], in: directory)
    }

    /// Validates FluidAudio's nested subfolder download (`<repo>/q8` or `<repo>/f16`) and moves it
    /// to the flat folder name expected by `SpeechModelCatalog.stagedDownload`.
    static func finalizeDownload(
        in root: URL,
        model: Model,
        fileManager: FileManager = .default
    ) throws {
        let downloaded = root.appending(path: model.repo.folderName, directoryHint: .isDirectory)
        guard modelsExist(at: downloaded) else {
            throw ParakeetError.incompleteDownload
        }
        let target = root.appending(path: model.folderName, directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: target.path(percentEncoded: false)) {
            try fileManager.removeItem(at: target)
        }
        try fileManager.moveItem(at: downloaded, to: target)
    }

    static func download(
        to root: URL,
        model: Model,
        progress: @escaping @Sendable (Double) -> Void,
        fetch: @Sendable (Repo, URL, @escaping @Sendable (Double) -> Void) async throws -> Void = defaultFetch
    ) async throws {
        try await fetch(model.repo, root, progress)
        try finalizeDownload(in: root, model: model)
    }

    static func resolvedLanguage(for languageCode: String?) -> CohereAsrConfig.Language? {
        languageCode.flatMap(CohereAsrConfig.Language.init(rawValue:))
    }

    private static let defaultFetch: @Sendable (Repo, URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { repo, root, progress in
        try await ModelHub.download(
            repo,
            to: root,
            progressHandler: { progress($0.fractionCompleted) }
        )
    }
}

/// Runs FunASR SenseVoiceSmall (INT8 ANE) locally on Apple Silicon for CJK and English dictation.
enum SenseVoiceEngine {
    private static let precision: SenseVoiceEncoderPrecision = .int8

    static func makeEngine() -> OfflineSpeechEngine {
        OfflineSpeechEngine { directory in
            let models = try SenseVoiceModels.load(from: directory, precision: precision)
            return LiveSenseVoiceSession(manager: SenseVoiceManager(models: models))
        }
    }

    static func modelDirectory(in root: URL) -> URL {
        root.appending(path: Repo.senseVoiceSmall.folderName, directoryHint: .isDirectory)
    }

    static func modelsExist(at directory: URL) -> Bool {
        SenseVoiceModels.modelsExist(at: directory, precision: precision)
    }

    static func verifyDownload(in root: URL) throws {
        guard modelsExist(at: modelDirectory(in: root)) else {
            throw ParakeetError.incompleteDownload
        }
    }

    static func download(
        to root: URL,
        progress: @escaping @Sendable (Double) -> Void,
        fetch: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void = defaultFetch
    ) async throws {
        try await fetch(root, progress)
        try verifyDownload(in: root)
    }

    private static let defaultFetch: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { root, progress in
        try await ModelHub.download(
            .senseVoiceSmall,
            to: root,
            variant: precision.rawValue,
            progressHandler: { progress($0.fractionCompleted) }
        )
    }
}

/// Runs FunASR Paraformer-large (INT8 ANE) locally on Apple Silicon for Mandarin Chinese and English.
enum ParaformerEngine {
    private static let precision: ParaformerPrecision = .int8
    /// Paraformer's parallel decoder ceiling is 512 frames (~30 s), so callers segment shorter windows.
    static let wholeDecodeLimit = ParakeetTranscriber.samples(milliseconds: 24_000)
    static let pauseSearch = ParakeetTranscriber.samples(milliseconds: 5_000)

    static func makeEngine() -> OfflineSpeechEngine {
        OfflineSpeechEngine { directory in
            let models = try ParaformerModels.load(from: directory, precision: precision)
            return LiveParaformerSession(manager: ParaformerManager(models: models))
        }
    }

    static func modelDirectory(in root: URL) -> URL {
        root.appending(path: Repo.paraformerLargeZh.folderName, directoryHint: .isDirectory)
    }

    static func modelsExist(at directory: URL) -> Bool {
        ParaformerModels.modelsExist(at: directory, precision: precision)
    }

    static func verifyDownload(in root: URL) throws {
        guard modelsExist(at: modelDirectory(in: root)) else {
            throw ParakeetError.incompleteDownload
        }
    }

    static func download(
        to root: URL,
        progress: @escaping @Sendable (Double) -> Void,
        fetch: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void = defaultFetch
    ) async throws {
        try await fetch(root, progress)
        try verifyDownload(in: root)
    }

    private static let defaultFetch: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { root, progress in
        try await ModelHub.download(
            .paraformerLargeZh,
            to: root,
            progressHandler: { progress($0.fractionCompleted) }
        )
    }
}
