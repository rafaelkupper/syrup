import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryPromptInspectionTests {
    @Test
    func dictationRecordCodableBackwardCompatibilityInspectablePromptAndPrivacyFlags() throws {
        // 1. promptSent == nil omits key on encode; legacy JSON without key decodes with nil.
        let legacyTranslation = DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            transcript: "ola",
            output: "hello",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible
        )
        let legacyData = try JSONEncoder().encode(legacyTranslation)
        let legacyObj = try #require(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        #expect(legacyObj["promptSent"] == nil)
        let decodedLegacy = try JSONDecoder().decode(DictationRecord.self, from: legacyData)
        #expect(decodedLegacy.promptSent == nil)
        #expect(decodedLegacy.inspectablePrompt == nil)
        #expect(decodedLegacy.promptOmittedSelectionContext == false)

        // 2. Non-empty promptSent encodes and round-trips cleanly.
        let withPrompt = DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            transcript: "ola",
            output: "hello",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible,
            promptSent: "Translate to English.\n\nOutput only the result."
        )
        let encodedWithPrompt = try JSONEncoder().encode(withPrompt)
        let decodedWithPrompt = try JSONDecoder().decode(DictationRecord.self, from: encodedWithPrompt)
        #expect(decodedWithPrompt == withPrompt)
        #expect(decodedWithPrompt.inspectablePrompt == "Translate to English.\n\nOutput only the result.")
        #expect(decodedWithPrompt.promptOmittedSelectionContext == false)

        // 3. Whitespace-only promptSent normalizes to nil on both init and decode.
        let blankPrompt = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "ola",
            output: "hello",
            transformation: .polish(workflowName: "Polish", intensity: .standard, toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible,
            promptSent: "  \n\t "
        )
        #expect(blankPrompt.promptSent == nil)
        #expect(blankPrompt.inspectablePrompt == nil)

        // 4. Transcribe-only records NEVER expose or retain promptSent (on init or decode).
        let transcribeRecord = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "hello world",
            output: "hello world",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success,
            provider: nil,
            promptSent: "should be stripped"
        )
        #expect(transcribeRecord.isTranscribeOnly)
        #expect(transcribeRecord.promptSent == nil)
        #expect(transcribeRecord.inspectablePrompt == nil)
        #expect(transcribeRecord.promptOmittedSelectionContext == false)

        var injectedTranscribeObj = try #require(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(transcribeRecord)) as? [String: Any]
        )
        injectedTranscribeObj["promptSent"] = "injected prompt"
        let decodedInjectedTranscribe = try JSONDecoder().decode(
            DictationRecord.self,
            from: try JSONSerialization.data(withJSONObject: injectedTranscribeObj)
        )
        #expect(decodedInjectedTranscribe.isTranscribeOnly)
        #expect(decodedInjectedTranscribe.promptSent == nil)
        #expect(decodedInjectedTranscribe.inspectablePrompt == nil)

        // 5. Legacy .custom and .revision records fall back to snapshot instruction; empty instructions return nil.
        let legacyCustom = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "draft",
            output: "result",
            transformation: .custom(workflowName: "Summary", instruction: "Summarize in bullets."),
            outcome: .success,
            provider: .openAICompatible
        )
        #expect(legacyCustom.promptSent == nil)
        #expect(legacyCustom.inspectablePrompt == "Summarize in bullets.")
        #expect(legacyCustom.promptOmittedSelectionContext == false)

        let legacyEmptyCustom = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "draft",
            output: "result",
            transformation: .custom(workflowName: "Blank", instruction: "   "),
            outcome: .success,
            provider: .openAICompatible
        )
        #expect(legacyEmptyCustom.inspectablePrompt == nil)

        let legacyRevision = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "shorter",
            output: "short",
            transformation: .revision(adjustment: "shorter", instruction: "Revise shorter."),
            outcome: .success,
            provider: .openAICompatible
        )
        #expect(legacyRevision.inspectablePrompt == "Revise shorter.")
        #expect(legacyRevision.promptOmittedSelectionContext == false)

        // 6. Contextual non-transcribe records set promptOmittedSelectionContext = true and expose promptSent when present.
        let contextualWithPrompt = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "reply yes",
            output: "Sounds good!",
            transformation: .contextual(workflowName: "Reply Draft", instruction: "Draft a reply."),
            outcome: .success,
            provider: .openAICompatible,
            promptSent: "Draft a reply.\n\n\(PromptBuilder.outputContract)"
        )
        #expect(contextualWithPrompt.isTranscribeOnly == false)
        #expect(contextualWithPrompt.promptOmittedSelectionContext == true)
        #expect(contextualWithPrompt.inspectablePrompt == "Draft a reply.\n\n\(PromptBuilder.outputContract)")

        let legacyContextual = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "reply yes",
            output: "Sounds good!",
            transformation: .contextual(workflowName: "Reply Draft", instruction: "Draft a reply."),
            outcome: .success,
            provider: .openAICompatible
        )
        #expect(legacyContextual.promptOmittedSelectionContext == true)
        #expect(legacyContextual.inspectablePrompt == nil)
    }

    @Test
    func pipelinePopulatesPromptSentForLLMRunsExcludesSelectionContextAndOmitsTranscribeOnly() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("HistoryPromptPipeline"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let settings = makeTestSettings()
        settings.hotkeyMode = .toggle
        settings.addGlossaryTerm(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))

        let translateWF = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible
        )
        let polishWF = Workflow(
            id: UUID(),
            name: "Polish",
            kind: .polish(intensity: .heavy, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible
        )
        let customWF = Workflow(
            id: UUID(),
            name: "Custom With Examples",
            kind: .custom(instruction: "Format as ticket.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            examples: [FewShotExample(input: "fix login", output: "Fix login flow")]
        )
        let voiceContextWF = Workflow(
            id: UUID(),
            name: "Reply With Context",
            kind: .custom(instruction: "Draft a reply.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            input: .voice,
            includeSelectionContext: true
        )
        let selectionWF = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize clearly.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            input: .selection
        )
        let transcribeWF = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(
            workflows: [translateWF, polishWF, customWF, voiceContextWF, selectionWF, transcribeWF],
            activeWorkflowID: translateWF.id
        )

        let secretSelection = "TOP-SECRET-SELECTION-CANARY-\(UUID().uuidString)"
        let history = HistoryStore(persistenceEnabled: true, storageDirectory: dir)
        let transformer = FakeTextTransformer(.success("Transformed output"))
        let transcriber = FakeTranscriber(.success("spoken phrase"))
        let recorder = FakeRecorder()
        let selectionReader = FakeSelectionReader(.text(secretSelection))
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer,
            selectionReader: selectionReader
        )

        func runVoice(workflowID: UUID) async throws -> DictationRecord {
            state.triggerPressed(workflowID: workflowID)
            await expectRecorderStartCount(recorder, recorder.startCallCount + 1)
            state.triggerPressed(workflowID: workflowID)
            await settleRun(state)
            return try #require(history.records.first)
        }

        // 1. Translate run captures exact rendered prompt.
        let translateRecord = try await runVoice(workflowID: translateWF.id)
        #expect(translateRecord.promptSent == PromptBuilder.instruction(
            for: translateWF.kind,
            glossary: settings.glossaryList
        ))
        #expect(translateRecord.promptOmittedSelectionContext == false)

        // 2. Polish run captures exact rendered prompt.
        let polishRecord = try await runVoice(workflowID: polishWF.id)
        #expect(polishRecord.promptSent == PromptBuilder.instruction(
            for: polishWF.kind,
            glossary: settings.glossaryList
        ))
        #expect(polishRecord.promptOmittedSelectionContext == false)

        // 3. Custom run with C5 examples captures prompt including Examples block.
        let customRecord = try await runVoice(workflowID: customWF.id)
        #expect(customRecord.promptSent == PromptBuilder.instruction(
            for: customWF.kind,
            examples: customWF.examples,
            glossary: settings.glossaryList
        ))
        #expect(customRecord.promptSent?.contains("Input: fix login\nOutput: Fix login flow") == true)

        // 4. Voice + selection context sends selection to provider but STRICTLY EXCLUDES it from history promptSent!
        let contextRecord = try await runVoice(workflowID: voiceContextWF.id)
        let providerInstruction = await transformer.receivedInstruction
        #expect(providerInstruction?.contains(secretSelection) == true)
        #expect(contextRecord.promptSent == PromptBuilder.instruction(
            for: voiceContextWF.kind,
            glossary: settings.glossaryList
        ))
        #expect(contextRecord.promptSent?.contains(secretSelection) == false)
        #expect(contextRecord.promptOmittedSelectionContext == true)

        // 5. Selected-text workflow stores promptSent strictly excluding selected text.
        state.triggerPressed(workflowID: selectionWF.id)
        await settleRun(state)
        let selectionRecord = try #require(history.records.first)
        #expect(selectionRecord.promptSent == PromptBuilder.instruction(
            for: selectionWF.kind,
            glossary: settings.glossaryList
        ))
        #expect(selectionRecord.promptSent?.contains(secretSelection) == false)
        #expect(selectionRecord.promptOmittedSelectionContext == true)

        // 6. Revision run stores the composed revision prompt (after spoken adjustment is transcribed).
        state.revisionTriggerPressed()
        await expectRecorderStartCount(recorder, recorder.startCallCount + 1)
        state.revisionTriggerPressed()
        await settleRun(state)
        let revisionRecord = try #require(history.records.first)
        #expect(revisionRecord.promptSent?.contains("Revise the provided text according to this spoken adjustment: \"spoken phrase\".") == true)
        #expect(revisionRecord.promptSent?.contains(PromptBuilder.outputContract) == true)
        #expect(revisionRecord.promptOmittedSelectionContext == false)

        // 7. Transcribe-only run NEVER populates promptSent.
        let transcribeRecord = try await runVoice(workflowID: transcribeWF.id)
        #expect(transcribeRecord.isTranscribeOnly == true)
        #expect(transcribeRecord.promptSent == nil)
        #expect(transcribeRecord.inspectablePrompt == nil)
        #expect(transcribeRecord.promptOmittedSelectionContext == false)

        // 8. Persisted history.json on disk NEVER contains the captured selection canary.
        await history.flush()
        let diskData = try Data(contentsOf: dir.appending(path: "history.json"))
        let diskText = String(decoding: diskData, as: UTF8.self)
        #expect(diskText.contains(secretSelection) == false)
    }

    @Test
    func failedRunAndClipboardRecoveryPreservePromptSentAndCopyHistoryPromptWorksSafely() async throws {
        let settings = makeTestSettings()
        settings.hotkeyMode = .toggle
        settings.autoPasteEnabled = true
        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        let recorder = FakeRecorder()
        let history = HistoryStore()
        let failingTransformer = FakeTextTransformer(.failure(.transformer))
        let state = makeState(
            settings: settings,
            recorder: recorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: failingTransformer,
            pasteboard: pasteboard,
            history: history,
            autoPaster: paster
        )

        // Failed LLM run still records promptSent so user can inspect/copy what failed.
        state.triggerPressed()
        await expectRecorderStartCount(recorder, 1)
        state.triggerPressed()
        await settleRun(state)

        let failedRecord = try #require(history.records.first)
        #expect(failedRecord.promptSent == PromptBuilder.instruction(for: settings.activeWorkflow.kind))

        // copyHistoryPrompt copies prompt to clipboard without pasting or appending history.
        let countBefore = history.records.count
        state.copyHistoryPrompt(recordID: failedRecord.id)
        #expect(pasteboard.writes == [failedRecord.promptSent ?? ""])
        #expect(history.records.count == countBefore)
        #expect(paster.pasteCount == 0)

        // Clipboard recovery via copyPendingResult preserves promptSent.
        let pendingPrompt = "Custom prompt\n\n\(PromptBuilder.outputContract)"
        state.results.pendingClipboardResult = ResultActions.PendingClipboardResult(
            output: "Recovered output",
            delivered: "Recovered output",
            transcript: "spoken",
            transformation: .custom(workflowName: "Custom", instruction: pendingPrompt),
            provider: .openAICompatible,
            isTranscribeOnly: false,
            promptSent: pendingPrompt
        )
        state.copyPendingResult()
        #expect(history.records.first?.promptSent == pendingPrompt)

        // No-ops: missing ID, Transcribe-only, legacy translation without promptSent, and active run.
        let transcribeOnly = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "hi", output: "hi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: nil
        )
        let legacyTranslation = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "hi",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        history.append(transcribeOnly)
        history.append(legacyTranslation)

        let writesBeforeNoOps = pasteboard.writes.count
        state.copyHistoryPrompt(recordID: UUID())
        state.copyHistoryPrompt(recordID: transcribeOnly.id)
        state.copyHistoryPrompt(recordID: legacyTranslation.id)
        #expect(pasteboard.writes.count == writesBeforeNoOps)

        // Blocked while a run is active.
        state.triggerPressed()
        await expectRecorderStartCount(recorder, 2)
        state.copyHistoryPrompt(recordID: failedRecord.id)
        #expect(pasteboard.writes.count == writesBeforeNoOps)
        state.cancelRequested()
        await expectState(state, .idle)
    }
}
