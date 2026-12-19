import Foundation
import Testing
@testable import Syrup

struct RecordingCueControlsPolicyTests {
    @Test func resolveTruthTableCoversEveryPhaseAndGate() {
        #expect(RecordingCueControls.none.allowsFinish == false)
        #expect(RecordingCueControls.none.allowsCancel == false)
        #expect(RecordingCueControls.none.acceptsMouseEvents == false)

        #expect(RecordingCueControls.finishAndCancel.allowsFinish == true)
        #expect(RecordingCueControls.finishAndCancel.allowsCancel == true)
        #expect(RecordingCueControls.finishAndCancel.acceptsMouseEvents == true)

        #expect(RecordingCueControls.cancelOnly.allowsFinish == false)
        #expect(RecordingCueControls.cancelOnly.allowsCancel == true)
        #expect(RecordingCueControls.cancelOnly.acceptsMouseEvents == true)

        // Recording capturing or release tail -> finishAndCancel.
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .recording(caption: nil),
            isCapturingOrTail: true, isStoppingOrProcessing: false, hasFailure: false, deliveryCommitted: false
        ) == .finishAndCancel)

        // Recording stopping -> cancelOnly.
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .recording(caption: "Mail"),
            isCapturingOrTail: false, isStoppingOrProcessing: true, hasFailure: false, deliveryCommitted: false
        ) == .cancelOnly)

        // Recording with neither flag -> none.
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .recording(caption: nil),
            isCapturingOrTail: false, isStoppingOrProcessing: false, hasFailure: false, deliveryCommitted: false
        ) == .none)

        // Processing -> cancelOnly when active, none otherwise.
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .processing,
            isCapturingOrTail: false, isStoppingOrProcessing: true, hasFailure: false, deliveryCommitted: false
        ) == .cancelOnly)
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .processing,
            isCapturingOrTail: false, isStoppingOrProcessing: false, hasFailure: false, deliveryCommitted: false
        ) == .none)

        // Hidden, success, error always resolve to none.
        for phase in [RecordingCuePhase.hidden, .success, .error("Oops")] {
            #expect(RecordingCueControls.resolve(
                showRecordingCue: true, interactiveRecordingCue: true, phase: phase,
                isCapturingOrTail: true, isStoppingOrProcessing: true, hasFailure: false, deliveryCommitted: false
            ) == .none)
        }

        // Disabled showRecordingCue, disabled interactiveRecordingCue, failure, or committed delivery -> none.
        #expect(RecordingCueControls.resolve(
            showRecordingCue: false, interactiveRecordingCue: true, phase: .recording(caption: nil),
            isCapturingOrTail: true, isStoppingOrProcessing: false, hasFailure: false, deliveryCommitted: false
        ) == .none)
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: false, phase: .recording(caption: nil),
            isCapturingOrTail: true, isStoppingOrProcessing: false, hasFailure: false, deliveryCommitted: false
        ) == .none)
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .recording(caption: nil),
            isCapturingOrTail: true, isStoppingOrProcessing: false, hasFailure: true, deliveryCommitted: false
        ) == .none)
        #expect(RecordingCueControls.resolve(
            showRecordingCue: true, interactiveRecordingCue: true, phase: .processing,
            isCapturingOrTail: false, isStoppingOrProcessing: true, hasFailure: false, deliveryCommitted: true
        ) == .none)
    }

    @Test func pipelineTransitionsFinishRecordingOnlyWhenRecordingWithActiveRun() {
        let run = ActiveRunTraits(
            isRevision: false,
            hotkeyMode: .hold,
            triggerWorkflowID: nil,
            deliveryCommitted: false,
            isLatched: false
        )
        #expect(PipelineTransitions.command(for: .finishRecording, in: .recording, run: run, hasLastResult: false) == .stopRecording)
        #expect(PipelineTransitions.command(for: .finishRecording, in: .recording, run: nil, hasLastResult: false) == .ignore)
        for state in [PipelineState.idle, .transcribing, .translating, .error("failed")] {
            #expect(PipelineTransitions.command(for: .finishRecording, in: state, run: run, hasLastResult: true) == .ignore)
        }
    }

    @MainActor
    @Test func defaultRecordingCuePresentingReportsPointerNotOverControl() {
        final class MinimalCueSpy: RecordingCuePresenting {
            func apply(_ state: RecordingCueState) {}
            func updateLevel(_ level: Double) {}
            func updateTranscript(_ text: String) {}
        }
        let spy = MinimalCueSpy()
        #expect(spy.isPointerOverInteractiveControl() == false)
    }
}

@MainActor
struct InteractiveRecordingCueTests {
    @Test func interactiveRecordingCueSettingIsStrictBoolMachineLocalWithNoInitWriteBack() throws {
        let suite = testDomainName("InteractiveRecordingCueSetting")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.interactiveRecordingCue == false)
        #expect(defaults.object(forKey: "interactiveRecordingCue") == nil)

