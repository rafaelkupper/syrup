import AVFoundation
import FluidAudio
import Foundation
import Testing
@testable import Syrup

@MainActor
struct AdditionalSpeechEnginesTests {
    @Test func cohereLanguagesMatchFluidAudio() {
        #expect(SpeechEngine.cohereLanguageCodes == CohereEngine.supportedLanguageCodes)
        #expect(SpeechEngine.cohereLanguageCodes.count == 14)
        #expect(SpeechEngine.cohereTranscribe2Nano.languageSummary == "14 languages")
        #expect(SpeechEngine.cohereTranscribe2.languageSummary == "14 languages")
        for locale in ["pt-BR", "en-US", "ja-JP", "zh-CN", "ko-KR", "ar-SA", "vi-VN", "el-GR"] {
            #expect(SpeechEngine.cohereTranscribe2Nano.supports(localeID: locale))
            #expect(SpeechEngine.cohereTranscribe2.supports(localeID: locale))
        }
        #expect(SpeechEngine.cohereTranscribe2Nano.supports(localeID: "uk-UA") == false)
        #expect(SpeechEngine.cohereTranscribe2.supports(localeID: "uk-UA") == false)
        #expect(SpeechEngine.cohereTranscribe2Nano.supports(localeID: "") == false)
        #expect(SpeechEngine.cohereTranscribe2.supports(localeID: "") == false)
    }

    @Test func senseVoiceAndParaformerLanguagesAndMetadata() {
        #expect(SpeechEngine.senseVoiceSmall.languageSummary == "5 languages")
        for locale in ["zh-CN", "yue-HK", "en-US", "ja-JP", "ko-KR"] {
            #expect(SpeechEngine.senseVoiceSmall.supports(localeID: locale))
        }
        #expect(SpeechEngine.senseVoiceSmall.supports(localeID: "pt-BR") == false)
        #expect(SpeechEngine.senseVoiceSmall.supports(localeID: "") == false)

        #expect(SpeechEngine.paraformerLargeZh.languageSummary == "2 languages")
        #expect(SpeechEngine.paraformerLargeZh.supports(localeID: "zh-CN"))
        #expect(SpeechEngine.paraformerLargeZh.supports(localeID: "en-US"))
        #expect(SpeechEngine.paraformerLargeZh.supports(localeID: "ja-JP") == false)
        #expect(SpeechEngine.paraformerLargeZh.supports(localeID: "pt-BR") == false)
        #expect(SpeechEngine.paraformerLargeZh.supports(localeID: "") == false)

        for engine in [
            SpeechEngine.cohereTranscribe2Nano,
            .cohereTranscribe2,
            .senseVoiceSmall,
            .paraformerLargeZh,
        ] {
            #expect(engine.isStreaming == false)
            #expect(engine.takesVocabulary == false)
            #expect(engine.downloadSize?.isEmpty == false)
            #expect(engine.displayName.isEmpty == false)
            #expect(engine.tagline.isEmpty == false)
            #expect(engine.tradeoff.isEmpty == false)
            #expect(engine.measuredScores == (accuracy: 0, speed: 0))
        }
    }

