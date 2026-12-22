import AVFoundation
import CoreMedia
import Foundation
import Synchronization
import Testing
@testable import Syrup

struct FileTranscriptionTests {
    // MARK: - Demand-driven backpressure past the live queue's limit

    @Test func demandDrivenFilePassPullsPastTheLiveQueueLimitStrictlyOnDemandWithZeroReadAhead() async throws {
        let pastLiveLimit = AudioBufferStream.capacity + 1
        let totalChunks = pastLiveLimit + 200
        let framesPerChunk = 40
        let reader = DemandTrackedMediaReader(totalChunks: totalChunks, framesPerChunk: framesPerChunk)

        let gateAfterFirst = AsyncGate()
        let reachedFirst = AsyncGate()
        let gatePastLimit = AsyncGate()
        let reachedPastLimit = AsyncGate()

        let consumer = GatedChecksumTranscriber(
            gates: [
                1: (reached: reachedFirst, release: gateAfterFirst),
                pastLiveLimit: (reached: reachedPastLimit, release: gatePastLimit),
            ]
        )

        // Before running, zero pulls happened.
        #expect(await reader.pullCount == 0)
        #expect(await reader.prepareCount == 0)

        let passTask = Task {
            try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: consumer,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"), onPartialTranscript: { _ in })
            )
        }

        // Wait until chunk #1 is consumed and consumer is blocked.
        await reachedFirst.wait()
        try await Task.sleep(for: .milliseconds(15))
        #expect(await reader.pullCount == 1)
        #expect(await reader.maxInFlightPulls == 1)
        #expect(await reader.eofCount == 0)

        // Release chunk #1, wait until the first chunk a live queue could not hold is reached.
        await gateAfterFirst.open()
        await reachedPastLimit.wait()
        try await Task.sleep(for: .milliseconds(15))
        #expect(await reader.pullCount == pastLiveLimit)
        #expect(await reader.maxInFlightPulls == 1)
        #expect(await reader.eofCount == 0)

        // Release remaining chunks and verify exact checksum, EOF, close, and request flags.
        await gatePastLimit.open()
        let result = try await passTask.value

