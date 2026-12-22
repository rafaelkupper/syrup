import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech
import Synchronization

struct AppleTranscriber: Transcriber {
    private let assetManager: TranscriberAssetManager
    private let allowAssetPreparation: Bool

    init(assetManager: TranscriberAssetManager, allowAssetPreparation: Bool = true) {
        self.assetManager = assetManager
        self.allowAssetPreparation = allowAssetPreparation
    }

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        let locale = request.locale
        let vocabulary = request.vocabulary
        let onPartialTranscript = request.onPartialTranscript
        let preferFastResults = request.preferFastResults
        let metrics = AppleTranscriberMetricsRecorder()
        let supportedLocale = try await metrics.measure(.assetReadiness) {
            try await assetManager.requireInstalled(locale: locale, allowPreparation: allowAssetPreparation)
        }
        let transcriber = SpeechTranscriber(
            locale: supportedLocale,
            transcriptionOptions: [],
            reportingOptions: Self.reportingOptions(
                preferFastResults: preferFastResults
            ),
            attributeOptions: []
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let analyzerFormat = await metrics.measure(.formatLookup) {
            await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        }
        guard let analyzerFormat else {
            throw TranscriptionError.noCompatibleAudioFormat
        }

        if request.inputMode == .file {
            return try await transcribeFile(
                audio,
                supportedLocale: supportedLocale,
                vocabulary: vocabulary,
                transcriber: transcriber,
                analyzer: analyzer,
                analyzerFormat: analyzerFormat,
                metrics: metrics
            )
        }

        let analyzerInput = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(AudioBufferStream.capacity))
        let resultsTask = Self.collectResults(
            from: transcriber,
            onPartialTranscript: onPartialTranscript
        )