        var changeCount = 0
        initial.onInteractiveRecordingCueChanged = { changeCount += 1 }
        initial.interactiveRecordingCue = false
        #expect(changeCount == 0)

        initial.interactiveRecordingCue = true
        #expect(changeCount == 1)
        let storedTrue = try #require(defaults.object(forKey: "interactiveRecordingCue") as? NSNumber)
        #expect(CFGetTypeID(storedTrue) == CFBooleanGetTypeID())
        #expect(storedTrue.boolValue == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).interactiveRecordingCue == true)

        initial.interactiveRecordingCue = false
        #expect(changeCount == 2)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).interactiveRecordingCue == false)

        // Non-boolean values (Int 1, String "true") must not coerce to true and init must not overwrite them.
        defaults.set(1, forKey: "interactiveRecordingCue")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).interactiveRecordingCue == false)
        let storedOne = try #require(defaults.object(forKey: "interactiveRecordingCue") as? NSNumber)
        #expect(CFGetTypeID(storedOne) != CFBooleanGetTypeID())
        #expect(storedOne.intValue == 1)

        defaults.set("true", forKey: "interactiveRecordingCue")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).interactiveRecordingCue == false)
        #expect(defaults.object(forKey: "interactiveRecordingCue") as? String == "true")
    }

    @Test func cueFinishSkipsShortHoldDiscardAndCutsReleaseTailShort() async throws {
        let settings = makeTestSettings()
        settings.hotkeyMode = .hold
        settings.showRecordingCue = true
        settings.interactiveRecordingCue = true
        let cue = InteractiveCueSpy()
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let pasteboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("quick note")),
            transformer: FakeTextTransformer(.success("Quick note.")),
            pasteboard: pasteboard,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )

        // 1. Sub-300 ms Finish from .capturing finishes and delivers (does NOT discard!).
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        #expect(cue.currentControls == .finishAndCancel)
        clock.advance(by: .milliseconds(50))
        try #require(cue.latestInteraction).onAction(.finish)
        await eventually { state.pipelineState == .idle && pasteboard.writes == ["Quick note."] }
        #expect(cue.currentControls == .none)

        // 2. Finish from .releaseTail cuts the 200 ms tail short immediately.
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        recorder.yield(dBFS: -10)
        await eventually { state.activeRun?.lastLevelAt != nil }
        clock.advance(by: .milliseconds(400))
        state.triggerReleased()
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        #expect(cue.currentControls == .finishAndCancel)

        try #require(cue.latestInteraction).onAction(.finish)
        #expect(state.activeRun?.recordingPhase == .stopping)
        await eventually { state.pipelineState == .idle && pasteboard.writes.count == 2 }
        #expect(cue.currentControls == .none)
    }

    @Test func cueCancelBypassesLongRecordingDoubleEscapeAndRejectsStaleRunID() async throws {
        let settings = makeTestSettings()
        settings.showRecordingCue = true
        settings.interactiveRecordingCue = true
        let cue = InteractiveCueSpy()
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )

        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        let firstInteraction = try #require(cue.latestInteraction)
        #expect(firstInteraction.controls == .finishAndCancel)

        // Advance past 30 s where keyboard Escape would require confirmation; cue Cancel discards immediately.
        clock.advance(by: .seconds(45))
        firstInteraction.onAction(.cancel)
        #expect(state.pipelineState == .idle)
        #expect(state.isConfirmingCancel == false)
        #expect(cue.currentControls == .none)
        if state.pipelineState != .idle { state.cancelRequested() }
        await state.waitForPendingWork()

        // Start a second run; stale interaction from the first run cannot finish or cancel it!
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        let secondRunID = try #require(state.activeRunID)
        firstInteraction.onAction(.finish)
        firstInteraction.onAction(.cancel)
        #expect(state.pipelineState == .recording)
        #expect(state.activeRunID == secondRunID)
        #expect(state.activeRun?.recordingPhase == .capturing)

        state.cancelRequested()
        await state.waitForPendingWork()
    }

    @Test func commitRevokesCueControlsSynchronouslyBeforePasteAwaitAndBlocksStaleCancel() async throws {
        let settings = makeTestSettings()
        settings.showRecordingCue = true
        settings.interactiveRecordingCue = true
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = false
        let cue = InteractiveCueSpy()
        let pasteSleeper = ManualResetSleeper()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let pasteboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            autoPasteDelayNanoseconds: 50_000_000,
            autoPasteSleeper: { try await pasteSleeper.sleep(nanoseconds: $0) },
            recordingClock: FastForwardClock(),
            recordingCue: cue
        )

        state.triggerPressed()
        let runID = try #require(state.activeRunID)
        let capturedInteraction = try #require(cue.latestInteraction)
        state.triggerReleased()

        // Wait until commit has written clipboard and auto-paste delay is sleeping.
        await pasteSleeper.waitForCallCount(1)
        #expect(pasteboard.writes == ["Hello."])
        #expect(state.activeRun?.deliveryCommitted == true)
        // Controls were revoked synchronously right at commit, BEFORE paste completed!
        #expect(cue.currentControls == .none)

        // Even a stale Cancel callback with the same runID is ignored after commit.
        capturedInteraction.onAction(.cancel)
        state.performCueAction(.cancel, runID: runID)
        #expect(state.activeRun?.id == runID)

        await pasteSleeper.resumeCall(0)
        await eventually { state.pipelineState == .idle && autoPaster.pasteCount == 1 }
    }

    @Test func liveSettingsTogglesRecordingFailureStoppingPhaseAndSelectionRunsUpdateControls() async throws {
        let settings = makeTestSettings()
        settings.showRecordingCue = true
        settings.interactiveRecordingCue = false
        let cue = InteractiveCueSpy()
        let recorder = FinishGatedRecorder()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            selectionReader: FakeSelectionReader(.text("Selected text")),
            recordingCue: cue
        )

        // 1. Live toggle of interactiveRecordingCue and showRecordingCue while recording.
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        #expect(cue.currentControls == .none)

        settings.interactiveRecordingCue = true
        #expect(cue.currentControls == .finishAndCancel)

        // Re-assigning the same value does not re-trigger live callbacks unnecessarily.
        let updateCount = cue.interactionUpdates.count
        settings.interactiveRecordingCue = true
        #expect(cue.interactionUpdates.count == updateCount)

        // Toggling showRecordingCue off hides cue and revokes controls live.
        settings.showRecordingCue = false
        #expect(cue.states.last == .hidden)
        #expect(cue.currentControls == .none)

        settings.showRecordingCue = true
        #expect(cue.states.last == .recording(caption: nil))
        #expect(cue.currentControls == .finishAndCancel)

        // 2. Stopping phase transitions controls from .finishAndCancel -> .cancelOnly while finish() awaits.
        let runID = try #require(state.activeRunID)
        state.performCueAction(.finish, runID: runID)
        #expect(state.activeRun?.recordingPhase == .stopping)
        #expect(cue.currentControls == .cancelOnly)
        // Second Finish while stopping is ignored.
        state.performCueAction(.finish, runID: runID)
        #expect(state.pipelineState == .recording)

        // 3. recordingFailed revokes controls immediately.
        state.recordingFailed(FakeFailure.recorder, runID: runID)
        #expect(cue.currentControls == .none)
        recorder.resumeFinish()
        await eventually { state.pipelineState.isError }

        // 4. Selection-input run enters .translating directly with .cancelOnly (no Finish button).
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.input = .selection }
        state.triggerPressed()
        await eventually { state.pipelineState == .translating }
        #expect(cue.currentControls == .cancelOnly)
        let selectionRunID = try #require(state.activeRunID)
        // Finish is disallowed during .translating; Cancel ends it.
        state.performCueAction(.finish, runID: selectionRunID)
        #expect(state.pipelineState == .translating)
        state.performCueAction(.cancel, runID: selectionRunID)
        #expect(state.pipelineState == .idle)
        #expect(cue.currentControls == .none)
        if state.pipelineState != .idle { state.cancelRequested() }
        recorder.resumeFinish()
        await state.waitForPendingWork()
    }
}

