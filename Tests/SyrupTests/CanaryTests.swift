import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Syrup

private actor FakeCanary: CanaryDecoding {
    let windowSamples: Int
    private(set) var segments: [Int] = []
    private(set) var segmentSamples: [[Float]] = []
    private(set) var originals: [[Float]?] = []
    private(set) var languages: [String] = []

    init(windowSamples: Int = 160_000) {
        self.windowSamples = windowSamples
    }

    func transcribe(_ samples: [Float], language: String, original: [Float]?) async throws -> String {
        segments.append(samples.count)
        segmentSamples.append(samples)
        originals.append(original)
        languages.append(language)
        return "part\(segments.count)"
    }
}

struct CanaryTests {
    /// Tone bursts with short gaps, like words separated by pauses.
    private func speechLike(seconds: Double) -> [Float] {
        let count = Int(seconds * 16_000)
        return (0..<count).map { index in
            let inWord = (index / 4_000) % 4 != 3
            return inWord ? 0.3 * sin(Float(index) * 0.2) : 0
        }
    }

    private func audio(_ samples: [Float]) -> AudioBufferSequence {
        let source = AudioBufferStream.make()
        for start in stride(from: 0, to: samples.count, by: 1_600) {
            let piece = samples[start..<min(start + 1_600, samples.count)]
            let buffer = AVAudioPCMBuffer(pcmFormat: ParakeetTranscriber.format, frameCapacity: AVAudioFrameCount(piece.count))!
            buffer.frameLength = AVAudioFrameCount(piece.count)
            piece.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: piece.count) }
            source.continuation.yield(buffer)
        }
        source.continuation.finish()
        return source.stream
    }

    @Test func longDictationIsCutIntoWindowsTheModelCanSee() async throws {
        let fake = FakeCanary()
        let text = try await CanaryTranscriber(decoder: fake).transcribe(audio(speechLike(seconds: 27)), request: TranscriptionRequest(locale: Locale(identifier: "en_US"), vocabulary: [], onPartialTranscript: nil))
        let segments = await fake.segments
        #expect(segments.count >= 3)
        #expect(segments.allSatisfy { $0 <= 160_000 })
        #expect(segments.reduce(0, +) <= 27 * 16_000)
        #expect(segments.prefix(2).allSatisfy { $0 >= 160_000 - CanaryTranscriber.pauseSearch })
        #expect(text == (1...segments.count).map { "part\($0)" }.joined(separator: " "))
        #expect(await fake.languages == Array(repeating: "en", count: segments.count))
    }

    @Test func silenceIsNeverDecoded() async throws {
        let fake = FakeCanary()
        let text = try await CanaryTranscriber(decoder: fake).transcribe(audio([Float](repeating: 0, count: 48_000)), request: TranscriptionRequest(locale: Locale(identifier: "de-DE"), vocabulary: [], onPartialTranscript: nil))
        #expect(text.isEmpty)
        #expect(await fake.segments.isEmpty)
    }

    @Test func portugueseIsRefusedSoThePipelineUsesApple() async {
        await #expect(throws: CanaryError.unsupportedLanguage) {
            _ = try await CanaryTranscriber(decoder: FakeCanary()).transcribe(audio(speechLike(seconds: 2)), request: TranscriptionRequest(locale: Locale(identifier: "pt-BR"), vocabulary: [], onPartialTranscript: nil))
        }
    }

    @Test func piecesJoinIntoWordsWithoutControlTokens() {
        #expect(CanaryModel.text(["▁Hello", ",", "▁wor", "ld", ".", "<|endoftext|>"]) == "Hello, world.")
        #expect(CanaryModel.text(["<|en|>"]).isEmpty)
    }

    @Test func aBundleIsCompleteOnlyWithEveryFileAtItsSize() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "CanaryTests-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(CanaryModel.isComplete(at: directory) == false)
        for file in CanaryModel.files {
            let url = directory.appending(path: file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #expect(FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.bytes))
            try handle.close()
        }
        #expect(CanaryModel.isComplete(at: directory))
        let last = directory.appending(path: CanaryModel.files.last!.path)
        let handle = try FileHandle(forWritingTo: last)
        try handle.truncate(atOffset: 10)
        try handle.close()
        #expect(CanaryModel.isComplete(at: directory) == false)
        #expect(CanaryModel.downloadBytes == 256_138_163)
    }

    @Test func featuresHaveTheEncoderShapeAndAreNormalizedPerBin() throws {
        let samples: [Float] = (0..<32_000).map { index in
            let time = Float(index) / 16_000
            let tone: Float = 0.2 * sin(2 * Float.pi * 440 * time)
            let hum: Float = 0.01 * sin(Float(index) * 0.37)
            return tone + hum
        }
        let (features, frames) = try CanaryMelSpectrogram().features(samples, window: 1_000)
        #expect(features.shape == [1, 128, 1_000])
        #expect(frames == 200)
        let values = features.dataPointer.assumingMemoryBound(to: Float.self)
        for bin in [10, 64, 120] {
            let row = (0..<frames).map { values[bin * 1_000 + $0] }
            #expect(abs(row.reduce(0, +) / Float(frames)) < 1e-3)
            #expect(values[bin * 1_000 + 500] == 0, "Frames after the audio stay zero")
        }
    }

    @Test func canaryTranscriberPassesPreparedAndRawOriginalOnlyWhenEnhancementIsEnabled() async throws {
        // 1s silence + 0.5s quiet speech + 1s silence
        let leading = [Float](repeating: 0, count: 16_000)
        let speech: [Float] = (0..<8_000).map { 0.02 * sin(Float($0) * 0.2) }
        let trailing = [Float](repeating: 0, count: 16_000)
        let clip = leading + speech + trailing

        let rawFake = FakeCanary()
        let rawText = try await CanaryTranscriber(decoder: rawFake).transcribe(
            audio(clip),
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: false)
        )
        #expect(rawText == "part1")
        #expect(await rawFake.segments == [clip.count])
        #expect(await rawFake.originals == [nil])

        let enhancedFake = FakeCanary()
        let enhancedText = try await CanaryTranscriber(decoder: enhancedFake).transcribe(
            audio(clip),
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: true)
        )
        #expect(enhancedText == "part1")
        let prepared = try #require(await enhancedFake.segmentSamples.first)
        let original = try #require(await enhancedFake.originals.first)
        #expect(prepared.count < clip.count)
        #expect(original == clip)
        let preparedPeak = prepared.map(abs).max() ?? 0
        #expect(preparedPeak > 0.1)

        // Multi-window enhanced dictation forwards enhanceBatchAudio to full windows as well as final window.
        let multiFake = FakeCanary(windowSamples: 96_000)
        let quietLong = [Float](repeating: 0, count: 16_000)
            + (0..<32_000).map { 0.02 * sin(Float($0) * 0.2) }
            + [Float](repeating: 0, count: 48_000)
            + (0..<32_000).map { 0.02 * sin(Float($0) * 0.2) }
            + [Float](repeating: 0, count: 16_000)
        _ = try await CanaryTranscriber(decoder: multiFake).transcribe(
            audio(quietLong),
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"), enhanceBatchAudio: true)
        )
        let multiOriginals = await multiFake.originals
        let multiSegments = await multiFake.segmentSamples
        #expect(multiOriginals.count == 2)
        #expect(multiOriginals.allSatisfy { $0 != nil })
        #expect(multiSegments.allSatisfy { ($0.map(abs).max() ?? 0) > 0.1 })
        #expect(zip(multiSegments, multiOriginals).allSatisfy { segment, orig in
            segment.count < (orig?.count ?? 0)
        })
    }

    @Test func recoverEmptyDecodeReturnsDirectTextOrSplitsRawOriginalAtThreshold() throws {
        // Non-empty first pass never splits.
        var directCalls = 0
        let direct = try CanaryModel.recoverEmptyDecode(prepared: speechLike(seconds: 5), original: nil) { _ in
            directCalls += 1
            return "hello"
        }
        #expect(direct == "hello")
        #expect(directCalls == 1)

        // First-pass error propagates.
        #expect(throws: CanaryError.missingOutput) {
            _ = try CanaryModel.recoverEmptyDecode(prepared: speechLike(seconds: 5), original: nil) { _ in
                throw CanaryError.missingOutput
            }
        }

        // Below 4-second threshold (63,999 samples): never splits.
        var shortCalls = 0
        let tooShort = try CanaryModel.recoverEmptyDecode(prepared: speechLike(seconds: 3.9999), original: nil) { _ in
            shortCalls += 1
            return ""
        }
        #expect(tooShort == "")
        #expect(shortCalls == 1)

        // Exact 4-second threshold (64,000 samples) with no 300ms silence anywhere (1 quiet frame every
        // 8 frames sets roomFloor = 0 while every 15-frame window has speech) and a quieter speech valley
        // around 1.4s (19,200..<25,600, off midpoint 32,000): proves both `>= 64_000` and `force: true`.
        var continuous = [Float](repeating: 0, count: 64_000)
        for index in 0..<64_000 {
            let frame = index / SpeechSegmenter.frameLength
            if frame.isMultiple(of: 8) {
                continuous[index] = 0
            } else {
                let amp: Float = (19_200..<25_600).contains(index) ? 0.15 : 0.45
                continuous[index] = amp * sin(Float(index) * 0.2)
            }
        }
        var seenContinuous: [[Float]] = []
        let continuousRecovered = try CanaryModel.recoverEmptyDecode(prepared: continuous, original: nil) { samples in
            seenContinuous.append(samples)
            if seenContinuous.count == 1 { return "" }
            return seenContinuous.count == 2 ? "first" : "second"
        }
        #expect(continuousRecovered == "first second")
        #expect(seenContinuous.count == 3)
        // Valley is centered at 22,400 (< midpoint 32,000), proving force: true found the valley instead of falling back to 32,000.
        #expect(seenContinuous[1].count < 28_000)
        #expect(seenContinuous[1].count + seenContinuous[2].count == 64_000)

        // Unenhanced recovery (original == nil) passes raw halves without clamping (> 0.98 preserved).
        var rawOver = [Float](repeating: 0, count: 64_000)
        for index in 0..<24_000 { rawOver[index] = 0.3 * sin(Float(index) * 0.2) }
        rawOver[1_000] = 1.15
        for index in 40_000..<64_000 { rawOver[index] = 0.3 * sin(Float(index) * 0.2) }
        var seenRaw: [[Float]] = []
        let rawRecovered = try CanaryModel.recoverEmptyDecode(prepared: rawOver, original: nil) { samples in
            seenRaw.append(samples)
            if seenRaw.count == 1 { return "" }
            return "ok"
        }
        #expect(rawRecovered == "ok ok")
        #expect(seenRaw.count == 3)
        #expect(seenRaw[1].contains(1.15))

        // Enhanced recovery (original != nil): trimmed prepared < 4s still recovers because original >= 4s,
        // gates each half on raw speech (silent half skipped), clamps non-finite/overs to 0.98, and tolerates half error.
        var rawOriginal = [Float](repeating: 0, count: 80_000)
        for index in 4_000..<20_000 { rawOriginal[index] = 0.03 * sin(Float(index) * 0.2) }
        rawOriginal[4_500] = .nan
        rawOriginal[4_501] = 1.5
        // Second half (40_000..<80_000) is silent -> skipped by raw containsSpeech gate.
        let trimmedPrepared = [Float](repeating: 0.2, count: 24_000)
        var seenEnhanced: [[Float]] = []
        let enhancedRecovered = try CanaryModel.recoverEmptyDecode(prepared: trimmedPrepared, original: rawOriginal) { samples in
            seenEnhanced.append(samples)
            if seenEnhanced.count == 1 { return "" }
            return "recovered"
        }
        #expect(enhancedRecovered == "recovered")
        // Only the speech first half was decoded (silent second half skipped).
        try #require(seenEnhanced.count == 2)
        #expect(seenEnhanced[1].allSatisfy { $0.isFinite })
        #expect((seenEnhanced[1].map(abs).max() ?? 0) <= Float(SpeechSegmenter.peakCeiling))
        #expect(seenEnhanced[1][4_500] == 0)
        #expect(seenEnhanced[1][4_501] == Float(SpeechSegmenter.peakCeiling))

        // If one recovery half throws, the other half's text is still returned without stray spaces.
        var halfAttempt = 0
        let partialRecovery = try CanaryModel.recoverEmptyDecode(prepared: rawOver, original: nil) { _ in
            halfAttempt += 1
            if halfAttempt == 1 { return "" }
            if halfAttempt == 2 { throw CanaryError.missingOutput }
            return "tail"
        }
        #expect(partialRecovery == "tail")
    }

    @Test func fullWindowsDecodeWhileRecordingContinuesBeforeStreamCloses() async throws {
        let fake = FakeCanary(windowSamples: 80_000)
        let samples = speechLike(seconds: 6) // 96,000 samples > 80,000 window
        var chunks: [AVAudioPCMBuffer] = []
        for start in stride(from: 0, to: samples.count, by: 1_600) {
            let piece = samples[start..<min(start + 1_600, samples.count)]
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: ParakeetTranscriber.format, frameCapacity: AVAudioFrameCount(piece.count)))
            buffer.frameLength = AVAudioFrameCount(piece.count)
            piece.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: piece.count) }
            chunks.append(buffer)
        }
        actor ChunkFeeder {
            private let chunks: [AVAudioPCMBuffer]
            private var index = 0
            private(set) var decodedBeforeEnd = 0

            init(chunks: [AVAudioPCMBuffer]) {
                self.chunks = chunks
            }

            func next(fake: FakeCanary) async -> AVAudioPCMBuffer? {
                if index < chunks.count {
                    let buffer = chunks[index]
                    index += 1
                    return buffer
                }
                decodedBeforeEnd = await fake.segments.count
                return nil
            }
        }
        let feeder = ChunkFeeder(chunks: chunks)
        let stream = AudioBufferSequence {
            await feeder.next(fake: fake)
        }

        _ = try await CanaryTranscriber(decoder: fake).transcribe(
            stream,
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
        )
        #expect(await feeder.decodedBeforeEnd >= 1)
    }

    @Test func resampledDrainAtEndOfInputStillRespectsWindowLimit() async throws {
        let format48k = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let totalFrames48k = 240_000 // 5 seconds at 48 kHz
        var buffers: [AVAudioPCMBuffer] = []
        for start in stride(from: 0, to: totalFrames48k, by: 4_800) {
            let count = min(4_800, totalFrames48k - start)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format48k, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let channel = buffer.floatChannelData![0]
            for index in 0..<count {
                let sampleIndex = start + index
                let inWord = (sampleIndex / 12_000) % 4 != 3
                channel[index] = inWord ? 0.3 * sin(Float(sampleIndex) * 0.067) : 0
            }
            buffers.append(buffer)
        }

        // Measure the exact 16 kHz frames produced during streaming vs drained on finish().
        var probe = AnalyzerAudioConverter(targetFormat: ParakeetTranscriber.format)
        var streamedFrames = 0
        for buffer in buffers {
            streamedFrames += Int(try probe.convert(buffer).frameLength)
        }
        let drainedFrames = try probe.finish().reduce(0) { $0 + Int($1.frameLength) }
        try #require(drainedFrames > 0)

        // Choose window == streamedFrames so the stream loop stays <= window and only finish() crosses it.
        let fake = FakeCanary(windowSamples: streamedFrames)
        let source = AudioBufferStream.make()
        for buffer in buffers {
            source.continuation.yield(buffer)
        }
        source.continuation.finish()

        _ = try await CanaryTranscriber(decoder: fake).transcribe(
            source.stream,
            request: TranscriptionRequest(locale: Locale(identifier: "en-US"))
        )
        let segments = await fake.segments
        #expect(segments.isEmpty == false)
        #expect(segments.allSatisfy { $0 <= streamedFrames })
    }
}
