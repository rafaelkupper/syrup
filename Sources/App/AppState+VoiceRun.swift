import AVFoundation
import Foundation

/// Child tasks one voice run starts. They are cancelled together when the run ends, however it ends.
@MainActor
final class VoiceRunWork {
    var transcription: Task<String, any Error>?
    var appleTranscription: Task<String, any Error>?
    var transformer: Task<any TextTransformer, Never>?

    func cancel() {
        transcription?.cancel()
        appleTranscription?.cancel()
        transformer?.cancel()
    }
}

/// A finished transcript: `raw` as the engine returned it, trimmed, for usage counts; `text` after
/// the workflow's corrections, which the rest of the run uses.
struct VoiceTranscript {
    let raw: String
    let text: String
}

/// The voice run, in phases: open the microphone, wait for the run's configuration, transcribe until
/// the stop, then transform and deliver (`AppState+Delivery.swift`).
extension AppState {
    func runPipeline(runID: UUID, resolvedConfiguration: Task<RunConfiguration?, Never>) async {
        let work = VoiceRunWork()
        defer {
            resolvedConfiguration.cancel()
            work.cancel()
        }

        do {
            guard let run = activeRun, run.id == runID else { return }
            let audio = try await openMicrophone(for: run)
            let configuration = try await awaitConfiguration(resolvedConfiguration, for: run)
            work.transformer = run.preparedTransformer
            run.transformationInstruction = configuration.instruction
            startTranscription(of: audio, configuration: configuration, run: run, work: work)
            let transcript = try await finishTranscription(configuration: configuration, run: run, work: work)
            try await deliverTranscript(transcript, configuration: configuration, run: run, work: work)
            work.transformer = nil
            recordUsage(rawTranscript: transcript.raw, transcript: transcript.text, configuration: configuration, run: run)
            if run.changesOtherAudio, let pendingVolumeChange = outputVolume.pending {
                _ = try? await withOperationTimeout(.seconds(1), error: CancellationError()) {
                    await pendingVolumeChange.value
                }
            }
            finishRunSucceeded(runID)
        } catch {
            if isCurrentRun(runID) {
                audioRecorder.stop()
            }
            finishRunFailed(runID, error: error)
        }
    }

    // MARK: - Recording and transcription

    /// Starts capture and wraps the stream with the level tap and the pause-transformation copy.
    /// Returns once audio is flowing.
    private func openMicrophone(for run: PipelineRun) async throws -> AudioBufferSequence {
        let runID = run.id
        try Task.checkCancellation()
        if let failure = run.failure { throw failure }

        audioRecorder.onFailure = { [weak self] error in
            self?.recordingFailed(error, runID: runID)
        }
        let rawAudio = try await audioRecorder.start()
        let levelCue = run.showRecordingCue ? recordingCue : nil
        var audio = AudioLevelTap.attach(to: rawAudio, onOverflow: { [weak self] in
            Task { @MainActor in self?.recordingFailed(AudioRecordingError.audioBufferOverflow, runID: runID) }
        }) { [weak self, weak levelCue] level in
            Task { @MainActor in
                guard self?.isCurrentRun(runID) == true else { return }
                levelCue?.updateLevel(level.smoothed)
                self?.receiveBufferLevel(dBFS: level.dBFS, duration: level.duration, runID: runID)
            }
        }
        if let capture = run.pauseAudio {
            audio = capture.attach(to: audio) { [weak run] in
                run?.pauseCheckTask?.cancel()
                run?.pauseCheckTask = nil
            }
        }
        guard isCurrentRun(runID) else {
            throw CancellationError()
        }
        metrics.end(.hotkeyToRecordingStarted, runID: runID)
        run.isMicrophoneOpen = true
        beginBackgroundAudio(for: run)
        if run.raisesMicrophoneVolume, let uid = audioRecorder.activeInputDeviceUID {
            inputVolume.raise(deviceUID: uid)
        }
        try Task.checkCancellation()
        playStartCueIfEnabled(for: run)
        return audio
    }

