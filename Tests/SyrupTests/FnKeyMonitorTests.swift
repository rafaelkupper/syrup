import Carbon.HIToolbox
import CoreGraphics
import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

struct FnKeyGestureTests {
    private func sample(_ time: TimeInterval, fn: Bool, others: Bool = false, lastKeyAt: TimeInterval = -100) -> FnKeySample {
        FnKeySample(isFnDown: fn, hasOtherModifiers: others, secondsSinceKeyDown: time - lastKeyAt, time: time)
    }

    @Test func holdingAndReleasingFnAloneIsAGesture() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(0, fn: false)) == nil)
        #expect(gesture.advance(sample(1, fn: true)) == .pressed)
        #expect(gesture.advance(sample(1.2, fn: true)) == nil)
        #expect(gesture.advance(sample(2, fn: true)) == .holdQualified)
        #expect(gesture.advance(sample(2.5, fn: true)) == nil)
        #expect(gesture.advance(sample(3, fn: false)) == .released(heldFor: 2))
    }

    @Test func anotherKeyDuringTheHoldMakesItACombination() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(1, fn: true)) == .pressed)
        #expect(gesture.advance(sample(1.5, fn: true, lastKeyAt: 1.2)) == .combined)
        #expect(gesture.advance(sample(2, fn: true, lastKeyAt: 1.2)) == nil)
        #expect(gesture.advance(sample(3, fn: false, lastKeyAt: 1.2)) == nil)
    }

    @Test func aKeyPressedBeforeFnDoesNotCount() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(1, fn: true, lastKeyAt: 0.9)) == .pressed)
        #expect(gesture.advance(sample(1.2, fn: true, lastKeyAt: 0.9)) == nil)
        #expect(gesture.advance(sample(2, fn: true, lastKeyAt: 0.9)) == .holdQualified)
        #expect(gesture.advance(sample(2.5, fn: true, lastKeyAt: 0.9)) == nil)
    }

    @Test func otherModifiersAreNotFnAlone() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(1, fn: true, others: true)) == nil)
        #expect(gesture.advance(sample(2, fn: true)) == nil)
        #expect(gesture.advance(sample(3, fn: false)) == nil)
        #expect(gesture.advance(sample(4, fn: true)) == .pressed)
        #expect(gesture.advance(sample(5, fn: true, others: true)) == .combined)
    }

    /// Whether this tap completed a double-tap.
    private func tap(_ gesture: inout FnKeyGesture, at time: TimeInterval, for held: TimeInterval = 0.1) -> Bool {
        _ = gesture.advance(sample(time, fn: true))
        guard case .released(_, let completesDoubleTap)? = gesture.advance(sample(time + held, fn: false)) else {
            Issue.record("Expected a release")
            return false
        }
        return completesDoubleTap
    }

    @Test func twoQuickTapsCompleteADoubleTap() {
        var gesture = FnKeyGesture()
        #expect(tap(&gesture, at: 1) == false)
        #expect(tap(&gesture, at: 1.3))
    }

    @Test func theDoubleTapWindowIsEnforced() {
        var inside = FnKeyGesture()
        _ = tap(&inside, at: 1)
        #expect(tap(&inside, at: 1.09 + FnKeyGesture.doubleTapWindow))

        var outside = FnKeyGesture()
        _ = tap(&outside, at: 1)
        #expect(tap(&outside, at: 1.11 + FnKeyGesture.doubleTapWindow) == false)
    }

    @Test func aHoldIsNeitherHalfOfADoubleTap() {
        var longFirst = FnKeyGesture()
        _ = tap(&longFirst, at: 1, for: 0.5)
        #expect(tap(&longFirst, at: 1.6) == false)

        var longSecond = FnKeyGesture()
        _ = tap(&longSecond, at: 1)
        #expect(tap(&longSecond, at: 1.2, for: 0.5) == false)
    }

    @Test func aThirdTapStartsOver() {
        var gesture = FnKeyGesture()
        _ = tap(&gesture, at: 1)
        #expect(tap(&gesture, at: 1.2))
        #expect(tap(&gesture, at: 1.4) == false)
        #expect(tap(&gesture, at: 1.6))
    }

    @Test func aCombinationClearsTheFirstTap() {
        var gesture = FnKeyGesture()
        _ = tap(&gesture, at: 1)
        #expect(gesture.advance(sample(1.2, fn: true)) == .pressed)
        #expect(gesture.advance(sample(1.25, fn: true, lastKeyAt: 1.22)) == .combined)
        #expect(gesture.advance(sample(1.3, fn: false, lastKeyAt: 1.22)) == nil)
        #expect(tap(&gesture, at: 1.4) == false)
    }

    @Test func fnWithAModifierClearsTheFirstTap() {
        var gesture = FnKeyGesture()
        _ = tap(&gesture, at: 1)
        #expect(gesture.advance(sample(1.2, fn: true, others: true)) == nil)
        #expect(gesture.advance(sample(1.3, fn: false)) == nil)
        #expect(tap(&gesture, at: 1.4) == false)
    }

    @Test func holdQualifiedEmitsOnceAtExactMaximumTapThreshold() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(0, fn: true)) == .pressed)
        #expect(gesture.advance(sample(0.299, fn: true)) == nil)
        #expect(gesture.advance(sample(FnKeyGesture.maximumTap, fn: true)) == .holdQualified)
        #expect(gesture.advance(sample(0.5, fn: true)) == nil)
        #expect(gesture.advance(sample(0.6, fn: false)) == .released(heldFor: 0.6, completesDoubleTap: false))

        // Exact maximumTap hold on release is NOT a tap and does not arm a double-tap.
        var exactHold = FnKeyGesture()
        #expect(exactHold.advance(sample(0, fn: true)) == .pressed)
        #expect(exactHold.advance(sample(FnKeyGesture.maximumTap, fn: false)) == .released(heldFor: FnKeyGesture.maximumTap, completesDoubleTap: false))
        #expect(tap(&exactHold, at: 0.35) == false)

        // Exact doubleTapWindow gap still completes a double-tap.
        var exactWindow = FnKeyGesture()
        #expect(exactWindow.advance(sample(0, fn: true)) == .pressed)
        #expect(exactWindow.advance(sample(0, fn: false)) == .released(heldFor: 0, completesDoubleTap: false))
        #expect(exactWindow.advance(sample(FnKeyGesture.doubleTapWindow, fn: true)) == .pressed)
        if case .released(_, let completes)? = exactWindow.advance(sample(FnKeyGesture.doubleTapWindow + 0.05, fn: false)) {
            #expect(completes)
        } else {
            Issue.record("Expected double-tap release at exact doubleTapWindow")
        }
    }

    @Test func combinationBeforeReleaseClosesTheReleaseEdgeChordRace() {
        var gesture = FnKeyGesture()
        #expect(gesture.advance(sample(1.0, fn: true)) == .pressed)
        // Another key AND modifier release both land inside the same poll: MUST emit .combined (not .released)
        // and leave the gesture in .up with previousUpTime updated.
        #expect(gesture.advance(sample(1.03, fn: false, lastKeyAt: 1.01)) == .combined)
        // Next clean press after a brief pause emits .pressed (proves phase became .up, not .ignoring,
        // and previousUpTime updated to 1.03 so the 1.01 key does not block it).
        #expect(gesture.advance(sample(1.125, fn: true, lastKeyAt: 1.01)) == .pressed)
        #expect(gesture.advance(sample(1.25, fn: false, lastKeyAt: 1.01)) == .released(heldFor: 0.125, completesDoubleTap: false))

        // Modifier overlap + release on the same poll also emits .combined and returns to .up.
        var modEdge = FnKeyGesture()
        #expect(modEdge.advance(sample(2.0, fn: true)) == .pressed)
        #expect(modEdge.advance(sample(2.03, fn: false, others: true)) == .combined)
        #expect(modEdge.advance(sample(2.1, fn: true)) == .pressed)

        // Exact keyDown at pressedAt (not strictly after) is NOT a combination.
        var boundary = FnKeyGesture()
        #expect(boundary.advance(sample(1.0, fn: true)) == .pressed)
        #expect(boundary.advance(sample(1.25, fn: true, lastKeyAt: 1.0)) == nil)
    }

    @Test func firstDownIntervalChordRaceAndPreviousUpTimeTracking() {
        // Key pressed between the previous .up poll and the first .down poll is ignored and clears prior tap.
        var gesture = FnKeyGesture()
        _ = tap(&gesture, at: 1.0) // releases at 1.1, setting previousUpTime = 1.1
        #expect(gesture.advance(sample(1.13, fn: true, lastKeyAt: 1.11)) == nil)
        #expect(gesture.advance(sample(1.2, fn: false, lastKeyAt: 1.11)) == nil)
        // Prior tap was cleared by the ignored chord.
        #expect(tap(&gesture, at: 1.25) == false)

        // Exact boundary: priorWindow == 0.25 and secondsSinceKeyDown == 0.25 -> ignored; > 0.25 -> pressed.
        var atBoundary = FnKeyGesture()
        #expect(atBoundary.advance(sample(1.0, fn: false)) == nil)
        #expect(atBoundary.advance(sample(1.25, fn: true, lastKeyAt: 1.0)) == nil)

        var pastBoundary = FnKeyGesture()
        #expect(pastBoundary.advance(sample(1.0, fn: false)) == nil)
        #expect(pastBoundary.advance(sample(1.25, fn: true, lastKeyAt: 0.99)) == .pressed)

        // No prior up poll yet (priorWindow == 0): secondsSinceKeyDown == 0 does NOT falsely ignore.
        var noPriorUp = FnKeyGesture()
        #expect(noPriorUp.advance(FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 0, time: 1.0)) == .pressed)

        // Leaving .ignoring updates previousUpTime so keys from inside the ignored chord do not poison the next press.
        var afterIgnore = FnKeyGesture()
        #expect(afterIgnore.advance(sample(0.0, fn: false)) == nil)
        #expect(afterIgnore.advance(sample(1.0, fn: true, others: true)) == nil)
        #expect(afterIgnore.advance(sample(2.0, fn: false, lastKeyAt: 1.5)) == nil)
        #expect(afterIgnore.advance(sample(2.125, fn: true, lastKeyAt: 1.5)) == .pressed)
    }

    @Test func primeAndSuppressCurrentPressHandleAlreadyHeldAndCarbonPriority() {
        // prime(isDown: true) ignores an already-held key until physical up.
        var primedDown = FnKeyGesture()
        primedDown.prime(isDown: true)
        #expect(primedDown.advance(sample(1.0, fn: true)) == nil)
        #expect(primedDown.advance(sample(1.5, fn: false)) == nil)
        #expect(primedDown.advance(sample(2.0, fn: true)) == .pressed)

        // prime(isDown: false) clears prior tap, clears previousUpTime, and exits .ignoring.
        var primedUp = FnKeyGesture()
        _ = tap(&primedUp, at: 1.0)
        #expect(primedUp.advance(sample(1.15, fn: true, others: true)) == nil)
        primedUp.prime(isDown: false)
        #expect(primedUp.advance(sample(1.25, fn: true, lastKeyAt: 1.18)) == .pressed)
        #expect(primedUp.advance(sample(1.375, fn: false)) == .released(heldFor: 0.125, completesDoubleTap: false))

        // suppressCurrentPress while .active moves to .ignoring even if key already released before poll.
        var suppressActive = FnKeyGesture()
        #expect(suppressActive.advance(sample(1.0, fn: true)) == .pressed)
        suppressActive.suppressCurrentPress(isKeyDown: false)
        #expect(suppressActive.advance(sample(1.05, fn: false)) == nil)
        #expect(suppressActive.advance(sample(1.1, fn: true)) == .pressed)

        // suppressCurrentPress while .up with key physically down ignores until release.
        var suppressPrePoll = FnKeyGesture()
        suppressPrePoll.suppressCurrentPress(isKeyDown: true)
        #expect(suppressPrePoll.advance(sample(1.0, fn: true)) == nil)
        #expect(suppressPrePoll.advance(sample(1.05, fn: false)) == nil)
        #expect(suppressPrePoll.advance(sample(1.1, fn: true)) == .pressed)

        // suppressCurrentPress while .up with key up clears prior tap but leaves phase .up.
        var suppressTap = FnKeyGesture()
        _ = tap(&suppressTap, at: 1.0)
        suppressTap.suppressCurrentPress(isKeyDown: false)
        #expect(tap(&suppressTap, at: 1.2) == false)

        // suppressCurrentPress while .ignoring stays .ignoring until physical up.
        var suppressIgnoring = FnKeyGesture()
        #expect(suppressIgnoring.advance(sample(1.0, fn: true, others: true)) == nil)
        suppressIgnoring.suppressCurrentPress(isKeyDown: false)
        #expect(suppressIgnoring.advance(sample(1.05, fn: true)) == nil)
        #expect(suppressIgnoring.advance(sample(1.1, fn: false)) == nil)
        #expect(suppressIgnoring.advance(sample(1.2, fn: true)) == .pressed)
    }
}