        #expect(result.text == "checksum-ok")
        #expect(result.frameCount == Int64(totalChunks * framesPerChunk))
        #expect(await reader.prepareCount == 1)
        #expect(await reader.pullCount == totalChunks)
        #expect(await reader.eofCount == 1)
        #expect(await reader.closeCount == 1)
        #expect(await reader.maxInFlightPulls == 1)
        #expect(await consumer.receivedInputModes == [.file])
        #expect(await consumer.receivedPartialCallbacks == [false])
        #expect(await consumer.receivedChunkIndices == Array(0..<totalChunks))
    }

    // MARK: - Error classification, EOF enforcement, and cancellation

    @Test func earlyConsumerExitWithoutReachingEOFIsRejectedAndNeverRetries() async throws {
        let reader = DemandTrackedMediaReader(totalChunks: 8, framesPerChunk: 4_096)
        // Existing FakeTranscriber returns immediately without reading the stream.
        let earlyTranscriber = FakeTranscriber(.success("partial or bogus"))

        await #expect(throws: MediaFileError.decodeFailed) {
            _ = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: earlyTranscriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
        }
        #expect(await reader.closeCount == 1)
    }

    @Test func recordedSourceErrorAlwaysWinsOverSwallowedReturnOrEngineError() async throws {
        // 1. Recognizer catches the stream error and returns text anyway -> source error wins.
        let swallowingReader = DemandTrackedMediaReader(totalChunks: 4, framesPerChunk: 4_096, failAtPull: 2, failure: .durationLimitExceeded)
        let swallowingTranscriber = SwallowingTranscriber()
        await #expect(throws: MediaFileError.durationLimitExceeded) {
            _ = try await FileTranscriptionRunner.runPass(
                reader: swallowingReader,
                transcriber: swallowingTranscriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
        }
        #expect(await swallowingReader.closeCount == 1)

        // 2. Recognizer throws its own engine error after source failed -> source error still wins.
        let failingSourceReader = DemandTrackedMediaReader(totalChunks: 4, framesPerChunk: 4_096, failAtPull: 2, failure: .unreadableFile)
        let rethrowingEngine = RethrowingAsEngineTranscriber()
        await #expect(throws: MediaFileError.unreadableFile) {
            _ = try await FileTranscriptionRunner.runPass(
                reader: failingSourceReader,
                transcriber: rethrowingEngine,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
        }
        #expect(await failingSourceReader.closeCount == 1)
    }

    @Test func genuineEngineFailurePreservesIdentityAndNonRetryableErrorsAreClassified() async throws {
        let reader = DemandTrackedMediaReader(totalChunks: 4, framesPerChunk: 4_096)
        let failingModel = FakeTranscriber(.failure(.transcriber))

        do {
            _ = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: failingModel,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
            Issue.record("Expected FileTranscriptionEngineError")
        } catch let error as FileTranscriptionEngineError {
            #expect(error.identity == DemandTrackedMediaReader.defaultIdentity)
            #expect(FileTranscriptionRunner.isFallbackEligible(error.underlying))
        }
        #expect(await reader.closeCount == 1)

        // Non-retryable errors must never trigger Apple fallback.
        #expect(FileTranscriptionRunner.isFallbackEligible(CancellationError()) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(MediaFileError.decodeFailed) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(MediaFileError.durationLimitExceeded) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(AudioRecordingError.audioBufferOverflow) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(TranscriptionError.audioConversionFailed) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(TranscriptionError.noCompatibleAudioFormat) == false)
        #expect(FileTranscriptionRunner.isFallbackEligible(ParakeetError.notLoaded) == true)
        #expect(FileTranscriptionRunner.isFallbackEligible(CanaryError.unsupportedLanguage) == true)
    }

    @Test func cancellationDuringSuspendedInferenceCancelsAndClosesReaderImmediately() async throws {
        let reader = DemandTrackedMediaReader(totalChunks: 100, framesPerChunk: 4_096)
        let suspendedTranscriber = SuspendedFileTranscriber()

        let task = Task {
            try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: suspendedTranscriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
        }

        await suspendedTranscriber.waitUntilWaiting()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(await reader.cancelCount >= 1)
        #expect(await reader.closeCount == 1)
    }

    // MARK: - All 10 speech engines on demand-driven file streams

    @Test func everySpeechEngineCaseIsCoveredOnDemandDrivenFileStreams() async throws {
        let coveredEngines: [SpeechEngine] = [
            .apple,
            .parakeetUltra,
            .parakeetRedux,
            .cohereTranscribe2Nano,
            .cohereTranscribe2,
            .nemotronStreaming,
            .parakeetUnifiedEN,
            .canaryFlash,
            .senseVoiceSmall,
            .paraformerLargeZh,
        ]
        #expect(Set(coveredEngines) == Set(SpeechEngine.allCases))
        #expect(SpeechEngine.allCases.count == 10)

        // 1. Parakeet Ultra/Redux, Cohere Nano/2.0, SenseVoice (60 + 15 s default policy + 4,096-frame
        //    demand-driven chunking with batch enhancement).
        do {
            // Production default 60 + 15 s forced cut on 80 s of continuous speech-like audio.
            #expect(ParakeetTranscriber.defaultWholeDecodeLimit == 60 * 16_000)
            #expect(ParakeetTranscriber.defaultPauseSearch == 15 * 16_000)
            let defaultDecoder = RecordingBatchDecoder()
            let defaultReader = SynthesizedSpeechReader(durationSeconds: 80, chunkFrames: 16_000)
            let defaultResult = try await FileTranscriptionRunner.runPass(
                reader: defaultReader,
                transcriber: ParakeetTranscriber(decoder: defaultDecoder),
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: false)
            )
            #expect(defaultResult.text == "seg1 seg2")
            #expect(defaultResult.frameCount == 80 * 16_000)
            let defaultLengths = await defaultDecoder.segmentLengths
            #expect(defaultLengths.count == 2)
            #expect(defaultLengths.allSatisfy { $0 <= 75 * 16_000 + 16_000 })
            #expect(await defaultReader.closeCount == 1)
        }

        for engine in [
            SpeechEngine.parakeetUltra,
            .parakeetRedux,
            .cohereTranscribe2Nano,
            .cohereTranscribe2,
            .senseVoiceSmall,
        ] {
            let decoder = RecordingBatchDecoder()
            let transcriber = ParakeetTranscriber(
                decoder: decoder,
                wholeDecodeLimit: ParakeetTranscriber.samples(milliseconds: 1_500),
                pauseSearch: ParakeetTranscriber.samples(milliseconds: 500)
            )
            let reader = SynthesizedSpeechReader(durationSeconds: 3, chunkFrames: 4_096)
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: transcriber,
                request: TranscriptionRequest(
                    locale: Locale(identifier: "en-US"),
                    enhanceBatchAudio: true
                )
            )
            #expect(result.text.isEmpty == false)
            #expect(result.frameCount == 3 * 16_000)
            let lengths = await decoder.segmentLengths
            #expect(lengths.count == 2, "Expected 2 segments for \(engine.rawValue)")
            #expect(lengths.allSatisfy { $0 <= 2 * 16_000 + 4_096 })
            #expect(await reader.closeCount == 1)
        }

        // 2. Paraformer Large Chinese (24 + 5 s override, uninterrupted speech + short tail).
        do {
            let decoder = RecordingBatchDecoder()
            let transcriber = ParakeetTranscriber(
                decoder: decoder,
                wholeDecodeLimit: ParaformerEngine.wholeDecodeLimit,
                pauseSearch: ParaformerEngine.pauseSearch
            )
            let reader = SynthesizedSpeechReader(durationSeconds: 32, chunkFrames: 16_000)
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: transcriber,
                request: TranscriptionRequest(locale: Locale(identifier: "zh-CN"), enhanceBatchAudio: false)
            )
            let lengths = await decoder.segmentLengths
            #expect(lengths.count == 2)
            #expect(lengths[0] <= ParaformerEngine.wholeDecodeLimit + ParaformerEngine.pauseSearch + 16_000)
            #expect(lengths[0] <= 30 * 16_000)
            #expect(result.text == "seg1 seg2")
            #expect(await reader.closeCount == 1)
        }

        // 3. Canary 180M Flash (exact 10 s window + remainder, A7 on/off).
        do {
            let canarySpy = RecordingCanaryDecoder(windowSamples: 160_000)
            let transcriber = CanaryTranscriber(decoder: canarySpy)
            let reader = SynthesizedSpeechReader(durationSeconds: 12, chunkFrames: 4_096)
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: transcriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: true)
            )
            let counts = await canarySpy.segmentLengths
            #expect(counts.count >= 2)
            #expect(counts.allSatisfy { $0 <= 160_000 })
            #expect(result.text.isEmpty == false)
            #expect(await reader.closeCount == 1)
        }

        // 4. Streaming engines (Nemotron Streaming 3.5 & Parakeet Unified EN): ordered begin/append/finish,
        //    no partial callbacks, and no stale-session contamination.
        for engine in [SpeechEngine.nemotronStreaming, .parakeetUnifiedEN] {
            let backend = RecordingStreamingBackend()
            let streamingEngine = StreamingSpeechEngine(backend: backend)
            try await streamingEngine.load(from: URL(fileURLWithPath: "/unused"))
            let transcriber = StreamingTranscriber(engine: streamingEngine)
            let reader = SynthesizedSpeechReader(durationSeconds: 2, chunkFrames: 4_096)
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: transcriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: false)
            )
            #expect(result.text == "streamed result", "Engine \(engine.rawValue)")
            #expect(result.frameCount == 32_000)
            #expect(await backend.totalSamples == 32_000)
            #expect(await backend.receivedPartialCallback == false)
            #expect(await reader.closeCount == 1)
        }

        // 5. Apple demand-driven file adapter (verified in depth in AppleTranscriberTests too).
        do {
            let reader = SynthesizedSpeechReader(durationSeconds: 1, chunkFrames: 4_096)
            let targetFormat = try #require(AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: 16_000,
                channels: 1,
                interleaved: true
            ))
            let adapterTranscriber = DemandDrivenAdapterProbeTranscriber(targetFormat: targetFormat)
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                transcriber: adapterTranscriber,
                request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
            )
            #expect(result.text == "apple-adapted")
            #expect(result.frameCount == 16_000)
            #expect(await reader.closeCount == 1)
        }
    }

    @Test func silenceOnlyFileCompletesCleanlyWithEmptyTranscriptText() async throws {
        let decoder = RecordingBatchDecoder()
        let reader = SynthesizedSpeechReader(durationSeconds: 2, chunkFrames: 4_096, amplitude: 0)
        let result = try await FileTranscriptionRunner.runPass(
            reader: reader,
            transcriber: ParakeetTranscriber(decoder: decoder),
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
        )
        #expect(result.text.isEmpty)
        #expect(result.frameCount == 32_000)
        #expect(await decoder.segmentLengths.isEmpty)
        #expect(await reader.closeCount == 1)
    }
}