        return try await withTaskCancellationHandler {
            do {
                try await metrics.measure(.prepareAndStart) {
                    if let context = Self.analysisContext(vocabulary: vocabulary) {
                        try await analyzer.setContext(context)
                    }
                    try await analyzer.prepareToAnalyze(in: analyzerFormat)
                    try await analyzer.start(inputSequence: analyzerInput.stream)
                }

                try Task.checkCancellation()

                return try await runWhileMonitoring {
                    try await metrics.measure(.audioConversionFeed) {
                        try await AnalyzerAudioFeedWorker(targetFormat: analyzerFormat)
                            .feed(audio, into: analyzerInput.continuation)
                    }

                    analyzerInput.continuation.finish()
                    try Task.checkCancellation()
                    try await metrics.measure(.finalization) {
                        try await withOperationTimeout(.seconds(15), error: TranscriptionError.finalizationTimedOut) {
                            try await analyzer.finalizeAndFinishThroughEndOfInput()
                        }
                    }
                    try Task.checkCancellation()
                    let transcript = try await metrics.measure(.resultCollection) {
                        try await withOperationTimeout(.seconds(15), error: TranscriptionError.finalizationTimedOut) { try await resultsTask.value }
                    }
                    try Task.checkCancellation()
                    return transcript
                } monitor: {
                    _ = try await awaitCancellableValue(of: resultsTask)
                }
            } catch is CancellationError {
                analyzerInput.continuation.finish()
                resultsTask.cancel()
                Task { await analyzer.cancelAndFinishNow() }
                throw CancellationError()
            } catch {
                await assetManager.invalidateInstalledLocale(supportedLocale)
                analyzerInput.continuation.finish()
                resultsTask.cancel()
                Task { await analyzer.cancelAndFinishNow() }
                throw error
            }
        } onCancel: {
            analyzerInput.continuation.finish()
            resultsTask.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// Demand-driven file path using `SpeechAnalyzer.analyzeSequence(_:)` + `finalizeAndFinish(through:)`.
    /// Never allocates a push queue ahead of demand, never invalidates installed locales on source or
    /// conversion errors, and maps an error-free non-cancelled `nil` `CMTime?` to `""`.
    private func transcribeFile(
        _ audio: AudioBufferSequence,
        supportedLocale: Locale,
        vocabulary: [String],
        transcriber: SpeechTranscriber,
        analyzer: SpeechAnalyzer,
        analyzerFormat: AVAudioFormat,
        metrics: AppleTranscriberMetricsRecorder
    ) async throws -> String {
        let tracker = FileAnalyzerInputTracker()
        let inputSequence = FileAnalyzerInputSequence(
            audio: audio,
            targetFormat: analyzerFormat,
            tracker: tracker
        )
        let resultsTask = Self.collectResults(
            from: transcriber,
            onPartialTranscript: nil
        )

        do {
            try await metrics.measure(.prepareAndStart) {
                if let context = Self.analysisContext(vocabulary: vocabulary) {
                    try await analyzer.setContext(context)
                }
                try await analyzer.prepareToAnalyze(in: analyzerFormat)
            }
            try Task.checkCancellation()

            return try await Self.runFileAnalysis(
                tracker: tracker,
                resultsTask: resultsTask,
                analyze: {
                    try await metrics.measure(.audioConversionFeed) {
                        try await analyzer.analyzeSequence(inputSequence)
                    }
                },
                finalizeThrough: { lastTime in
                    try await metrics.measure(.finalization) {
                        try await withOperationTimeout(.seconds(15), error: TranscriptionError.finalizationTimedOut) {
                            try await analyzer.finalizeAndFinish(through: lastTime)
                        }
                    }
                },
                collectFinalResult: {
                    try await metrics.measure(.resultCollection) {
                        try await withOperationTimeout(.seconds(15), error: TranscriptionError.finalizationTimedOut) {
                            try await resultsTask.value
                        }
                    }
                },
                cancelAndFinishNow: {
                    await analyzer.cancelAndFinishNow()
                }
            )
        } catch is CancellationError {
            resultsTask.cancel()
            Task { await analyzer.cancelAndFinishNow() }
            throw CancellationError()
        } catch {
            if Self.shouldInvalidateInstalledLocale(
                for: error,
                hadSourceOrConversionError: tracker.hadSourceOrConversionError
            ) {
                await assetManager.invalidateInstalledLocale(supportedLocale)
            }
            resultsTask.cancel()
            Task { await analyzer.cancelAndFinishNow() }
            throw error
        }
    }

    /// Testable core for demand-driven file analysis with `SpeechAnalyzer.analyzeSequence(_:)`.
    static func runFileAnalysis(
        tracker: FileAnalyzerInputTracker,
        resultsTask: Task<String, any Error>,
        analyze: @escaping @Sendable () async throws -> CMTime?,
        finalizeThrough: @escaping @Sendable (CMTime) async throws -> Void,
        collectFinalResult: @escaping @Sendable () async throws -> String,
        cancelAndFinishNow: @escaping @Sendable () async -> Void
    ) async throws -> String {
        try await withTaskCancellationHandler {
            try await runWhileMonitoring {
                let lastAudioTime: CMTime?
                do {
                    lastAudioTime = try await analyze()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if let sourceError = tracker.recordedError {
                        throw sourceError
                    }
                    throw error
                }

                try Task.checkCancellation()
                if let sourceError = tracker.recordedError {
                    throw sourceError
                }
                guard tracker.didCompleteDrain else {
                    throw MediaFileError.decodeFailed
                }
                guard let lastAudioTime else {
                    resultsTask.cancel()
                    await cancelAndFinishNow()
                    return ""
                }

                try await finalizeThrough(lastAudioTime)
                try Task.checkCancellation()
                let transcript = try await collectFinalResult()
                try Task.checkCancellation()
                return transcript
            } monitor: {
                _ = try await awaitCancellableValue(of: resultsTask)
            }
        } onCancel: {
            resultsTask.cancel()
            Task { await cancelAndFinishNow() }
        }
    }

    static func shouldInvalidateInstalledLocale(
        for error: any Error,
        hadSourceOrConversionError: Bool
    ) -> Bool {
        if hadSourceOrConversionError { return false }
        if error is CancellationError || error is MediaFileError || error is AudioRecordingError {
            return false
        }
        if let transcriptionError = error as? TranscriptionError {
            switch transcriptionError {
            case .audioConversionFailed, .noCompatibleAudioFormat:
                return false
            default:
                return true
            }
        }
        return true
    }

    /// Fast recognition is an explicit preference, independent of whether the
    /// cue displays volatile results. Accurate recognition is the default.
    static func reportingOptions(
        preferFastResults: Bool
    ) -> Set<SpeechTranscriber.ReportingOption> {
        preferFastResults ? [.volatileResults, .fastResults] : [.volatileResults]
    }

    static func analysisContext(vocabulary: [String]) -> AnalysisContext? {
        let terms = Array(vocabulary.prefix(GlossaryList.maximumUsedTerms))
        guard terms.isEmpty == false else { return nil }

        let context = AnalysisContext()
        context.contextualStrings[.general] = terms
        return context
    }

    private static func collectResults(
        from transcriber: SpeechTranscriber,
        onPartialTranscript: (@Sendable (String) -> Void)?
    ) -> Task<String, any Error> {
        Task {
            var finalized = ""
            var volatile = ""

            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalized += text
                        volatile = ""
                    } else {
                        volatile = text
                    }
                    onPartialTranscript?(finalized + volatile)
                }
            } catch is CancellationError {
                throw CancellationError()
            }