    /// Changes other audio as the run's workflow asks, once the microphone is open and that workflow is
    /// certain. Whichever comes last calls this.
    func beginBackgroundAudio(for run: PipelineRun) {
        guard run.isMicrophoneOpen, run.pendingWebsiteRoute == nil else { return }
        outputVolume.begin(run.backgroundAudio)
    }

    private func playStartCueIfEnabled(for run: PipelineRun) {
        guard let volume = SoundGating.volumeIfEnabled(settings.playStartSound, volume: settings.soundVolume) else {
            return
        }
        if run.hotkeyMode == .toggle || run.hotkeyMode == .hybrid || run.isPreQualifiedModifierHold {
            feedback.playSound(.recordingStarted, volume: volume)
            return
        }
        let runID = run.id
        let clock = recordingClock
        let deadline = run.triggeredAt + Self.minimumHold
        run.startSoundTask = Task { [weak self, weak run] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, let run, !Task.isCancelled, self.isCurrentRun(runID),
                  run.recordingPhase == .capturing, run.failure == nil,
                  let liveVolume = SoundGating.volumeIfEnabled(self.settings.playStartSound, volume: self.settings.soundVolume)
            else { return }
            self.feedback.playSound(.recordingStarted, volume: liveVolume)
        }
    }

    /// Audio is already buffering. The selection and editor reads finish here, before the instruction
    /// is used by transcription vocabulary or an early transformation.
    private func awaitConfiguration(
        _ resolvedConfiguration: Task<RunConfiguration?, Never>, for run: PipelineRun
    ) async throws -> RunConfiguration {
        let resolved = await withTaskCancellationHandler {
            await resolvedConfiguration.value
        } onCancel: {
            resolvedConfiguration.cancel()
        }
        guard let configuration = resolved, isCurrentRun(run.id) else { throw CancellationError() }
        try Task.checkCancellation()
        return configuration
    }