struct ModifierTriggerHardwareTests {
    private func sample(
        for trigger: ModifierTrigger,
        downKeys: Set<CGKeyCode> = [],
        flags: CGEventFlags = [],
        downButtons: Set<CGMouseButton> = [],
        eventSeconds: [CGEventType: TimeInterval] = [:],
        uptime: TimeInterval = 42.0,
        queriedEvents: UnsafeMutablePointer<[CGEventType]>? = nil
    ) -> FnKeySample {
        ModifierTriggerHardware.sample(
            for: trigger,
            isKeyDown: { downKeys.contains($0) },
            flags: { flags },
            isButtonDown: { downButtons.contains($0) },
            secondsSince: { eventType in
                queriedEvents?.pointee.append(eventType)
                return eventSeconds[eventType] ?? 100.0
            },
            uptime: { uptime }
        )
    }

    @Test func offDescriptorIsNilAndSampleIsInert() {
        #expect(ModifierTriggerHardware.descriptor(for: .off) == nil)
        var queried: [CGEventType] = []
        let s = sample(
            for: .off,
            downKeys: [CGKeyCode(kVK_Function), CGKeyCode(kVK_RightCommand)],
            flags: [.maskCommand, .maskShift],
            downButtons: [.left],
            eventSeconds: [.keyDown: 0.01],
            uptime: 12.5,
            queriedEvents: &queried
        )
        #expect(s == FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: .infinity, time: 12.5))
        #expect(queried.isEmpty)
    }

