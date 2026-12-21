import Foundation
import Testing
@testable import Syrup

struct PipelineTransitionsTests {
    private let hold = ActiveRunTraits(isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false)
    private let toggle = ActiveRunTraits(isRevision: false, hotkeyMode: .toggle, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false)
    private let hybridUnlatched = ActiveRunTraits(isRevision: false, hotkeyMode: .hybrid, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false)
    private let hybridLatched = ActiveRunTraits(isRevision: false, hotkeyMode: .hybrid, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: true)
    private let revisionHold = ActiveRunTraits(isRevision: true, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false)
    private let revisionHybridUnlatched = ActiveRunTraits(isRevision: true, hotkeyMode: .hybrid, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false)
    private let revisionHybridLatched = ActiveRunTraits(isRevision: true, hotkeyMode: .hybrid, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: true)

    private func command(_ event: PipelineEvent, _ state: PipelineState, _ run: ActiveRunTraits? = nil,
                         hasLastResult: Bool = true) -> PipelineCommand {
        PipelineTransitions.command(for: event, in: state, run: run, hasLastResult: hasLastResult)
    }

    @Test func pressingStartsFromIdleOrErrorAndCancelsWhileProcessing() {
        let workflow = UUID()
        #expect(command(.triggerPressed(workflowID: workflow), .idle) == .startRun(workflowID: workflow))
        #expect(command(.triggerPressed(workflowID: nil), .error("x")) == .startRun(workflowID: nil))
        #expect(command(.triggerPressed(workflowID: nil), .transcribing, hold) == .cancelRun)
        #expect(command(.triggerPressed(workflowID: nil), .translating, hold) == .cancelRun)
    }

    @Test func holdStopsOnReleaseAndToggleStopsOnTheSecondPressOfTheSameTrigger() {
        let workflow = UUID()
        let toggleWorkflow = ActiveRunTraits(isRevision: false, hotkeyMode: .toggle, triggerWorkflowID: workflow,
                                             deliveryCommitted: false, isLatched: false)
        #expect(command(.triggerReleased(workflowID: nil), .recording, hold) == .stopRecording)
        #expect(command(.triggerPressed(workflowID: nil), .recording, hold) == .ignore)
        #expect(command(.triggerPressed(workflowID: nil), .recording, toggle) == .stopRecording)
        #expect(command(.triggerReleased(workflowID: nil), .recording, toggle) == .ignore)
        #expect(command(.triggerPressed(workflowID: nil), .recording, toggleWorkflow) == .ignore)
        #expect(command(.triggerPressed(workflowID: workflow), .recording, toggleWorkflow) == .stopRecording)
    }

    @Test func releaseOutsideRecordingIsAlwaysIgnored() {
        for state in [PipelineState.idle, .transcribing, .translating, .error("x")] {
            #expect(command(.triggerReleased(workflowID: nil), state, hold) == .ignore)
        }
    }

    @Test func dictationTriggersNeverStopARevisionAndRevisionTriggersNeverStopADictation() {
        #expect(command(.triggerReleased(workflowID: nil), .recording, revisionHold) == .ignore)
        #expect(command(.revisionReleased, .recording, revisionHold) == .stopRecording)
        #expect(command(.revisionReleased, .recording, hold) == .ignore)
        #expect(command(.revisionMenu, .recording, revisionHold) == .stopRecording)
        #expect(command(.revisionMenu, .recording, hold) == .ignore)
    }

    @Test func revisionStartsOnlyWithAResultAndOnlyWhenNothingRuns() {
        #expect(command(.revisionPressed, .idle) == .startRevision)
        #expect(command(.revisionPressed, .idle, hasLastResult: false) == .ignore)
        #expect(command(.revisionMenu, .error("x")) == .startRevision)
        for state in [PipelineState.transcribing, .translating] {
            #expect(command(.revisionPressed, state, revisionHold) == .ignore)
            #expect(command(.revisionMenu, state, revisionHold) == .ignore)
        }
    }