    /// Starts transcription beside capture. With a ready downloadable model, Apple gets one copy of the
    /// audio for the preview and the model the other for the delivered text, falling back to Apple.
    private func startTranscription(
        of audio: AudioBufferSequence, configuration: RunConfiguration, run: PipelineRun, work: VoiceRunWork
    ) {
        let runID = run.id
        let transcriber = transcriber
        let locale = Locale(identifier: configuration.dictationLocaleID)
        metrics.begin(.transcriptionWindow, runID: runID)
        var onPartialTranscript: (@Sendable (String) -> Void)?
        if recordingCue != nil && run.showRecordingCue && run.showLiveTranscript {
            onPartialTranscript = { [weak self] text in
                Task { @MainActor in
                    guard let self, self.isCurrentRun(runID) else { return }
                    if run.showRecordingCue && run.showLiveTranscript {
                        self.recordingCue?.updateTranscript(text)
                    }
                }
            }
        }
        guard let modelTranscriber = run.speechModel.transcriber else {
            let preferFastResults = run.preferFastTranscription
            work.transcription = Task {
                do {
                    return try await transcriber.transcribe(audio, request: TranscriptionRequest(
                        locale: locale, vocabulary: configuration.speechVocabulary,
                        onPartialTranscript: onPartialTranscript, preferFastResults: preferFastResults
                    ))
                } catch {
                    recordingFailed(error, runID: runID)
                    throw error
                }
            }
            return
        }

        let (previewAudio, finalAudio) = AudioFanOut.split(audio)
        let streams = configuration.speechEngine.isStreaming
        let preview = Task {
            try await transcriber.transcribe(previewAudio, request: TranscriptionRequest(
                locale: locale, vocabulary: configuration.speechVocabulary,
                onPartialTranscript: streams ? nil : onPartialTranscript, preferFastResults: true
            ))
        }
        work.appleTranscription = preview
        let releaseModel = run.speechModel.takeRelease()
        work.transcription = Task {
            let modelText: String?
            do {
                defer { releaseModel?() }
                modelText = try await modelTranscriber.transcribe(finalAudio, request: TranscriptionRequest(
                    locale: locale, vocabulary: configuration.speechVocabulary,
                    onPartialTranscript: streams ? onPartialTranscript : nil,
                    enhanceBatchAudio: run.enhanceBatchAudio && !streams
                ))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                modelText = nil
            }
            if let modelText, modelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                return modelText
            }
            do {
                return try await withTaskCancellationHandler {
                    try await preview.value
                } onCancel: {
                    preview.cancel()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch _ where modelText != nil {
                return ""
            } catch {
                recordingFailed(error, runID: runID)
                throw error
            }
        }
    }

    /// Waits for the stop, closes the microphone, and returns the corrected transcript.
    private func finishTranscription(
        configuration: RunConfiguration, run: PipelineRun, work: VoiceRunWork
    ) async throws -> VoiceTranscript {
        let runID = run.id
        try Task.checkCancellation()

        await waitForStopRecording(run)
        guard isCurrentRun(runID) else { throw CancellationError() }
        try Task.checkCancellation()

        if let failure = run.failure { throw failure }
        try await audioRecorder.finish()
        guard isCurrentRun(runID) else { throw CancellationError() }
        metrics.end(.releaseToRecorderStopped, runID: runID)
        if run.changesOtherAudio {
            outputVolume.restore()
        }
        if run.raisesMicrophoneVolume {
            inputVolume.restore()
        }
        if run.failure == nil, !Task.isCancelled,
           let volume = SoundGating.volumeIfEnabled(settings.playStopSound, volume: settings.soundVolume) {
            feedback.playSound(.recordingStopped, volume: volume)
        }
        enterProcessing(.transcribing)

        guard let activeTranscriptionTask = work.transcription else {
            throw CancellationError()
        }
        let transcript = try await withTaskCancellationHandler {
            try await activeTranscriptionTask.value
        } onCancel: {
            activeTranscriptionTask.cancel()
        }
        metrics.end(.transcriptionWindow, runID: runID)
        metrics.end(.releaseToTranscript, runID: runID)
        work.transcription = nil
        work.appleTranscription?.cancel()
        work.appleTranscription = nil
        guard isCurrentRun(runID) else { throw CancellationError() }
        try Task.checkCancellation()

        if let failure = run.failure { throw failure }
        let text = PauseTransformation.input(transcript, corrections: configuration.corrections)
        guard text.isEmpty == false else {
            throw PipelineError.emptyTranscript
        }
        if let notice = speech.fallbackNoticeToShow(run.speechModel.fallbackNotice) {
            feedback.notifyError(message: notice)
        }
        return VoiceTranscript(raw: transcript.trimmingCharacters(in: .whitespacesAndNewlines), text: text)
    }

    // MARK: - Transformation and delivery

    /// Cleans a Transcribe run locally, or transforms the transcript (or, for a revision, the captured
    /// earlier result), using an early result from a pause when it matches, then delivers.
    private func deliverTranscript(
        _ transcript: VoiceTranscript, configuration: RunConfiguration, run: PipelineRun, work: VoiceRunWork
    ) async throws {
        try await deliverPreparedTranscript(
            transcript,
            configuration: configuration,
            run: run,
            preparedTransformerTask: work.transformer,
            recordReleaseToClipboard: true
        )
    }

    /// Shared post-transcription delivery for voice and file runs: local cleanup for Transcribe-only,
    /// or one-shot transformation (with revision / pause-transformation support for voice runs).
    func deliverPreparedTranscript(
        _ transcript: VoiceTranscript,
        configuration: RunConfiguration,
        run: PipelineRun,
        preparedTransformerTask: Task<any TextTransformer, Never>?,
        recordReleaseToClipboard: Bool
    ) async throws {
        let runID = run.id
        if case .transcribeOnly(let cleanup, let symbols) = configuration.purpose {
            let output: String
            if run.isFileInput {
                let text = transcript.text
                let localeID = configuration.dictationLocaleID
                output = await Task.detached(priority: .userInitiated) {
                    TranscriptCleanup.apply(text, localeID: localeID, cleanup: cleanup, spokenSymbols: symbols)
                }.value
                guard isCurrentRun(runID) else { throw CancellationError() }
            } else {
                output = TranscriptCleanup.apply(
                    transcript.text,
                    localeID: configuration.dictationLocaleID,
                    cleanup: cleanup,
                    spokenSymbols: symbols
                )
            }
            guard output.isEmpty == false else { throw PipelineError.emptyTranscript }
            try Task.checkCancellation()
            _ = try await commitAtomicOutput(
                output,
                transcript: transcript.text,
                configuration: configuration,
                runID: runID,
                recordReleaseToClipboard: recordReleaseToClipboard
            )
            return
        }

        let transformationInput: String
        let resolvedConfiguration: RunConfiguration
        switch configuration.purpose {
        case .revision(let base):
            transformationInput = base
            resolvedConfiguration = RunConfigurationBuilder.revision(
                configuration, adjustment: transcript.text, glossaryBlock: run.glossaryBlock
            )
        case .dictation, .transcribeOnly:
            transformationInput = transcript.text
            resolvedConfiguration = configuration
        }

        enterProcessing(.translating)
        if run.isFileInput == false,
           let earlyOutput = try await pauseTransformationOutput(for: transformationInput, run: run) {
            _ = try await commitAtomicOutput(
                earlyOutput,
                transcript: transcript.text,
                configuration: resolvedConfiguration,
                runID: runID,
                recordReleaseToClipboard: recordReleaseToClipboard
            )
        } else {
            _ = try await translateAndDeliver(
                inputText: transformationInput,
                transcript: transcript.text,
                configuration: resolvedConfiguration,
                runID: runID,
                preparedTransformerTask: preparedTransformerTask,
                recordReleaseToClipboard: recordReleaseToClipboard
            )
        }
    }

    /// Counts only. The transcript is measured here and goes no further.
    private func recordUsage(rawTranscript: String, transcript: String, configuration: RunConfiguration, run: PipelineRun) {
        guard run.keepsUsageStats, settings.keepsUsageStats else { return }
        var fixes = Correction.replacementCount(configuration.corrections, in: rawTranscript)
        switch configuration.purpose {
        case .revision:
            return
        case .transcribeOnly(let cleanup, _):
            if cleanup {
                fixes += TranscriptCleanup.fillerCount(in: transcript, localeID: configuration.dictationLocaleID)
            }
        case .dictation:
            break
        }
        let recorded = run.voicedDuration > .zero
            ? run.voicedDuration
            : run.releasedAt.map { run.triggeredAt.duration(to: $0) } ?? .zero
        let parts = recorded.components
        let frontmost = frontmostApplication(true).bundleID
        usageStats.record(
            words: UsageStats.wordCount(in: transcript),
            seconds: Double(parts.seconds) + Double(parts.attoseconds) / 1e18,
            fixes: fixes,
            appBundleID: frontmost == Bundle.main.bundleIdentifier ? nil : frontmost
        )
    }

    // MARK: - Recording control

    func recordingFailed(_ error: any Error, runID: UUID) {
        guard let run = activeRun, run.id == runID, run.deliveryCommitted == false else { return }
        if run.failure == nil { run.failure = error }
        syncRecordingCueInteraction()
        run.cancelPauseTransformation()
        if pipelineState == .recording {
            audioRecorder.stop()
            requestStopRecording(.failure)
        }
    }

    /// Waits on `run` itself, so a run that is superseded meanwhile cannot leave its caller waiting on
    /// another run's stop. A run that is no longer active, or already stopping, gets no further signal.
    private func waitForStopRecording(_ run: PipelineRun) async {
        await withCheckedContinuation { continuation in
            if activeRun !== run || run.recordingPhase == .stopping {
                continuation.resume()
            } else {
                run.stopWaiter = continuation
            }
        }
    }

    func latchOrStopRecording() {
        guard let run = activeRun, run.recordingPhase == .capturing else { return }
        if run.triggeredAt.duration(to: recordingClock.now) < Self.minimumHold {
            run.isLatched = true
            isHybridRecordingLatched = true
            status.syncRecordingCue()
        } else {
            requestStopRecording(.hotkey)
        }
    }

    func requestStopRecording(_ reason: RunStopReason) {
        guard let run = activeRun else { return }

        switch (run.recordingPhase, reason) {
        case (.capturing, .hotkey) where run.hotkeyMode == .hold
            && run.isPreQualifiedModifierHold == false
            && run.triggeredAt.duration(to: recordingClock.now) < Self.minimumHold:
            if run.pendingWebsiteRoute == .workflowAndInput {
                run.wasReleasedEarly = true
            } else {
                cancelRequested()
            }
        case (.capturing, _):
            isHybridRecordingLatched = false
            disarmCancelConfirmation()
            run.startSoundTask?.cancel()
            metrics.begin(.releaseToRecorderStopped, runID: run.id)
            metrics.begin(.releaseToTranscript, runID: run.id)
            metrics.begin(.releaseToClipboard, runID: run.id)
            run.releasedAt = recordingClock.now
            run.stopPauseTranscription()
            metrics.recordQuietBeforeRelease(run.lastLoudAt.duration(to: recordingClock.now), runID: run.id)
            if reason == .hotkey, run.lastBufferWasQuiet == false {
                run.recordingPhase = .releaseTail
                scheduleReleaseTailDeadline(for: run)
            } else {
                stopRecording(run)
            }
        case (.releaseTail, .failure), (.releaseTail, .cue):
            stopRecording(run)
        case (.releaseTail, _), (.stopping, _):
            break
        }
    }

    private func scheduleReleaseTailDeadline(for run: PipelineRun) {
        let runID = run.id
        let clock = recordingClock
        let deadline = clock.now + ReleaseTail.deadline
        run.releaseTailDeadline = Task { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }

            self?.receiveReleaseTail(.deadlineReached, runID: runID)
        }
    }