    @Test func cohereDownloadAndFinalizeWithSpacesInPath() async throws {
        // Space in path distinguishes percentEncoded: false from true when checking existing targets.
        let root = FileManager.default.temporaryDirectory
            .appending(path: "Cohere Space \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let nano = CohereEngine.Model.transcribe2Nano
        #expect(nano.repo == .cohereTranscribe2NanoCoreml)
        #expect(CohereEngine.Model.transcribe2.repo == .cohereTranscribe2Coreml)
        #expect(nano.folderName == SpeechEngine.cohereTranscribe2Nano.modelFolder)
        #expect(CohereEngine.Model.transcribe2.folderName == SpeechEngine.cohereTranscribe2.modelFolder)

        // Incomplete download throws ParakeetError.incompleteDownload.
        await #expect(throws: ParakeetError.incompleteDownload) {
            try await CohereEngine.download(
                to: root,
                model: nano,
                progress: { _ in },
                fetch: { repo, destination, _ in
                    try FileManager.default.createDirectory(
                        at: destination.appending(path: repo.folderName, directoryHint: .isDirectory),
                        withIntermediateDirectories: true
                    )
                }
            )
        }

        // Pre-seed stale target folder to verify overwrite removes it before moving.
        let targetDir = root.appending(path: nano.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: targetDir.appending(path: "old.txt"))

        actor ProgressBox {
            var values: [Double] = []
            func record(_ v: Double) { values.append(v) }
        }
        let progressBox = ProgressBox()

        try await CohereEngine.download(
            to: root,
            model: nano,
            progress: { value in Task { await progressBox.record(value) } },
            fetch: { repo, destination, onProgress in
                onProgress(0.5)
                let downloaded = destination.appending(path: repo.folderName, directoryHint: .isDirectory)
                try Self.createCohereRequiredFiles(in: downloaded)
                onProgress(1.0)
            }
        )
        #expect(CohereEngine.modelsExist(at: targetDir))
        #expect(FileManager.default.fileExists(atPath: targetDir.appending(path: "old.txt").path(percentEncoded: false)) == false)
    }

