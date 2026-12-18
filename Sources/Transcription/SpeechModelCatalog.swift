import Foundation

/// What the pipeline needs for one downloadable engine.
struct InstalledSpeechModel {
    let transcriber: any Transcriber
    let models: any SpeechModelProviding
}

/// Every downloadable speech model, each with its own folder and state.
@MainActor
final class SpeechModelCatalog {
    let managers: [SpeechEngine: SpeechModelManager]
    let installed: [SpeechEngine: InstalledSpeechModel]

    init(managers: [SpeechEngine: SpeechModelManager], transcribers: [SpeechEngine: any Transcriber]) {
        self.managers = managers
        installed = managers.reduce(into: [:]) { result, entry in
            guard let transcriber = transcribers[entry.key] else { return }
            result[entry.key] = InstalledSpeechModel(transcriber: transcriber, models: entry.value)
        }
    }

    func manager(for engine: SpeechEngine) -> SpeechModelManager? {
        managers[engine]
    }

    func unloadIdleModels(after interval: Duration) {
        for manager in managers.values {
            manager.unloadIfIdle(after: interval)
        }
    }

    /// Ultra replaced Parakeet v3 after 0.9. Ultra downloads in place of a v3 download left by 0.9, so
    /// the workflows that chose v3 keep a model on this Mac. The v3 folder is removed only once Ultra is
    /// on disk: if the download fails, v3 stays, and its folder makes the next launch try again.
    func replaceRetiredParakeetV3() {
        guard let ultra = managers[.parakeetUltra] else { return }
        let retired = ultra.directory.deletingLastPathComponent()
            .appending(path: SpeechEngine.retiredParakeetV3Folder, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: retired.path(percentEncoded: false)) else { return }
        ultra.replace(retired)
    }

    static func live(storageDirectory: URL? = nil) -> SpeechModelCatalog {
        FluidAudioLogging.silence()
        let ultra = ParakeetEngine(model: .ultra)
        let redux = ParakeetEngine(model: .redux)
        let cohereNano = CohereEngine.makeEngine(model: .transcribe2Nano)
        let cohere2 = CohereEngine.makeEngine(model: .transcribe2)
        let nemotron = StreamingSpeechEngine(backend: NemotronBackend())
        let unified = StreamingSpeechEngine(backend: ParakeetUnifiedBackend())
        let canary = CanaryEngine()
        let senseVoice = SenseVoiceEngine.makeEngine()
        let paraformer = ParaformerEngine.makeEngine()
        let managers: [SpeechEngine: SpeechModelManager] = [
            .parakeetUltra: stagedManager(
                .parakeetUltra, storageDirectory: storageDirectory,
                modelsExist: { ParakeetEngine.modelsExist(at: $0, model: .ultra) },
                download: { try await ParakeetEngine.download(to: $0, model: .ultra, progress: $1) },
                load: { try await ultra.load(from: $0) },
                unload: { await ultra.unload() }
            ),
            .parakeetRedux: stagedManager(
                .parakeetRedux, storageDirectory: storageDirectory,
                modelsExist: { ParakeetEngine.modelsExist(at: $0, model: .redux) },
                download: { try await ParakeetEngine.download(to: $0, model: .redux, progress: $1) },
                load: { try await redux.load(from: $0) },
                unload: { await redux.unload() }
            ),
            .cohereTranscribe2Nano: stagedManager(
                .cohereTranscribe2Nano, storageDirectory: storageDirectory,
                modelsExist: { CohereEngine.modelsExist(at: $0) },
                download: { try await CohereEngine.download(to: $0, model: .transcribe2Nano, progress: $1) },
                load: { try await cohereNano.load(from: $0) },
                unload: { await cohereNano.unload() }
            ),
            .cohereTranscribe2: stagedManager(
                .cohereTranscribe2, storageDirectory: storageDirectory,
                modelsExist: { CohereEngine.modelsExist(at: $0) },
                download: { try await CohereEngine.download(to: $0, model: .transcribe2, progress: $1) },
                load: { try await cohere2.load(from: $0) },
                unload: { await cohere2.unload() }
            ),
            .nemotronStreaming: stagedManager(
                .nemotronStreaming, engine: nemotron, storageDirectory: storageDirectory,
                modelsExist: { NemotronBackend.modelsExist(at: $0) },
                download: { try await NemotronBackend.download(to: $0, progress: $1) }
            ),
            .parakeetUnifiedEN: stagedManager(
                .parakeetUnifiedEN, engine: unified, storageDirectory: storageDirectory,
                modelsExist: { ParakeetUnifiedBackend.modelsExist(at: $0) },
                download: { try await ParakeetUnifiedBackend.download(to: $0, progress: $1) }
            ),
            .canaryFlash: stagedManager(
                .canaryFlash, storageDirectory: storageDirectory,
                modelsExist: { CanaryModel.isComplete(at: $0) },
                download: { try await CanaryModel.download(to: $0, progress: $1) },
                load: { try await canary.load(from: $0) },
                unload: { await canary.unload() }
            ),
            .senseVoiceSmall: stagedManager(
                .senseVoiceSmall, storageDirectory: storageDirectory,
                modelsExist: { SenseVoiceEngine.modelsExist(at: $0) },
                download: { try await SenseVoiceEngine.download(to: $0, progress: $1) },
                load: { try await senseVoice.load(from: $0) },
                unload: { await senseVoice.unload() }
            ),
            .paraformerLargeZh: stagedManager(
                .paraformerLargeZh, storageDirectory: storageDirectory,
                modelsExist: { ParaformerEngine.modelsExist(at: $0) },
                download: { try await ParaformerEngine.download(to: $0, progress: $1) },
                load: { try await paraformer.load(from: $0) },
                unload: { await paraformer.unload() }
            ),
        ]
        return SpeechModelCatalog(managers: managers, transcribers: [
            .parakeetUltra: ParakeetTranscriber(decoder: ultra),
            .parakeetRedux: ParakeetTranscriber(decoder: redux),
            .cohereTranscribe2Nano: ParakeetTranscriber(decoder: cohereNano),
            .cohereTranscribe2: ParakeetTranscriber(decoder: cohere2),
            .nemotronStreaming: StreamingTranscriber(engine: nemotron),
            .parakeetUnifiedEN: StreamingTranscriber(engine: unified),
            .canaryFlash: CanaryTranscriber(decoder: canary),
            .senseVoiceSmall: ParakeetTranscriber(decoder: senseVoice),
            .paraformerLargeZh: ParakeetTranscriber(
                decoder: paraformer,
                wholeDecodeLimit: ParaformerEngine.wholeDecodeLimit,
                pauseSearch: ParaformerEngine.pauseSearch
            ),
        ])
    }