    private func receiveBufferLevel(dBFS: Double, duration: Duration, runID: UUID) {
        guard let run = activeRun, run.id == runID else { return }
        let bufferIsQuiet = ReleaseTail.isQuiet(dBFS: dBFS)
        run.consecutiveQuietDuration = ReleaseTail.nextQuietDuration(
            after: dBFS,
            bufferDuration: duration,
            accumulated: run.consecutiveQuietDuration
        )
        run.lastBufferWasQuiet = ReleaseTail.decision(
            after: .bufferLevel(dBFS: dBFS, quietDuration: run.consecutiveQuietDuration)
        ) == .finish
        let now = recordingClock.now
        if let last = run.lastLevelAt, bufferIsQuiet == false {
            run.voicedDuration += last.duration(to: now)
        }
        run.lastLevelAt = now
        if run.recordingPhase == .capturing {
            if bufferIsQuiet {
                if run.quietSince == nil { run.quietSince = now }
                schedulePauseTransformation(for: run)
            } else {
                run.lastLoudAt = now
                run.quietSince = nil
                run.pauseCheckedQuiet = false
                run.pauseCheckTask?.cancel()
                run.pauseCheckTask = nil
            }
        }
        receiveReleaseTail(
            .bufferLevel(dBFS: dBFS, quietDuration: run.consecutiveQuietDuration),
            runID: runID
        )
        metrics.recordBufferLevel(runID: runID)
    }