    @Test func fnDescriptorMatchesShippedBehaviorAndSkipsMouseChecks() {
        let descriptor = ModifierTriggerHardware.descriptor(for: .fn)
        #expect(descriptor == ModifierTriggerDescriptor(
            keyCode: CGKeyCode(kVK_Function),
            otherFlags: [.maskCommand, .maskControl, .maskAlternate, .maskShift],
            oppositeKeyCode: nil,
            checksMouse: false
        ))

        var queried: [CGEventType] = []
        let clean = sample(
            for: .fn,
            downKeys: [CGKeyCode(kVK_Function)],
            flags: [.maskSecondaryFn],
            downButtons: [.left, .right, .center],
            eventSeconds: [.keyDown: 5.0, .leftMouseDown: 0.01, .scrollWheel: 0.001],
            uptime: 9.0,
            queriedEvents: &queried
        )
        #expect(clean == FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 5.0, time: 9.0))
        #expect(queried == [.keyDown])

        for otherFlag: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskShift] {
            let s = sample(for: .fn, downKeys: [CGKeyCode(kVK_Function)], flags: [.maskSecondaryFn, otherFlag])
            #expect(s.isFnDown)
            #expect(s.hasOtherModifiers)
        }
    }

    @Test func rightCommandDisambiguatesLeftCommandChecksMouseAndExcludesScrollWheel() {
        let descriptor = ModifierTriggerHardware.descriptor(for: .rightCommand)
        #expect(descriptor == ModifierTriggerDescriptor(
            keyCode: CGKeyCode(kVK_RightCommand),
            otherFlags: [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn],
            oppositeKeyCode: CGKeyCode(kVK_Command),
            checksMouse: true
        ))

        // Right ⌘ alone with .maskCommand flag is clean; .scrollWheel recency is ignored.
        var queried: [CGEventType] = []
        let clean = sample(
            for: .rightCommand,
            downKeys: [CGKeyCode(kVK_RightCommand)],
            flags: [.maskCommand],
            eventSeconds: [.keyDown: 2.0, .leftMouseDown: 3.0, .rightMouseDown: 4.0, .otherMouseDown: 5.0, .scrollWheel: 0.001],
            uptime: 7.0,
            queriedEvents: &queried
        )
        #expect(clean == FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 2.0, time: 7.0))
        #expect(queried == [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown])
        #expect(queried.contains(.scrollWheel) == false)

        // Left ⌘ alone is NOT Right ⌘ and flags opposite key.
        let leftOnly = sample(for: .rightCommand, downKeys: [CGKeyCode(kVK_Command)], flags: [.maskCommand])
        #expect(leftOnly.isFnDown == false)
        #expect(leftOnly.hasOtherModifiers == true)

        // Both Left ⌘ + Right ⌘ is treated as combined.
        let both = sample(for: .rightCommand, downKeys: [CGKeyCode(kVK_RightCommand), CGKeyCode(kVK_Command)], flags: [.maskCommand])
        #expect(both.isFnDown == true)
        #expect(both.hasOtherModifiers == true)

        // Each other modifier flag marks interference.
        for otherFlag: CGEventFlags in [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn] {
            let s = sample(for: .rightCommand, downKeys: [CGKeyCode(kVK_RightCommand)], flags: [.maskCommand, otherFlag])
            #expect(s.hasOtherModifiers)
        }

        // Each mouse button held down (Cmd-drag) marks interference.
        for button: CGMouseButton in [.left, .right, .center] {
            let s = sample(for: .rightCommand, downKeys: [CGKeyCode(kVK_RightCommand)], flags: [.maskCommand], downButtons: [button])
            #expect(s.hasOtherModifiers)
        }

        // Each mouse-down event type takes the minimum recency.
        for mouseEvent: CGEventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let s = sample(
                for: .rightCommand,
                downKeys: [CGKeyCode(kVK_RightCommand)],
                flags: [.maskCommand],
                eventSeconds: [.keyDown: 10.0, mouseEvent: 0.02]
            )
            #expect(s.secondsSinceKeyDown == 0.02)
        }
    }

    @Test func rightOptionDisambiguatesLeftOptionChecksMouseAndExcludesScrollWheel() {
        let descriptor = ModifierTriggerHardware.descriptor(for: .rightOption)
        #expect(descriptor == ModifierTriggerDescriptor(
            keyCode: CGKeyCode(kVK_RightOption),
            otherFlags: [.maskCommand, .maskControl, .maskShift, .maskSecondaryFn],
            oppositeKeyCode: CGKeyCode(kVK_Option),
            checksMouse: true
        ))

        let clean = sample(
            for: .rightOption,
            downKeys: [CGKeyCode(kVK_RightOption)],
            flags: [.maskAlternate],
            eventSeconds: [.keyDown: 4.0, .leftMouseDown: 5.0, .rightMouseDown: 6.0, .otherMouseDown: 7.0, .scrollWheel: 0.001],
            uptime: 11.0
        )
        #expect(clean == FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 4.0, time: 11.0))

        // Left ⌥ alone or both ⌥ keys.
        #expect(sample(for: .rightOption, downKeys: [CGKeyCode(kVK_Option)], flags: [.maskAlternate]).isFnDown == false)
        #expect(sample(for: .rightOption, downKeys: [CGKeyCode(kVK_RightOption), CGKeyCode(kVK_Option)], flags: [.maskAlternate]).hasOtherModifiers)

        // Each other modifier flag and mouse button marks interference.
        for otherFlag: CGEventFlags in [.maskCommand, .maskControl, .maskShift, .maskSecondaryFn] {
            #expect(sample(for: .rightOption, downKeys: [CGKeyCode(kVK_RightOption)], flags: [.maskAlternate, otherFlag]).hasOtherModifiers)
        }
        for button: CGMouseButton in [.left, .right, .center] {
            #expect(sample(for: .rightOption, downKeys: [CGKeyCode(kVK_RightOption)], flags: [.maskAlternate], downButtons: [button]).hasOtherModifiers)
        }
    }
}