    /// Downloads into a hidden folder and moves the finished model into place,
    /// so a model folder that exists is always complete.
    private static func stagedManager(
        _ speechEngine: SpeechEngine,
        engine: StreamingSpeechEngine,
        storageDirectory: URL?,
        modelsExist: @escaping @Sendable (URL) -> Bool,
        download: @escaping @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void
    ) -> SpeechModelManager {
        stagedManager(
            speechEngine, storageDirectory: storageDirectory, modelsExist: modelsExist, download: download,
            load: { try await engine.load(from: $0) }, unload: { await engine.unload() }
        )
    }

    /// Downloads into a staging folder, then moves the finished model into place. A complete model
    /// already at the destination is kept and nothing downloads. An incomplete folder there is
    /// replaced; otherwise the move would fail on every retry until the person chose Delete.
    static func stagedDownload(
        into directory: URL,
        modelsExist: @Sendable (URL) -> Bool,
        download: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard modelsExist(directory) == false else { return }
        let staging = SpeechModelManager.stagingDirectory(for: directory)
        try await download(staging, progress)
        // A cancelled download that finished anyway is not moved into place; the next one keeps it.
        try Task.checkCancellation()
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fileManager.removeItem(at: directory)
            // Removing a large incomplete folder takes a moment; a Cancel during it still wins.
            try Task.checkCancellation()
        }
        try fileManager.moveItem(
            at: staging.appending(path: directory.lastPathComponent, directoryHint: .isDirectory),
            to: directory
        )
        // The model is in place; an empty staging folder left behind is not a failed download.
        try? fileManager.removeItem(at: staging)
    }

    private static func stagedManager(
        _ speechEngine: SpeechEngine,
        storageDirectory: URL?,
        modelsExist: @escaping @Sendable (URL) -> Bool,
        download: @escaping @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void,
        load: @escaping @Sendable (URL) async throws -> Void,
        unload: @escaping @Sendable () async -> Void
    ) -> SpeechModelManager {
        SpeechModelManager(
            engine: speechEngine,
            operations: .init(
                modelsExist: modelsExist,
                download: { directory, progress in
                    try await stagedDownload(into: directory, modelsExist: modelsExist, download: download, progress: progress)
                },
                load: load,
                unload: unload
            ),
            isSupported: ParakeetEngine.isSupported,
            storageDirectory: storageDirectory
        )
    }
}
