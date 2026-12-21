import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AppStateFileRunTests {
    private static let sampleURL = URL(fileURLWithPath: "/tmp/SECRET-CANARY-PATH-991/private-meeting.m4a")

    // MARK: - RunConfigurationBuilder & DictationRecord copy-only retry safety (Grafts 1 & 7)

    @Test func fileTranscriptionConfigurationStripsContextForcesCopyOnlyAndRejectsSelectionWorkflows() throws {
        let settings = makeTestSettings()
        let voiceWithContext = Workflow(
            id: UUID(),
            name: "Reply Draft",
            kind: .custom(instruction: "Reply concisely.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            input: .voice,
            includeSelectionContext: true,
            speechEngine: .parakeetUltra,
            corrections: [Correction(heard: "sirup", replacement: "Syrup")],
            deliveryOverride: .paste,
            backgroundAudio: .mute
        )
        let config = try #require(RunConfigurationBuilder.fileTranscription(for: settings.runInputs(for: voiceWithContext)))
        #expect(config.deliveryOverride == .copyOnly)
        #expect(config.backgroundAudio == .keepPlaying)
        #expect(config.contextText == nil)
        #expect(config.speechEngine == .parakeetUltra)
        #expect(config.corrections.contains { $0.replacement == "Syrup" })
        if case .contextual = config.transformation {
            Issue.record("File transcription without selection context must not be marked contextual")
        }

        let selectionWorkflow = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        #expect(RunConfigurationBuilder.fileTranscription(for: settings.runInputs(for: selectionWorkflow)) == nil)
    }

    @Test func dictationRecordOmitsIsFileTranscriptionWhenFalseAndRoundTripsWhenTrue() throws {
        let voiceRecord = DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            transcript: "hello",
            output: "Hello.",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .appleOnDevice
        )
        let voiceData = try JSONEncoder().encode(voiceRecord)
        let voiceJSON = try #require(String(data: voiceData, encoding: .utf8))
        #expect(voiceJSON.contains("isFileTranscription") == false)
        let decodedVoice = try JSONDecoder().decode(DictationRecord.self, from: voiceData)
        #expect(decodedVoice.isFileTranscription == false)

        let fileRecord = DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            transcript: "hello",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Timed out"),
            provider: .openAICompatible,
            isFileTranscription: true
        )
        let fileData = try JSONEncoder().encode(fileRecord)
        let fileJSON = try #require(String(data: fileData, encoding: .utf8))
        #expect(fileJSON.contains("\"isFileTranscription\":true"))
        let decodedFile = try JSONDecoder().decode(DictationRecord.self, from: fileData)
        #expect(decodedFile.isFileTranscription == true)
        #expect(decodedFile == fileRecord)
    }

    @Test func retryingFailedFileRecordFromMenuOrNotificationStaysCopyOnlyWithoutEditorCaptureOrPaste() async throws {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.pinDeliveryTarget = true
        settings.matchesSentenceAtCaret = true
        settings.smartSpacingEnabled = true
        settings.typeInsteadOfPaste = true

        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2])
        let transcriber = ConsumingFileTranscriber(results: [.success("bom dia")])
        let transformer = QueuedOutcomeTransformer(outcomes: [
            .failure(TranslationError.timedOut),
            .success("Good morning."),
        ])
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let typist = SpyStreamingTypist()
        let feedback = SpyFeedback()
        let history = HistoryStore()
        let usageStats = UsageStatsStore()
        var frontmostLookups = 0
        var targetCaptures = 0

        let state = AppState.fixture(
            settings: settings,
            history: history,
            mediaAudioReaderFactory: factory,
            transcriber: transcriber,
            usageStats: usageStats,
            transformer: transformer,
            pasteboard: pasteboard,
            feedback: feedback,
            autoPaster: autoPaster,
            streamingTypistFactory: { typist },
            frontmostApplication: { _ in
                frontmostLookups += 1
                return ("com.apple.TextEdit", 999)
            },
            captureDeliveryTarget: { _ in
                targetCaptures += 1
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        await settleRun(state)
        await state.waitForPendingWork()

        let failedRecord = try #require(history.records.first)
        #expect(failedRecord.isFileTranscription == true)
        #expect(failedRecord.canRetry == true)
        #expect(failedRecord.duration == nil)
        #expect(pasteboard.writes.isEmpty)
        #expect(feedback.transformationFailures.count == 1)

        // Retry via menu/notification path (`retryTranslation`), NOT `retryFromSettings`!
        state.retryTranslation(recordID: failedRecord.id)
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["Good morning."])
        #expect(autoPaster.pasteCount == 0)
        #expect(autoPaster.returnKeyCount == 0)
        #expect(typist.startCount == 0)
        #expect(frontmostLookups == 0)
        #expect(targetCaptures == 0)
        #expect(usageStats.stats.isEmpty)
        #expect(history.records.first?.isFileTranscription == true)
        #expect(history.records.first?.duration == nil)
    }

    // MARK: - Complete side-effect isolation, UsageStats skip (Graft 5), and privacy canaries

    @Test func fileRunIsolatesHardwareEditorStreamingUsageStatsAndPrivacyCanaries() async throws {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.typeInsteadOfPaste = true
        settings.smartSpacingEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.pinDeliveryTarget = true
        settings.transformsOnPause = true
        settings.backgroundAudioMode = .lower
        settings.raiseMicrophoneVolumeWhileRecording = true
        settings.playStartSound = true
        settings.playStopSound = true
        settings.playSounds = true
        settings.showRecordingCue = true
        settings.showLiveTranscript = true
        settings.keepsUsageStats = true

        // Active workflow has selection context ON, and another workflow is routed to Finder;
        // file transcription MUST use activeWorkflow without context and ignore app routing!
        let activeWorkflow = Workflow(
            id: UUID(),
            name: "Active Polish",
            kind: .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            input: .voice,
            includeSelectionContext: true,
            corrections: [Correction(heard: "sirup", replacement: "Syrup")],
            deliveryOverride: .paste,
            backgroundAudio: .mute
        )
        let routedWorkflow = Workflow(
            id: UUID(),
            name: "Finder Routed",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(
            workflows: [activeWorkflow, routedWorkflow],
            activeWorkflowID: activeWorkflow.id,
            appRouting: ["com.apple.finder": routedWorkflow.id]
        )

        let recorder = FakeRecorder()
        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [4])
        let transcriber = ConsumingFileTranscriber(results: [.success("  hello sirup world  ")])
        let streamingTransformer = SpyStreamingTransformer(atomicOutput: "Hello, Syrup world.")
        let pasteboard = SpyPasteboard()
        let feedback = SpyFeedback()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let typist = SpyStreamingTypist()
        let selectionReader = FakeSelectionReader(.text("NEVER-CAPTURE-THIS"))
        let volumeFake = VolumeControllerFake(channels: [1: 0.8])
        defer { volumeFake.cleanUp() }
        let usageStats = UsageStatsStore()
        let history = HistoryStore()
        var frontmostLookups = 0
        var targetCaptures = 0

        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: recorder,
            mediaAudioReaderFactory: factory,
            transcriber: transcriber,
            usageStats: usageStats,
            transformer: streamingTransformer,
            pasteboard: pasteboard,
            feedback: feedback,
            autoPaster: autoPaster,
            streamingTypistFactory: { typist },
            selectionReader: selectionReader,
            outputDucker: volumeFake.makeDucker(),
            frontmostApplication: { _ in
                frontmostLookups += 1
                return ("com.apple.finder", 42)
            },
            captureDeliveryTarget: { _ in
                targetCaptures += 1
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        #expect(state.pipelineState == .transcribing)
        await settleRun(state)
        await state.waitForPendingWork()

        // Exactly one atomic clipboard write, never streamed, never pasted, never returned.
        #expect(pasteboard.writes == ["Hello, Syrup world."])
        #expect(await streamingTransformer.streamCallCount == 0)
        #expect(await streamingTransformer.atomicCallCount == 1)
        #expect(await streamingTransformer.receivedInputs == ["hello Syrup world"])
        #expect(typist.startCount == 0)
        #expect(autoPaster.pasteCount == 0)
        #expect(autoPaster.returnKeyCount == 0)

        // Zero mic/audio-hardware/editor/AX/stats side effects.
        #expect(recorder.startCallCount == 0)
        #expect(recorder.stopCallCount == 0)
        #expect(volumeFake.accessCount == 0)
        #expect(selectionReader.captureCallCount == 0)
        #expect(frontmostLookups == 0)
        #expect(targetCaptures == 0)
        #expect(usageStats.stats.totalWords == 0)
        #expect(usageStats.stats.totalSpeechSeconds == 0)
        #expect(usageStats.stats.totalFixes == 0)
        #expect(usageStats.stats.wordsByApp.isEmpty)

        // Only success sound played (no recording start/stop cues).
        #expect(feedback.sounds.map(\.sound).contains(.recordingStarted) == false)
        #expect(feedback.sounds.map(\.sound).contains(.recordingStopped) == false)
        #expect(feedback.successSoundCount == 1)

        // History record is path-free, has nil duration, isFileTranscription == true, and contains no path canary.
        let record = try #require(history.records.first)
        #expect(record.isFileTranscription == true)
        #expect(record.duration == nil)
        #expect(record.transcript == "hello Syrup world")
        #expect(record.output == "Hello, Syrup world.")
        let serialized = try #require(String(data: JSONEncoder().encode(record), encoding: .utf8))
        #expect(serialized.contains("SECRET-CANARY-PATH-991") == false)
        #expect(serialized.contains("private-meeting") == false)
        #expect(serialized.contains("NEVER-CAPTURE-THIS") == false)
    }

    // MARK: - Model states, sequential single-replay Apple fallback, and reservation lifetime

    @Test func readyModelSucceedsWithoutAppleAndReleasesReservationOnce() async throws {
        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            speechEngine: .parakeetUltra
        )])

        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [3])
        let apple = ConsumingFileTranscriber(results: [.success("apple should not run")])
        let parakeet = ConsumingFileTranscriber(results: [.success("Um hello there")])
        let models = TrackingSpeechModelProvider(state: .ready)
        let providerProbe = CountingTransformerProvider()
        let pasteboard = SpyPasteboard()

        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: factory,
            transcriber: apple,
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: parakeet, models: models)],
            transformerProvider: providerProbe,
            pasteboard: pasteboard
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        await settleRun(state)
        await state.waitForPendingWork()

        // Cleanup applied once; Transcribe-only never prepared a transformer; Apple never called.
        #expect(pasteboard.writes == ["Hello there"])
        #expect(await parakeet.callCount == 1)
        #expect(await apple.callCount == 0)
        #expect(await factory.createdReaders.count == 1)
        #expect(models.reserveCount == 1)
        #expect(models.releaseCount == 1)
        #expect(providerProbe.snapshotCount == 0)
    }

    @Test func downloadedColdModelLoadsAndFallsBackToAppleWithOncePerLaunchNotice() async throws {
        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            speechEngine: .parakeetUltra
        )])

        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2, 2])
        let apple = ConsumingFileTranscriber(results: [.success("first file"), .success("second file")])
        let parakeet = ConsumingFileTranscriber(results: [.success("unused")])
        let models = TrackingSpeechModelProvider(state: .downloaded)
        let feedback = SpyFeedback()
        let pasteboard = SpyPasteboard()

        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: factory,
            transcriber: apple,
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: parakeet, models: models)],
            pasteboard: pasteboard,
            feedback: feedback
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["first file"])
        #expect(models.loadIfDownloadedCount == 1)
        #expect(await parakeet.callCount == 0)
        #expect(await apple.callCount == 1)
        #expect(feedback.errorMessages.count == 1)

        // Second run while still loading does NOT repeat the once-per-launch notice.
        #expect(state.startFileTranscription(url: Self.sampleURL))
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(pasteboard.writes == ["first file", "second file"])
        #expect(feedback.errorMessages.count == 1)
    }

    @Test func blankOrFailingReadyModelReplaysOnceWithFreshAppleReaderAndValidatesFileIdentity() async throws {
        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            speechEngine: .parakeetUltra
        )])

        // 1. Failing ready model -> releases reservation, opens ONE fresh reader at frame 0 for Apple.
        do {
            let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2, 2])
            let model = ConsumingFileTranscriber(results: [.failure(ParakeetError.notLoaded)])
            let apple = ConsumingFileTranscriber(results: [.success("rescued by apple")])
            let models = TrackingSpeechModelProvider(state: .ready)
            let pasteboard = SpyPasteboard()

            let state = AppState.fixture(
                settings: settings,
                mediaAudioReaderFactory: factory,
                transcriber: apple,
                speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model, models: models)],
                pasteboard: pasteboard
            )

            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()

            #expect(pasteboard.writes == ["rescued by apple"])
            #expect(await model.callCount == 1)
            #expect(await apple.callCount == 1)
            #expect(await factory.createdReaders.count == 2)
            #expect(models.reserveCount == 1)
            #expect(models.releaseCount == 1)
            let secondReader = await factory.createdReaders[1]
            #expect(await secondReader.receivedExpectedIdentity == ScriptedMediaReaderFactory.defaultIdentity)
        }

        // 2. Blank ready model -> replays once with Apple; if file changed between passes -> unreadableFile.
        do {
            let alteredIdentity = MediaFileIdentity(
                deviceID: 1, inode: 99, fileSize: 999, modificationSeconds: 200, modificationNanoseconds: 0
            )
            let factory = ScriptedMediaReaderFactory(
                chunksPerAttempt: [2, 2],
                identitiesPerAttempt: [ScriptedMediaReaderFactory.defaultIdentity, alteredIdentity]
            )
            let model = ConsumingFileTranscriber(results: [.success("   ")])
            let apple = ConsumingFileTranscriber(results: [.success("must not run")])
            let models = TrackingSpeechModelProvider(state: .ready)
            let pasteboard = SpyPasteboard()

            let state = AppState.fixture(
                settings: settings,
                mediaAudioReaderFactory: factory,
                transcriber: apple,
                speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model, models: models)],
                pasteboard: pasteboard
            )

            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()

            #expect(state.pipelineState == .error("Syrup couldn't read the file. Choose it again."))
            #expect(pasteboard.writes.isEmpty)
            #expect(await apple.callCount == 0)
            #expect(models.releaseCount == 1)
        }

        // 3. Source error on Pass 1 MUST NOT trigger Apple fallback.
        do {
            let factory = ScriptedMediaReaderFactory(
                chunksPerAttempt: [2],
                failuresPerAttempt: [0: .durationLimitExceeded]
            )
            let model = ConsumingFileTranscriber(results: [.success("unused")])
            let apple = ConsumingFileTranscriber(results: [.success("unused")])
            let models = TrackingSpeechModelProvider(state: .ready)

            let state = AppState.fixture(
                settings: settings,
                mediaAudioReaderFactory: factory,
                transcriber: apple,
                speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model, models: models)]
            )

            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()

            #expect(state.pipelineState == .error("Choose a file up to 60 minutes long."))
            #expect(await apple.callCount == 0)
            #expect(await factory.createdReaders.count == 1)
            #expect(models.releaseCount == 1)
        }

        // 4. Both model and Apple fail -> Apple's error is mapped (noCompatibleAudioFormat -> file message).
        do {
            let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2, 2])
            let model = ConsumingFileTranscriber(results: [.failure(ParakeetError.notLoaded)])
            let apple = ConsumingFileTranscriber(results: [.failure(TranscriptionError.noCompatibleAudioFormat)])
            let models = TrackingSpeechModelProvider(state: .ready)

            let state = AppState.fixture(
                settings: settings,
                mediaAudioReaderFactory: factory,
                transcriber: apple,
                speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model, models: models)]
            )

            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()

            #expect(state.pipelineState == .error("Syrup couldn't decode the audio. Try another file or format."))
            #expect(models.releaseCount == 1)
        }
    }

    // MARK: - Hotkey isolation (Graft 7), Pause Shortcuts allowance (Graft 6), and gated cancellation

    @Test func dictateHotkeysAreIgnoredDuringFileRunsWhileCancelAndPausedOperationWork() async throws {
        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )])

        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2, 2])
        let gatedTranscriber = GatedFileTranscriber()
        let pasteboard = SpyPasteboard()

        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: factory,
            transcriber: gatedTranscriber,
            pasteboard: pasteboard
        )

        // 1. Start file run while unpaused; primary Dictate and Dictate & Send hotkeys must be ignored.
        #expect(state.startFileTranscription(url: Self.sampleURL))
        await gatedTranscriber.waitForCall(1)
        let firstRunID = try #require(state.activeFileTranscriptionRunID)

        state.triggerPressed()
        state.dictateAndSendTriggerPressed()
        #expect(state.pipelineState == .transcribing)
        #expect(state.activeFileTranscriptionRunID == firstRunID)

        // Toggling Pause Shortcuts during a file run does not cancel it.
        state.isHotkeyPaused = true
        #expect(state.pipelineState == .transcribing)
        #expect(state.activeFileTranscriptionRunID == firstRunID)

        // Menu Bar cancel with wrong runID is ignored; matching runID cancels immediately.
        state.cancelFileTranscription(runID: UUID())
        #expect(state.pipelineState == .transcribing)
        state.cancelFileTranscription(runID: firstRunID)
        #expect(state.pipelineState == .idle)
        await gatedTranscriber.release(1, with: .success("stale result"))
        await state.waitForPendingWork()
        #expect(pasteboard.writes.isEmpty)

        // 2. Starting a new file run WHILE shortcuts are already paused succeeds (Graft 6).
        #expect(state.isHotkeyPaused == true)
        #expect(state.canStartFileTranscription == true)
        #expect(state.startFileTranscription(url: Self.sampleURL))
        await gatedTranscriber.waitForCall(2)
        await gatedTranscriber.release(2, with: .success("transcribed while paused"))
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["transcribed while paused"])
    }

    @Test func cancellationDuringUninterruptibleModelHoldsReservationUntilUnwindAndBlocksStaleCompletion() async throws {
        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            speechEngine: .parakeetUltra
        )])

        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2, 2])
        let model = NonCooperativeGatedTranscriber()
        let models = TrackingSpeechModelProvider(state: .ready)
        let pasteboard = SpyPasteboard()

        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: factory,
            transcriber: ConsumingFileTranscriber(results: [.success("unused")]),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model, models: models)],
            pasteboard: pasteboard
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        await model.waitUntilEntered(1)

        // Cancel via Escape while model inference is stuck: pipeline returns to idle, reader is
        // cancelled immediately, and reservation stays held until the inference actually unwinds!
        state.escapePressed()
        #expect(state.pipelineState == .idle)
        let reader1 = await factory.createdReaders[0]
        #expect(await eventually { await reader1.cancelCount >= 1 })
        #expect(models.reserveCount == 1)
        #expect(models.releaseCount == 0)

        // Start a second run while the first inference is still unwinding; late completion from run 1
        // must not touch clipboard or run 2!
        #expect(state.startFileTranscription(url: Self.sampleURL))
        await model.waitUntilEntered(2)
        await model.release(1, text: "STALE RUN 1")
        #expect(await eventually { models.releaseCount == 1 })
        #expect(pasteboard.writes.isEmpty)

        await model.release(2, text: "FRESH RUN 2")
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["FRESH RUN 2"])
        #expect(models.reserveCount == 2)
        #expect(models.releaseCount == 2)
    }

    @Test func providerCancellationWhitespaceOutputAndFailedClipboardRecoveryWorkCleanly() async throws {
        let settings = makeTestSettings()

        // 1. Provider throwing CancellationError on a file run does NOT record a failed history entry.
        do {
            let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2])
            let history = HistoryStore()
            let pasteboard = SpyPasteboard()
            let state = AppState.fixture(
                settings: settings,
                history: history,
                mediaAudioReaderFactory: factory,
                transcriber: ConsumingFileTranscriber(results: [.success("hello")]),
                transformer: StaticErrorTextTransformer(error: CancellationError()),
                pasteboard: pasteboard
            )
            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()
            #expect(state.pipelineState == .idle)
            #expect(history.records.isEmpty)
            #expect(pasteboard.writes.isEmpty)
        }

        // 2. Whitespace-only provider output records a failed history entry with emptyResponse and leaves clipboard untouched.
        do {
            let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2])
            let history = HistoryStore()
            let pasteboard = SpyPasteboard()
            let state = AppState.fixture(
                settings: settings,
                history: history,
                mediaAudioReaderFactory: factory,
                transcriber: ConsumingFileTranscriber(results: [.success("hello")]),
                transformer: FakeTextTransformer(.success("   \n  ")),
                pasteboard: pasteboard
            )
            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()
            #expect(state.pipelineState == .error("Translation was empty"))
            #expect(pasteboard.writes.isEmpty)
            #expect(history.records.count == 1)
            #expect(history.records[0].isFileTranscription == true)
        }

        // 3. Clipboard failure preserves pending result and recovers via copyPendingResult().
        do {
            let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2])
            let pasteboard = SpyPasteboard()
            pasteboard.failuresRemaining = 1
            let state = AppState.fixture(
                settings: settings,
                mediaAudioReaderFactory: factory,
                transcriber: ConsumingFileTranscriber(results: [.success("hello")]),
                transformer: FakeTextTransformer(.success("Recovered result")),
                pasteboard: pasteboard
            )
            #expect(state.startFileTranscription(url: Self.sampleURL))
            await settleRun(state)
            await state.waitForPendingWork()
            #expect(state.pipelineState == .error("Clipboard could not be written"))
            #expect(state.canCopyPendingResult == true)
            #expect(pasteboard.writes.isEmpty)

            state.copyPendingResult()
            #expect(pasteboard.writes == ["Recovered result"])
            #expect(state.pipelineState == .idle)
        }
    }

    @Test func endToEndRealAssetAudioReaderThroughAppState() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupFileRunE2E")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appending(path: "speech.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 8_000)

        let settings = makeTestSettings()
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )])
        let pasteboard = SpyPasteboard()
        let transcriber = ConsumingFileTranscriber(results: [.success("Um actual decoded wav")])

        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: AssetAudioReaderFactory(),
            transcriber: transcriber,
            pasteboard: pasteboard
        )

        #expect(state.startFileTranscription(url: wavURL))
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["Actual decoded wav"])
        #expect(await transcriber.totalFramesReceived == 8_000)
    }

    @Test func prepareForTerminationCancelsInFlightFileRunAndUnwindsCleanly() async throws {
        let settings = makeTestSettings()
        let factory = ScriptedMediaReaderFactory(chunksPerAttempt: [2])
        let gatedTranscriber = GatedFileTranscriber()
        let pasteboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            mediaAudioReaderFactory: factory,
            transcriber: gatedTranscriber,
            pasteboard: pasteboard
        )

        #expect(state.startFileTranscription(url: Self.sampleURL))
        await gatedTranscriber.waitForCall(1)

        let quitTask = Task { await state.prepareForTermination() }
        let reader = await factory.createdReaders[0]
        #expect(await eventually { await reader.cancelCount >= 1 })
        await gatedTranscriber.release(1, with: .failure(CancellationError()))
        await quitTask.value

        #expect(state.pipelineState == .idle)
        #expect(state.activeRun == nil)
        #expect(pasteboard.writes.isEmpty)
    }
}