@MainActor
struct FnKeyHotkeyTests {
    @Test func installingAControllerDoesNotCancelAnExistingShortcutRecording() async throws {
        let recorder = FakeRecorder()
        let state = AppState.fixture(
            settings: makeTestSettings(), audioRecorder: recorder, transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0
        )
        state.triggerPressed()
        await eventually { recorder.startCallCount == 1 }
        let runID = try #require(state.activeRunID)
        let monitor = FnKeyMonitor(sample: {
            FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        })
        let controller = HotkeyController(
            appState: state, registration: FnSilentRegistration(), fnKeyMonitor: monitor, isTypingInSyrup: { false }
        )
        state.install(controller)
        #expect(state.pipelineState == .recording)
        #expect(state.activeRunID == runID)
        state.cancelRequested()
        await state.waitForPendingWork()
    }

    private final class Keys {
        var current = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        func set(_ time: TimeInterval, fn: Bool, lastKeyAgo: TimeInterval = 100) {
            current = FnKeySample(isFnDown: fn, hasOtherModifiers: false, secondsSinceKeyDown: lastKeyAgo, time: time)
        }
    }

    @MainActor private struct Fixture {
        let suite = testDomainName("SyrupFnKeyTests")
        let keys = Keys()
        let settings: AppSettings
        let state: AppState
        let monitor: FnKeyMonitor
        let controller: HotkeyController
        let pasteboard = SpyPasteboard()
        let metrics = SpyPipelineMetrics()

