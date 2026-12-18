import AVFoundation
import Foundation

protocol ParakeetDecoding: Sendable {
    func transcribe(_ samples: [Float], languageCode: String?) async throws -> String
}

extension ParakeetEngine: ParakeetDecoding {}

struct ParakeetTranscriber: Transcriber {
    static let sampleRate = 16_000
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)!
    static let shortestDecode = samples(milliseconds: 500)
    static let defaultWholeDecodeLimit = samples(milliseconds: 60_000)
    static let defaultPauseSearch = samples(milliseconds: 15_000)

    private let decoder: any ParakeetDecoding
    private let wholeDecodeLimit: Int
    private let pauseSearch: Int
    private var longestDecode: Int { wholeDecodeLimit + pauseSearch }

    init(
        decoder: any ParakeetDecoding,
        wholeDecodeLimit: Int = ParakeetTranscriber.defaultWholeDecodeLimit,
        pauseSearch: Int = ParakeetTranscriber.defaultPauseSearch
    ) {
        self.decoder = decoder
        self.wholeDecodeLimit = wholeDecodeLimit
        self.pauseSearch = pauseSearch
    }

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        let locale = request.locale
        let languageCode = SpeechEngine.languageCode(for: locale.identifier)
        var converter = AnalyzerAudioConverter(targetFormat: Self.format)
        var pending: [Float] = []
        pending.reserveCapacity(longestDecode + 8_192)
        var texts: [String] = []
        for try await buffer in audio {
            try Task.checkCancellation()
            Self.append(try converter.convert(buffer), to: &pending)
            if pending.count >= wholeDecodeLimit,
               let cut = pauseCut(in: pending, force: pending.count >= longestDecode) {
                texts.append(try await decode(Array(pending[..<cut]), languageCode: languageCode))
                pending.removeFirst(cut)
            }
        }
        for buffer in try converter.finish() {
            Self.append(buffer, to: &pending)
        }
        try Task.checkCancellation()
        texts.append(try await decode(pending, languageCode: languageCode))
        return texts.filter { $0.isEmpty == false }.joined(separator: " ")
    }

    private func decode(_ samples: [Float], languageCode: String?) async throws -> String {
        guard Self.containsSpeech(samples) else { return "" }
        let padding = Self.shortestDecode - samples.count
        return try await decoder.transcribe(padding > 0 ? samples + repeatElement(0, count: padding) : samples, languageCode: languageCode)
    }

    /// Parakeet invents short words such as "Yeah." for audio without speech.
    private static func containsSpeech(_ samples: [Float]) -> Bool {
        SpeechSegmenter.containsSpeech(samples)
    }

    /// Each Parakeet decode ends its text as a finished sentence, so a cut mid-sentence adds a
    /// false period and capital.
    private func pauseCut(in samples: [Float], force: Bool) -> Int? {
        SpeechSegmenter.pauseCut(in: samples, search: pauseSearch, force: force)
    }

    static func samples(milliseconds: Int) -> Int {
        sampleRate * milliseconds / 1_000
    }

    private static func append(_ buffer: AVAudioPCMBuffer, to samples: inout [Float]) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
