import AVFoundation
import Foundation

/// Result of one complete, verified single-pass file transcription.
struct FileTranscriptionPassResult: Equatable, Sendable {
    let text: String
    let frameCount: Int64
    let identity: MediaFileIdentity
}

/// Wraps a genuine speech-engine error together with the source file identity captured at open,
/// so the outer orchestrator can verify the file did not change before attempting a single Apple
/// fallback pass.
struct FileTranscriptionEngineError: Error, Sendable {
    let underlying: any Error
    let identity: MediaFileIdentity
}

/// Runs one single-pass, demand-driven file transcription against one `MediaAudioReading` and one
/// `Transcriber`. Contains no App types, enforces complete EOF, guarantees explicit reader cleanup
/// on all exits, and classifies whether a failure is eligible for a single Apple fallback replay.
enum FileTranscriptionRunner {
    static func isFallbackEligible(_ error: any Error) -> Bool {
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

    static func runPass(
        reader: any MediaAudioReading,
        expectedIdentity: MediaFileIdentity? = nil,
        transcriber: any Transcriber,
        request: TranscriptionRequest
    ) async throws -> FileTranscriptionPassResult {
        var fileRequest = request
        fileRequest.inputMode = .file
        fileRequest.onPartialTranscript = nil

        return try await withTaskCancellationHandler {
            let identity: MediaFileIdentity
            do {
                try Task.checkCancellation()
                identity = try await reader.prepare(expectedIdentity: expectedIdentity)
                try Task.checkCancellation()
            } catch is CancellationError {
                await reader.cancel()
                await reader.close()
                throw CancellationError()
            } catch let error as MediaFileError {
                await reader.close()
                throw error
            } catch {
                let outcome = await reader.outcome()
                await reader.close()
                if case .failed(let fileError) = outcome {
                    throw fileError
                }
                if outcome == .cancelled || Task.isCancelled {
                    throw CancellationError()
                }
                throw MediaFileError.unreadableFile
            }

            let audio = AudioBufferSequence {
                try await reader.next()
            }

            let transcriberOutcome: Result<String, any Error>
            do {
                transcriberOutcome = .success(try await transcriber.transcribe(audio, request: fileRequest))
            } catch {
                transcriberOutcome = .failure(error)
            }

            let readerOutcome = await reader.outcome()
            await reader.close()

            switch transcriberOutcome {
            case .success(let rawText):
                if Task.isCancelled || readerOutcome == .cancelled {
                    throw CancellationError()
                }
                switch readerOutcome {
                case .completed(let frameCount):
                    guard frameCount > 0 else {
                        throw MediaFileError.emptyAudioTrack
                    }
                    return FileTranscriptionPassResult(
                        text: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
                        frameCount: frameCount,
                        identity: identity
                    )
                case .failed(let fileError):
                    // A recorded source error always wins over a recognizer that swallowed it.
                    throw fileError
                case .cancelled:
                    throw CancellationError()
                case .reading:
                    // Recognizer exited early without consuming the stream to completed EOF.
                    throw MediaFileError.decodeFailed
                }
            case .failure(let error):
                if error is CancellationError || Task.isCancelled || readerOutcome == .cancelled {
                    throw CancellationError()
                }
                // A recorded source error always wins over a downstream engine error.
                if case .failed(let fileError) = readerOutcome {
                    throw fileError
                }
                if let fileError = error as? MediaFileError {
                    throw fileError
                }
                if isFallbackEligible(error) == false {
                    throw error
                }
                throw FileTranscriptionEngineError(underlying: error, identity: identity)
            }
        } onCancel: {
            Task { await reader.cancel() }
        }
    }
}