    @Test func aTriggerPressAfterDeliveryIsCommittedLeavesTheRunToFinish() {
        let committed = ActiveRunTraits(isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: true, isLatched: false)
        for state in [PipelineState.transcribing, .translating] {
            #expect(command(.triggerPressed(workflowID: nil), state, committed) == .ignore)
            #expect(command(.triggerPressed(workflowID: UUID()), state, committed) == .ignore)
        }
    }

    @Test func cancelEndsAnyRunUntilDeliveryIsCommitted() {
        let committed = ActiveRunTraits(isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: true, isLatched: false)
        #expect(command(.cancel, .idle) == .ignore)
        #expect(command(.cancel, .error("x")) == .cancelRun)
        #expect(command(.cancel, .recording, hold) == .cancelRun)
        #expect(command(.cancel, .translating, committed) == .ignore)
    }

    @Test func hybridTransitionsRespectLatchStateAndTriggerOwnership() {
        let workflowA = UUID()
        let workflowB = UUID()
        let hybridWorkflowLatched = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hybrid, triggerWorkflowID: workflowA, deliveryCommitted: false, isLatched: true
        )
        let holdLatchedHypothetical = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: true
        )
        let revisionHoldLatchedHypothetical = ActiveRunTraits(
            isRevision: true, hotkeyMode: .hold, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: true
        )
        let revisionToggle = ActiveRunTraits(
            isRevision: true, hotkeyMode: .toggle, triggerWorkflowID: nil, deliveryCommitted: false, isLatched: false
        )

        // Dictation in hybrid: unlatched ignores press (repeats), release -> latchOrStopRecording.
        #expect(command(.triggerPressed(workflowID: nil), .recording, hybridUnlatched) == .ignore)
        #expect(command(.triggerReleased(workflowID: nil), .recording, hybridUnlatched) == .latchOrStopRecording)
        #expect(command(.triggerReleased(workflowID: workflowA), .recording, hybridUnlatched) == .ignore)

        // Dictation in hybrid: latched stops on same trigger press, ignores different trigger and release.
        #expect(command(.triggerPressed(workflowID: nil), .recording, hybridLatched) == .stopRecording)
        #expect(command(.triggerReleased(workflowID: nil), .recording, hybridLatched) == .ignore)
        #expect(command(.triggerPressed(workflowID: workflowA), .recording, hybridWorkflowLatched) == .stopRecording)
        #expect(command(.triggerPressed(workflowID: workflowB), .recording, hybridWorkflowLatched) == .ignore)
        #expect(command(.triggerPressed(workflowID: nil), .recording, hybridWorkflowLatched) == .ignore)
        #expect(command(.triggerPressed(workflowID: nil), .recording, holdLatchedHypothetical) == .ignore)

        // Revision in hybrid: symmetric rules, and dictation never crosses over.
        #expect(command(.revisionPressed, .recording, revisionHybridUnlatched) == .ignore)
        #expect(command(.revisionReleased, .recording, revisionHybridUnlatched) == .latchOrStopRecording)
        #expect(command(.revisionPressed, .recording, revisionHybridLatched) == .stopRecording)
        #expect(command(.revisionReleased, .recording, revisionHybridLatched) == .ignore)
        #expect(command(.revisionPressed, .recording, revisionHoldLatchedHypothetical) == .ignore)
        #expect(command(.revisionPressed, .recording, revisionToggle) == .stopRecording)
        #expect(command(.revisionReleased, .recording, revisionToggle) == .ignore)
        #expect(command(.triggerPressed(workflowID: nil), .recording, revisionHybridLatched) == .ignore)
        #expect(command(.revisionPressed, .recording, hybridLatched) == .ignore)
    }
}

@MainActor
@Suite(.serialized)
struct PipelineRunTests {
    private let suite = testDomainName("SyrupPipelineRunTests")