    private func schedulePauseTransformation(for run: PipelineRun) {
        guard run.pauseTransformationEligible, run.recordingPhase == .capturing,
              run.failure == nil, run.pauseCheckTask == nil, !run.pauseCheckedQuiet,
              let capture = run.pauseAudio, capture.isCapturing,
              let quietSince = run.quietSince else { return }
        let clock = recordingClock
        let transcriber = transcriber
        run.pauseCheckTask = Task { [weak self, weak run] in
            do {
                try await clock.sleep(until: quietSince + PauseTransformation.quietDuration)
                try Task.checkCancellation()
                guard let self, let run else { return }
                guard self.isCurrentRun(run.id), run.recordingPhase == .capturing,
                      run.failure == nil, let audio = capture.snapshot() else {
                    run.pauseCheckTask = nil
                    return
                }
                run.pauseCheckedQuiet = true
                let transcript = try await transcriber.transcribe(audio, request: TranscriptionRequest(
                    locale: Locale(identifier: run.configuration.dictationLocaleID),
                    vocabulary: run.configuration.speechVocabulary,
                    preferFastResults: run.preferFastTranscription
                ))
                try Task.checkCancellation()
                guard self.isCurrentRun(run.id), run.recordingPhase == .capturing,
                      run.failure == nil, capture.isCapturing else { return }
                run.pauseCheckTask = nil
                let input = PauseTransformation.input(transcript, corrections: run.configuration.corrections)
                guard !input.isEmpty, let snapshot = run.providerSnapshot else { return }
                if let previous = run.pauseAttempt, PauseTransformation.attemptMatches(
                    (previous.input, previous.instruction), input: input, instruction: run.transformationInstruction
                ) { return }
                run.pauseAttempt?.task.cancel()
                run.pauseAttemptCount += 1
                run.pauseAttempt = PauseTransformationAttempt(input: input, instruction: run.transformationInstruction,
                    provider: run.configuration.provider, snapshot: snapshot, clock: clock)
            } catch {
                if !Task.isCancelled { run?.pauseCheckTask = nil }
            }
        }
    }