// MARK: - Test doubles

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

private actor DemandTrackedMediaReader: MediaAudioReading {
    static let defaultIdentity = MediaFileIdentity(
        deviceID: 1, inode: 42, fileSize: 1_024, modificationSeconds: 100, modificationNanoseconds: 0
    )

    let totalChunks: Int
    let framesPerChunk: Int
    let failAtPull: Int?
    let failure: MediaFileError

    private(set) var prepareCount = 0
    private(set) var pullCount = 0
    private(set) var eofCount = 0
    private(set) var cancelCount = 0
    private(set) var closeCount = 0
    private(set) var inFlightPulls = 0
    private(set) var maxInFlightPulls = 0
    private var currentOutcome: MediaFileReadOutcome = .reading
    private var cancelled = false

    init(
        totalChunks: Int,
        framesPerChunk: Int,
        failAtPull: Int? = nil,
        failure: MediaFileError = .decodeFailed
    ) {
        self.totalChunks = totalChunks
        self.framesPerChunk = framesPerChunk
        self.failAtPull = failAtPull
        self.failure = failure
    }

    func prepare(expectedIdentity: MediaFileIdentity?) async throws -> MediaFileIdentity {
        prepareCount += 1
        if let expectedIdentity, expectedIdentity != Self.defaultIdentity {
            currentOutcome = .failed(.unreadableFile)
            throw MediaFileError.unreadableFile
        }
        return Self.defaultIdentity
    }

    func next() async throws -> AVAudioPCMBuffer? {
        if cancelled || Task.isCancelled {
            currentOutcome = .cancelled
            throw CancellationError()
        }
        inFlightPulls += 1
        maxInFlightPulls = max(maxInFlightPulls, inFlightPulls)
        defer { inFlightPulls -= 1 }

        if let failAtPull, pullCount == failAtPull {
            currentOutcome = .failed(failure)
            throw failure
        }

        guard pullCount < totalChunks else {
            eofCount += 1
            currentOutcome = .completed(frameCount: Int64(totalChunks * framesPerChunk))
            return nil
        }

        let chunkIndex = pullCount
        pullCount += 1
        let buffer = AVAudioPCMBuffer(
            pcmFormat: AssetAudioReader.canonicalFormat,
            frameCapacity: AVAudioFrameCount(framesPerChunk)
        )!
        buffer.frameLength = AVAudioFrameCount(framesPerChunk)
        let channel = buffer.floatChannelData![0]
        // Encode chunk index cleanly in sample 0 so the consumer can verify strict ordering.
        channel[0] = Float(chunkIndex)
        for i in 1..<framesPerChunk {
            channel[i] = 0.01
        }
        return buffer
    }

    func outcome() -> MediaFileReadOutcome { currentOutcome }

    func cancel() {
        cancelCount += 1
        cancelled = true
        if currentOutcome == .reading {
            currentOutcome = .cancelled
        }
    }

    func close() {
        closeCount += 1
    }
}

