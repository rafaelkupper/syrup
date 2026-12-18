import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

@MainActor
struct CancelConfirmationTests {
    // MARK: - Pure CancelConfirmation decision

    @Test
    func cancelConfirmationDecisionHonorsThresholdAndMonotonicDeadline() {
        let start = ContinuousClock.now

        // Below 30s cancels immediately.
        #expect(CancelConfirmation.decision(
            startedAt: start,
            now: start + .milliseconds(29_999),
            currentDeadline: nil
        ) == .cancelNow)

        // Exact 30s arms a 4-second confirmation window.
        let at30 = start + .seconds(30)
        let expectedDeadline = at30 + .seconds(4)
        #expect(CancelConfirmation.decision(
            startedAt: start,
            now: at30,
            currentDeadline: nil
        ) == .arm(deadline: expectedDeadline))

        // Inside the window (< deadline) cancels immediately.
        #expect(CancelConfirmation.decision(
            startedAt: start,
            now: expectedDeadline - .milliseconds(1),
            currentDeadline: expectedDeadline
        ) == .cancelNow)

        // At exact deadline (now == currentDeadline) re-arms instead of cancelling.
        #expect(CancelConfirmation.decision(
            startedAt: start,
            now: expectedDeadline,
            currentDeadline: expectedDeadline
        ) == .arm(deadline: expectedDeadline + .seconds(4)))

        // Past deadline also re-arms.
        let pastDeadline = expectedDeadline + .seconds(1)
        #expect(CancelConfirmation.decision(
            startedAt: start,
            now: pastDeadline,
            currentDeadline: expectedDeadline
        ) == .arm(deadline: pastDeadline + .seconds(4)))
    }

    // MARK: - RecordingCueCaption & panel-free RecordingCueController

    @Test
    func recordingCueCaptionFollowsPrecedenceAndBoundaries() {
        // Processing output preview
        #expect(RecordingCueCaption.text(
            phase: .processing,
            isOutputPreview: true,
            confirmsCancel: false,
            recordingFor: 40
        ) == RecordingCueCaption.outputPreview)
        #expect(RecordingCueCaption.text(
            phase: .processing,
            isOutputPreview: false,
            confirmsCancel: true,
            recordingFor: 40
        ) == nil)

        // Non-recording phases return nil even if confirmsCancel is true.
        for phase in [RecordingCuePhase.hidden, .success, .error("Oops")] {
            #expect(RecordingCueCaption.text(
                phase: phase,
                isOutputPreview: true,
                confirmsCancel: true,
                recordingFor: 45
            ) == nil)
        }

        // Recording caption before 5s (including exact 5.0s) preserves workflow/revision caption.
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: true,
            confirmsCancel: false,
            recordingFor: nil
        ) == "Polish")
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: false,
            confirmsCancel: false,
            recordingFor: 5.0
        ) == "Polish")

        // >5s and <30s shows "esc to cancel".
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: false,
            confirmsCancel: false,
            recordingFor: 5.01
        ) == RecordingCueCaption.escHint)
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: false,
            confirmsCancel: false,
            recordingFor: 29.99
        ) == RecordingCueCaption.escHint)

        // >=30s shows "Esc twice to cancel".
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: false,
            confirmsCancel: false,
            recordingFor: 30.0
        ) == RecordingCueCaption.longRecordingEscHint)

        // Confirming cancel overrides everything while recording.
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"),
            isOutputPreview: false,
            confirmsCancel: true,
            recordingFor: 35.0
        ) == RecordingCueCaption.cancelConfirmation)
    }

    @Test
    func recordingCueControllerSetCancelConfirmationPreservesTranscriptLevelAndStartTime() {
        let model = RecordingCueModel()
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        model.phase = .recording(caption: "Polish")
        model.transcript = "live words heard so far"
        model.level = 0.72
        model.recordingStartedAt = startedAt

        let controller = RecordingCueController(model: model)
        #expect(controller.model === model)
        #expect(model.confirmsCancel == false)

        controller.setCancelConfirmation(true)
        #expect(model.confirmsCancel == true)
        #expect(model.transcript == "live words heard so far")
        #expect(model.level == 0.72)
        #expect(model.recordingStartedAt == startedAt)
        #expect(model.phase == .recording(caption: "Polish"))

        controller.setCancelConfirmation(false)
        #expect(model.confirmsCancel == false)
        #expect(model.transcript == "live words heard so far")
    }

    @Test
    func menuBarSymbolShowsEscapeOnlyWhileRecordingAndConfirmingCancel() {
        #expect(StatusIndicator.menuBarSymbol(for: .recording, showingSuccess: false) == "waveform.badge.microphone")
        #expect(StatusIndicator.menuBarSymbol(for: .recording, showingSuccess: false, confirmingCancel: true) == "escape")
        #expect(AppState.menuBarSymbol(for: .recording, showingSuccess: false) == "waveform.badge.microphone")
        #expect(AppState.menuBarSymbol(for: .recording, showingSuccess: false, confirmingCancel: false) == "waveform.badge.microphone")
        #expect(AppState.menuBarSymbol(for: .recording, showingSuccess: false, confirmingCancel: true) == "escape")
        #expect(AppState.menuBarSymbol(for: .idle, showingSuccess: false, confirmingCancel: true) == "waveform")
        #expect(AppState.menuBarSymbol(for: .transcribing, showingSuccess: false, confirmingCancel: true) == "ellipsis")
    }

    // MARK: - AppState double-Esc behavior

    @Test
    func escapeUnder30SecondsCancelsImmediately() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)

        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        clock.advance(by: .milliseconds(29_999))

        state.escapePressed()
        #expect(state.pipelineState == .idle)
        #expect(state.isConfirmingCancel == false)
        #expect(cue.cancelConfirmations.isEmpty)
        await cleanupRun(state)
    }

    @Test
    func escapeAt30SecondsArmsConfirmationAndSecondEscapeWithin4SecondsCancels() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)

        state.triggerPressed()
        await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
        clock.advance(by: .seconds(30))

        // First Esc arms confirmation without stopping recording.
        state.escapePressed()
        #expect(state.pipelineState == .recording)
        #expect(state.isConfirmingCancel == true)
        #expect(state.menuBarSymbol == "escape")
        #expect(cue.cancelConfirmations == [true])
        await eventually(timeout: .seconds(1)) { clock.pendingSleeperCount == 1 }

        // Second Esc at +3.999s cancels and disarms cleanly.
        clock.advance(by: .milliseconds(3_999))
        state.escapePressed()
        #expect(state.pipelineState == .idle)
        #expect(state.isConfirmingCancel == false)
        #expect(state.menuBarSymbol == "waveform")
        #expect(cue.cancelConfirmations == [true, false])
        let sleeperCancelled = await eventually(timeout: .seconds(1)) { clock.cancelledSleeperCount == 1 }
        #expect(sleeperCancelled)
        await cleanupRun(state)
    }

    @Test
    func confirmationWindowExpiresNaturallyAfter4Seconds() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)

        state.triggerPressed()
        await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
        clock.advance(by: .seconds(30))

        state.escapePressed()
        #expect(state.isConfirmingCancel == true)
        await eventually(timeout: .seconds(1)) { clock.pendingSleeperCount == 1 }

        clock.advance(by: .seconds(4))
        let disarmed = await eventually(timeout: .seconds(1)) { state.isConfirmingCancel == false }
        #expect(disarmed)
        #expect(state.pipelineState == .recording)
        #expect(state.menuBarSymbol == "waveform.badge.microphone")
        #expect(cue.cancelConfirmations == [true, false])

        // Next Esc after expiry re-arms rather than cancelling.
        state.escapePressed()
        #expect(state.pipelineState == .recording)
        #expect(state.isConfirmingCancel == true)
        #expect(cue.cancelConfirmations == [true, false, true])

        await cleanupRun(state)
    }

    @Test
    func exact4SecondEscapeBeforeTimerYieldsRearmsAndIgnoresStaleTimerWake() async {
        let clock = StaleTimerRecordingClock()
        defer { clock.cancelAll() }
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)

        state.triggerPressed()
        await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
        clock.advanceTimeOnly(by: .seconds(30))

        // Arm window #1 (deadline = t + 34s).
        state.escapePressed()
        #expect(state.isConfirmingCancel == true)
        #expect(cue.cancelConfirmations == [true])
        let firstSleeperRegistered = await eventually(timeout: .seconds(1)) { clock.sleeperCount == 1 }
        #expect(firstSleeperRegistered)

        // Jump to exact t + 34s WITHOUT waking sleeper #1.
        // Synchronous monotonic deadline check must re-arm (deadline = t + 38s),
        // cancel sleeper #1, and avoid a duplicate setCancelConfirmation(true).
        clock.advanceTimeOnly(by: .seconds(4))
        state.escapePressed()
        #expect(state.pipelineState == .recording)
        #expect(state.isConfirmingCancel == true)
        #expect(cue.cancelConfirmations == [true])
        let secondRegisteredAndFirstCancelled = await eventually(timeout: .seconds(1)) {
            clock.cancelledIDs.count == 1 && clock.sleeperCount == 2
        }
        #expect(secondRegisteredAndFirstCancelled)

        // Simulate stale timer #1 waking anyway (ignoring cancellation):
        // matching (runID, deadline) guard must keep window #2 armed.
        clock.forceWakeFirstSleeper()
        for _ in 0..<5 { await Task.yield() }
        #expect(state.isConfirmingCancel == true)
        #expect(cue.cancelConfirmations == [true])

        // Pressing Esc inside window #2 cancels.
        clock.advanceTimeOnly(by: .seconds(1))
        state.escapePressed()
        #expect(state.pipelineState == .idle)
        #expect(state.isConfirmingCancel == false)
        #expect(cue.cancelConfirmations == [true, false])
        await cleanupRun(state)
    }

    @Test
    func stoppingRecordingImmediatelyDisarmsConfirmationAndReleaseTailEscCancelsOnFirstPress() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)

        state.triggerPressed()
        await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
        // Yield speech so releasing enters .releaseTail (pipelineState stays .recording).
        recorder.yield(dBFS: -10)
        await eventually(timeout: .seconds(1)) { state.activeRun?.lastLevelAt != nil }

        clock.advance(by: .seconds(35))
        state.escapePressed()
        #expect(state.isConfirmingCancel == true)
        await eventually(timeout: .seconds(1)) { clock.pendingSleeperCount == 1 }

        // Release enters .releaseTail: confirmation must disarm immediately even though pipelineState is still .recording.
        state.triggerReleased()
        #expect(state.pipelineState == .recording)
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        #expect(state.isConfirmingCancel == false)
        #expect(state.menuBarSymbol == "waveform.badge.microphone")
        #expect(cue.cancelConfirmations == [true, false])
        let cancelled = await eventually(timeout: .seconds(1)) { clock.cancelledSleeperCount == 1 }
        #expect(cancelled)

        // First Esc during .releaseTail cancels immediately.
        state.escapePressed()
        #expect(state.pipelineState == .idle)
        await cleanupRun(state)
    }

    @Test
    func escapeCancelsImmediatelyDuringProcessingFailureIdleIsIgnoredAndCommittedIgnores() async throws {
        // 1. Idle ignores Esc.
        do {
            let state = makeCancelState(recorder: LevelRecorder(), clock: ManualRecordingClock(), cue: CancelConfirmationCueSpy())
            state.escapePressed()
            #expect(state.pipelineState == .idle)
            #expect(state.isConfirmingCancel == false)
        }

        // 2. Transcribing after >30s recording cancels on first Esc.
        do {
            let clock = ManualRecordingClock()
            let recorder = LevelRecorder()
            let state = makeCancelState(
                recorder: recorder,
                transcriber: FakeTranscriber(.suspended),
                clock: clock,
                cue: CancelConfirmationCueSpy()
            )
            state.triggerPressed()
            await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
            recorder.yield(dBFS: -60)
            await eventually(timeout: .seconds(1)) { state.activeRun?.lastBufferWasQuiet == true }
            clock.advance(by: .seconds(35))
            state.triggerReleased()
            await eventually(timeout: .seconds(1)) { state.pipelineState == .transcribing }

            state.escapePressed()
            #expect(state.pipelineState == .idle)
            await cleanupRun(state)
        }

        // 3. Capturing run with run.failure != nil cancels on first Esc even after 30s.
        do {
            let clock = ManualRecordingClock()
            let recorder = LevelRecorder()
            let state = makeCancelState(recorder: recorder, clock: clock, cue: CancelConfirmationCueSpy())
            state.triggerPressed()
            await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
            clock.advance(by: .seconds(35))
            state.activeRun?.failure = AudioRecordingError.audioBufferOverflow

            state.escapePressed()
            #expect(state.pipelineState == .idle)
            await cleanupRun(state)
        }

        // 4. Committed delivery ignores Esc.
        do {
            let settings = makeCancelSettings()
            settings.autoPasteEnabled = true
            let sleeper = ManualResetSleeper()
            let clock = ManualRecordingClock()
            let recorder = LevelRecorder()
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: recorder,
                transcriber: FakeTranscriber(.success("hello")),
                transformer: FakeTextTransformer(.success("Hello")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: SpyAutoPaster(isTrusted: true),
                maximumRecordingDurationNanoseconds: 0,
                autoPasteSleeper: { try await sleeper.sleep(nanoseconds: $0) },
                recordingClock: clock,
                frontmostApplication: { _ in ("fixture", 1) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            state.triggerPressed()
            await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
            recorder.yield(dBFS: -60)
            await eventually(timeout: .seconds(1)) { state.activeRun?.lastBufferWasQuiet == true }
            clock.advance(by: .seconds(35))
            state.triggerReleased()
            await eventually(timeout: .seconds(1)) { await sleeper.observedCallCount() == 1 }

            state.escapePressed()
            #expect(state.pipelineState == .translating)
            await sleeper.resumeCall(0)
            await eventually(timeout: .seconds(1)) { state.pipelineState == .idle }
            await cleanupRun(state)
        }
    }

    @Test
    func programmaticCancelAndPauseBypassDoubleEscGuardWhileHotkeyEscUsesEscapePressed() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelConfirmationCueSpy()
        let state = makeCancelState(recorder: recorder, clock: clock, cue: cue)
        let registration = CapturingHotkeyRegistration()
        state.installHotkeys(registration: registration)

        // Hotkey .cancelDictation routes through escapePressed() and arms at >=30s.
        state.triggerPressed()
        await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
        clock.advance(by: .seconds(35))

        registration.fireKeyDown(.cancelDictation)
        let armed = await eventually(timeout: .seconds(1)) { state.isConfirmingCancel == true }
        #expect(armed)
        #expect(state.pipelineState == .recording)

        // Pause Shortcuts (programmatic cancelRequested) cancels immediately even after 30s.
        state.isHotkeyPaused = true
        #expect(state.pipelineState == .idle)
        #expect(state.isConfirmingCancel == false)
        await cleanupRun(state)
    }
}

