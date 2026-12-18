import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryReprocessingTests {
    @Test
    func workflowEligibilityAndReprocessConfigurationEnforceCopyOnlyAndNoReCorrections() throws {
        let voiceTranslate = Workflow(
            id: UUID(), name: "Translate",
            kind: .translation(targetLanguage: "Spanish", tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            corrections: [Correction(heard: "foo", replacement: "bar")],
            deliveryOverride: .paste
        )
        let voicePolish = Workflow(
            id: UUID(), name: "Polish",
            kind: .polish(intensity: .heavy, tonePreset: .friendly, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: .openAICompatible,
            deliveryOverride: .paste
        )
        let voiceCustom = Workflow(
            id: UUID(), name: "Mail",
            kind: .custom(instruction: "Write an email.", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil,
            deliveryOverride: .paste
        )
        let voiceWithSelection = Workflow(
            id: UUID(), name: "Reply",
            kind: .custom(instruction: "Reply.", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .voice, includeSelectionContext: true
        )
        let selectionOnly = Workflow(
            id: UUID(), name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .selection
        )
        let transcribeOnly = Workflow(
            id: UUID(), name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )

        #expect(voiceTranslate.acceptsStoredTranscript)
        #expect(voicePolish.acceptsStoredTranscript)
        #expect(voiceCustom.acceptsStoredTranscript)
        #expect(voiceWithSelection.acceptsStoredTranscript == false)
        #expect(selectionOnly.acceptsStoredTranscript == false)
        #expect(transcribeOnly.acceptsStoredTranscript == false)

        var glossary = GlossaryList()
        glossary.append(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))

        #expect(RunConfigurationBuilder.reprocess(workflow: voiceWithSelection, provider: .openAICompatible, glossary: glossary, dictation: .all) == nil)
        #expect(RunConfigurationBuilder.reprocess(workflow: selectionOnly, provider: .openAICompatible, glossary: glossary, dictation: .all) == nil)
        #expect(RunConfigurationBuilder.reprocess(workflow: transcribeOnly, provider: .openAICompatible, glossary: glossary, dictation: .all) == nil)

        let translateConfig = try #require(RunConfigurationBuilder.reprocess(
            workflow: voiceTranslate, provider: .openAICompatible, glossary: glossary, dictation: .all
        ))
        #expect(translateConfig.workflowID == voiceTranslate.id)
        #expect(translateConfig.workflowName == "Translate")
        #expect(translateConfig.deliveryOverride == .copyOnly)
        #expect(translateConfig.corrections.isEmpty)
        #expect(translateConfig.speechVocabulary.isEmpty)
        #expect(translateConfig.purpose == .dictation)
        #expect(translateConfig.provider == .openAICompatible)
        #expect(translateConfig.transformation == .translation(
            targetLanguage: "Spanish",
            toneInstruction: TonePreset.concise.instruction()
        ))
        #expect(translateConfig.instruction == PromptBuilder.instruction(
            for: voiceTranslate.kind, glossary: glossary, dictation: .all
        ))

        let polishConfig = try #require(RunConfigurationBuilder.reprocess(
            workflow: voicePolish, provider: .appleOnDevice, glossary: glossary, dictation: .off
        ))
        #expect(polishConfig.deliveryOverride == .copyOnly)
        #expect(polishConfig.openAIProfileID == nil)
        #expect(polishConfig.transformation == .polish(
            workflowName: "Polish",
            intensity: .heavy,
            toneInstruction: TonePreset.friendly.instruction()
        ))

        let profileID = UUID()
        let profiledWorkflow = Workflow(
            id: UUID(), name: "Fast Polish",
            kind: .polish(intensity: .light, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: .openAICompatible,
            openAIProfileID: profileID
        )
        let openAIReprocess = try #require(RunConfigurationBuilder.reprocess(
            workflow: profiledWorkflow, provider: .openAICompatible, glossary: glossary, dictation: .off
        ))
        #expect(openAIReprocess.openAIProfileID == profileID)
        let nonOpenAIReprocess = try #require(RunConfigurationBuilder.reprocess(
            workflow: profiledWorkflow, provider: .appleOnDevice, glossary: glossary, dictation: .off
        ))
        #expect(nonOpenAIReprocess.openAIProfileID == nil)

        let openAIConfig = RunConfigurationBuilder.configuration(for: RunInputs(
            workflow: profiledWorkflow, provider: .openAICompatible, glossary: glossary, dictation: .off, speechVocabulary: []
        ))
        #expect(openAIConfig.openAIProfileID == profileID)
        let mismatchedInputsConfig = RunConfigurationBuilder.configuration(for: RunInputs(
            workflow: profiledWorkflow, provider: .appleOnDevice, glossary: glossary, dictation: .off, speechVocabulary: []
        ))
        #expect(mismatchedInputsConfig.openAIProfileID == nil)

        let retryWithProfile = try #require(RunConfigurationBuilder.retry(
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            transcript: "ola", output: nil, provider: .openAICompatible, openAIProfileID: profileID,
            activeWorkflow: profiledWorkflow, glossary: glossary, dictation: .off
        ))
        #expect(retryWithProfile.configuration.openAIProfileID == profileID)
        let retryDefaultIgnoresActiveProfile = try #require(RunConfigurationBuilder.retry(
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            transcript: "ola", output: nil, provider: .openAICompatible, openAIProfileID: nil,
            activeWorkflow: profiledWorkflow, glossary: glossary, dictation: .off
        ))
        #expect(retryDefaultIgnoresActiveProfile.configuration.openAIProfileID == nil)
        let retryNonOpenAIClearsProfile = try #require(RunConfigurationBuilder.retry(
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            transcript: "ola", output: nil, provider: .appleOnDevice, openAIProfileID: profileID,
            activeWorkflow: profiledWorkflow, glossary: glossary, dictation: .off
        ))
        #expect(retryNonOpenAIClearsProfile.configuration.openAIProfileID == nil)
    }

    @Test
    func runAgainTransformsStoredTranscriptCopyOnlyWithoutStatsOrPauseTransform() async throws {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.pinDeliveryTarget = true
        settings.transformsOnPause = true
        settings.handlesSelfCorrections = true
        settings.handlesSpokenFormatting = true
        settings.translationProvider = .appleOnDevice
        settings.addGlossaryTerm(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))

        let polishWorkflow = Workflow(
            id: UUID(),
            name: "Clean Email",
            kind: .polish(intensity: .standard, tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            corrections: [Correction(heard: "bom", replacement: "BAD_RECORRECTION")],
            deliveryOverride: .paste
        )
        settings.workflowList.append(polishWorkflow, activate: false)

        let transcribeRecord = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "bom dia Syrup",
            output: "Bom dia Syrup.",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success,
            provider: nil
        )
        let history = HistoryStore()
        history.append(transcribeRecord)

        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        let typist = SpyStreamingTypist()
        let metrics = SpyPipelineMetrics()
        var captureCount = 0
        let transformer = FakeTextTransformer(.success("Bom dia, Syrup."))
        let providerTracker = ReprocessTrackingProvider(transformer: transformer)
        let statsFile = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SyrupReprocessStats"), directoryHint: .isDirectory)
            .appending(path: "usage.json")
        defer { try? FileManager.default.removeItem(at: statsFile.deletingLastPathComponent()) }
        let usageStats = UsageStatsStore(fileURL: statsFile)

        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("unused")),
            usageStats: usageStats,
            transformerProvider: providerTracker,
            pasteboard: pasteboard,
            feedback: SpyFeedback(),
            metrics: metrics,
            autoPaster: paster,
            streamingTypistFactory: { typist },
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in (nil, 4242) },
            captureDeliveryTarget: { _ in
                captureCount += 1
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        state.runAgain(recordID: transcribeRecord.id, workflowID: polishWorkflow.id)
        #expect(state.activeRun?.pauseTransformationEligible == false)
        #expect(state.activeRun?.pauseAudio == nil)
        await settleRun(state)

        #expect(await transformer.receivedText == "bom dia Syrup")
        #expect(await transformer.receivedInstruction == PromptBuilder.instruction(
            for: polishWorkflow.kind,
            glossary: settings.glossaryList,
            dictation: .all
        ))
        #expect(await providerTracker.requestedProviders == [.openAICompatible])
        #expect(pasteboard.writes == ["Bom dia, Syrup."])
        #expect(paster.pasteCount == 0)
        #expect(captureCount == 0)
        #expect(typist.startCount == 0)
        #expect(metrics.pauseOutcomes.isEmpty)
        #expect(usageStats.stats.isEmpty)
        #expect(history.records.count == 2)
        #expect(history.records.last == transcribeRecord)
        let fresh = try #require(history.records.first)
        #expect(fresh.output == "Bom dia, Syrup.")
        #expect(fresh.transcript == "bom dia Syrup")
        #expect(fresh.provider == .openAICompatible)
        #expect(fresh.transformation == .polish(
            workflowName: "Clean Email",
            intensity: .standard,
            toneInstruction: TonePreset.concise.instruction()
        ))
    }

    @Test
    func runAgainRejectsIneligibleRecordsUnknownWorkflowsAndSupportsCancel() async throws {
        let settings = makeTestSettings()
        let activeWorkflowID = settings.activeWorkflow.id
        let selectionWorkflow = Workflow(
            id: UUID(), name: "Selection",
            kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, input: .selection
        )
        let transcribeWorkflow = Workflow(
            id: UUID(), name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        settings.workflowList.append(selectionWorkflow, activate: false)
        settings.workflowList.append(transcribeWorkflow, activate: false)

        let goodRecord = successfulRecord(output: "Good")
        let revisionRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "shorter", output: "Short",
            transformation: .revision(adjustment: "shorter", instruction: "Revise"),
            outcome: .success, provider: .openAICompatible
        )
        let contextualRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "reply voice", output: "Reply",
            transformation: .contextual(workflowName: "Reply Draft", instruction: "Reply"),
            outcome: .success, provider: .openAICompatible
        )
        let history = HistoryStore()
        for record in [goodRecord, revisionRecord, contextualRecord] {
            history.append(record)
        }

        let suspendedTransformer = FakeTextTransformer(.suspended)
        let pasteboard = SpyPasteboard()
        let state = makeState(
            settings: settings,
            transformer: suspendedTransformer,
            pasteboard: pasteboard,
            history: history
        )
        defer {
            if state.pipelineState != .idle { state.cancelRequested() }
        }

        // All ineligible invocations must be no-ops.
        state.runAgain(recordID: UUID(), workflowID: activeWorkflowID)
        try #require(state.pipelineState == .idle)
        state.runAgain(recordID: goodRecord.id, workflowID: UUID())
        try #require(state.pipelineState == .idle)
        state.runAgain(recordID: goodRecord.id, workflowID: selectionWorkflow.id)
        try #require(state.pipelineState == .idle)
        state.runAgain(recordID: goodRecord.id, workflowID: transcribeWorkflow.id)
        try #require(state.pipelineState == .idle)
        state.runAgain(recordID: revisionRecord.id, workflowID: activeWorkflowID)
        try #require(state.pipelineState == .idle)
        state.runAgain(recordID: contextualRecord.id, workflowID: activeWorkflowID)
        try #require(state.pipelineState == .idle)
        #expect(await suspendedTransformer.callCount == 0)

        // Eligible invocation starts translating, blocks duplicate triggers while active, and cancels cleanly.
        state.runAgain(recordID: goodRecord.id, workflowID: activeWorkflowID)
        try #require(state.pipelineState == .translating)
        try #require(await waitFor { await suspendedTransformer.callCount == 1 })
        state.runAgain(recordID: goodRecord.id, workflowID: activeWorkflowID)
        #expect(await suspendedTransformer.callCount == 1)

        state.cancelRequested()
        try #require(await waitFor { await suspendedTransformer.cancellationCount == 1 })
        await settleRun(state)
        #expect(state.pipelineState == .idle)
        #expect(pasteboard.writes.isEmpty)
        #expect(history.records.count == 3)
    }

    @Test
    func volatilityPropagatesForRunAgainAndRetryFromSettingsWhileNormalAndPersistedRunsSave() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SyrupVolatilityPropagation"), directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let settings = makeTestSettings()
        let targetWorkflowID = settings.activeWorkflow.id
        let history = HistoryStore(persistenceEnabled: false, storageDirectory: directory)
        let transformer = FakeTextTransformer(.success("Processed output"))
        let state = makeState(
            settings: settings,
            transcriber: FakeTranscriber(.success("live voice")),
            transformer: transformer,
            history: history
        )

        // Pre-opt-in records created while persistence is off.
        let volatileSuccess = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "secret pre-opt-in", output: "Old output",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        let volatileFailed = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "secret failed pre-opt-in", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Offline"), provider: .openAICompatible
        )
        history.append(volatileSuccess)
        history.append(volatileFailed)

        // Opt in to persisting future history.
        await settings.privacyOptIns.setPersistHistory(true)

        // Reprocessing and retrying pre-opt-in records must keep the new results memory-only.
        state.runAgain(recordID: volatileSuccess.id, workflowID: targetWorkflowID)
        await settleRun(state)
        let reprocessedVolatile = try #require(history.records.first)
        #expect(history.isMemoryOnly(id: reprocessedVolatile.id))

        state.retryFromSettings(recordID: volatileFailed.id)
        await settleRun(state)
        let retriedVolatile = try #require(history.records.first)
        #expect(history.isMemoryOnly(id: retriedVolatile.id))

        await history.flush()
        let reloadedAfterVolatile = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        #expect(reloadedAfterVolatile.records.isEmpty)

        // A normal voice run after opt-in persists to disk (verifies default forcesMemoryOnlyHistory == false).
        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)
        let livePersisted = try #require(history.records.first)
        #expect(history.isMemoryOnly(id: livePersisted.id) == false)

        // Reprocessing a persisted record and retrying a persisted failed record both persist to disk.
        let persistedFailed = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "persisted failed", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Offline"), provider: .openAICompatible
        )
        history.append(persistedFailed)

        state.runAgain(recordID: livePersisted.id, workflowID: targetWorkflowID)
        await settleRun(state)
        let reprocessedPersisted = try #require(history.records.first)
        #expect(history.isMemoryOnly(id: reprocessedPersisted.id) == false)

        state.retryFromSettings(recordID: persistedFailed.id)
        await settleRun(state)
        let retriedPersisted = try #require(history.records.first)
        #expect(history.isMemoryOnly(id: retriedPersisted.id) == false)

        await history.flush()
        let reloadedFinal = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        #expect(reloadedFinal.records.map(\.id) == [
            retriedPersisted.id,
            reprocessedPersisted.id,
            persistedFailed.id,
            livePersisted.id,
        ])
    }

    private func waitFor(_ predicate: @escaping @MainActor () async -> Bool, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }
}

private actor ReprocessTrackingProvider: TransformerSnapshotting {
    private(set) var requestedProviders: [TranslationProvider] = []
    let transformer: any TextTransformer

    init(transformer: any TextTransformer) {
        self.transformer = transformer
    }

    @MainActor
    func snapshot(for provider: TranslationProvider) -> TransformerSnapshot {
        TransformerSnapshot(permitsUnfinalizedInput: true) { _ in
            await self.record(provider: provider)
        }
    }

    private func record(provider: TranslationProvider) -> any TextTransformer {
        requestedProviders.append(provider)
        return transformer
    }
}