// MARK: - Test doubles

private actor ScriptedMediaReaderFactory: MediaAudioReaderFactory {
    static let defaultIdentity = MediaFileIdentity(
        deviceID: 7, inode: 77, fileSize: 4_096, modificationSeconds: 10, modificationNanoseconds: 0
    )

    private let chunksPerAttempt: [Int]
    private let identitiesPerAttempt: [MediaFileIdentity]
    private let failuresPerAttempt: [Int: MediaFileError]
    private var nextAttempt = 0
    private(set) var createdReaders: [ScriptedMediaReader] = []

    init(
        chunksPerAttempt: [Int],
        identitiesPerAttempt: [MediaFileIdentity] = [],
        failuresPerAttempt: [Int: MediaFileError] = [:]
    ) {
        self.chunksPerAttempt = chunksPerAttempt
        self.identitiesPerAttempt = identitiesPerAttempt
        self.failuresPerAttempt = failuresPerAttempt
    }

    nonisolated func makeReader(for url: URL) -> any MediaAudioReading {
        let reader = ScriptedMediaReader(factory: self)
        return reader
    }

    func claimAttempt(for reader: ScriptedMediaReader) -> (chunks: Int, identity: MediaFileIdentity, failure: MediaFileError?) {
        let index = nextAttempt
        nextAttempt += 1
        createdReaders.append(reader)
        let chunks = index < chunksPerAttempt.count ? chunksPerAttempt[index] : (chunksPerAttempt.last ?? 1)
        let identity = index < identitiesPerAttempt.count ? identitiesPerAttempt[index] : Self.defaultIdentity
        let failure = failuresPerAttempt[index]
        return (chunks, identity, failure)
    }
}