@MainActor
private final class InteractiveCueSpy: RecordingCuePresenting {
    private(set) var states: [RecordingCueState] = []
    private(set) var interactionUpdates: [RecordingCueControls] = []
    private(set) var latestInteraction: RecordingCueInteraction?

    var currentControls: RecordingCueControls {
        latestInteraction?.controls ?? .none
    }

    func apply(_ state: RecordingCueState) {
        states.append(state)
    }

    func updateLevel(_ level: Double) {}
    func updateTranscript(_ text: String) {}

    func setInteraction(_ interaction: RecordingCueInteraction?) {
        latestInteraction = interaction
        interactionUpdates.append(interaction?.controls ?? .none)
    }
}

@MainActor
private final class FinishGatedRecorder: AudioRecording {
    var onFailure: (@MainActor (any Error) -> Void)?
    private(set) var startCount = 0
    private var continuation: AudioBufferSequence.Continuation?
    private var finishWaiter: CheckedContinuation<Void, Never>?

    func start() async throws -> AudioBufferSequence {
        startCount += 1
        let (stream, continuation) = AudioBufferSequence.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
        resumeFinish()
    }

    func finish() async throws {
        continuation?.finish()
        continuation = nil
        await withCheckedContinuation { waiter in
            finishWaiter = waiter
        }
    }

    func resumeFinish() {
        let waiter = finishWaiter
        finishWaiter = nil
        waiter?.resume()
    }
}
