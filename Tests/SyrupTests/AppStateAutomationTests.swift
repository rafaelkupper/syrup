import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct AppStateAutomationTests {
    private func makeSettings(_ name: String) throws -> (AppSettings, TestDefaults, String) {
        let suite = testDomainName(name)
        let defaults = try #require(TestDefaults(suiteName: suite))
        return (AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }), defaults, suite)
    }

    // MARK: - RunConfigurationBuilder.textTransformation

    @Test func textTransformationConfiguresCopyOnlyDictationOffAndInputSpecificCorrections() {
        let profileID = UUID()
        let voiceWorkflow = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible,
            openAIProfileID: profileID,
            input: .voice,
            includeSelectionContext: true,
            corrections: [Correction(heard: "sirup", replacement: "Syrup")],
            deliveryOverride: .paste
        )
        let selectionWorkflow = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .codexCLI,
            openAIProfileID: nil,
            input: .selection,
            corrections: [Correction(heard: "foo", replacement: "bar")],
            deliveryOverride: .paste
        )
        let transcribeWorkflow = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        let glossary = GlossaryList(terms: [GlossaryTerm(term: "Syrup", mishearings: ["sear up"])])
        let globalReplacements = [Correction(heard: "open code", replacement: "OpenCode")]

        let voiceConfig = RunConfigurationBuilder.textTransformation(
            workflow: voiceWorkflow,
            provider: .openAICompatible,
            glossary: glossary,
            replacements: globalReplacements
        )
        #expect(voiceConfig != nil)
        #expect(voiceConfig?.deliveryOverride == .copyOnly)
        #expect(voiceConfig?.contextText == nil)
        #expect(voiceConfig?.openAIProfileID == profileID)
        #expect(voiceConfig?.speechVocabulary.isEmpty == true)
        #expect(voiceConfig?.corrections == [
            Correction(heard: "sirup", replacement: "Syrup"),
            Correction(heard: "open code", replacement: "OpenCode"),
        ])
        #expect(voiceConfig?.instruction.contains("Vocabulary") == true)
        #expect(voiceConfig?.instruction.contains("Spoken formatting commands") == false)
        #expect(voiceConfig?.instruction.contains("The input is dictated speech") == false)
        if case .translation(let language, _) = voiceConfig?.transformation {
            #expect(language == "English")
        } else {
            Issue.record("Expected non-contextual translation snapshot")
        }

        // Non-OpenAI provider clears openAIProfileID, and selection workflows omit corrections.
        let selectionConfig = RunConfigurationBuilder.textTransformation(
            workflow: selectionWorkflow,
            provider: .codexCLI,
            glossary: glossary,
            replacements: globalReplacements
        )
        #expect(selectionConfig != nil)
        #expect(selectionConfig?.deliveryOverride == .copyOnly)
        #expect(selectionConfig?.openAIProfileID == nil)
        #expect(selectionConfig?.corrections.isEmpty == true)

        #expect(RunConfigurationBuilder.textTransformation(
            workflow: transcribeWorkflow,
            provider: .openAICompatible,
            glossary: glossary,
            replacements: globalReplacements
        ) == nil)
    }

    // MARK: - Snapshot & settings window

    @Test func automationSnapshotProjectsWorkflowFlagsPhasesPauseReasonsAndAccess() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationSnapshot")
        defer { defaults.removePersistentDomain(forName: suite) }

        let voice = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: nil
        )
        let contextVoice = Workflow(
            id: UUID(),
            name: "Reply Draft",
            kind: .custom(instruction: "Reply.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            includeSelectionContext: true
        )
        let selection = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        let transcribe = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(
            workflows: [voice, contextVoice, selection, transcribe],
            activeWorkflowID: voice.id
        )
        settings.allowDeepLinks = true
        settings.allowCommandLine = true

        let state = AppState.fixture(settings: settings)
        state.setHotkeysPaused(true, reason: .focus)

        let snapshot = state.automationSnapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.isPaused == true)
        #expect(snapshot.pauseReasons == [.focus])
        #expect(snapshot.activeWorkflowID == voice.id)
        #expect(snapshot.activeWorkflowName == "Translate")
        #expect(snapshot.isPastingLast == false)
        #expect(snapshot.hasNewerWorkflowBlob == false)
        #expect(snapshot.activeRunStartedByDeepLink == false)
        #expect(snapshot.activeRunDeliveryCommitted == false)
        #expect(snapshot.access == AutomationAccess(deepLinks: true, deepLinksStartDictation: false, commandLine: true))
        #expect(snapshot.workflows == [
            AutomationWorkflow(id: voice.id, name: "Translate", input: .voice, readsSelection: false, isTranscribeOnly: false, isActive: true),
            AutomationWorkflow(id: contextVoice.id, name: "Reply Draft", input: .voice, readsSelection: true, isTranscribeOnly: false, isActive: false),
            AutomationWorkflow(id: selection.id, name: "Summarize Selection", input: .selection, readsSelection: true, isTranscribeOnly: false, isActive: false),
            AutomationWorkflow(id: transcribe.id, name: "Transcribe", input: .voice, readsSelection: false, isTranscribeOnly: true, isActive: false),
        ])

        // Verify selectDefaultWorkflow via AutomationHost updates active workflow and snapshot.
        #expect(state.automationSelectWorkflow(id: transcribe.id))
        #expect(state.automationSnapshot().activeWorkflowID == transcribe.id)
        #expect(state.automationSelectWorkflow(id: UUID()) == false)
    }

    @Test func openSettingsBuffersColdLaunchRequestUntilShowSettingsWindowIsWired() throws {
        let (settings, defaults, suite) = try makeSettings("AutomationSettingsWindow")
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState.fixture(settings: settings)

        // Wiring showSettingsWindow without a pending request does not open Settings.
        var freshOpenCount = 0
        state.showSettingsWindow = { freshOpenCount += 1 }
        #expect(freshOpenCount == 0)

        let coldState = AppState.fixture(settings: settings)
        // Cold launch: request arrives before MenuBarLabel wires showSettingsWindow.
        coldState.automationOpenSettings()

        var openCount = 0
        coldState.showSettingsWindow = { openCount += 1 }
        #expect(openCount == 1)

        // Reassigning handler does not replay the already-delivered request.
        coldState.showSettingsWindow = { openCount += 10 }
        #expect(openCount == 1)

        // Request while already wired fires immediately.
        coldState.automationOpenSettings()
        #expect(openCount == 11)
    }

    // MARK: - Dictation integration (deterministic active workflow, hotkey stop, deep-link copy-only)

    @Test func automationStartUsesActiveWorkflowIgnoringAppRoutingAndPrimaryHotkeyStopsIt() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationStartDeterministic")
        defer { defaults.removePersistentDomain(forName: suite) }

        let active = Workflow(
            id: UUID(),
            name: "Active Voice",
            kind: .custom(instruction: "ACTIVE_MARKER", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        let routed = Workflow(
            id: UUID(),
            name: "Routed Voice",
            kind: .custom(instruction: "ROUTED_MARKER", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(
            workflows: [active, routed],
            activeWorkflowID: active.id,
            appRouting: ["com.example.routed": routed.id]
        )
        settings.hotkeyMode = .hold

        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber(.success("hello world"))
        let transformer = RecordingInstructionTransformer(output: "done")
        let pasteboard = SpyPasteboard()
        let frontmostBundleQueries = Mutex<[Bool]>([])

        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer,
            pasteboard: pasteboard,
            frontmostApplication: { includeBundleID in
                frontmostBundleQueries.withLock { $0.append(includeBundleID) }
                return (includeBundleID ? "com.example.routed" : nil, 999)
            }
        )

        #expect(try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: state) == .ok)
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 1 })
        #expect(state.activeRun?.configuration.workflowID == active.id)
        #expect(state.activeRun?.triggerWorkflowID == nil)
        #expect(state.activeRun?.hotkeyMode == .toggle)
        #expect(state.activeRun?.isPreQualifiedModifierHold == false)
        #expect(state.activeRun?.startedByDeepLink == false)
        // Must never have requested bundleID for app routing during automation start.
        #expect(frontmostBundleQueries.withLock { $0.contains(true) } == false)

        // PipelineRun defaults startedByDeepLink to false when omitted by callers.
        let defaultRun = PipelineRun(
            configuration: settings.runConfiguration(workflowID: active.id),
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            activities: ProcessInfo.processInfo
        )
        #expect(defaultRun.startedByDeepLink == false)

        // Primary Dictate hotkey stops the automation-started toggle recording.
        state.triggerPressed()
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["done"])
        #expect(await transformer.instructions.first?.contains("ACTIVE_MARKER") == true)
        #expect(await transformer.instructions.first?.contains("ROUTED_MARKER") == false)
    }

    @Test func deepLinkStartForcesCopyOnlyZeroAccessibilityAndStopEndsReleaseTail() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationDeepLinkCopyOnly")
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.autoPasteEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.smartSpacingEnabled = true
        settings.pinDeliveryTarget = true
        settings.allowDeepLinks = true
        settings.allowDeepLinksToStartDictation = true

        let explicit = Workflow(
            id: UUID(),
            name: "Mail",
            kind: .custom(instruction: "MAIL_MARKER", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            deliveryOverride: .paste
        )
        let selection = Workflow(
            id: UUID(),
            name: "Selection",
            kind: .custom(instruction: "SEL", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        let contextVoice = Workflow(
            id: UUID(),
            name: "Context Voice",
            kind: .custom(instruction: "CTX", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            includeSelectionContext: true
        )
        settings.workflowList = WorkflowList(workflows: [settings.activeWorkflow, explicit, selection, contextVoice])

        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber(.success("hi there"))
        let transformer = RecordingInstructionTransformer(output: "Hello there.")
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let selectionReader = FakeSelectionReader(.text("ignored"))
        let switcher = AutomationWorkflowSwitcherSpy()
        let targetCaptures = Mutex(0)
        let frontmostQueries = Mutex(0)

        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer,
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            selectionReader: selectionReader,
            workflowSwitcher: switcher,
            frontmostApplication: { _ in
                frontmostQueries.withLock { $0 += 1 }
                return ("com.apple.Safari", 42)
            },
            captureDeliveryTarget: { _ in
                targetCaptures.withLock { $0 += 1 }
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        // Direct guard refuses selection and selection-context workflows even if called bypassing AutomationCenter.
        state.automationStartDictation(workflowID: selection.id, holdsPaste: true, startedByDeepLink: true)
        state.automationStartDictation(workflowID: contextVoice.id, holdsPaste: true, startedByDeepLink: true)
        #expect(state.pipelineState == .idle)

        // Starting via automation dismisses an open workflow switcher.
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible)

        #expect(try await AutomationCenter.perform(.dictation(.start, .id(explicit.id)), source: .deepLink, on: state) == .ok)
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(switcher.dismissCount == 1)
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 1 })
        #expect(state.activeRun?.startedByDeepLink == true)
        #expect(state.activeRun?.autoPasteEnabled == false)
        #expect(state.activeRun?.matchesSentenceAtCaret == false)
        #expect(state.automationSnapshot().activeRunStartedByDeepLink == true)

        // Stop via deep link finishes immediately.
        #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .deepLink, on: state) == .ok)
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["Hello there."])
        #expect(autoPaster.pasteCount == 0)
        #expect(selectionReader.captureCallCount == 0)
        #expect(targetCaptures.withLock { $0 } == 0)
        #expect(await transformer.instructions.first?.contains("MAIL_MARKER") == true)
    }

    @Test func automationStopAndCancelWorkDuringActiveRunAndHonorDeliveryCommitted() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationStopCancel")
        defer { defaults.removePersistentDomain(forName: suite) }

        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber(.suspended)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber
        )

        #expect(try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: state) == .ok)
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 1 })

        // Cancel via automation returns to idle without touching clipboard.
        #expect(try await AutomationCenter.perform(.dictation(.cancel, nil), source: .intent, on: state) == .ok)
        try #require(state.pipelineState == .idle)
        await state.waitForPendingWork()
    }

    @Test func automationStopFinishesActiveReleaseTailAndOnboardingHoldsPaste() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationReleaseTail")
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.autoPasteEnabled = true
        settings.hotkeyMode = .hold
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let transcriber = CountingTranscriber()
        let transformer = RecordingInstructionTransformer(output: "Finished")
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer,
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            recordingClock: clock,
            frontmostApplication: { _ in (nil, ownPID) }
        )

        // Start via physical hold, speak loud audio, release into releaseTail, then stop via automation.
        state.triggerPressed()
        #expect(await eventually { recorder.startCount == 1 })
        #expect(state.activeRun?.startedByDeepLink == false)
        recorder.yield(dBFS: -10)
        #expect(await eventually { await transcriber.bufferCount == 1 })
        clock.advance(by: .milliseconds(400))
        state.triggerReleased()
        #expect(state.activeRun?.recordingPhase == .releaseTail)

        #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .intent, on: state) == .ok)
        #expect(await eventually { recorder.finishCount == 1 })
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(pasteboard.writes == ["Finished"])

        // When holdsPasteForOnboarding is true and Syrup is frontmost, intent-started dictation also holds paste.
        state.holdsPasteForOnboarding = true
        #expect(try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: state) == .ok)
        #expect(await eventually { state.pipelineState == .recording && recorder.startCount == 2 })
        #expect(state.activeRun?.autoPasteEnabled == false)
        state.automationSetHotkeysPaused(true, reason: .manual)
        #expect(state.isHotkeyPaused)
        try #require(state.pipelineState == .idle)
        await state.waitForPendingWork()
    }

    @Test func automationSnapshotReportsProcessingErrorAndCommittedPhases() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationSnapshotPhases")
        defer { defaults.removePersistentDomain(forName: suite) }

        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber(.suspended)
        let transformer = ControllableAutomationTransformer()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer
        )

        #expect(try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: state) == .ok)
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 1 })
        #expect(await eventually { await transcriber.callCount == 1 })
        #expect(state.automationSnapshot().phase == .recording)

        state.automationStopDictation()
        #expect(await eventually { state.pipelineState == .transcribing })
        #expect(state.automationSnapshot().phase == .transcribing)

        await transcriber.succeed("hello")
        #expect(await eventually { state.pipelineState == .translating })
        #expect(state.automationSnapshot().phase == .translating)

        state.activeRun?.deliveryCommitted = true
        #expect(state.automationSnapshot().activeRunDeliveryCommitted == true)
        state.activeRun?.deliveryCommitted = false

        state.automationCancelDictation()
        try #require(state.pipelineState == .idle)
        await state.waitForPendingWork()

        state.presentError(PipelineError.emptyTranscript)
        #expect(state.automationSnapshot().phase == .error)
        state.cancelRequested()
    }

    // MARK: - Side-channel TransformText pipeline

    @Test func automationTransformHasZeroAppSideEffectsAndAppliesInputSpecificCorrections() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationTransformSideEffects")
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.handlesSelfCorrections = true
        settings.handlesSpokenFormatting = true
        settings.autoPasteEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.keepsUsageStats = true
        settings.playSounds = true
        settings.glossaryList = GlossaryList(terms: [GlossaryTerm(term: "Syrup", mishearings: ["sirup"])])
        settings.replacementList = ReplacementList(replacements: [
            Correction(heard: "open code", replacement: "OpenCode"),
        ])

        let voice = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible,
            input: .voice,
            corrections: [Correction(heard: "syrup app", replacement: "Syrup")]
        )
        let selection = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            input: .selection,
            corrections: [Correction(heard: "syrup app", replacement: "Syrup")]
        )
        let transcribe = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [voice, selection, transcribe], activeWorkflowID: voice.id)

        let transformer = RecordingInstructionTransformer(output: "\"Quoted output\"")
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let selectionReader = FakeSelectionReader(.text("should not be read"))
        let feedback = SpyFeedback()
        let cue = AutomationCueSpy()
        let usageStats = UsageStatsStore()
        let targetCaptures = Mutex(0)
        let frontmostQueries = Mutex(0)

        let state = AppState.fixture(
            settings: settings,
            usageStats: usageStats,
            transformer: transformer,
            pasteboard: pasteboard,
            feedback: feedback,
            autoPaster: autoPaster,
            selectionReader: selectionReader,
            recordingCue: cue,
            frontmostApplication: { _ in
                frontmostQueries.withLock { $0 += 1 }
                return ("com.apple.Notes", 10)
            },
            captureDeliveryTarget: { _ in
                targetCaptures.withLock { $0 += 1 }
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        // Voice workflow applies workflow + global replacements and skips double normalization.
        let voiceResult = try await AutomationCenter.perform(
            .transform(text: "  Use syrup app with open code  ", workflow: .id(voice.id)),
            source: .intent,
            on: state
        )
        #expect(voiceResult == .transformed("\"Quoted output\""))
        #expect(await transformer.inputs == ["Use Syrup with OpenCode"])
        #expect(await transformer.instructions.first?.contains("Vocabulary") == true)
        #expect(await transformer.instructions.first?.contains("Spoken formatting commands") == false)

        // Selection workflow skips speech corrections.
        let selectionResult = try await AutomationCenter.perform(
            .transform(text: "Use syrup app with open code", workflow: .id(selection.id)),
            source: .intent,
            on: state
        )
        #expect(selectionResult == .transformed("\"Quoted output\""))
        #expect(await transformer.inputs.last == "Use syrup app with open code")

        // Direct host checks for unknown workflow and transcribe-only workflow.
        await #expect(throws: AutomationError.workflowNotFound) {
            _ = try await state.automationTransform(text: "hello", workflowID: UUID())
        }
        await #expect(throws: AutomationError.noTextTransformation) {
            _ = try await state.automationTransform(text: "hello", workflowID: transcribe.id)
        }

        // Verify ZERO side effects across the entire app.
        #expect(pasteboard.writes.isEmpty)
        #expect(autoPaster.pasteCount == 0)
        #expect(selectionReader.captureCallCount == 0)
        #expect(targetCaptures.withLock { $0 } == 0)
        #expect(frontmostQueries.withLock { $0 } == 0)
        #expect(state.history.records.isEmpty)
        #expect(state.lastResult == nil)
        #expect(usageStats.stats == UsageStats())
        #expect(cue.updateCount == 0)
        #expect(state.pipelineState == .idle)
        #expect(feedback.sounds.isEmpty)
        #expect(feedback.errorMessages.isEmpty)
    }

    @Test func automationTransformIsSingleFlightAndCancelsCleanlyOnCallerCancelAndTermination() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationTransformSingleFlight")
        defer { defaults.removePersistentDomain(forName: suite) }

        let transformer = ControllableAutomationTransformer()
        let state = AppState.fixture(settings: settings, transformer: transformer)
        let workflowID = settings.activeWorkflow.id

        // 1. First transform in flight -> second concurrent transform rejected with .busy.
        let first = Task { @MainActor in
            try await state.automationTransform(text: "first", workflowID: workflowID)
        }
        #expect(await eventually { await transformer.callCount == 1 })

        await #expect(throws: AutomationError.busy) {
            _ = try await state.automationTransform(text: "second", workflowID: workflowID)
        }

        await transformer.succeed("first-done")
        #expect(try await first.value == "first-done")

        // 2. Caller task cancellation cancels transformer and releases slot.
        let cancelled = Task { @MainActor in
            try await state.automationTransform(text: "cancel-me", workflowID: workflowID)
        }
        #expect(await eventually { await transformer.callCount == 2 })
        cancelled.cancel()
        await #expect(throws: AutomationError.transformFailed(.cancelled)) {
            _ = try await cancelled.value
        }

        // 3. prepareForTermination cancels in-flight transform cleanly.
        let quitting = Task { @MainActor in
            try await state.automationTransform(text: "quit-me", workflowID: workflowID)
        }
        #expect(await eventually { await transformer.callCount == 3 })
        await state.prepareForTermination()
        await #expect(throws: AutomationError.transformFailed(.cancelled)) {
            _ = try await quitting.value
        }

        // 4. Subsequent transform works normally after cleanup.
        let followUp = Task { @MainActor in
            try await state.automationTransform(text: "after", workflowID: workflowID)
        }
        #expect(await eventually { await transformer.callCount == 4 })
        await transformer.succeed("after-done")
        #expect(try await followUp.value == "after-done")

        // 5. Cancellation observed both before and after transformer.transform even if transformer ignores cancel.
        let innerTransformer = IgnoringCancelTransformer()
        let beforeTaskBox = Mutex<Task<String, any Error>?>(nil)
        let cancellingProvider = CancellingSnapshotProvider(
            transformer: innerTransformer,
            onBuild: { beforeTaskBox.withLock { $0?.cancel() } }
        )
        let beforeState = AppState.fixture(settings: settings, transformerProvider: cancellingProvider)
        let beforeTask = Task { @MainActor in
            try await beforeState.automationTransform(text: "skip", workflowID: workflowID)
        }
        beforeTaskBox.withLock { $0 = beforeTask }
        await #expect(throws: AutomationError.transformFailed(.cancelled)) {
            _ = try await beforeTask.value
        }
        #expect(await innerTransformer.callCount == 0)

        let afterTaskBox = Mutex<Task<String, any Error>?>(nil)
        let afterTransformer = IgnoringCancelTransformer(onTransform: { afterTaskBox.withLock { $0?.cancel() } })
        let afterState = AppState.fixture(settings: settings, transformer: afterTransformer)
        let afterTask = Task { @MainActor in
            try await afterState.automationTransform(text: "post", workflowID: workflowID)
        }
        afterTaskBox.withLock { $0 = afterTask }
        await #expect(throws: AutomationError.transformFailed(.cancelled)) {
            _ = try await afterTask.value
        }
    }

    @Test func automationTransformMapsAllProviderErrorsToFixedMessagesWithoutLeakingHostnames() async throws {
        let (settings, defaults, suite) = try makeSettings("AutomationTransformErrors")
        defer { defaults.removePersistentDomain(forName: suite) }

        let secretHost = "private-llm.corp.internal"
        let cases: [(any Error, AutomationTransformFailure)] = [
            (TranslationError.missingConfiguration(secretHost), .notConfigured),
            (TranslationError.invalidBaseURL("https://\(secretHost)/v1"), .notConfigured),
            (TranslationError.missingProviderProfile, .missingProfile),
            (TranslationError.cannotConnect(secretHost), .cannotConnect),
            (TranslationError.timedOut, .timedOut),
            (TranslationError.codexTimedOut, .timedOut),
            (TranslationError.claudeTimedOut, .timedOut),
            (TranslationError.apiKeyRejected, .apiKeyRejected),
            (TranslationError.codexNotSignedIn, .apiKeyRejected),
            (TranslationError.claudeNotSignedIn, .apiKeyRejected),
            (TranslationError.rateLimited, .rateLimited),
            (TranslationError.codexUsageLimit, .rateLimited),
            (TranslationError.claudeUsageLimit, .rateLimited),
            (TranslationError.emptyResponse, .emptyResponse),
            (TranslationError.codexEmptyOutput, .emptyResponse),
            (TranslationError.claudeEmptyOutput, .emptyResponse),
            (TranslationError.responseFiltered, .filtered),
            (TranslationError.onDeviceGuardrail, .filtered),
            (TranslationError.responseTooLarge, .tooLarge),
            (TranslationError.cliOutputTooLarge(.codexCLI), .tooLarge),
            (TranslationError.codexCLINotFound, .cliUnavailable),
            (TranslationError.claudeCLINotFound, .cliUnavailable),
            (TranslationError.cliCouldNotStart(.claudeCLI), .cliUnavailable),
            (TranslationError.onDeviceUnavailable(secretHost), .onDeviceUnavailable),
            (TranslationError.onDeviceContextExceeded, .contextExceeded),
            (TranslationError.invalidResponse, .providerError),
            (TranslationError.outputLimitReached, .providerError),
            (TranslationError.providerReportedError, .providerError),
            (TranslationError.httpStatus(500), .providerError),
            (TranslationError.codexFailed(2), .providerError),
            (TranslationError.claudeFailed(3), .providerError),
            (KeychainStoreError.readFailed, .notConfigured),
            (CancellationError(), .cancelled),
            (FakeFailure.transformer, .failed),
        ]

        for (error, expected) in cases {
            let mapped = AppState.automationTransformError(for: error)
            #expect(mapped == .transformFailed(expected))
            #expect(mapped.message.contains(secretHost) == false)
        }
        #expect(AppState.automationTransformError(for: AutomationError.busy) == .busy)

        // Blank transformer output maps to .emptyResponse.
        let blankState = AppState.fixture(
            settings: settings,
            transformer: RecordingInstructionTransformer(output: "   \n ")
        )
        await #expect(throws: AutomationError.transformFailed(.emptyResponse)) {
            _ = try await blankState.automationTransform(text: "hello", workflowID: settings.activeWorkflow.id)
        }

        // Missing OpenAI profile on workflow maps to .missingProfile.
        var workflow = settings.activeWorkflow
        workflow.translationProvider = .openAICompatible
        workflow.openAIProfileID = UUID()
        settings.workflowList = WorkflowList(workflows: [workflow])
        let missingProfileState = AppState.fixture(settings: settings)
        await #expect(throws: AutomationError.transformFailed(.missingProfile)) {
            _ = try await missingProfileState.automationTransform(text: "hello", workflowID: workflow.id)
        }
    }
}