        init(
            mode: HotkeyMode = .hold,
            typing: Bool = false,
            clock: any RecordingClock = FastForwardClock(),
            transformer: FakeTextTransformer = FakeTextTransformer(.success("fixture"))
        ) {
            let settings = AppSettings(userDefaults: TestDefaults(suiteName: suite)!, defaultMicrophoneIDProvider: { "" })
            settings.hotkeyMode = mode
            let state = AppState.fixture(
                settings: settings, audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("fixture")), transformer: transformer,
                pasteboard: pasteboard, feedback: SpyFeedback(), metrics: metrics, autoPaster: SpyAutoPaster(),
                maximumRecordingDurationNanoseconds: 0, recordingClock: clock
            )
            let keys = self.keys
            let monitor = FnKeyMonitor(sample: { keys.current })
            self.settings = settings
            self.state = state
            self.monitor = monitor
            controller = HotkeyController(
                appState: state, registration: FnSilentRegistration(), fnKeyMonitor: monitor, isTypingInSyrup: { typing }
            )
            controller.setFnKeyEnabled(true)
        }

        func press(_ time: TimeInterval, fn: Bool, lastKeyAgo: TimeInterval = 100) {
            keys.set(time, fn: fn, lastKeyAgo: lastKeyAgo)
            monitor.poll()
        }

