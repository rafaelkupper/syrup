import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

/// A run is timed from the key press. Whatever Syrup does between the press and the microphone counts
/// toward the start latency it logs and toward the shortest hold it keeps.
@MainActor
struct TriggerTimingTests {
    @Test func timeSpentStartingARunCountsTowardItsHold() async {
        let clock = ManualRecordingClock()
        let metrics = SpyPipelineMetrics()
        let pasteboard = SpyPasteboard()
        let settings = makeTestSettings()
        settings.hotkeyMode = .hold
        let state = AppState.fixture(
            settings: settings,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            pasteboard: pasteboard,
            metrics: metrics,
            recordingClock: clock,
            // Setup that takes longer than the shortest hold.
            frontmostApplication: { _ in
                clock.advance(by: .milliseconds(400))
                return (nil, nil)
            }
        )

        let pressedAt = clock.now
        state.triggerPressed()
        #expect(state.activeRun?.triggeredAt == pressedAt)
        #expect(metrics.stageStarts[.hotkeyToRecordingStarted] == pressedAt)

        // The key was down for 400 ms, so this is a dictation and not a tap to discard.
        state.triggerReleased()
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        clock.advance(by: ReleaseTail.deadline)
        await settleRun(state)
        #expect(pasteboard.writes == ["Hello."])
    }

    /// A key callback reaches the app as a main-actor task, which can wait behind other work.
    @Test func everyShortcutIsTimedWhenItsKeyGoesDown() async {
        let clock = ManualRecordingClock()
        let metrics = SpyPipelineMetrics()
        let settings = makeTestSettings()
        let history = HistoryStore()
        history.append(successfulRecord(output: "Earlier result"))
        let state = AppState.fixture(
            settings: settings, history: history, transcriber: FakeTranscriber(.suspended),
            metrics: metrics, recordingClock: clock
        )
        let registration = RegistrationSpy()
        state.installHotkeys(registration: registration)

        let names: [KeyboardShortcuts.Name] = [
            .dictate, .dictateAndSend, .revise, .dictateWorkflow(settings.activeWorkflow.id),
        ]
        for name in names {
            let pressedAt = clock.now
            registration.fireKeyDown(name)
            #expect(state.activeRun == nil)
            clock.advance(by: .milliseconds(120))
            await eventually { state.activeRun != nil }
            #expect(state.activeRun?.triggeredAt == pressedAt, "\(name.rawValue)")
            #expect(metrics.stageStarts[.hotkeyToRecordingStarted] == pressedAt, "\(name.rawValue)")
            state.cancelRequested()
            await state.waitForPendingWork()
        }
    }

    /// The modifier's own wait is not part of the run, so this counts from when the hold qualified.
    @Test func aModifierHoldIsTimedWhenItQualifies() async {
        let clock = ManualRecordingClock()
        let settings = makeTestSettings()
        settings.hotkeyMode = .hold
        settings.modifierTrigger = .rightCommand
        let state = AppState.fixture(
            settings: settings, transcriber: FakeTranscriber(.suspended), recordingClock: clock,
            frontmostApplication: { _ in
                clock.advance(by: .milliseconds(80))
                return (nil, nil)
            }
        )
        var sample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        let monitor = FnKeyMonitor(trigger: .rightCommand, sample: { _ in sample })
        defer { monitor.stop() }
        state.install(HotkeyController(
            appState: state, registration: RegistrationSpy(), fnKeyMonitor: monitor, isTypingInSyrup: { false }
        ))
        monitor.poll()
        sample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1)
        monitor.poll()

        let qualifiedAt = clock.now
        sample.time = 1.35
        monitor.poll()
        #expect(state.activeRun?.triggeredAt == qualifiedAt)
        state.cancelRequested()
        await state.waitForPendingWork()
    }
}