private actor ScriptedMediaReader: MediaAudioReading {
    private let factory: ScriptedMediaReaderFactory
    private var chunksRemaining = 0
    private var failure: MediaFileError?
    private var currentOutcome: MediaFileReadOutcome = .reading
    private var emittedFrames: Int64 = 0
    private var cancelled = false
    private(set) var receivedExpectedIdentity: MediaFileIdentity?
    private(set) var cancelCount = 0
    private(set) var closeCount = 0

    init(factory: ScriptedMediaReaderFactory) {
        self.factory = factory
    }

    func prepare(expectedIdentity: MediaFileIdentity?) async throws -> MediaFileIdentity {
        receivedExpectedIdentity = expectedIdentity
        let config = await factory.claimAttempt(for: self)
        chunksRemaining = config.chunks
        failure = config.failure
        if let expectedIdentity, expectedIdentity != config.identity {
            currentOutcome = .failed(.unreadableFile)
            throw MediaFileError.unreadableFile
        }
        return config.identity
    }

    func next() async throws -> AVAudioPCMBuffer? {
        if cancelled || Task.isCancelled {
            currentOutcome = .cancelled
            throw CancellationError()
        }
        if let failure {
            currentOutcome = .failed(failure)
            throw failure
        }
        guard chunksRemaining > 0 else {
            currentOutcome = .completed(frameCount: emittedFrames)
            return nil
        }
        chunksRemaining -= 1
        let buffer = AVAudioPCMBuffer(pcmFormat: AssetAudioReader.canonicalFormat, frameCapacity: 1_600)!
        buffer.frameLength = 1_600
        emittedFrames += 1_600
        return buffer
    }

    func outcome() -> MediaFileReadOutcome { currentOutcome }
    func cancel() {
        cancelCount += 1
        cancelled = true
        if currentOutcome == .reading { currentOutcome = .cancelled }
    }
    func close() { closeCount += 1 }
}