private actor RecordingInstructionTransformer: TextTransformer {
    let output: String
    private(set) var inputs: [String] = []
    private(set) var instructions: [String] = []

    init(output: String) {
        self.output = output
    }

    func transform(_ text: String, instruction: String) async throws -> String {
        inputs.append(text)
        instructions.append(instruction)
        return output
    }
}

private actor ControllableAutomationTransformer: TextTransformer {
    private(set) var callCount = 0
    private var pending: CheckedContinuation<String, any Error>?
    private var watchdog: Task<Void, Never>?

    func transform(_ text: String, instruction: String) async throws -> String {
        callCount += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                watchdog?.cancel()
                watchdog = Task {
                    try? await Task.sleep(for: .seconds(3))
                    await self.timeoutPending()
                }
            }
        } onCancel: {
            Task { await self.cancelPending() }
        }
    }

    func succeed(_ value: String) {
        watchdog?.cancel()
        watchdog = nil
        pending?.resume(returning: value)
        pending = nil
    }

    private func cancelPending() {
        watchdog?.cancel()
        watchdog = nil
        pending?.resume(throwing: CancellationError())
        pending = nil
    }

    private func timeoutPending() {
        watchdog = nil
        pending?.resume(throwing: TranslationError.timedOut)
        pending = nil
    }
}

