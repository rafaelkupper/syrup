import AVFoundation
import CoreMedia
import Foundation
import Speech
import Synchronization
import Testing
@testable import Syrup

struct AppleTranscriberTests {
    @Test
    func onlyExplicitFastPreferenceEnablesFastResults() {
        let liveOptions = AppleTranscriber.reportingOptions(preferFastResults: true)
        let accurateOptions = AppleTranscriber.reportingOptions(preferFastResults: false)

        #expect(liveOptions.contains(.fastResults))
        #expect(liveOptions.contains(.volatileResults))
        #expect(accurateOptions.contains(.fastResults) == false)
        #expect(accurateOptions.contains(.volatileResults))
    }

    @Test
    func matchingFormatConversionReturnsOriginalBuffer() throws {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 16_000,
            channels: 1
        ))
        let buffer = try makeBuffer(format: format, frameLength: 1_600)
        var converter = AnalyzerAudioConverter(targetFormat: format)

        let converted = try converter.convert(buffer)

        #expect(converted === buffer)
    }

    @Test
    func conversionProducesTargetFormat() throws {
        let sourceFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: true
        ))
        let targetFormat = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 16_000,
            channels: 1
        ))
        let buffer = try makeBuffer(format: sourceFormat, frameLength: 4_800)
        var converter = AnalyzerAudioConverter(targetFormat: targetFormat)

        let converted = try converter.convert(buffer)

        #expect(converted.format.sampleRate == targetFormat.sampleRate)
        #expect(converted.format.channelCount == targetFormat.channelCount)
        #expect(converted.format.commonFormat == targetFormat.commonFormat)
        #expect(converted.format.isInterleaved == targetFormat.isInterleaved)
        #expect(converted.frameLength > 0)
    }

    @Test
    func finishDrainsConverterTailFrames() throws {
        let sourceFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: true
        ))
        let targetFormat = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 16_000,
            channels: 1
        ))
        let buffer = try makeBuffer(format: sourceFormat, frameLength: 4_096)
        var converter = AnalyzerAudioConverter(targetFormat: targetFormat)

        for _ in 0..<10 {
            _ = try converter.convert(buffer)
        }

        let drainedBuffers = try converter.finish()

        #expect(drainedBuffers.contains { $0.frameLength > 0 })
    }

    @Test
    func audioFeedWorkerYieldsConvertedAnalyzerInputs() async throws {
        let sourceFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: true
        ))
        // Exercise Float32 capture conversion into an analyzer-compatible format.
        let targetFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))
        let buffer = try makeBuffer(format: sourceFormat, frameLength: 4_800)
        let audioStream = AudioBufferSequence.makeStream()
        let analyzerInputStream = AsyncStream.makeStream(of: AnalyzerInput.self)
        let worker = AnalyzerAudioFeedWorker(targetFormat: targetFormat)

        audioStream.continuation.yield(buffer)
        audioStream.continuation.finish()

        try await worker.feed(audioStream.stream, into: analyzerInputStream.continuation)
        analyzerInputStream.continuation.finish()

        var inputCount = 0
        for await _ in analyzerInputStream.stream {
            inputCount += 1
        }

        #expect(inputCount > 0)
    }

    @Test
    func analysisContextUsesOnlyFirstHundredExactTerms() throws {
        let vocabulary = (1...101).map { "Term \($0)" }

        let context = try #require(AppleTranscriber.analysisContext(vocabulary: vocabulary))

        #expect(context.contextualStrings[.general] == Array(vocabulary.prefix(100)))
    }

    @Test
    func emptyVocabularyCreatesNoAnalysisContext() {
        let hasContext = AppleTranscriber.analysisContext(vocabulary: []).map { _ in true } ?? false

        #expect(hasContext == false)
    }

    @Test
    func fileAnalyzerInputSequencePullsPastTheLiveQueueLimitOnDemandAndDrainsConverterTail() async throws {
        let sourceFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))
        let targetFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))

        let totalChunks = AudioBufferStream.capacity + 64
        let framesPerChunk = 120
        let produced = Mutex(0)
        let upstreamCalls = Mutex(0)
        let stream = AudioBufferSequence {
            upstreamCalls.withLock { $0 += 1 }
            let nextIndex = produced.withLock { value -> Int? in
                guard value < totalChunks else { return nil }
                defer { value += 1 }
                return value
            }
            guard let nextIndex else { return nil }
            let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(framesPerChunk))!
            buffer.frameLength = AVAudioFrameCount(framesPerChunk)
            let channel = buffer.floatChannelData![0]
            for i in 0..<framesPerChunk {
                channel[i] = 0.25 * sin(Float(nextIndex * framesPerChunk + i) * 0.05)
            }
            return buffer
        }

        let tracker = FileAnalyzerInputTracker()
        let sequence = FileAnalyzerInputSequence(audio: stream, targetFormat: targetFormat, tracker: tracker)
        var iterator = sequence.makeAsyncIterator()

        // Zero upstream reads before first pull.
        #expect(produced.withLock { $0 } == 0)

        // Pull first converted chunk: demand-driven so upstream pulled only what was needed.
        let first = try #require(try await iterator.next())
        #expect(first.buffer.format.commonFormat == .pcmFormatInt16)
        #expect(first.buffer.format.sampleRate == 16_000)
        let afterFirst = produced.withLock { $0 }
        #expect(afterFirst >= 1 && afterFirst <= 2)

        // Drain past the live queue's limit through EOF, including converter tail frames.
        var inputCount = 1
        var totalOutputFrames = Int(first.buffer.frameLength)
        while let nextInput = try await iterator.next() {
            #expect(nextInput.buffer.frameLength > 0)
            inputCount += 1
            totalOutputFrames += Int(nextInput.buffer.frameLength)
        }

        #expect(produced.withLock { $0 } == totalChunks)
        #expect(upstreamCalls.withLock { $0 } == totalChunks + 1)
        #expect(inputCount > AudioBufferStream.capacity)
        #expect(totalOutputFrames >= totalChunks * 37)
        #expect(tracker.didCompleteDrain == true)
        #expect(tracker.hadSourceOrConversionError == false)
    }

    @Test
    func runFileAnalysisHandlesNilCMTimeEmptyResultCancellationWithPartialTimeEarlyStopAndMonitorFailure() async throws {
        // 1. Error-free non-cancelled nil CMTime? maps cleanly to "" without calling finalizeThrough.
        do {
            let tracker = FileAnalyzerInputTracker()
            tracker.markDrainCompleted()
            let finalizeCalled = Mutex(false)
            let cancelCalled = Mutex(false)
            let resultsTask = Task<String, any Error> {
                try await Task.sleep(for: .seconds(60))
                return "unused"
            }
            let text = try await AppleTranscriber.runFileAnalysis(
                tracker: tracker,
                resultsTask: resultsTask,
                analyze: { nil },
                finalizeThrough: { _ in finalizeCalled.withLock { $0 = true } },
                collectFinalResult: { "should not collect" },
                cancelAndFinishNow: { cancelCalled.withLock { $0 = true } }
            )
            #expect(text == "")
            #expect(finalizeCalled.withLock { $0 } == false)
            #expect(cancelCalled.withLock { $0 } == true)
        }

        // 2. Early stop (analyze returns a CMTime without draining source to EOF) fails with decodeFailed.
        do {
            let tracker = FileAnalyzerInputTracker()
            let resultsTask = Task<String, any Error> { "partial" }
            await #expect(throws: MediaFileError.decodeFailed) {
                _ = try await AppleTranscriber.runFileAnalysis(
                    tracker: tracker,
                    resultsTask: resultsTask,
                    analyze: { CMTime(value: 16_000, timescale: 16_000) },
                    finalizeThrough: { _ in },
                    collectFinalResult: { try await resultsTask.value },
                    cancelAndFinishNow: {}
                )
            }
        }

        // 3. Recorded source error wins even if analyze swallows it and returns a CMTime.
        do {
            let tracker = FileAnalyzerInputTracker()
            tracker.recordSourceError(MediaFileError.durationLimitExceeded)
            let resultsTask = Task<String, any Error> { "partial" }
            await #expect(throws: MediaFileError.durationLimitExceeded) {
                _ = try await AppleTranscriber.runFileAnalysis(
                    tracker: tracker,
                    resultsTask: resultsTask,
                    analyze: { CMTime(value: 16_000, timescale: 16_000) },
                    finalizeThrough: { _ in },
                    collectFinalResult: { try await resultsTask.value },
                    cancelAndFinishNow: {}
                )
            }
        }

        // 4. Cancellation while analyze returns a partial CMTime still throws CancellationError without finalizing.
        do {
            let tracker = FileAnalyzerInputTracker()
            tracker.markDrainCompleted()
            let finalizeCalled = Mutex(false)
            let resultsTask = Task<String, any Error> {
                try await Task.sleep(for: .seconds(60))
                return "partial"
            }
            let task = Task {
                try await AppleTranscriber.runFileAnalysis(
                    tracker: tracker,
                    resultsTask: resultsTask,
                    analyze: {
                        while Task.isCancelled == false {
                            await Task.yield()
                        }
                        // Simulate SpeechAnalyzer returning a partial CMTime on cancellation.
                        return CMTime(value: 8_000, timescale: 16_000)
                    },
                    finalizeThrough: { _ in finalizeCalled.withLock { $0 = true } },
                    collectFinalResult: { try await resultsTask.value },
                    cancelAndFinishNow: {}
                )
            }
            task.cancel()
            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
            #expect(finalizeCalled.withLock { $0 } == false)
        }

        // 5. Results task error cancels analysis via runWhileMonitoring.
        do {
            let tracker = FileAnalyzerInputTracker()
            let resultsTask = Task<String, any Error> {
                throw TranscriptionError.finalizationTimedOut
            }
            await #expect(throws: TranscriptionError.finalizationTimedOut) {
                _ = try await AppleTranscriber.runFileAnalysis(
                    tracker: tracker,
                    resultsTask: resultsTask,
                    analyze: {
                        try await Task.sleep(for: .seconds(60))
                        return nil
                    },
                    finalizeThrough: { _ in },
                    collectFinalResult: { try await resultsTask.value },
                    cancelAndFinishNow: {}
                )
            }
        }
    }

    @Test
    func sourceAndConversionErrorsNeverInvalidateInstalledLocales() {
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: MediaFileError.decodeFailed, hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: MediaFileError.durationLimitExceeded, hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: AudioRecordingError.audioBufferOverflow, hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: TranscriptionError.audioConversionFailed, hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: TranscriptionError.noCompatibleAudioFormat, hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: CancellationError(), hadSourceOrConversionError: false) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: FakeFailure.transcriber, hadSourceOrConversionError: true) == false)
        #expect(AppleTranscriber.shouldInvalidateInstalledLocale(for: TranscriptionError.finalizationTimedOut, hadSourceOrConversionError: false) == true)
    }

    private func makeBuffer(
        format: AVAudioFormat,
        frameLength: AVAudioFrameCount
    ) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: frameLength
        ))
        buffer.frameLength = frameLength
        return buffer
    }
}