    private func settings() throws -> (AppSettings, UserDefaults) {
        let defaults = try #require(TestDefaults(suiteName: suite))
        return (AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }), defaults)
    }

    private func settle(_ state: AppState) async {
        await settleRun(state)
    }

    @Test func clipboardRecoveryDeliversTheFittedTextAndKeepsTheExactResultInHistory() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.matchesSentenceAtCaret = true
        let context = CaretContext(precedingWordCharacter: true, continuesSentence: true, textFollows: true)
        let output = "Então vamos."
        let fitted = SentenceFit.apply(output, context: context, protectedTerms: [])
        #expect(fitted != output)
        let clipboard = FailingOncePasteboard()
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(), transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success(output)), pasteboard: clipboard, feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(isTrusted: true), maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(), frontmostApplication: { _ in ("fixture", 1) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }, contextProbe: { context }) }
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)
        #expect(state.pipelineState == .error("Clipboard could not be written"))
        #expect(state.canCopyPendingResult)

        state.copyPendingResult()

        #expect(clipboard.writes == [fitted])
        #expect(state.history.records.first?.output == output)
        #expect(state.lastResult == output)
    }

    @Test func pipelineRunDefaultsSendsAfterPasteToFalseAndClearsItForFileInputs() throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }

        let configuration = settings.runConfiguration(workflowID: nil)
        let defaultRun = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            activities: ProcessInfo.processInfo
        )
        #expect(defaultRun.sendsAfterPaste == false)

        let fileRun = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            sendsAfterPaste: true,
            triggerTargetProcessID: 42,
            activities: ProcessInfo.processInfo,
            isVoiceInput: false,
            isFileInput: true
        )
        #expect(fileRun.sendsAfterPaste == false)
        #expect(fileRun.triggerTargetProcessID == nil)
    }

    @Test func aFailureBeforeTransformationNeverOffersAnOlderRecordsActions() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let error = TranslationError.missingConfiguration("fixture")
        let history = HistoryStore()
        history.append(DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "older dictation", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: userMessage(for: error)), provider: .openAICompatible
        ))
        let feedback = SpyFeedback()
        let state = AppState.fixture(
            settings: settings, history: history, audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("fixture")),
            transformerProvider: StaticTransformerProvider(transformer: FailedTextTransformer(error: error)),
            pasteboard: SpyPasteboard(), feedback: feedback, autoPaster: SpyAutoPaster(),
            maximumRecordingDurationNanoseconds: 0, recordingClock: FastForwardClock()
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)

        #expect(state.pipelineState == .error(userMessage(for: error)))
        #expect(feedback.transformationFailures.isEmpty)
        #expect(feedback.errorMessages == [userMessage(for: error)])
    }

    @Test func aTransformationFailureOffersThisRunsRecord() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feedback = SpyFeedback()
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(), transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.failure(.transformer)), pasteboard: SpyPasteboard(),
            feedback: feedback, autoPaster: SpyAutoPaster(), maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)

        let record = try #require(state.history.records.first)
        #expect(feedback.transformationFailures.map(\.recordID) == [record.id])
    }

    @Test func theMicrophoneOpensBeforeASlowSelectionReadFinishes() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.includeSelectionContext = true }
        let recorder = FakeRecorder()
        let reader = SuspendedSelectionReader()
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings, audioRecorder: recorder, transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("Done")), pasteboard: clipboard, feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(), maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(), selectionReader: reader
        )

        state.triggerPressed()
        await eventually("The selection read never started") { reader.isWaiting }
        await eventually("The recorder waited for the selection read") { recorder.startCallCount == 1 }

        reader.resume(with: .text("selected context"))
        state.triggerReleased()
        await settle(state)

        #expect(state.pipelineState == .idle)
        #expect(clipboard.writes == ["Done"])
    }

    @Test func aTriggerPressDuringTheAutoPasteDelayLetsTheCommittedRunFinish() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.autoPasteEnabled = true
        settings.playSounds = true
        let sleeper = ManualResetSleeper()
        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        let feedback = SpyFeedback()
        let recorder = FakeRecorder()
        let state = AppState.fixture(
            settings: settings, audioRecorder: recorder, transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("Done")), pasteboard: clipboard, feedback: feedback,
            autoPaster: paster, maximumRecordingDurationNanoseconds: 0,
            autoPasteSleeper: { try await sleeper.sleep(nanoseconds: $0) }, recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("fixture", 1) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await eventually("The run never reached the auto-paste delay") { await sleeper.observedCallCount() == 1 }
        #expect(clipboard.writes == ["Done"])
        #expect(state.pipelineState.acceptsNewRun == false)

        state.triggerPressed()
        state.triggerReleased()
        await sleeper.resumeCall(0)
        await settle(state)

        #expect(paster.pasteCount == 1)
        #expect(feedback.successSoundCount == 1)
        #expect(state.pipelineState == .idle)
        #expect(recorder.startCallCount == 1)
    }

    @Test func spokenEditSettingsAreReadAtTheTriggerNotAfterTheSelectionRead() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.translationProvider = .openAICompatible
        settings.handlesSelfCorrections = true
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.includeSelectionContext = true }
        let reader = SuspendedSelectionReader()
        let transformer = FakeTextTransformer(.success("Done"))
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(), transcriber: FakeTranscriber(.success("fixture")),
            transformer: transformer, pasteboard: SpyPasteboard(), feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(), maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(), selectionReader: reader
        )

        state.triggerPressed()
        await eventually("The selection read never started") { reader.isWaiting }
        settings.handlesSelfCorrections = false
        reader.resume(with: .text("selected context"))
        state.triggerReleased()
        await settle(state)

        let instruction = try #require(await transformer.receivedInstruction)
        #expect(instruction.contains(PromptBuilder.selfCorrectionInstruction))
    }

    @Test func quittingEndsTheActiveRun() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = FakeRecorder()
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings, audioRecorder: recorder, transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.success("never")), pasteboard: clipboard, feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(), maximumRecordingDurationNanoseconds: 0, recordingClock: FastForwardClock()
        )
        state.triggerPressed()
        await eventually { recorder.startCallCount == 1 }

        await state.prepareForTermination()

        #expect(state.pipelineState == .idle)
        #expect(recorder.stopCallCount >= 1)
        #expect(clipboard.writes.isEmpty)
    }

    /// Quitting waits for a cancelled run to finish unwinding. The transcriber here ignores
    /// cancellation, so the run stays open until the test lets it go.
    @Test func quittingWaitsForACancelledRunToUnwind() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transcriber = CancellationIgnoringTranscriber()
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(), transcriber: transcriber,
            transformer: FakeTextTransformer(.success("never")), pasteboard: clipboard, feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(), maximumRecordingDurationNanoseconds: 0, recordingClock: FastForwardClock()
        )
        state.triggerPressed()
        state.triggerReleased()
        await eventually { state.pipelineState == .transcribing }

        var quitFinished = false
        let quit = Task { await state.prepareForTermination(); quitFinished = true }
        await eventually("The run was never cancelled") { await transcriber.wasCancelled }
        await expectStillPending(quitFinished)
        await transcriber.finish()
        await quit.value

        #expect(state.pipelineState == .idle)
        #expect(clipboard.writes.isEmpty)
    }

    @Test func hybridShortTapLatchesSameRunAndExactThresholdStopsWithoutLatching() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.hotkeyMode = .hybrid
        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("Done")),
            pasteboard: clipboard,
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock
        )

        // 1. Tap released at 299 ms latches the same run, keeps audio open, clears isHybridRecordingLatched on accepted stop in releaseTail.
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        let runID = try #require(state.activeRunID)
        // Key repeat while unlatched is ignored.
        state.triggerPressed()
        #expect(state.activeRunID == runID)
        #expect(state.isHybridRecordingLatched == false)

        recorder.yield(dBFS: -10)
        await eventually { state.activeRun?.lastLevelAt != nil }
        clock.advance(by: .milliseconds(299))
        state.triggerReleased()
        #expect(state.pipelineState == .recording)
        #expect(state.activeRunID == runID)
        #expect(state.activeRun?.isLatched == true)
        #expect(state.isHybridRecordingLatched == true)
        #expect(recorder.startCount == 1)

        // Second press stops and clears isHybridRecordingLatched immediately while entering releaseTail.
        state.triggerPressed()
        #expect(state.pipelineState == .recording)
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        #expect(state.isHybridRecordingLatched == false)
        // Releasing the stopping press changes nothing.
        state.triggerReleased()
        clock.advance(by: ReleaseTail.deadline)
        await settle(state)
        #expect(clipboard.writes == ["Done"])

        // 2. Holding to exact 300 ms stops on release (entering releaseTail), and a duplicate release during releaseTail never latches.
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        recorder.yield(dBFS: -10)
        await eventually { state.activeRun?.lastLevelAt != nil }
        clock.advance(by: .milliseconds(300))
        state.triggerReleased()
        #expect(state.pipelineState == .recording)
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        #expect(state.activeRun?.isLatched == false)
        #expect(state.isHybridRecordingLatched == false)

        // Duplicate release during releaseTail must not latch.
        state.triggerReleased()
        #expect(state.activeRun?.isLatched == false)
        #expect(state.isHybridRecordingLatched == false)

        clock.advance(by: ReleaseTail.deadline)
        await settle(state)
        #expect(clipboard.writes == ["Done", "Done"])

        // 3. Cancelling a latched hybrid run clears isHybridRecordingLatched.
        state.triggerPressed()
        await eventually { recorder.startCount == 3 }
        clock.advance(by: .milliseconds(50))
        state.triggerReleased()
        #expect(state.isHybridRecordingLatched == true)
        state.cancelRequested()
        await state.waitForPendingWork()
        #expect(state.isHybridRecordingLatched == false)
        #expect(state.pipelineState == .idle)
    }

    @Test func preQualifiedModifierHoldDeliversOnImmediateReleaseWhileOrdinaryHoldDiscards() async throws {
        let (settings, defaults) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.hotkeyMode = .hold
        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("Delivered")),
            pasteboard: clipboard,
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock
        )

        // Ordinary hold released at 10 ms is discarded.
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        clock.advance(by: .milliseconds(10))
        state.triggerReleased()
        await state.waitForPendingWork()
        #expect(state.pipelineState == .idle)
        #expect(clipboard.writes.isEmpty)

        // Pre-qualified modifier hold released at 10 ms delivers (already waited 300 ms before starting capture).
        state.triggerPressed(runMode: .hold, preQualifiedModifierHold: true)
        await eventually { recorder.startCount == 2 }
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        clock.advance(by: .milliseconds(10))
        state.triggerReleased()
        await settle(state)
        #expect(clipboard.writes == ["Delivered"])
    }
}