@MainActor
private func cleanupRun(_ state: AppState) async {
    if state.pipelineState != .idle { state.cancelRequested() }
    await state.waitForPendingWork()
}

@MainActor
private final class CancelConfirmationCueSpy: RecordingCuePresenting {
    private(set) var states: [RecordingCueState] = []
    private(set) var cancelConfirmations: [Bool] = []

    func apply(_ state: RecordingCueState) {
        states.append(state)
    }

    func updateLevel(_ level: Double) {}
    func updateTranscript(_ text: String) {}

    func setCancelConfirmation(_ isPending: Bool) {
        cancelConfirmations.append(isPending)
    }
}

@MainActor
private final class StaleTimerRecordingClock: RecordingClock {
    private let origin = ContinuousClock.now
    private var elapsed: Duration = .zero
    private var sleepers: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    private(set) var cancelledIDs: [UUID] = []

    var now: ContinuousClock.Instant { origin + elapsed }
    var sleeperCount: Int { sleepers.count }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sleepers.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelledIDs.append(id)
            }
        }
    }

    func advanceTimeOnly(by duration: Duration) {
        elapsed += duration
    }

    func forceWakeFirstSleeper() {
        guard sleepers.isEmpty == false else { return }
        let first = sleepers.removeFirst()
        first.continuation.resume()
    }

    func cancelAll() {
        let pending = sleepers
        sleepers.removeAll()
        for entry in pending {
            entry.continuation.resume(throwing: CancellationError())
        }
    }
}