            return finalized + volatile
        }
    }
}

private enum AppleTranscriberMetricStage: String {
    case assetReadiness
    case formatLookup
    case prepareAndStart
    case audioConversionFeed
    case finalization
    case resultCollection

    var signpostName: StaticString {
        switch self {
        case .assetReadiness:
            "speech_asset_readiness"
        case .formatLookup:
            "speech_format_lookup"
        case .prepareAndStart:
            "speech_prepare_and_start"
        case .audioConversionFeed:
            "speech_audio_conversion_feed"
        case .finalization:
            "speech_finalization"
        case .resultCollection:
            "speech_result_collection"
        }
    }
}

private final class AppleTranscriberMetricsRecorder: @unchecked Sendable {
    private let clock = ContinuousClock()
    private let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "SpeechTranscription")
    private let signposter = OSSignposter(subsystem: "org.syrup.SyrupApp", category: "SpeechTranscription")
    private let transcriptionID = UUID()

    func measure<Value>(
        _ stage: AppleTranscriberMetricStage,
        operation: () async throws -> Value
    ) async throws -> Value {
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval(stage.signpostName, id: signpostID)
        let startedAt = clock.now

        do {
            let value = try await operation()
            finish(stage, state: state, startedAt: startedAt, outcome: "success")
            return value
        } catch is CancellationError {
            finish(stage, state: state, startedAt: startedAt, outcome: "canceled")
            throw CancellationError()
        } catch {
            finish(stage, state: state, startedAt: startedAt, outcome: "failed")
            throw error
        }
    }

    func measure<Value>(
        _ stage: AppleTranscriberMetricStage,
        operation: () async -> Value
    ) async -> Value {
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval(stage.signpostName, id: signpostID)
        let startedAt = clock.now
        let value = await operation()
        finish(stage, state: state, startedAt: startedAt, outcome: "success")
        return value
    }

    private func finish(
        _ stage: AppleTranscriberMetricStage,
        state: OSSignpostIntervalState,
        startedAt: ContinuousClock.Instant,
        outcome: String
    ) {
        let duration = startedAt.duration(to: clock.now)
        signposter.endInterval(stage.signpostName, state)
        logger.info(
            "speech_stage=\(stage.rawValue, privacy: .public) transcription_id=\(self.transcriptionID.uuidString, privacy: .public) outcome=\(outcome, privacy: .public) duration_ms=\(duration.millisecondsDescription, privacy: .public)"
        )
    }
}

actor AnalyzerAudioFeedWorker {
    private var converter: AnalyzerAudioConverter

    init(targetFormat: AVAudioFormat) {
        converter = AnalyzerAudioConverter(targetFormat: targetFormat)
    }

    func feed(
        _ audio: AudioBufferSequence,
        into continuation: AsyncStream<AnalyzerInput>.Continuation
    ) async throws {
        for try await buffer in audio {
            try Task.checkCancellation()
            let convertedBuffer = try converter.convert(buffer)
            if case .dropped = continuation.yield(AnalyzerInput(buffer: convertedBuffer)) {
                throw AudioRecordingError.audioBufferOverflow
            }
        }

        for convertedBuffer in try converter.finish() {
            try Task.checkCancellation()
            if case .dropped = continuation.yield(AnalyzerInput(buffer: convertedBuffer)) {
                throw AudioRecordingError.audioBufferOverflow
            }
        }
    }
}

/// Thread-safe completion and error state for `FileAnalyzerInputSequence`, allowing `AppleTranscriber`
/// to distinguish source/conversion errors and premature analyzer stops from normal EOF.
final class FileAnalyzerInputTracker: Sendable {
    private struct State {
        var sourceError: (any Error)?
        var conversionError: (any Error)?
        var didCompleteDrain = false
    }

    private let state = Mutex(State())

    var recordedError: (any Error)? {
        state.withLock { $0.sourceError ?? $0.conversionError }
    }

    var hadSourceOrConversionError: Bool {
        state.withLock { $0.sourceError != nil || $0.conversionError != nil }
    }

    var didCompleteDrain: Bool {
        state.withLock { $0.didCompleteDrain }
    }

