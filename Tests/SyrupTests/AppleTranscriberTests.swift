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

    /// Speech on one input, on both, or wired as left and inverted right converts to what a mono
    /// microphone gives: same level, same waveform, no clipping at full scale.
    @Test(.serialized, arguments: [16_000.0, 44_100, 48_000], [(1, 0), (0, 1), (1, 1), (1, -1)] as [(Float, Float)])
    func stereoCaptureConvertsLikeAMonoMicrophone(sampleRate: Double, gains: (Float, Float)) throws {
        let speech = Self.speech(sampleRate: sampleRate)
        let expected = try Self.convert([try Self.capture([speech], sampleRate: sampleRate)])

        let converted = try Self.convert([try Self.capture(
            [speech.map { $0 * gains.0 }, speech.map { $0 * gains.1 }], sampleRate: sampleRate)])

        #expect(expected.contains { abs($0) > 0.99 })
        #expect(converted.count == expected.count)
        #expect(zip(converted, expected).allSatisfy { abs($0 - $1) < 0.001 })
    }

    /// Two inputs that hear one voice at any balance, in or out of phase, stay within 1 dB of the
    /// louder one. Averaging them would lose 6 dB at one end and everything at the other.
    @Test(.serialized, arguments: [1, 0.7, 0.42, 0.28, 0.25, 0.1, 0.001, 0, -0.001, -0.1, -0.25, -0.28, -0.42, -0.7, -1] as [Float])
    func aQuieterOrInvertedSecondInputNeverHidesTheVoice(gain: Float) throws {
        let voice = Self.speech(sampleRate: 16_000)
        let other = voice.map { $0 * gain }

        for channels in [[voice, other], [other, voice]] {
            let level = Self.decibels(try Self.convert([try Self.capture(channels, sampleRate: 16_000)]), relativeTo: voice)
            #expect(abs(level) < 1)
        }
    }

    /// Hum on an input nobody uses, and that input's inverted crosstalk, do not disturb the voice.
    @Test func noiseOnTheUnusedInputBarelyTouchesTheVoice() throws {
        let voice = Self.speech(sampleRate: 16_000)
        let hum = Self.tone(60, sampleRate: 16_000).map { $0 * 0.01 }
        let crosstalk = zip(voice, Self.tone(3_100, sampleRate: 16_000)).map { $0 * -0.001 + $1 * 0.0003 }

        for unused in [hum, crosstalk] {
            for channels in [[voice, unused], [unused, voice]] {
                let converted = try Self.convert([try Self.capture(channels, sampleRate: 16_000)])
                let error = zip(converted, voice).map { $0 - $1 }
                #expect(Self.decibels(error, relativeTo: voice) < -30)
            }
        }
    }

    @Test func differentSoundsOnEachInputAreBothHeard() throws {
        let left = Self.tone(300, sampleRate: 48_000).map { $0 * 0.5 }
        let right = Self.tone(1_100, sampleRate: 48_000).map { $0 * 0.5 }

        let converted = try Self.convert([try Self.capture([left, right], sampleRate: 48_000)])

        for frequency in [300.0, 1_100] {
            let reference = Self.tone(frequency, sampleRate: 16_000)
            let projection = zip(converted, reference).reduce(0) { $0 + $1.0 * $1.1 } / reference.reduce(0) { $0 + $1 * $1 }
            #expect(abs(projection - 0.25) < 0.01)
        }
    }

    /// Two speakers, one on each input. The second starts at full level the moment the first stops, and
    /// still loses under 7 dB of the first 30 ms. A 50 ms memory would lose 11 dB, a 100 ms one 16 dB.
    @Test func aSpeakerOnTheOtherInputIsHeardFromTheFirstSyllable() throws {
        let sampleRate = 16_000.0
        let voice = Self.tone(200, sampleRate: sampleRate).map { $0 * 0.5 }
        let silence = [Float](repeating: 0, count: voice.count)

        for channels in [[voice + silence, silence + voice], [silence + voice, voice + silence]] {
            let converted = try Self.convert([try Self.capture(channels, sampleRate: sampleRate)])
            try #require(converted.count == 2 * voice.count)
            let onset = Array(converted[voice.count..<(voice.count + 480)])
            let settled = Array(converted[(voice.count + 1_600)...])
            #expect(Self.decibels(onset, relativeTo: Array(voice[..<480])) > -7)
            #expect(abs(Self.decibels(settled, relativeTo: Array(voice[1_600...]))) < 0.1)
        }
    }

    /// The offline pass receives the whole recording as one buffer, the live one 20 ms at a time.
    @Test func stereoFoldsTheSameHoweverItIsSplit() throws {
        let left = Self.speech(sampleRate: 16_000)
        let right = Self.tone(170, sampleRate: 16_000).map { $0 * 0.3 }
        let whole = try Self.convert([try Self.capture([left, right], sampleRate: 16_000)])

        for frames in [1, 7, 320] {
            let buffers = try stride(from: 0, to: left.count, by: frames).map { start in
                let end = min(start + frames, left.count)
                return try Self.capture([Array(left[start..<end]), Array(right[start..<end])], sampleRate: 16_000)
            }
            #expect(try Self.convert(buffers) == whole)
        }
    }

    @Test func anInvalidSampleDoesNotSpoilTheRestOfTheDictation() throws {
        let voice = Self.speech(sampleRate: 16_000) + Self.speech(sampleRate: 16_000)
        var broken = voice
        broken[100] = .nan
        broken[200] = .infinity
        let silence = [Float](repeating: 0, count: voice.count)

        for channels in [[broken, silence], [silence, broken], [broken, voice]] {
            let converted = try Self.convert([try Self.capture(channels, sampleRate: 16_000)])
            #expect(converted.count == voice.count)
            #expect(converted.allSatisfy { $0.isFinite })
            #expect(zip(converted, voice).dropFirst(1_600).allSatisfy { abs($0 - $1) < 0.001 })
        }
    }

    @Test func aMicrophoneOnTheThirdOfFourInputsKeepsItsLevel() throws {
        let voice = Self.speech(sampleRate: 48_000)
        let silence = [Float](repeating: 0, count: voice.count)
        let mono = try Self.convert([try Self.capture([voice], sampleRate: 48_000)])

        let converted = try Self.convert([try Self.capture([silence, silence, voice, silence], sampleRate: 48_000)])

        #expect(abs(Self.decibels(converted, relativeTo: mono)) < 0.1)
    }

    /// Capture is always Float32. Any other sample type is averaged, so the second input still counts.
    @Test func integerStereoKeepsTheSecondInput() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let voice = Self.speech(sampleRate: 48_000)
        let buffer = try makeBuffer(format: format, frameLength: AVAudioFrameCount(voice.count))
        let samples = try #require(buffer.int16ChannelData)[0]
        for (frame, sample) in voice.enumerated() {
            samples[frame * 2] = 0
            samples[frame * 2 + 1] = Int16(sample * 32_767)
        }

        let level = Self.decibels(try Self.convert([buffer]), relativeTo: voice)

        #expect(abs(level + 6.02) < 0.1)
    }

    /// What production does with an interface whose microphone is on input 2.
    @Test func aMicrophoneOnTheSecondInputReachesTheAnalyzer() async throws {
        let voice = Self.speech(sampleRate: 48_000)
        let frames = Int(AudioQueueCaptureSession.bufferFrameCount(sampleRate: 48_000))
        let audio = AudioBufferSequence.makeStream()
        for start in stride(from: 0, to: voice.count, by: frames) {
            let part = Array(voice[start..<min(start + frames, voice.count)])
            audio.continuation.yield(try Self.capture([[Float](repeating: 0, count: part.count), part], sampleRate: 48_000))
        }
        audio.continuation.finish()
        let analyzerFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let inputs = AsyncStream.makeStream(of: AnalyzerInput.self)

        try await AnalyzerAudioFeedWorker(targetFormat: analyzerFormat).feed(audio.stream, into: inputs.continuation)
        inputs.continuation.finish()

        var heard: [Float] = []
        for await input in inputs.stream {
            // `AnalyzerInput` hands out a temporary buffer; its samples go when it does.
            try withExtendedLifetime(input.buffer) { buffer in
                #expect(buffer.format == analyzerFormat)
                let samples = try #require(buffer.int16ChannelData)[0]
                heard += (0..<Int(buffer.frameLength)).map { Float(samples[$0]) / 32_768 }
            }
        }
        #expect(heard.count == 4_000)
        #expect(abs(Self.decibels(heard, relativeTo: voice)) < 0.1)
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

    /// One syllable of a 150 Hz voice that peaks at full scale, then as much silence: a quarter of a
    /// second. Kept short, and the tests that repeat it serialized, because they are all computation and
    /// share the process's threads with tests that have time limits.
    private static func speech(sampleRate: Double) -> [Float] {
        let samples = (0..<Int(sampleRate / 4)).map { frame in
            let time = Double(frame) / sampleRate
            let voice = sin(2 * .pi * 150 * time) + 0.6 * sin(2 * .pi * 450 * time) + 0.3 * sin(2 * .pi * 1_200 * time)
            return max(0, sin(2 * .pi * 4 * time)) * voice
        }
        let peak = samples.map(abs).max() ?? 1
        return samples.map { Float($0 / peak) }
    }

    private static func tone(_ frequency: Double, sampleRate: Double) -> [Float] {
        (0..<Int(sampleRate / 4)).map { Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) }
    }

    /// One buffer in the interleaved Float32 layout the recorder delivers.
    private static func capture(_ channels: [[Float]], sampleRate: Double) throws -> AVAudioPCMBuffer {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels.count)))
        let format = channels.count > 2
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: true, channelLayout: layout)
            : try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: UInt32(channels.count), interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(channels[0].count)))
        buffer.frameLength = UInt32(channels[0].count)
        let samples = try #require(buffer.floatChannelData)[0]
        for (channel, values) in channels.enumerated() {
            for (frame, value) in values.enumerated() { samples[frame * channels.count + channel] = value }
        }
        return buffer
    }

    /// Runs buffers through the converter every live engine uses, into the engines' format.
    private static func convert(_ buffers: [AVAudioPCMBuffer]) throws -> [Float] {
        var converter = AnalyzerAudioConverter(targetFormat: ParakeetTranscriber.format)
        return try (buffers.map { try converter.convert($0) } + converter.finish()).flatMap { buffer in
            Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
    }

    private static func decibels(_ samples: [Float], relativeTo reference: [Float]) -> Float {
        func power(_ samples: [Float]) -> Float { samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count) }
        return 10 * log10(power(samples) / power(reference))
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
