import AVFoundation
import Foundation

/// Whether audio arrives from a live microphone capture (bounded push stream) or an on-demand
/// file reader (pull-driven backpressure).
enum TranscriptionInputMode: Equatable, Sendable {
    case live
    case file
}

/// Everything a transcriber needs besides the audio. New options belong here, not in new
/// `transcribe` overloads.
struct TranscriptionRequest: Sendable {
    var locale: Locale
    var vocabulary: [String] = []
    /// Receives the running "heard so far" text (finalized plus the latest volatile segment) as
    /// recognition progresses. Callers that don't need live feedback leave it nil.
    var onPartialTranscript: (@Sendable (String) -> Void)? = nil
    /// Lets an engine trade some accuracy for latency. Apple's SpeechTranscriber honors it; engines
    /// without such a mode ignore it.
    var preferFastResults = false
    /// Boosts quiet speech and trims outer silence in memory for batch downloaded models.
    /// Apple speech and streaming models ignore it.
    var enhanceBatchAudio = false
    /// Live capture uses the bounded push queue; file input is demand-driven end to end.
    var inputMode: TranscriptionInputMode = .live
}

protocol Transcriber: Sendable {
    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String
}