        func tap(at time: TimeInterval) {
            press(time, fn: true)
            press(time + 0.1, fn: false)
        }

        func finish() {
            controller.setFnKeyEnabled(false)
            state.cancelRequested()
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    @Test func holdStartsOnPress() {
        let fixture = Fixture()
        defer { fixture.finish() }
        fixture.press(1, fn: true)
        #expect(fixture.state.pipelineState == .recording)
    }

    @Test func aCombinationCancelsTheRunItStarted() {
        let fixture = Fixture()
        defer { fixture.finish() }
        fixture.press(1, fn: true)
        fixture.press(1.2, fn: true, lastKeyAgo: 0.1)
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func typingInSyrupIgnoresFn() {
        let fixture = Fixture(typing: true)
        defer { fixture.finish() }
        fixture.press(1, fn: true)
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func pollingRunsOnlyWhileEnabledAndListening() {
        let fixture = Fixture()
        defer { fixture.finish() }
        #expect(fixture.monitor.isRunning)
        fixture.controller.setListening(false)
        #expect(fixture.monitor.isRunning == false)
        fixture.controller.setListening(true)
        #expect(fixture.monitor.isRunning)
        fixture.controller.setFnKeyEnabled(false)
        #expect(fixture.monitor.isRunning == false)
    }

    /// Runs the release tail out on the manual clock until the run delivers.
    private func waitForDelivery(_ fixture: Fixture, _ clock: ManualRecordingClock) async {
        for _ in 0..<400 where fixture.pasteboard.writes.isEmpty || fixture.state.pipelineState != .idle {
            clock.advance(by: .milliseconds(50))
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Lets a second pass on the manual clock, as between real taps, then checks the run is still recording.
    /// A stop enters the release tail while the state still reads `.recording`, but a stop request begins
    /// the release-to-recorder-stopped stage at once and ends it when the recorder stops, so equal counts
    /// mean no stop is pending.
    private func expectStillRecording(_ fixture: Fixture, _ clock: ManualRecordingClock, sourceLocation: SourceLocation = #_sourceLocation) async {
        clock.advance(by: .seconds(1))
        let stage = PipelineMetricStage.releaseToRecorderStopped
        #expect(fixture.state.pipelineState == .recording, sourceLocation: sourceLocation)
        #expect(fixture.metrics.begunStages.filter { $0 == stage }.count
            == fixture.metrics.endedStages.filter { $0 == stage }.count, sourceLocation: sourceLocation)
        #expect(fixture.pasteboard.writes.isEmpty, sourceLocation: sourceLocation)
    }

    @Test func holdSingleTapIsStillDiscarded() {
        let fixture = Fixture(clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        #expect(fixture.state.pipelineState == .idle)
        #expect(fixture.pasteboard.writes.isEmpty)
    }

    @Test func holdDoubleTapKeepsRecordingUntilTheNextDoubleTap() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        #expect(fixture.state.pipelineState == .idle)
        fixture.tap(at: 1.3)
        await expectStillRecording(fixture, clock)

        fixture.tap(at: 6)
        await expectStillRecording(fixture, clock)
        fixture.tap(at: 6.3)
        await waitForDelivery(fixture, clock)
        #expect(fixture.pasteboard.writes == ["fixture"])
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func tapsAHoldAndCombinationsDoNotStopALatchedRun() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        clock.advance(by: .seconds(5))

        fixture.tap(at: 6)
        await expectStillRecording(fixture, clock)
        fixture.press(10, fn: true)
        fixture.press(12, fn: false)
        await expectStillRecording(fixture, clock)
        fixture.press(20, fn: true)
        fixture.press(20.1, fn: true, lastKeyAgo: 0.05)
        fixture.press(20.2, fn: false)
        await expectStillRecording(fixture, clock)
    }

    @Test func homeTellsALatchedRunHowToFinishAndForgetsWhenItEnds() {
        let fixture = Fixture(clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        #expect(fixture.state.isFnRecordingLatched)
        let headline = HomeStatus.headline(
            phase: .recording, input: .voice, mode: .hold, hasShortcut: true,
            latchedModifierTrigger: fixture.state.activeModifierLatchTrigger
        )
        #expect(headline == HomeStatus.Headline(before: "Listening. Double-tap Fn to finish", showsShortcut: false))

        fixture.state.cancelRequested()
        #expect(fixture.state.isFnRecordingLatched == false)
    }

    @Test func tapThenHoldIsAnOrdinaryHold() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.press(1.3, fn: true)
        clock.advance(by: .seconds(2))
        fixture.press(3.3, fn: false)
        await waitForDelivery(fixture, clock)
        #expect(fixture.pasteboard.writes == ["fixture"])
    }

    @Test func aLatchEndsWithItsRun() {
        let fixture = Fixture(clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        fixture.state.cancelRequested()
        #expect(fixture.state.pipelineState == .idle)
        fixture.press(5, fn: true)
        #expect(fixture.state.pipelineState == .recording)
    }

    @Test(arguments: [true, false])
    func turningFnOffCancelsALatchedRun(viaPause: Bool) {
        let fixture = Fixture(clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        if viaPause {
            fixture.controller.setListening(false)
        } else {
            fixture.controller.setFnKeyEnabled(false)
        }
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test(arguments: [true, false])
    func disablingFnClearsTheLatchWhileARecordingIsFinishing(viaPause: Bool) async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        #expect(fixture.state.isFnRecordingLatched)
        clock.advance(by: .seconds(2))
        fixture.state.triggerReleased()
        #expect(fixture.state.pipelineState == .recording)
        if viaPause {
            fixture.controller.setListening(false)
        } else {
            fixture.controller.setFnKeyEnabled(false)
        }
        #expect(fixture.state.pipelineState == .recording)
        #expect(fixture.state.isFnRecordingLatched == false)
        fixture.state.cancelRequested()
        await fixture.state.waitForPendingWork()
    }

    @Test func toggleSingleTapWhileIdleDoesNothing() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        #expect(fixture.state.pipelineState == .idle)
        fixture.tap(at: 10)
        #expect(fixture.state.pipelineState == .idle)
        #expect(fixture.pasteboard.writes.isEmpty)
    }

    @Test func toggleDoubleTapStartsOnTheSecondRelease() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        #expect(fixture.state.pipelineState == .idle)
        fixture.press(1.3, fn: true)
        #expect(fixture.state.pipelineState == .idle)
        fixture.press(1.4, fn: false)
        await expectStillRecording(fixture, clock)
    }

    @Test func toggleSingleTapStopsARecordingAndDelivers() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        await expectStillRecording(fixture, clock)
        fixture.tap(at: 6)
        await waitForDelivery(fixture, clock)
        #expect(fixture.pasteboard.writes == ["fixture"])
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func toggleSingleTapAlsoStopsARunFromTheDictateShortcut() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.state.triggerPressed()
        await expectStillRecording(fixture, clock)
        fixture.tap(at: 1)
        await waitForDelivery(fixture, clock)
        #expect(fixture.pasteboard.writes == ["fixture"])
    }

    @Test func toggleSlowSecondTapDoesNotStart() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.11 + FnKeyGesture.doubleTapWindow)
        #expect(fixture.state.pipelineState == .idle)

        // The slow tap can still be the first of a new double-tap.
        fixture.tap(at: 1.3 + FnKeyGesture.doubleTapWindow)
        await expectStillRecording(fixture, clock)
    }

    @Test func toggleLongPressesAreNotTaps() {
        let fixture = Fixture(mode: .toggle, clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.press(1.2, fn: true)
        fixture.press(1.6, fn: false)
        #expect(fixture.state.pipelineState == .idle)
        fixture.press(1.8, fn: true)
        fixture.press(2.2, fn: false)
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func toggleLongPressDoesNotStopARecording() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        fixture.press(5, fn: true)
        fixture.press(7, fn: false)
        await expectStillRecording(fixture, clock)
    }

    @Test func toggleIgnoresCombinationsWhenIdleAndWhileRecording() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.press(1.2, fn: true)
        fixture.press(1.25, fn: true, lastKeyAgo: 0.01)
        fixture.press(1.3, fn: false, lastKeyAgo: 0.01)
        #expect(fixture.state.pipelineState == .idle)

        fixture.tap(at: 3)
        fixture.tap(at: 3.3)
        fixture.press(5, fn: true)
        fixture.press(5.1, fn: true, lastKeyAgo: 0.01)
        fixture.press(5.2, fn: false, lastKeyAgo: 0.01)
        await expectStillRecording(fixture, clock)
    }

    @Test func toggleDoubleTapToStopDoesNotStartAgain() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock)
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        await expectStillRecording(fixture, clock)