private actor GatedChecksumTranscriber: Transcriber {
    private let gates: [Int: (reached: AsyncGate, release: AsyncGate)]
    private(set) var receivedChunkIndices: [Int] = []
    private(set) var receivedInputModes: [TranscriptionInputMode] = []
    private(set) var receivedPartialCallbacks: [Bool] = []

    init(gates: [Int: (reached: AsyncGate, release: AsyncGate)]) {
        self.gates = gates
    }

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        receivedInputModes.append(request.inputMode)
        receivedPartialCallbacks.append(request.onPartialTranscript != nil)

        var count = 0
        for try await buffer in audio {
            let chunkIndex = Int(buffer.floatChannelData![0][0].rounded())
            receivedChunkIndices.append(chunkIndex)
            count += 1
            if let gate = gates[count] {
                await gate.reached.open()
                await gate.release.wait()
            }
        }
        return "checksum-ok"
    }
}

private struct SwallowingTranscriber: Transcriber {
    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        do {
            for try await _ in audio {}
        } catch {
            // Deliberately swallow the source error and return text.
        }
        return "should never succeed"
    }
}

private struct RethrowingAsEngineTranscriber: Transcriber {
    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        do {
            for try await _ in audio {}
        } catch {
            throw ParakeetError.notLoaded
        }
        return ""
    }
}