    private func pauseTransformationOutput(for input: String, run: PipelineRun) async throws -> String? {
        guard run.pauseTransformationEligible else { return nil }
        guard let attempt = run.pauseAttempt else {
            run.pauseOutcome = PauseTransformationOutcome.none
            return nil
        }
        guard PauseTransformation.attemptMatches(
            (attempt.input, attempt.instruction), input: input, instruction: run.transformationInstruction
        ) else {
            attempt.task.cancel()
            run.pauseOutcome = .miss
            return nil
        }
        let output = await withTaskCancellationHandler {
            await attempt.task.value
        } onCancel: {
            attempt.task.cancel()
        }
        guard isCurrentRun(run.id) else { throw CancellationError() }
        try Task.checkCancellation()
        run.pauseOutcome = output == nil ? .failed : .hit
        if let output { metrics.recordDuration(.translation, duration: output.duration, runID: run.id) }
        return output?.text
    }

    private func receiveReleaseTail(_ event: ReleaseTail.Event, runID: UUID) {
        guard let run = activeRun, run.id == runID, run.recordingPhase == .releaseTail,
              ReleaseTail.decision(after: event) == .finish else { return }

        stopRecording(run)
    }

    func stopRecording(_ run: PipelineRun) {
        run.recordingPhase = .stopping
        syncRecordingCueInteraction()
        run.releaseTailDeadline?.cancel()
        run.resumeStopWaiter()
    }

    func scheduleRecordingDurationLimit(for runID: UUID) {
        activeRun?.recordingDurationTask?.cancel()

        let duration = maximumRecordingDurationNanoseconds ?? settings.maximumRecordingDurationNanoseconds
        guard duration > 0 else { return }

        let sleeper = recordingDurationSleeper
        activeRun?.recordingDurationTask = Task { [weak self] in
            do {
                try await sleeper(duration)
            } catch {
                return
            }

            self?.stopRecordingIfDurationExceeded(runID: runID)
        }
    }

    private func stopRecordingIfDurationExceeded(runID: UUID) {
        guard activeRunID == runID, pipelineState == .recording,
              activeRun?.recordingPhase == .capturing else { return }

        requestStopRecording(.durationLimit)
        let duration = maximumRecordingDurationNanoseconds ?? settings.maximumRecordingDurationNanoseconds
        feedback.notifyRecordingAutoStopped(afterSeconds: Int(duration / 1_000_000_000))
    }

    func resumeStopWaiter() {
        let continuation = activeRun?.stopWaiter
        activeRun?.stopWaiter = nil
        continuation?.resume()
    }
}