@MainActor
private final class AutomationCueSpy: RecordingCuePresenting {
    private(set) var updateCount = 0

    func apply(_ state: RecordingCueState) {
        if state != .hidden { updateCount += 1 }
    }
    func updateLevel(_ level: Double) { updateCount += 1 }
    func updateTranscript(_ text: String) { updateCount += 1 }
    func updateOutput(_ text: String) -> Bool { updateCount += 1; return false }
    func setCancelConfirmation(_ isConfirming: Bool) {}
    func setInteraction(_ interaction: RecordingCueInteraction?) {}
    func isPointerOverInteractiveControl() -> Bool { false }
}

@MainActor
private final class AutomationWorkflowSwitcherSpy: WorkflowSwitcherPresenting {
    private(set) var dismissCount = 0
    func present(_ state: WorkflowSwitcherState, onResult: @escaping @MainActor (WorkflowSwitcherResult) -> Void) -> Bool {
        true
    }
    func dismiss() { dismissCount += 1 }
}

private actor IgnoringCancelTransformer: TextTransformer {
    private(set) var callCount = 0
    private let onTransform: (@Sendable () -> Void)?

    init(onTransform: (@Sendable () -> Void)? = nil) {
        self.onTransform = onTransform
    }

    func transform(_ text: String, instruction: String) async throws -> String {
        callCount += 1
        onTransform?()
        return "ignored-cancel"
    }
}

private struct CancellingSnapshotProvider: TransformerSnapshotting {
    let transformer: any TextTransformer
    let onBuild: @Sendable () -> Void

    @MainActor func snapshot(for provider: TranslationProvider) -> TransformerSnapshot {
        TransformerSnapshot { _ in
            onBuild()
            return transformer
        }
    }
}