    @Test func senseVoiceAndParaformerDownloadVerification() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SenseVoiceParaformer"), directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let senseDir = SenseVoiceEngine.modelDirectory(in: root)
        #expect(senseDir.lastPathComponent == SpeechEngine.senseVoiceSmall.modelFolder)
        await #expect(throws: ParakeetError.incompleteDownload) {
            try await SenseVoiceEngine.download(to: root, progress: { _ in }, fetch: { _, _ in })
        }
        try await SenseVoiceEngine.download(
            to: root,
            progress: { _ in },
            fetch: { destination, onProgress in
                onProgress(1.0)
                let dir = SenseVoiceEngine.modelDirectory(in: destination)
                try Self.createCompiledBundle(ModelNames.SenseVoice.preprocessorFile, in: dir)
                try Self.createCompiledBundle(ModelNames.SenseVoice.encoderInt8File, in: dir)
                try Data("{}".utf8).write(to: dir.appending(path: ModelNames.SenseVoice.vocabularyFile))
            }
        )
        #expect(SenseVoiceEngine.modelsExist(at: senseDir))

        let paraDir = ParaformerEngine.modelDirectory(in: root)
        #expect(paraDir.lastPathComponent == SpeechEngine.paraformerLargeZh.modelFolder)
        await #expect(throws: ParakeetError.incompleteDownload) {
            try await ParaformerEngine.download(to: root, progress: { _ in }, fetch: { _, _ in })
        }
        try await ParaformerEngine.download(
            to: root,
            progress: { _ in },
            fetch: { destination, onProgress in
                onProgress(1.0)
                let dir = ParaformerEngine.modelDirectory(in: destination)
                try Self.createCompiledBundle(ModelNames.ParaformerZh.preprocessorFile, in: dir)
                try Self.createCompiledBundle(ModelNames.ParaformerZh.encoderInt8File, in: dir)
                try Self.createCompiledBundle(ModelNames.ParaformerZh.cifAlphasFile, in: dir)
                try Self.createCompiledBundle(ModelNames.ParaformerZh.decoderInt8File, in: dir)
                try Data("{}".utf8).write(to: dir.appending(path: ModelNames.ParaformerZh.vocabularyFile))
            }
        )
        #expect(ParaformerEngine.modelsExist(at: paraDir))
    }

    @Test func offlineSpeechEngineLifecycleLoadWarmupTranscribeUnload() async throws {
        actor FakeSession: OfflineSpeechSession {
            var calls: [(count: Int, language: String?)] = []
            func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
                calls.append((samples.count, languageCode))
                return "  hello world \n"
            }
        }
        actor LoadCounter {
            var loads = 0
            func increment() { loads += 1 }
        }

        let session = FakeSession()
        let counter = LoadCounter()
        let engine = OfflineSpeechEngine { _ in
            await counter.increment()
            return session
        }

        // Before load, transcribe throws notLoaded.
        await #expect(throws: ParakeetError.notLoaded) {
            _ = try await engine.transcribe([Float](repeating: 0.1, count: 16_000), languageCode: "pt")
        }

        let dir = URL(fileURLWithPath: "/tmp/fake-model")
        try await engine.load(from: dir)
        #expect(await counter.loads == 1)
        // Warmup ran exactly once with 16,000 silence samples.
        let warmupCalls = await session.calls
        #expect(warmupCalls.count == 1)
        #expect(warmupCalls[0].count == 16_000)

        // Second load while already loaded is a no-op.
        try await engine.load(from: dir)
        #expect(await counter.loads == 1)

        // Transcribe passes samples + language and trims whitespace.
        let output = try await engine.transcribe([Float](repeating: 0.2, count: 8_000), languageCode: "pt")
        #expect(output == "hello world")
        let allCalls = await session.calls
        #expect(allCalls.count == 2)
        #expect(allCalls[1].language == "pt")

        // Unload clears the session so subsequent transcribe fails with notLoaded.
        await engine.unload()
        await #expect(throws: ParakeetError.notLoaded) {
            _ = try await engine.transcribe([Float](repeating: 0.1, count: 8_000), languageCode: "pt")
        }
    }

    @Test func liveEngineFactoriesFailCleanlyOnEmptyDirectories() async throws {
        let emptyDir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("EmptyEngineDir"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        #expect(CohereEngine.resolvedLanguage(for: "pt") == .portuguese)
        #expect(CohereEngine.resolvedLanguage(for: "ja") == .japanese)
        #expect(CohereEngine.resolvedLanguage(for: "xx") == nil)
        #expect(CohereEngine.resolvedLanguage(for: nil) == nil)

        for engine in [
            CohereEngine.makeEngine(model: .transcribe2Nano),
            CohereEngine.makeEngine(model: .transcribe2),
            SenseVoiceEngine.makeEngine(),
            ParaformerEngine.makeEngine(),
        ] {
            await #expect(throws: Error.self) {
                try await engine.load(from: emptyDir)
            }
        }
    }

    @Test func catalogLiveRegistersEveryDownloadableEngine() {
        let root = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("CatalogAllEngines"), directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = SpeechModelCatalog.live(storageDirectory: root)
        let downloadable = SpeechEngine.allCases.filter { $0 != .apple }
        #expect(Set(catalog.managers.keys) == Set(downloadable))
        #expect(Set(catalog.installed.keys) == Set(downloadable))
    }

    @Test func parakeetTranscriberHonorsCustomShorterWindowForParaformer() async throws {
        #expect(ParaformerEngine.wholeDecodeLimit + ParaformerEngine.pauseSearch < ParakeetTranscriber.samples(milliseconds: 30_000))

        actor SegmentRecorder: ParakeetDecoding {
            var counts: [Int] = []
            func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
                counts.append(samples.count)
                return "chunk"
            }
        }

        let decoder = SegmentRecorder()
        let transcriber = ParakeetTranscriber(
            decoder: decoder,
            wholeDecodeLimit: ParakeetTranscriber.samples(milliseconds: 2_000),
            pauseSearch: ParakeetTranscriber.samples(milliseconds: 500)
        )

        // Feed 2.0s of speech + silence pause (exact wholeDecodeLimit boundary -> cuts cleanly),
        // followed by 1.0s of speech + silence (2nd segment).
        let chunkSamples = ParakeetTranscriber.samples(milliseconds: 500)
        let stream = AudioBufferSequence { continuation in
            let segments: [(amplitude: Float, chunks: Int)] = [
                (0.0, 1),   // 0.0–0.5s quiet floor so dynamic range > 6 dB
                (0.4, 2),   // 0.5–1.5s speech
                (0.0, 1),   // 1.5–2.0s pause (exact wholeDecodeLimit = 2.0s -> cut!)
                (0.4, 1),   // 2.0–2.5s speech
                (0.0, 1),   // 2.5–3.0s quiet floor
            ]
            var phase = 0
            for segment in segments {
                for _ in 0..<segment.chunks {
                    let buffer = AVAudioPCMBuffer(pcmFormat: ParakeetTranscriber.format, frameCapacity: AVAudioFrameCount(chunkSamples))!
                    buffer.frameLength = AVAudioFrameCount(chunkSamples)
                    let ptr = buffer.floatChannelData![0]
                    for i in 0..<chunkSamples {
                        ptr[i] = sin(Float(phase) * 0.15) * segment.amplitude
                        phase += 1
                    }
                    continuation.yield(buffer)
                }
            }
            continuation.finish()
        }

        let text = try await transcriber.transcribe(
            stream,
            request: TranscriptionRequest(locale: Locale(identifier: "zh-CN"))
        )
        let counts = await decoder.counts
        #expect(counts.count == 2)
        // Must cut at the exact wholeDecodeLimit (2.0s) pause rather than waiting for 2.5s.
        #expect(counts[0] < ParakeetTranscriber.samples(milliseconds: 2_000))
        #expect(text == "chunk chunk")
    }

    @Test func parakeetTranscriberForcesCutAtExactLongestDecodeWithoutPause() async throws {
        actor SegmentRecorder: ParakeetDecoding {
            var counts: [Int] = []
            func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
                counts.append(samples.count)
                return "chunk"
            }
        }

        let decoder = SegmentRecorder()
        let transcriber = ParakeetTranscriber(
            decoder: decoder,
            wholeDecodeLimit: ParakeetTranscriber.samples(milliseconds: 2_000),
            pauseSearch: ParakeetTranscriber.samples(milliseconds: 500)
        )

        // Each 500ms buffer has 100ms quiet floor (0.05) + 400ms loud speech (0.4), so no 300ms
        // stretch is silent: pauseCut returns nil unless force == true.
        // At 2.5s (exact longestDecode), force must cut (counts[0] <= 2.5s) instead of waiting for 3.0s.
        let chunkSamples = ParakeetTranscriber.samples(milliseconds: 500)
        let quietPrefix = ParakeetTranscriber.samples(milliseconds: 100)
        let stream = AudioBufferSequence { continuation in
            var phase = 0
            for _ in 0..<7 {
                let buffer = AVAudioPCMBuffer(pcmFormat: ParakeetTranscriber.format, frameCapacity: AVAudioFrameCount(chunkSamples))!
                buffer.frameLength = AVAudioFrameCount(chunkSamples)
                let ptr = buffer.floatChannelData![0]
                for i in 0..<chunkSamples {
                    let amplitude: Float = i < quietPrefix ? 0.05 : 0.4
                    ptr[i] = sin(Float(phase) * 0.15) * amplitude
                    phase += 1
                }
                continuation.yield(buffer)
            }
            continuation.finish()
        }

        let text = try await transcriber.transcribe(
            stream,
            request: TranscriptionRequest(locale: Locale(identifier: "zh-CN"))
        )
        let counts = await decoder.counts
        #expect(counts.count == 2)
        #expect(counts[0] <= ParakeetTranscriber.samples(milliseconds: 2_500))
        #expect(text == "chunk chunk")
    }

    nonisolated private static func createCohereRequiredFiles(in directory: URL) throws {
        try createCompiledBundle(ModelNames.CohereTranscribe.encoderV3CompiledFile, in: directory)
        try createCompiledBundle(ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile, in: directory)
        try Data("{}".utf8).write(to: directory.appending(path: ModelNames.CohereTranscribe.vocab))
    }

    nonisolated private static func createCompiledBundle(_ name: String, in directory: URL) throws {
        let bundle = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data([0x01]).write(to: bundle.appending(path: "coremldata.bin"))
        try Data("program(1.3) {}".utf8).write(to: bundle.appending(path: "model.mil"))
    }
}