        fixture.tap(at: 6)
        await waitForDelivery(fixture, clock)
        #expect(fixture.state.pipelineState == .idle)
        // The result landed between the taps, so this second tap completes a double-tap from idle.
        fixture.tap(at: 6.3)
        #expect(fixture.state.pipelineState == .idle)
        #expect(fixture.pasteboard.writes == ["fixture"])
    }

    @Test func toggleTapsDoNotCancelAResultOnItsWay() async {
        let clock = ManualRecordingClock()
        let fixture = Fixture(mode: .toggle, clock: clock, transformer: FakeTextTransformer(.suspended))
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        await expectStillRecording(fixture, clock)
        fixture.tap(at: 6)
        for _ in 0..<400 where fixture.state.pipelineState != .translating {
            clock.advance(by: .milliseconds(50))
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(fixture.state.pipelineState == .translating)

        fixture.tap(at: 8)
        #expect(fixture.state.pipelineState == .translating)
        fixture.tap(at: 8.3)
        #expect(fixture.state.pipelineState == .translating)
    }

    @Test func toggleDoubleTapDoesNotStartWhileTypingInSyrup() {
        let fixture = Fixture(mode: .toggle, typing: true, clock: ManualRecordingClock())
        defer { fixture.finish() }
        fixture.tap(at: 1)
        fixture.tap(at: 1.3)
        #expect(fixture.state.pipelineState == .idle)
    }

    @Test func theOptionIsOffByDefaultAndPersists() {
        let suite = testDomainName("SyrupFnKeyTests")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.dictateWithFnKey == false)
        settings.dictateWithFnKey = true
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).dictateWithFnKey)
    }

    @Test func monitorPrimesOnStartSwitchesTriggerAndSuppressesCurrentPress() {
        var receivedTrigger: ModifierTrigger?
        var sample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.0)
        var events: [FnKeyEvent] = []
        let monitor = FnKeyMonitor(trigger: .rightCommand, sample: { trigger in
            receivedTrigger = trigger
            return sample
        })
        monitor.onEvent = { events.append($0) }
        defer { monitor.stop() }

        // Starting while already held primes into .ignoring so no spurious .pressed fires.
        monitor.start()
        #expect(receivedTrigger == .rightCommand)
        monitor.poll()
        #expect(events.isEmpty)

        // Release returns to .up, then clean press fires .pressed.
        sample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.1)
        monitor.poll()
        sample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.2)
        monitor.poll()
        #expect(events == [.pressed])

        // suppressCurrentPress prevents .released when releasing.
        monitor.suppressCurrentPress()
        sample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.3)
        monitor.poll()
        #expect(events == [.pressed])

        // Switching trigger passes the new trigger to sampleProvider.
        monitor.setTargetTrigger(.rightOption)
        sample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.4)
        monitor.poll()
        #expect(receivedTrigger == .rightOption)
        #expect(events == [.pressed, .pressed])
    }
}

@MainActor
private final class FnSilentRegistration: HotkeyRegistering {
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func enable(_ name: KeyboardShortcuts.Name) {}
    func disable(_ name: KeyboardShortcuts.Name) {}
}