private actor ConsumingFileTranscriber: Transcriber {
    private var results: [Result<String, any Error>]
    private(set) var callCount = 0
    private(set) var totalFramesReceived = 0

    init(results: [Result<String, any Error>]) {
        self.results = results
    }

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        callCount += 1
        for try await buffer in audio {
            totalFramesReceived += Int(buffer.frameLength)
        }
        let next = results.isEmpty ? .success("") : results.removeFirst()
        return try next.get()
    }
}

private actor GatedFileTranscriber: Transcriber {
    private var calls = 0
    private var callWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var continuations: [Int: CheckedContinuation<String, any Error>] = [:]

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        for try await _ in audio {}
        calls += 1
        let id = calls
        let ready = callWaiters.filter { id >= $0.0 }
        callWaiters.removeAll { id >= $0.0 }
        for waiter in ready { waiter.1.resume() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                continuations[id] = continuation
            }
        } onCancel: {
            Task { await self.cancelCall(id) }
        }
    }

    func waitForCall(_ n: Int) async {
        if calls >= n { return }
        await withCheckedContinuation { callWaiters.append((n, $0)) }
    }

    func release(_ id: Int, with result: Result<String, any Error>) {
        guard let cont = continuations.removeValue(forKey: id) else { return }
        switch result {
        case .success(let text): cont.resume(returning: text)
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    private func cancelCall(_ id: Int) {
        continuations.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

private actor NonCooperativeGatedTranscriber: Transcriber {
    private var calls = 0
    private var callWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var continuations: [Int: CheckedContinuation<String, Never>] = [:]

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        var iterator = audio.makeAsyncIterator()
        _ = try? await iterator.next()
        calls += 1
        let id = calls
        let ready = callWaiters.filter { id >= $0.0 }
        callWaiters.removeAll { id >= $0.0 }
        for waiter in ready { waiter.1.resume() }
        let text = await withCheckedContinuation { continuation in
            continuations[id] = continuation
        }
        // Drain rest if uncancelled so run 2 reaches EOF cleanly.
        if Task.isCancelled == false {
            while let _ = try? await iterator.next() {}
        }
        return text
    }

    func waitUntilEntered(_ n: Int) async {
        if calls >= n { return }
        await withCheckedContinuation { callWaiters.append((n, $0)) }
    }

    func release(_ id: Int, text: String) {
        continuations.removeValue(forKey: id)?.resume(returning: text)
    }
}

private actor QueuedOutcomeTransformer: TextTransformer {
    private var outcomes: [Result<String, any Error>]

    init(outcomes: [Result<String, any Error>]) {
        self.outcomes = outcomes
    }

    func transform(_ text: String, instruction: String) async throws -> String {
        let next = outcomes.removeFirst()
        return try next.get()
    }
}

private actor SpyStreamingTransformer: StreamingTextTransformer {
    let atomicOutput: String
    private(set) var atomicCallCount = 0
    private(set) var streamCallCount = 0
    private(set) var receivedInputs: [String] = []

    init(atomicOutput: String) {
        self.atomicOutput = atomicOutput
    }

    func transform(_ text: String, instruction: String) async throws -> String {
        atomicCallCount += 1
        receivedInputs.append(text)
        return atomicOutput
    }

    nonisolated func transformStream(_ text: String, instruction: String) -> AsyncThrowingStream<String, any Error> {
        Task { await self.recordStreamCall() }
        return AsyncThrowingStream { $0.finish() }
    }

    private func recordStreamCall() {
        streamCallCount += 1
    }
}

@MainActor
private final class TrackingSpeechModelProvider: SpeechModelProviding {
    var state: SpeechModelState
    var unloadedWhileIdle = false
    private(set) var loadIfDownloadedCount = 0
    private(set) var reserveCount = 0
    private(set) var releaseCount = 0

    init(state: SpeechModelState) {
        self.state = state
    }

    func loadIfDownloaded() { loadIfDownloadedCount += 1 }
    func prepareIfDownloaded() {}
    func reserveUse() -> @MainActor () -> Void {
        reserveCount += 1
        return { [weak self] in
            self?.releaseCount += 1
        }
    }
    func unloadIfIdle(after interval: Duration) {}
}

@MainActor
private final class CountingTransformerProvider: TransformerSnapshotting {
    private(set) var snapshotCount = 0

    func snapshot(for provider: TranslationProvider) -> TransformerSnapshot {
        snapshot(for: provider, openAIProfileID: nil)
    }

    func snapshot(for provider: TranslationProvider, openAIProfileID: UUID?) -> TransformerSnapshot {
        snapshotCount += 1
        return TransformerSnapshot { _ in FakeTextTransformer(.success("unused")) }
    }
}