@MainActor
private final class CapturingHotkeyRegistration: HotkeyRegistering {
    private var keyDownHandlers: [KeyboardShortcuts.Name: () -> Void] = [:]

    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {
        keyDownHandlers[name] = action
    }

    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func enable(_ name: KeyboardShortcuts.Name) {}
    func disable(_ name: KeyboardShortcuts.Name) {}

    func fireKeyDown(_ name: KeyboardShortcuts.Name) {
        keyDownHandlers[name]?()
    }
}

@MainActor
private func makeCancelSettings() -> AppSettings {
    let suite = testDomainName("CancelConfirmationTests")
    let defaults = TestDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
}

@MainActor
private func makeCancelState(
    recorder: LevelRecorder,
    transcriber: any Transcriber = FakeTranscriber(.success("hello")),
    clock: any RecordingClock,
    cue: CancelConfirmationCueSpy
) -> AppState {
    AppState.fixture(
        settings: makeCancelSettings(),
        audioRecorder: recorder,
        transcriber: transcriber,
        transformer: FakeTextTransformer(.success("Hello")),
        pasteboard: SpyPasteboard(),
        feedback: SpyFeedback(),
        autoPaster: SpyAutoPaster(),
        errorResetDelayNanoseconds: 0,
        feedbackFlashDurationNanoseconds: 0,
        maximumRecordingDurationNanoseconds: 0,
        recordingClock: clock,
        recordingCue: cue
    )
}