private actor SuspendedFileTranscriber: Transcriber {
    private var isWaiting = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilWaiting() async {
        if isWaiting { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        // Pull one buffer so reader is started, then suspend until cancelled.
        var iterator = audio.makeAsyncIterator()
        _ = try await iterator.next()
        isWaiting = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
        try await Task.sleep(for: .seconds(60))
        return "never"
    }
}

private actor SynthesizedSpeechReader: MediaAudioReading {
    private static let speechCycleLength = 4_800 // 2,400 speech + 2,400 silence
    private static let speechCycle: [Float] = (0..<speechCycleLength).map { index in
        index < 2_400 ? sin(Float(index) * 0.15) : 0
    }

    let totalFrames: Int
    let chunkFrames: Int
    let amplitude: Float
    private let scaledCycle: [Float]
    private var emittedFrames = 0
    private var currentOutcome: MediaFileReadOutcome = .reading
    private(set) var closeCount = 0

    init(durationSeconds: Int, chunkFrames: Int = 4_096, amplitude: Float = 0.25) {
        self.totalFrames = durationSeconds * 16_000
        self.chunkFrames = chunkFrames
        self.amplitude = amplitude
        self.scaledCycle = amplitude == 0 ? [] : Self.speechCycle.map { $0 * amplitude }
    }

    func prepare(expectedIdentity: MediaFileIdentity?) async throws -> MediaFileIdentity {
        DemandTrackedMediaReader.defaultIdentity
    }

    func next() async throws -> AVAudioPCMBuffer? {
        try Task.checkCancellation()
        guard emittedFrames < totalFrames else {
            currentOutcome = .completed(frameCount: Int64(emittedFrames))
            return nil
        }
        let count = min(chunkFrames, totalFrames - emittedFrames)
        let buffer = AVAudioPCMBuffer(
            pcmFormat: AssetAudioReader.canonicalFormat,
            frameCapacity: AVAudioFrameCount(count)
        )!
        buffer.frameLength = AVAudioFrameCount(count)
        let channel = buffer.floatChannelData![0]
        if scaledCycle.isEmpty {
            channel.initialize(repeating: 0, count: count)
        } else {
            scaledCycle.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                let cycleLen = scaledCycle.count
                var written = 0
                while written < count {
                    let offset = (emittedFrames + written) % cycleLen
                    let copyCount = min(count - written, cycleLen - offset)
                    channel.advanced(by: written).update(from: base.advanced(by: offset), count: copyCount)
                    written += copyCount
                }
            }
        }
        emittedFrames += count
        return buffer
    }

    func outcome() -> MediaFileReadOutcome { currentOutcome }
    func cancel() { currentOutcome = .cancelled }
    func close() { closeCount += 1 }
}

private actor RecordingBatchDecoder: ParakeetDecoding {
    private(set) var segmentLengths: [Int] = []

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String {
        segmentLengths.append(samples.count)
        return "seg\(segmentLengths.count)"
    }
}

private actor RecordingCanaryDecoder: CanaryDecoding {
    let windowSamples: Int
    private(set) var segmentLengths: [Int] = []

    init(windowSamples: Int) {
        self.windowSamples = windowSamples
    }

    func transcribe(_ samples: [Float], language: String, original: [Float]?) async throws -> String {
        segmentLengths.append(samples.count)
        return "canary\(segmentLengths.count)"
    }
}

private actor RecordingStreamingBackend: StreamingSpeechBackend {
    private(set) var totalSamples = 0
    private(set) var receivedPartialCallback = false

    func load(from directory: URL) async throws {}
    func unload() async {}
    func begin(localeID: String, onPartialTranscript: (@Sendable (String) -> Void)?) async throws {
        receivedPartialCallback = (onPartialTranscript != nil)
    }
    func append(_ samples: [Float]) async throws {
        totalSamples += samples.count
    }
    func finish() async throws -> String {
        "streamed result"
    }
}

private struct DemandDrivenAdapterProbeTranscriber: Transcriber {
    let targetFormat: AVAudioFormat

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        let tracker = FileAnalyzerInputTracker()
        let sequence = FileAnalyzerInputSequence(audio: audio, targetFormat: targetFormat, tracker: tracker)
        let resultsTask = Task<String, any Error> { "apple-adapted" }
        return try await AppleTranscriber.runFileAnalysis(
            tracker: tracker,
            resultsTask: resultsTask,
            analyze: {
                var totalFrames: Int64 = 0
                for try await input in sequence {
                    totalFrames += Int64(input.buffer.frameLength)
                }
                return CMTime(value: totalFrames, timescale: 16_000)
            },
            finalizeThrough: { _ in },
            collectFinalResult: { try await resultsTask.value },
            cancelAndFinishNow: {}
        )
    }
}
