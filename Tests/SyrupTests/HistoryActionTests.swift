import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryActionTests {
    @Test
    func copyHistoryOutputAndTranscriptWriteWithoutAppendingHistoryOrPasting() {
        let history = HistoryStore()
        let translation = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "bom dia", output: "Good morning",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        let failedTranslation = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "raw speech", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Offline"), provider: .openAICompatible
        )
        let failedRevision = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "shorter", output: "Previous output",
            transformation: .revision(adjustment: "shorter", instruction: "Revise"),
            outcome: .failed(message: "Timeout"), provider: .openAICompatible
        )
        let failedContextual = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "voice", output: "ignored",
            transformation: .contextual(workflowName: "Reply Draft", instruction: "Reply"),
            outcome: .failed(message: "Error"), provider: .openAICompatible
        )
        let selectionOnly = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "   ", output: "Summary",
            transformation: .contextual(workflowName: "Summarize Selection", instruction: "Summarize"),
            outcome: .success, provider: .openAICompatible
        )
        let blankOutput = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "spoken", output: " \n ",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        for record in [translation, failedTranslation, failedRevision, failedContextual, selectionOnly, blankOutput] {
            history.append(record)
        }

        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        let state = makeState(settings: settings, pasteboard: pasteboard, history: history, autoPaster: paster)
        let initialCount = history.records.count

        state.copyHistoryOutput(recordID: translation.id)
        state.copyHistoryTranscript(recordID: translation.id)
        state.copyHistoryOutput(recordID: failedRevision.id)
        state.copyHistoryTranscript(recordID: failedTranslation.id)

        // Refused cases: missing ID, nil/blank output, blank transcript, failed contextual.
        state.copyHistoryOutput(recordID: UUID())
        state.copyHistoryTranscript(recordID: UUID())
        state.copyHistoryOutput(recordID: failedTranslation.id)
        state.copyHistoryOutput(recordID: blankOutput.id)
        state.copyHistoryOutput(recordID: failedContextual.id)
        state.copyHistoryTranscript(recordID: failedContextual.id)
        state.copyHistoryTranscript(recordID: selectionOnly.id)

        #expect(pasteboard.writes == ["Good morning", "bom dia", "Previous output", "raw speech"])
        #expect(history.records.count == initialCount)
        #expect(paster.pasteCount == 0)
    }

    @Test
    func copyAndDeleteActionsAreNoOpsDuringActiveRun() async {
        let history = HistoryStore()
        let record = successfulRecord(output: "Earlier output")
        history.append(record)
        let recorder = FakeRecorder()
        let pasteboard = SpyPasteboard()
        let state = makeState(recorder: recorder, pasteboard: pasteboard, history: history)

        state.triggerPressed()
        await expectRecorderStartCount(recorder, 1)
        #expect(state.pipelineState == .recording)

        state.copyHistoryOutput(recordID: record.id)
        state.copyHistoryTranscript(recordID: record.id)
        state.removeHistoryRecord(id: record.id)

        #expect(pasteboard.writes.isEmpty)
        #expect(history.records.map(\.id) == [record.id])

        state.cancelRequested()
        await expectState(state, .idle)

        state.removeHistoryRecord(id: record.id)
        #expect(history.records.isEmpty)
    }

    @Test
    func retryFromSettingsAlwaysHoldsPasteAndSkipsTargetCaptureAndStreamingTyping() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.pinDeliveryTarget = true

        let failed = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "bom dia",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Rate limited"),
            provider: .openAICompatible
        )
        let noProvider = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "ola",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Rate limited"),
            provider: nil
        )
        let history = HistoryStore()
        history.append(noProvider)
        history.append(failed)

        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        let typist = SpyStreamingTypist()
        var captureCount = 0
        let transformer = FakeTextTransformer(.success("Good morning"))
        let state = makeState(
            settings: settings,
            transformer: transformer,
            pasteboard: pasteboard,
            history: history,
            autoPaster: paster,
            streamingTypistFactory: { typist },
            captureDeliveryTarget: { _ in
                captureCount += 1
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        // Missing record or nil provider without explicit override is a no-op.
        state.retryFromSettings(recordID: UUID())
        state.retryFromSettings(recordID: noProvider.id)
        await settleRun(state)
        #expect(await transformer.callCount == 0)

        // Retrying with original provider from Settings copies only and never pastes or captures target.
        state.retryFromSettings(recordID: failed.id)
        await settleRun(state)

        #expect(pasteboard.writes == ["Good morning"])
        #expect(paster.pasteCount == 0)
        #expect(captureCount == 0)
        #expect(typist.startCount == 0)
        #expect(history.records.first?.provider == .openAICompatible)

        // Explicit provider override works from Settings too, still holding paste.
        state.retryFromSettings(recordID: noProvider.id, using: .appleOnDevice)
        await settleRun(state)

        #expect(pasteboard.writes == ["Good morning", "Good morning"])
        #expect(paster.pasteCount == 0)
        #expect(captureCount == 0)
        #expect(history.records.first?.provider == .appleOnDevice)

        // Contrast: standard retryTranslation (menu bar / notification) DOES paste and capture target.
        state.retryTranslation(recordID: failed.id)
        await settleRun(state)
        #expect(paster.pasteCount == 1)
        #expect(captureCount == 1)
    }
}
