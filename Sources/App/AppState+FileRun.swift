import Foundation

/// Orchestrates one read-only local audio/video file transcription run: single-pass recognition
/// (with sequential single-replay Apple fallback when a ready downloaded model fails or returns
/// blank text), off-main correction/cleanup, copy-only atomic delivery, and zero usage-stats
/// mutation.
extension AppState {
    func runFilePipeline(
        runID: UUID,
        fileURL: URL,
        configuration: RunConfiguration,
        prepareTransformerForRun: @escaping @MainActor () -> Void
    ) async {
        do {
            guard let run = activeRun, run.id == runID else { return }
            try Task.checkCancellation()

            let rawText = try await transcribeFile(
                runID: runID,
                fileURL: fileURL,
                configuration: configuration,
                run: run
            )
            guard isCurrentRun(runID) else { throw CancellationError() }
            try Task.checkCancellation()

            let corrections = configuration.corrections
            let corrected = await Task.detached(priority: .userInitiated) {
                PauseTransformation.input(rawText, corrections: corrections)
            }.value
            guard isCurrentRun(runID) else { throw CancellationError() }
            try Task.checkCancellation()
            guard corrected.isEmpty == false else {
                throw PipelineError.emptyTranscript
            }

            if let notice = speech.fallbackNoticeToShow(run.speechModel.fallbackNotice) {
                feedback.notifyError(message: notice)
            }

            if configuration.purpose.isTransformation {
                prepareTransformerForRun()
            }

            let transcript = VoiceTranscript(
                raw: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
                text: corrected
            )
            try await deliverPreparedTranscript(
                transcript,
                configuration: configuration,
                run: run,
                preparedTransformerTask: run.preparedTransformer,
                recordReleaseToClipboard: false
            )
            // File imports intentionally skip UsageStats so imported audio never skews personal
            // speaking WPM, daily counts, or attributes Finder.
            finishRunSucceeded(runID)
        } catch {
            finishRunFailed(runID, error: error)
        }
    }

    // MARK: - Single-pass recognition with sequential Apple fallback

    private func transcribeFile(
        runID: UUID,
        fileURL: URL,
        configuration: RunConfiguration,
        run: PipelineRun
    ) async throws -> String {
        let locale = Locale(identifier: configuration.dictationLocaleID)
        let vocabulary = configuration.speechVocabulary

        guard let modelTranscriber = run.speechModel.transcriber else {
            return try await runAppleFilePass(
                fileURL: fileURL,
                expectedIdentity: nil,
                locale: locale,
                vocabulary: vocabulary,
                preferFastResults: run.preferFastTranscription
            )
        }

        let streams = configuration.speechEngine.isStreaming
        let modelRequest = TranscriptionRequest(
            locale: locale,
            vocabulary: vocabulary,
            onPartialTranscript: nil,
            preferFastResults: false,
            enhanceBatchAudio: run.enhanceBatchAudio && !streams,
            inputMode: .file
        )

        let fallbackIdentity: MediaFileIdentity
        do {
            // Release the downloaded model's active-use reservation as soon as Pass 1 unwinds
            // (including cancellation or failure), before any Apple replay or transformation.
            let releaseModel = run.speechModel.takeRelease()
            defer { releaseModel?() }

            let reader = mediaAudioReaderFactory.makeReader(for: fileURL)
            let passResult = try await FileTranscriptionRunner.runPass(
                reader: reader,
                expectedIdentity: nil,
                transcriber: modelTranscriber,
                request: modelRequest
            )
            if passResult.text.isEmpty == false {
                return passResult.text
            }
            fallbackIdentity = passResult.identity
        } catch let engineError as FileTranscriptionEngineError {
            guard FileTranscriptionRunner.isFallbackEligible(engineError.underlying) else {
                throw Self.mapFileTranscriptionError(engineError.underlying)
            }
            fallbackIdentity = engineError.identity
        } catch {
            throw Self.mapFileTranscriptionError(error)
        }

        // Verify ownership and cancellation before opening one fresh reader at frame 0 for Apple.
        guard isCurrentRun(runID) else { throw CancellationError() }
        try Task.checkCancellation()

        return try await runAppleFilePass(
            fileURL: fileURL,
            expectedIdentity: fallbackIdentity,
            locale: locale,
            vocabulary: vocabulary,
            preferFastResults: run.preferFastTranscription
        )
    }

    private func runAppleFilePass(
        fileURL: URL,
        expectedIdentity: MediaFileIdentity?,
        locale: Locale,
        vocabulary: [String],
        preferFastResults: Bool
    ) async throws -> String {
        let reader = mediaAudioReaderFactory.makeReader(for: fileURL)
        let request = TranscriptionRequest(
            locale: locale,
            vocabulary: vocabulary,
            onPartialTranscript: nil,
            preferFastResults: preferFastResults,
            enhanceBatchAudio: false,
            inputMode: .file
        )
        do {
            let result = try await FileTranscriptionRunner.runPass(
                reader: reader,
                expectedIdentity: expectedIdentity,
                transcriber: transcriber,
                request: request
            )
            return result.text
        } catch let engineError as FileTranscriptionEngineError {
            throw Self.mapFileTranscriptionError(engineError.underlying)
        } catch {
            throw Self.mapFileTranscriptionError(error)
        }
    }

    private static func mapFileTranscriptionError(_ error: any Error) -> any Error {
        if let transcriptionError = error as? TranscriptionError,
           transcriptionError == .noCompatibleAudioFormat {
            return PipelineError.fileAudioFormatIncompatible
        }
        return error
    }
}