    func recordSourceError(_ error: any Error) {
        state.withLock {
            if $0.sourceError == nil {
                $0.sourceError = error
            }
        }
    }

    func recordConversionError(_ error: any Error) {
        state.withLock {
            if $0.conversionError == nil {
                $0.conversionError = error
            }
        }
    }

    func markDrainCompleted() {
        state.withLock { $0.didCompleteDrain = true }
    }
}

/// Demand-driven `AsyncSequence` that pulls one PCM buffer at a time from `AudioBufferSequence`,
/// converts it to `SpeechAnalyzer`'s target format, skips zero-length outputs, and drains the
/// converter tail exactly once at upstream EOF.
struct FileAnalyzerInputSequence: AsyncSequence, Sendable {
    typealias Element = AnalyzerInput

    private let audio: AudioBufferSequence
    private let targetFormat: AVAudioFormat
    private let tracker: FileAnalyzerInputTracker

    init(
        audio: AudioBufferSequence,
        targetFormat: AVAudioFormat,
        tracker: FileAnalyzerInputTracker
    ) {
        self.audio = audio
        self.targetFormat = targetFormat
        self.tracker = tracker
    }

    func makeAsyncIterator() -> Iterator {
        Iterator(
            upstream: audio.makeAsyncIterator(),
            converter: AnalyzerAudioConverter(targetFormat: targetFormat),
            tracker: tracker
        )
    }

    struct Iterator: AsyncIteratorProtocol {
        private var upstream: AudioBufferSequence.AsyncIterator
        private var converter: AnalyzerAudioConverter
        private let tracker: FileAnalyzerInputTracker
        private var pendingTail: ArraySlice<AVAudioPCMBuffer> = []
        private var sourceEnded = false

        init(
            upstream: AudioBufferSequence.AsyncIterator,
            converter: AnalyzerAudioConverter,
            tracker: FileAnalyzerInputTracker
        ) {
            self.upstream = upstream
            self.converter = converter
            self.tracker = tracker
        }

        mutating func next() async throws -> AnalyzerInput? {
            try Task.checkCancellation()

            if let tailBuffer = pendingTail.popFirst() {
                return AnalyzerInput(buffer: tailBuffer)
            }
            if sourceEnded {
                tracker.markDrainCompleted()
                return nil
            }

            while true {
                try Task.checkCancellation()
                let nextBuffer: AVAudioPCMBuffer?
                do {
                    nextBuffer = try await upstream.next()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    tracker.recordSourceError(error)
                    throw error
                }
                try Task.checkCancellation()

                if let nextBuffer {
                    let converted: AVAudioPCMBuffer
                    do {
                        converted = try converter.convert(nextBuffer)
                    } catch {
                        tracker.recordConversionError(error)
                        throw error
                    }
                    if converted.frameLength == 0 {
                        continue
                    }
                    return AnalyzerInput(buffer: converted)
                }

                sourceEnded = true
                let drainedTail: [AVAudioPCMBuffer]
                do {
                    drainedTail = try converter.finish().filter { $0.frameLength > 0 }
                } catch {
                    tracker.recordConversionError(error)
                    throw error
                }
                if let firstTail = drainedTail.first {
                    pendingTail = drainedTail.dropFirst()
                    return AnalyzerInput(buffer: firstTail)
                }
                tracker.markDrainCompleted()
                return nil
            }
        }
    }
}

struct AnalyzerAudioConverter {
    private let targetFormat: AVAudioFormat
    private var fold = MonoFold()
    private var sourceFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var drainFrameCapacity: AVAudioFrameCount = 4096

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    mutating func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let buffer = targetFormat.channelCount == 1 ? fold.mono(from: buffer) ?? buffer : buffer
        guard formatsMatch(buffer.format, targetFormat) == false else {
            return buffer
        }