/// A quit that does not wait would finish within a few main-actor hops; this gives it far longer,
/// then checks it is still waiting.
@MainActor
func expectStillPending(_ finished: @autoclosure () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(finished() == false, "Quit finished before the held work was released", sourceLocation: sourceLocation)
}

/// Waits for `finish()` whether or not it is cancelled, and records the cancellation.
private actor CancellationIgnoringTranscriber: Transcriber {
    private var continuation: CheckedContinuation<String, Never>?
    private var finished = false
    private(set) var wasCancelled = false

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if finished { continuation.resume(returning: "late") } else { self.continuation = continuation }
            }
        } onCancel: {
            Task { await self.markCancelled() }
        }
    }

    func finish() {
        finished = true
        continuation?.resume(returning: "late")
        continuation = nil
    }

    private func markCancelled() { wasCancelled = true }
}

@MainActor
private final class FailingOncePasteboard: PasteboardWriting {
    private(set) var writes: [String] = []
    private var failsNext = true

    func write(_ string: String) throws {
        if failsNext {
            failsNext = false
            throw ClipboardError.writeFailed
        }
        writes.append(string)
    }
}

@MainActor
private final class SuspendedSelectionReader: SelectionReading {
    private var continuation: CheckedContinuation<RunSelectionCapture, Never>?
    var isWaiting: Bool { continuation != nil }

    func captureForRun(processID: pid_t?) async -> RunSelectionCapture {
        await withCheckedContinuation { continuation = $0 }
    }

    func resume(with selection: SelectionCapture) {
        continuation?.resume(returning: RunSelectionCapture(selection: selection))
        continuation = nil
    }
}