        if sourceFormat.map({ formatsMatch($0, buffer.format) }) != true {
            guard let newConverter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                throw TranscriptionError.audioConversionFailed
            }
            // Capture is Float32, folded above. Other sample types are averaged, not cut to one channel.
            newConverter.downmix = true
            sourceFormat = buffer.format
            converter = newConverter
        }

        guard let converter else {
            throw TranscriptionError.audioConversionFailed
        }

        let outputFrameCapacity = AVAudioFrameCount(
            max(1, Int(ceil(Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate)) + 1)
        )
        drainFrameCapacity = max(drainFrameCapacity, outputFrameCapacity)
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputFrameCapacity
        ) else {
            throw TranscriptionError.audioConversionFailed
        }

        let inputProvider = SingleBufferInputProvider(buffer: buffer)
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            inputProvider.nextBuffer(outStatus: outStatus)
        }

        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            return outputBuffer
        case .error:
            throw conversionError ?? TranscriptionError.audioConversionFailed
        @unknown default:
            throw TranscriptionError.audioConversionFailed
        }
    }

    mutating func finish() throws -> [AVAudioPCMBuffer] {
        guard let converter else {
            return []
        }

        var drainedBuffers: [AVAudioPCMBuffer] = []
        let inputProvider = EndOfStreamInputProvider()

        while true {
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: drainFrameCapacity
            ) else {
                throw TranscriptionError.audioConversionFailed
            }

            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                inputProvider.nextBuffer(outStatus: outStatus)
            }

            if outputBuffer.frameLength > 0 {
                drainedBuffers.append(outputBuffer)
            }

            switch status {
            case .haveData:
                continue
            case .inputRanDry:
                if outputBuffer.frameLength == 0 {
                    return drainedBuffers
                }
            case .endOfStream:
                return drainedBuffers
            case .error:
                throw conversionError ?? TranscriptionError.audioConversionFailed
            @unknown default:
                throw TranscriptionError.audioConversionFailed
            }
        }
    }

    private func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }
}

/// Folds captured channels into one, so speech is heard whichever input the microphone is on.
///
/// `AVAudioConverter` keeps only the first channel. Its `downmix` averages the two, which halves a
/// microphone on one input and cancels a balanced signal wired as left and inverted right. Here each
/// channel counts by its recent energy instead: one-sided speech keeps its level, matching channels
/// come out unchanged, and nothing clips, because the weights' magnitudes add up to one. Weights move
/// with every sample, not every buffer, so audio folds the same way however it was split.
private struct MonoFold {
    /// A pitch period or two. Shorter, and the weights ripple inside a vowel; longer, and one
    /// speaker's last syllable holds down the first syllable of a speaker on the other input.
    private static let memorySeconds = 0.02
    /// -120 dBFS, so digital silence has a weight to divide by.
    private static let silence = 1e-12

    /// Each channel's recent energy, negative while the channel is subtracted.
    private var weights: [Double] = []
    /// Each channel's recent product with the first one.
    private var products: [Double] = []

    /// Nil for a buffer that is already mono or does not hold Float32 samples.
    mutating func mono(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channelCount = Int(buffer.format.channelCount)
        guard channelCount > 1,
              let input = buffer.floatChannelData,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let output = mono.floatChannelData?[0]
        else {
            return nil
        }

        if weights.count != channelCount {
            weights = Array(repeating: 0, count: channelCount)
            products = weights
        }
        let rate = 1 / (Self.memorySeconds * buffer.format.sampleRate)
        let stride = buffer.stride
        for frame in 0..<Int(buffer.frameLength) {
            let first = Self.finite(input[0][frame * stride])
            var sum = 0.0
            var total = 0.0
            for channel in 0..<channelCount {
                let sample = Self.finite(input[channel][frame * stride])
                products[channel] += rate * (sample * first - products[channel])
                // Negative only for a channel that mirrors the first one within about 11 dB of its
                // level. Subtracting that channel keeps the pair from cancelling. A channel much
                // louder than the first is never subtracted, whatever faint crosstalk they share.
                let agreement = products[channel] + 0.25 * (weights[0] + abs(weights[channel]))
                weights[channel] += rate * (copysign(sample * sample + Self.silence, agreement) - weights[channel])
                sum += weights[channel] * sample
                total += abs(weights[channel])
            }
            output[frame] = Float(sum / total)
        }
        mono.frameLength = buffer.frameLength
        return mono
    }

    /// One invalid sample would otherwise stay in the running energies for the rest of the dictation.
    private static func finite(_ sample: Float) -> Double {
        sample.isFinite ? Double(sample) : 0
    }
}

private final class EndOfStreamInputProvider: @unchecked Sendable {
    private var didSignalEnd = false

    func nextBuffer(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if didSignalEnd {
            outStatus.pointee = .noDataNow
            return nil
        }

        didSignalEnd = true
        outStatus.pointee = .endOfStream
        return nil
    }
}

private final class SingleBufferInputProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var didProvideInput = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func nextBuffer(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if didProvideInput {
            outStatus.pointee = .noDataNow
            return nil
        }

        didProvideInput = true
        outStatus.pointee = .haveData
        return buffer
    }
}
