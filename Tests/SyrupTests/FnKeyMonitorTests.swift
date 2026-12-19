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
        // Key pressed right after the release-edge combine (inside the new previousUpTime window) is ignored.
        var postCombineWindow = FnKeyGesture()
        #expect(postCombineWindow.advance(sample(1.0, fn: true)) == .pressed)
        #expect(postCombineWindow.advance(sample(1.03, fn: false, lastKeyAt: 1.01)) == .combined)
        #expect(postCombineWindow.advance(sample(1.125, fn: true, lastKeyAt: 1.08)) == nil)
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

        // prime(isDown: false) directly clears a pending first tap even without an intermediate modifier press.
        var primedClearsTap = FnKeyGesture()
        _ = tap(&primedClearsTap, at: 1.0)
        primedClearsTap.prime(isDown: false)
        #expect(tap(&primedClearsTap, at: 1.2) == false)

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
        // Exact fnToggleMaximumTap (0.5 s) does not stop the recording.
        fixture.press(4.0, fn: true)
        fixture.press(4.5, fn: false)
        await expectStillRecording(fixture, clock)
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
struct ModifierTriggerControllerTests {
    private final class SampleBox {
        var current = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        var lastRequestedTrigger: ModifierTrigger?

        func set(_ time: TimeInterval, down: Bool, others: Bool = false, lastKeyAgo: TimeInterval = 100) {
            current = FnKeySample(isFnDown: down, hasOtherModifiers: others, secondsSinceKeyDown: lastKeyAgo, time: time)
        }
    }

    @MainActor
    private struct Harness {
        let suite = testDomainName("SyrupModifierTriggerTests")
        let samples = SampleBox()
        let settings: AppSettings
        let recorder = LevelRecorder()
        let history = HistoryStore()
        let pasteboard = SpyPasteboard()
        let feedback = SpyFeedback()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let registration = RegistrationSpy()
        let clock: ManualRecordingClock
        let state: AppState
        let monitor: FnKeyMonitor
        let controller: HotkeyController

        init(
            trigger: ModifierTrigger,
            mode: HotkeyMode = .hold,
            typing: Bool = false,
            selectionReader: any SelectionReading = FakeSelectionReader(.text("selected text")),
            frontmostBundleID: String? = nil,
            transcriber: any Transcriber = FakeTranscriber(.success("fixture")),
            transformer: any TextTransformer = FakeTextTransformer(.success("Delivered")),
            clock: ManualRecordingClock = ManualRecordingClock(),
            configureSettings: ((AppSettings) -> Void)? = nil
        ) {
            let defaults = TestDefaults(suiteName: suite)!
            let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
            settings.hotkeyMode = mode
            settings.modifierTrigger = trigger
            configureSettings?(settings)
            self.settings = settings
            self.clock = clock
            self.state = AppState.fixture(
                settings: settings,
                transcriberAssetManager: TranscriberAssetManager(prepare: { .installed($0) }),
                history: history,
                audioRecorder: recorder,
                transcriber: transcriber,
                transformer: transformer,
                pasteboard: pasteboard,
                feedback: feedback,
                autoPaster: autoPaster,
                errorResetDelayNanoseconds: 0,
                feedbackFlashDurationNanoseconds: 0,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: clock,
                selectionReader: selectionReader,
                frontmostApplication: { _ in (frontmostBundleID, 1) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            let samples = self.samples
            let monitor = FnKeyMonitor(trigger: trigger, sample: { requested in
                samples.lastRequestedTrigger = requested
                return samples.current
            })
            self.monitor = monitor
            self.controller = HotkeyController(
                appState: state,
                registration: registration,
                fnKeyMonitor: monitor,
                isTypingInSyrup: { typing }
            )
            state.install(controller)
        }

        func poll(_ time: TimeInterval, down: Bool, others: Bool = false, lastKeyAgo: TimeInterval = 100) {
            samples.set(time, down: down, others: others, lastKeyAgo: lastKeyAgo)
            monitor.poll()
        }

        func tap(at time: TimeInterval) {
            poll(time, down: true)
            poll(time + 0.1, down: false)
        }

        func waitForIdleDelivery(expectedCount: Int = 1) async {
            for _ in 0..<400 where pasteboard.writes.count < expectedCount || state.pipelineState != .idle {
                clock.advance(by: .milliseconds(50))
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        func tearDown() async {
            controller.setModifierTrigger(.off)
            state.cancelRequested()
            await state.waitForPendingWork()
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    @Test func fnInHybridModeFreezesHoldSemanticsSoSingleTapNeverLatches() async {
        let h = Harness(trigger: .fn, mode: .hybrid)
        defer { Task { await h.tearDown() } }

        // Single tap of bare Fn is silently discarded (never single-tap-latches!).
        h.tap(at: 1.0)
        #expect(h.state.pipelineState == .idle)
        #expect(h.state.isHybridRecordingLatched == false)
        #expect(h.state.activeModifierLatchTrigger == nil)

        // Hold >= 300 ms delivers cleanly.
        h.poll(2.0, down: true)
        await eventually { h.recorder.startCount == 1 }
        #expect(h.state.activeRun?.hotkeyMode == .hold)
        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }
        h.clock.advance(by: .milliseconds(350))
        h.poll(2.35, down: false)
        await h.waitForIdleDelivery(expectedCount: 1)
        #expect(h.pasteboard.writes == ["Delivered"])

        // Double-tap Fn latches hands-free and second double-tap finishes.
        h.tap(at: 4.0)
        #expect(h.state.pipelineState == .idle)
        h.tap(at: 4.2)
        #expect(h.state.pipelineState == .recording)
        #expect(h.state.activeModifierLatchTrigger == .fn)
        #expect(h.state.isHybridRecordingLatched == false)
        await eventually { h.recorder.startCount == 2 }
        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }
        h.clock.advance(by: .seconds(2))
        h.tap(at: 6.0)
        #expect(h.state.pipelineState == .recording)
        h.tap(at: 6.2)
        await h.waitForIdleDelivery(expectedCount: 2)
        #expect(h.pasteboard.writes == ["Delivered", "Delivered"])
        await h.tearDown()
    }

    @Test(arguments: [ModifierTrigger.rightCommand, .rightOption], [HotkeyMode.hold, .hybrid])
    func rightModifiersWaitForHoldQualificationAndSkipSecondMinimumHoldDiscard(trigger: ModifierTrigger, mode: HotkeyMode) async {
        let h = Harness(trigger: trigger, mode: mode)
        h.settings.playStartSound = true

        // 1. Pressing and quickly combining (e.g. Right ⌘ + C) NEVER opens the mic or starts a run.
        h.poll(1.0, down: true)
        #expect(h.state.pipelineState == .idle)
        #expect(h.recorder.startCount == 0)
        h.poll(1.05, down: true, lastKeyAgo: 0.01)
        h.poll(1.1, down: false, lastKeyAgo: 0.06)
        #expect(h.state.pipelineState == .idle)
        #expect(h.recorder.startCount == 0)
        #expect(h.feedback.sounds.isEmpty)

        // 2. Clean 300 ms hold triggers .holdQualified -> starts recording with preQualifiedModifierHold,
        // plays start sound immediately, and releasing just 10 ms later still delivers!
        h.poll(2.0, down: true)
        #expect(h.state.pipelineState == .idle)
        h.poll(2.29, down: true)
        #expect(h.state.pipelineState == .idle)
        h.poll(2.31, down: true)
        #expect(h.state.pipelineState == .recording)
        await eventually { h.recorder.startCount == 1 }
        #expect(h.feedback.sounds.map(\.sound) == [.recordingStarted])
        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }

        // Release only 10 ms after capture began — must NOT be discarded!
        h.clock.advance(by: .milliseconds(10))
        h.poll(2.32, down: false)
        await h.waitForIdleDelivery(expectedCount: 1)
        #expect(h.pasteboard.writes == ["Delivered"])

        // 3. Combining AFTER .holdQualified cancels cleanly.
        h.poll(4.0, down: true)
        h.poll(4.35, down: true)
        #expect(h.state.pipelineState == .recording)
        h.poll(4.4, down: true, lastKeyAgo: 0.01)
        #expect(h.state.pipelineState == .idle)
        h.poll(4.5, down: false, lastKeyAgo: 0.11)

        await h.tearDown()
    }

    @Test(arguments: [ModifierTrigger.rightCommand, .rightOption], [HotkeyMode.hold, .hybrid])
    func rightModifiersDoubleTapToLatchAndRespectExactTapBoundary(trigger: ModifierTrigger, mode: HotkeyMode) async {
        let h = Harness(trigger: trigger, mode: mode)

        // Single tap only arms, never opens mic.
        h.tap(at: 1.0)
        #expect(h.state.pipelineState == .idle)
        #expect(h.recorder.startCount == 0)

        // Second tap completes double-tap -> latches immediately with activeModifierLatchTrigger == trigger.
        h.tap(at: 1.2)
        #expect(h.state.pipelineState == .recording)
        #expect(h.state.activeModifierLatchTrigger == trigger)
        await eventually { h.recorder.startCount == 1 }

        // Hold past 300 ms while latched does NOT start another run or stop.
        h.poll(3.0, down: true)
        h.poll(3.4, down: true)
        h.poll(3.5, down: false)
        #expect(h.state.pipelineState == .recording)
        #expect(h.state.activeModifierLatchTrigger == trigger)

        // Second double-tap stops and delivers even within 10 ms (pre-qualified).
        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }
        h.tap(at: 5.0)
        #expect(h.state.pipelineState == .recording)
        h.tap(at: 5.2)
        await h.waitForIdleDelivery()
        #expect(h.pasteboard.writes == ["Delivered"])
        #expect(h.state.activeModifierLatchTrigger == nil)

        // Exact maximumTap release (0.3 s) does NOT arm a double-tap.
        h.monitor.onEvent?(.released(heldFor: FnKeyGesture.maximumTap, completesDoubleTap: false))
        h.monitor.onEvent?(.released(heldFor: 0.1, completesDoubleTap: true))
        #expect(h.state.pipelineState == .idle)

        await h.tearDown()
    }

    @Test(arguments: [ModifierTrigger.rightCommand, .rightOption])
    func rightModifierHoldSkipsSelectionWorkflowsWhileDoubleTapRunsSelectionWithoutLatching(trigger: ModifierTrigger) async {
        let countingReader = CountingSelectionReader(.text("Sensitive selection"))
        // 1. Active workflow is .selection: 300+ ms hold does NOT start and NEVER reads selection.
        do {
            let h = Harness(trigger: trigger, mode: .hold, selectionReader: countingReader) { settings in
                settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.input = .selection }
            }
            h.poll(1.0, down: true)
            h.poll(1.4, down: true)
            #expect(h.state.pipelineState == .idle)
            #expect(countingReader.captureCount == 0)
            h.poll(1.5, down: false)
            #expect(h.state.pipelineState == .idle)

            // Deliberate double-tap runs selection once without latching.
            h.tap(at: 3.0)
            #expect(h.state.pipelineState == .idle)
            h.tap(at: 3.2)
            await h.waitForIdleDelivery()
            #expect(countingReader.captureCount == 1)
            #expect(h.pasteboard.writes == ["Delivered"])
            #expect(h.state.activeModifierLatchTrigger == nil)
            await h.tearDown()
        }

        // 2. Active workflow is .voice, but app routing resolves frontmost app to a .selection workflow:
        // hold MUST still skip!
        do {
            let routedReader = CountingSelectionReader(.text("Routed sensitive selection"))
            let selectionWorkflow = Workflow(
                id: UUID(),
                name: "Selection Route",
                kind: .custom(instruction: "Summarize", enforceOutputContract: true),
                dictationLocaleID: "en-US",
                translationProvider: nil,
                input: .selection
            )
            let h = Harness(
                trigger: trigger,
                mode: .hybrid,
                selectionReader: routedReader,
                frontmostBundleID: "com.apple.Safari"
            ) { settings in
                let voice = settings.activeWorkflow
                settings.workflowList = WorkflowList(
                    workflows: [voice, selectionWorkflow],
                    activeWorkflowID: voice.id,
                    appRouting: ["com.apple.Safari": selectionWorkflow.id]
                )
            }
            h.poll(1.0, down: true)
            h.poll(1.4, down: true)
            #expect(h.state.pipelineState == .idle)
            #expect(routedReader.captureCount == 0)
            await h.tearDown()
        }
    }

    @Test(arguments: [ModifierTrigger.rightCommand, .rightOption])
    func rightModifiersInToggleModeOnlyStopRunsTheyStarted(trigger: ModifierTrigger) async {
        let h = Harness(trigger: trigger, mode: .toggle)

        // Carbon-started toggle recording is NOT stopped by a stray tap of Right ⌘ / Right ⌥.
        h.registration.fireKeyDown(.dictate)
        await eventually { h.recorder.startCount == 1 }
        #expect(h.state.pipelineState == .recording)

        h.tap(at: 1.0)
        #expect(h.state.pipelineState == .recording)
        #expect(h.pasteboard.writes.isEmpty)

        // Carbon stops its own run cleanly.
        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }
        h.registration.fireKeyDown(.dictate)
        await h.waitForIdleDelivery()
        #expect(h.pasteboard.writes == ["Delivered"])

        // Double-tap of Right ⌘ / Right ⌥ starts its own toggle run, and single tap stops it.
        h.tap(at: 3.0)
        #expect(h.state.pipelineState == .idle)
        h.tap(at: 3.2)
        await eventually { h.recorder.startCount == 2 }
        #expect(h.state.pipelineState == .recording)

        h.recorder.yield(dBFS: -60)
        await eventually { h.state.activeRun?.lastBufferWasQuiet == true }
        h.tap(at: 5.0)
        await h.waitForIdleDelivery(expectedCount: 2)
        #expect(h.pasteboard.writes == ["Delivered", "Delivered"])

        await h.tearDown()
    }

    @Test(arguments: [HotkeyMode.hold, .toggle, .hybrid])
    func carbonShortcutsTakePriorityOverRightOptionInBothCallbackOrderings(mode: HotkeyMode) async {
        // Ordering A: poll down -> Carbon .dictate onKeyDown -> release both.
        do {
            let h = Harness(trigger: .rightOption, mode: mode)
            h.poll(1.0, down: true)
            h.registration.fireKeyDown(.dictate)
            await eventually { h.recorder.startCount == 1 }
            #expect(h.state.pipelineState == .recording)
            h.poll(1.05, down: false)
            #expect(h.state.pipelineState == .recording)
            await h.tearDown()
        }

        // Ordering B: Carbon .dictate onKeyDown BEFORE poll -> poll down (350 ms) must stay suppressed!
        do {
            let h = Harness(trigger: .rightOption, mode: mode)
            h.samples.set(1.0, down: true)
            h.registration.fireKeyDown(.dictate)
            await eventually { h.recorder.startCount == 1 }
            h.state.cancelRequested()
            await h.state.waitForPendingWork()
            #expect(h.state.pipelineState == .idle)

            // Right ⌥ is STILL held from the Carbon chord: polling past 300 ms must stay ignored!
            h.poll(1.02, down: true)
            h.poll(1.4, down: true)
            #expect(h.state.pipelineState == .idle)
            h.poll(1.45, down: false)
            await h.tearDown()
        }
    }

    @Test func carbonReviseWorkflowAndPasteLastCancelCapturingModifierHoldButSpareReleaseTailAndSelection() async {
        // 1. Right ⌥ held past 300 ms (.holdQualified capturing), then Carbon .revise fires:
        // cancels capturing Right ⌥ run and immediately starts revision!
        do {
            let h = Harness(trigger: .rightOption, mode: .hold)
            h.history.append(successfulRecord(output: "Previous output"))
            h.poll(1.0, down: true)
            h.poll(1.35, down: true)
            await eventually { h.recorder.startCount == 1 }
            #expect(h.state.activeRun?.configuration.purpose.isRevision == false)

            h.registration.fireKeyDown(.revise)
            await eventually { h.state.activeRun?.configuration.purpose.isRevision == true }
            #expect(h.state.pipelineState == .recording)
            await h.tearDown()
        }

        // 2. Workflow shortcut cancels capturing Right ⌥ run and starts that workflow.
        do {
            let second = Workflow(
                id: UUID(),
                name: "Second",
                kind: .transcribeOnly(cleanup: true),
                dictationLocaleID: "en-US",
                translationProvider: nil
            )
            let h = Harness(trigger: .rightOption, mode: .hybrid) { settings in
                settings.workflowList = WorkflowList(workflows: [settings.activeWorkflow, second], activeWorkflowID: settings.activeWorkflow.id)
            }
            h.poll(1.0, down: true)
            h.poll(1.35, down: true)
            await eventually { h.recorder.startCount == 1 }

            h.registration.fireKeyDown(.dictateWorkflow(second.id))
            await eventually { h.state.activeRun?.triggerWorkflowID == second.id }
            #expect(h.state.pipelineState == .recording)
            await h.tearDown()
        }

        // 3. Paste Last cancels capturing Right ⌥ run and pastes last result;
        //    but does NOT cancel a finishing releaseTail run or a translating Fn selection run!
        do {
            let h = Harness(trigger: .rightOption, mode: .hold)
            h.history.append(successfulRecord(output: "Earlier"))
            h.poll(1.0, down: true)
            h.poll(1.35, down: true)
            await eventually { h.recorder.startCount == 1 }

            h.registration.fireKeyDown(.pasteLast)
            await eventually { h.pasteboard.writes == ["Earlier"] }
            #expect(h.state.pipelineState == .idle)

            // Now enter .releaseTail (loud buffer + release), then press Paste Last: must NOT cancel!
            h.poll(2.0, down: false)
            h.poll(3.0, down: true)
            h.poll(3.35, down: true)
            await eventually { h.recorder.startCount == 2 }
            h.recorder.yield(dBFS: -10)
            await eventually { h.state.activeRun?.lastLevelAt != nil }
            h.poll(3.4, down: false)
            #expect(h.state.activeRun?.recordingPhase == .releaseTail)

            h.registration.fireKeyDown(.pasteLast)
            for _ in 0..<5 { await Task.yield() }
            #expect(h.state.pipelineState == .recording)
            #expect(h.state.activeRun?.recordingPhase == .releaseTail)
            await h.tearDown()
        }

        // 4. Translating Fn .selection run (where recordingPhase is still default .capturing,
        //    but pipelineState is .translating) must NOT be cancelled by Carbon Paste Last!
        do {
            let suspended = FakeTextTransformer(.suspended)
            let h = Harness(trigger: .fn, mode: .hold, transformer: suspended) { settings in
                settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.input = .selection }
            }
            h.history.append(successfulRecord(output: "Earlier"))
            h.poll(1.0, down: true)
            await eventually { h.state.pipelineState == .translating }

            h.registration.fireKeyDown(.pasteLast)
            for _ in 0..<5 { await Task.yield() }
            #expect(h.state.pipelineState == .translating)
            await h.tearDown()
        }
    }

    @Test func triggerSwitchingIsIdempotentCancelsOwnedRunAndPrimesNewTrigger() async {
        let h = Harness(trigger: .rightCommand, mode: .hold)

        // Start a Right ⌘ hold run.
        h.poll(1.0, down: true)
        h.poll(1.35, down: true)
        await eventually { h.recorder.startCount == 1 }
        let runID = h.state.activeRunID

        // Re-setting the SAME trigger (e.g. via refreshWorkflowHotkeys) is a no-op and preserves the run!
        h.state.refreshWorkflowHotkeys()
        #expect(h.state.pipelineState == .recording)
        #expect(h.state.activeRunID == runID)
        #expect(h.monitor.isRunning)

        // Switching to .rightOption cancels the Right-⌘-owned capturing run, updates target, and primes!
        h.samples.set(2.0, down: true) // simulate Right ⌥ already held during switch
        h.settings.modifierTrigger = .rightOption
        h.state.refreshWorkflowHotkeys()
        #expect(h.state.pipelineState == .idle)
        #expect(h.monitor.isRunning)
        #expect(h.monitor.targetTrigger == .rightOption)
        #expect(h.samples.lastRequestedTrigger == .rightOption)
        // Because monitor primed with isDown == true, holding past 300 ms does NOT misfire!
        h.poll(2.4, down: true)
        #expect(h.state.pipelineState == .idle)

        // Switching trigger while a Carbon-owned recording is active preserves the Carbon recording!
        h.poll(2.5, down: false)
        h.registration.fireKeyDown(.dictate)
        await eventually { h.recorder.startCount == 2 }
        let carbonRunID = h.state.activeRunID
        h.settings.modifierTrigger = .fn
        h.state.refreshWorkflowHotkeys()
        #expect(h.state.pipelineState == .recording)
        #expect(h.state.activeRunID == carbonRunID)
        #expect(h.monitor.targetTrigger == .fn)

        await h.tearDown()
    }

    @Test func modifierTriggerHardwareIgnoreLeftMouseFiltersOnlyLeftClicks() {
        let sample = ModifierTriggerHardware.sample(
            for: .rightCommand,
            isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) },
            flags: { .maskCommand },
            isButtonDown: { $0 == .left },
            secondsSince: { $0 == .leftMouseDown ? 0.01 : 100 },
            uptime: { 5.0 },
            mouseFilter: .ignoreLeftClick
        )
        #expect(sample.isFnDown == true)
        #expect(sample.hasOtherModifiers == false)
        #expect(sample.secondsSinceKeyDown == 100)

        // Keyboard chord, opposite Command, and right/center mouse still trigger interference even when ignoring left clicks!
        let withKeyDown = ModifierTriggerHardware.sample(
            for: .rightCommand,
            isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) },
            flags: { .maskCommand },
            isButtonDown: { $0 == .left },
            secondsSince: { $0 == .keyDown ? 0.02 : 100 },
            uptime: { 5.0 },
            mouseFilter: .ignoreLeftClick
        )
        #expect(withKeyDown.secondsSinceKeyDown == 0.02)

        let withRightButton = ModifierTriggerHardware.sample(
            for: .rightCommand,
            isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) },
            flags: { .maskCommand },
            isButtonDown: { $0 == .right },
            secondsSince: { $0 == .rightMouseDown ? 0.03 : 100 },
            uptime: { 5.0 },
            mouseFilter: .ignoreLeftClick
        )
        #expect(withRightButton.hasOtherModifiers == true)
        #expect(withRightButton.secondsSinceKeyDown == 0.03)

        let withCenterButton = ModifierTriggerHardware.sample(
            for: .rightOption,
            isKeyDown: { $0 == CGKeyCode(kVK_RightOption) },
            flags: { .maskAlternate },
            isButtonDown: { $0 == .center },
            secondsSince: { $0 == .otherMouseDown ? 0.04 : 100 },
            uptime: { 5.0 },
            mouseFilter: .ignoreLeftClick
        )
        #expect(withCenterButton.hasOtherModifiers == true)
        #expect(withCenterButton.secondsSinceKeyDown == 0.04)

        let withOpposite = ModifierTriggerHardware.sample(
            for: .rightCommand,
            isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) || $0 == CGKeyCode(kVK_Command) },
            flags: { .maskCommand },
            isButtonDown: { $0 == .left },
            secondsSince: { _ in 100 },
            uptime: { 5.0 },
            mouseFilter: .ignoreLeftClick
        )
        #expect(withOpposite.hasOtherModifiers == true)
    }

    @Test func cueLeftClickArbitratorCoversAllTransitions() {
        var arb = CueLeftClickArbitrator()
        // Same seeded count does not defer even when pointer is over control.
        arb.seed(leftDownCount: 10)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 10, isPointerOverControl: { true }) == false)

        // Ordering B: new count while over control defers 1 poll; if unclaimed, second poll returns false and does not re-defer.
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 11, isPointerOverControl: { true }) == true)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 11, isPointerOverControl: { true }) == false)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 11, isPointerOverControl: { true }) == false)

        // Ordering B claimed: new count defers, then claimClick keeps ignoring until count changes.
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 12, isPointerOverControl: { true }) == true)
        arb.claimClick(leftDownCount: 12)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 12, isPointerOverControl: { false }) == true)
        // New click outside control clears claim and returns false.
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 13, isPointerOverControl: { false }) == false)
        // Same outside count stays false even if pointer moves over control.
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 13, isPointerOverControl: { true }) == false)

        // seed resets claimed and deferred states cleanly.
        arb.claimClick(leftDownCount: 14)
        arb.seed(leftDownCount: 14)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 14, isPointerOverControl: { true }) == false)

        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 15, isPointerOverControl: { true }) == true)
        arb.seed(leftDownCount: 14)
        #expect(arb.shouldIgnoreLeftMouse(leftDownCount: 15, isPointerOverControl: { true }) == true)
    }

    @Test func rightModifierCueClickArbitrationHandlesBothOrderingsDragOffUnclaimedAndRetirement() async throws {
        // Test Ordering A (mouseDown claims before poll), Ordering B (poll defers 1 tick, then mouseDown claims),
        // Ordering B unclaimed (poll defers 1 tick, next poll cancels), drag-off + release without cancel,
        // outside click still cancels, and Finish/Cancel retire still-held Right ⌘ cleanly!
        let settings = makeTestSettings()
        settings.modifierTrigger = .rightCommand
        settings.hotkeyMode = .hold
        settings.showRecordingCue = true
        settings.interactiveRecordingCue = true
        let cue = PointerSpyRecordingCue()
        let recorder = LevelRecorder()
        let pasteboard = SpyPasteboard()

        var time: TimeInterval = 0
        var rightCmdDown = false
        var leftButtonDown = false
        var leftDownCount: UInt32 = 10
        var lastLeftDownAt: TimeInterval = -100
        var lastKeyDownAt: TimeInterval = -100
        var lastObservedFilter: ModifierMouseFilter?

        let monitor = FnKeyMonitor(
            trigger: .rightCommand,
            sample: { trigger, mouseFilter in
                lastObservedFilter = mouseFilter
                return ModifierTriggerHardware.sample(
                    for: trigger,
                    isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) && rightCmdDown },
                    flags: { rightCmdDown ? .maskCommand : [] },
                    isButtonDown: { $0 == .left && leftButtonDown },
                    secondsSince: { eventType in
                        switch eventType {
                        case .leftMouseDown: time - lastLeftDownAt
                        case .keyDown: time - lastKeyDownAt
                        default: 100
                        }
                    },
                    uptime: { time },
                    mouseFilter: mouseFilter
                )
            },
            leftMouseDownCount: { leftDownCount }
        )
        defer { monitor.stop() }

        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("spoken words")),
            transformer: FakeTextTransformer(.success("Spoken words.")),
            pasteboard: pasteboard,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            recordingCue: cue
        )
        let registration = RegistrationSpy()
        let controller = HotkeyController(
            appState: state,
            registration: registration,
            fnKeyMonitor: monitor,
            isTypingInSyrup: { false }
        )
        state.install(controller)

        // When idle, polling with pointer over cue still uses .allButtons.
        cue.pointerOverControl = true
        leftDownCount += 1
        time = 0.5
        monitor.poll()
        #expect(lastObservedFilter == .allButtons)
        cue.pointerOverControl = false

        var expectedStarts = 0
        func startRightCommandHold(at startTime: TimeInterval) async {
            expectedStarts += 1
            rightCmdDown = true
            leftButtonDown = false
            time = startTime
            monitor.poll()
            time = startTime + 0.35
            monitor.poll()
            await eventually { state.pipelineState == .recording && recorder.startCount == expectedStarts }
        }

        // 1. Ordering A: AppKit mouseDown claims click BEFORE poll; Finish delivers and retires still-held Right ⌘!
        //    Check synchronously right after .holdQualified (before any 30 ms timer tick) that hovering over the cue
        //    with NO new click (count unchanged from .holdQualified seed) uses .allButtons rather than deferring!
        expectedStarts += 1
        rightCmdDown = true
        leftButtonDown = false
        cue.pointerOverControl = true
        time = 1.0
        monitor.poll()
        time = 1.35
        monitor.poll() // .holdQualified seeds leftDownCount and starts recording synchronously
        #expect(state.pipelineState == .recording)
        time = 1.38
        monitor.poll()
        #expect(lastObservedFilter == .allButtons)
        cue.pointerOverControl = false
        await eventually { state.pipelineState == .recording && recorder.startCount == expectedStarts }

        // Stale runID on press-began must NOT claim the click!
        state.handleRecordingCuePressBegan(runID: UUID())
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 1.45
        try #require(cue.latestInteraction).onPressBegan() // AppKit mouseDown first
        time = 1.48
        monitor.poll() // Must NOT emit .combined!
        #expect(lastObservedFilter == .ignoreLeftClick)
        #expect(state.pipelineState == .recording)

        // Release inside Finish while Right ⌘ is STILL physically held down.
        leftButtonDown = false
        try #require(cue.latestInteraction).onAction(.finish)
        await eventually { state.pipelineState == .idle && pasteboard.writes == ["Spoken words."] }

        // Polling while Right ⌘ is still held (and releasing it) must not misfire or cancel anything.
        time = 1.60
        monitor.poll()
        rightCmdDown = false
        time = 1.70
        monitor.poll()
        #expect(state.pipelineState == .idle)

        // 2. Ordering B (claimed): poll sees new click while pointer is over cue, defers 1 poll,
        //    then AppKit mouseDown claims it, then user DRAGS OFF and releases -> recording survives and finishes on Right ⌘ up!
        await startRightCommandHold(at: 3.0)
        cue.pointerOverControl = true
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 3.45
        time = 3.46
        monitor.poll() // Poll arrives BEFORE AppKit mouseDown -> deferred 1 poll!
        #expect(lastObservedFilter == .ignoreLeftClick)
        #expect(state.pipelineState == .recording)

        try #require(cue.latestInteraction).onPressBegan() // AppKit mouseDown arrives and claims!
        time = 3.49
        monitor.poll()
        #expect(state.pipelineState == .recording)

        // User drags off and releases mouse without firing action -> keeps recording cleanly!
        cue.pointerOverControl = false
        leftButtonDown = false
        time = 3.55
        monitor.poll()
        #expect(state.pipelineState == .recording)

        // Normal Right ⌘ release finishes dictation cleanly!
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        rightCmdDown = false
        time = 3.60
        monitor.poll()
        await eventually { state.pipelineState == .idle && pasteboard.writes.count == 2 }

        // 3. Ordering B (UNCLAIMED): poll defers 1 poll while pointer is over cue, AppKit NEVER claims -> next poll cancels via .combined!
        await startRightCommandHold(at: 5.0)
        cue.pointerOverControl = true
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 5.45
        time = 5.46
        monitor.poll() // Grace poll 1
        #expect(state.pipelineState == .recording)
        time = 5.49
        monitor.poll() // Unclaimed on poll 2 -> normal .combined cancels recording!
        #expect(lastObservedFilter == .allButtons)
        #expect(state.pipelineState == .idle)
        leftButtonDown = false
        rightCmdDown = false
        time = 5.55
        monitor.poll()
        await state.waitForPendingWork()

        // 4. Outside click (pointerOverControl == false) cancels immediately on first poll!
        //    And stale runID on handleRecordingCuePressBegan must NOT rescue an outside click.
        await startRightCommandHold(at: 7.0)
        cue.pointerOverControl = false
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 7.45
        state.handleRecordingCuePressBegan(runID: UUID())
        time = 7.46
        monitor.poll()
        #expect(lastObservedFilter == .allButtons)
        #expect(state.pipelineState == .idle)
        leftButtonDown = false
        rightCmdDown = false
        time = 7.55
        monitor.poll()
        await state.waitForPendingWork()

        // 5. Even during a claimed cue click, a keyboard chord (Right ⌘ + C) STILL cancels!
        await startRightCommandHold(at: 9.0)
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 9.45
        try #require(cue.latestInteraction).onPressBegan()
        lastKeyDownAt = 9.47
        time = 9.48
        monitor.poll()
        #expect(state.pipelineState == .idle)
        leftButtonDown = false
        rightCmdDown = false
        time = 9.55
        monitor.poll()
        await state.waitForPendingWork()

        // 6. Cue Cancel while Right ⌘ is still held retires the still-held modifier so holding past 300 ms
        //    afterwards NEVER misfires a second dictation!
        await startRightCommandHold(at: 11.0)
        leftDownCount += 1
        leftButtonDown = true
        lastLeftDownAt = 11.45
        try #require(cue.latestInteraction).onPressBegan()
        leftButtonDown = false
        try #require(cue.latestInteraction).onAction(.cancel)
        #expect(state.pipelineState == .idle)
        time = 11.50
        monitor.poll()
        time = 11.90
        monitor.poll()
        #expect(state.pipelineState == .idle)
        rightCmdDown = false
        time = 12.0
        monitor.poll()
        await state.waitForPendingWork()
    }

    @Test func cueRetirementClearsAllModifierFlagsAndNonCapturingPhasesUseAllButtonsFilter() async throws {
        // 1. Nil recordingCue returns false from isPointerOverInteractiveRecordingCueControl().
        let nilCueState = AppState.fixture(settings: makeTestSettings(), recordingCue: nil)
        #expect(nilCueState.isPointerOverInteractiveRecordingCueControl() == false)

        // 2. Stopping and transcribing phases while Right ⌘ is still held must NOT claim or filter left clicks!
        do {
            let settings = makeTestSettings()
            settings.modifierTrigger = .rightCommand
            settings.hotkeyMode = .hold
            settings.showRecordingCue = true
            settings.interactiveRecordingCue = true
            let cue = PointerSpyRecordingCue()
            cue.pointerOverControl = true
            let recorder = CueFinishGatedRecorder()
            let transcriber = FakeTranscriber(.suspended)
            var time: TimeInterval = 0
            var rightCmdDown = false
            var leftDownCount: UInt32 = 20
            var lastObservedFilter: ModifierMouseFilter?

            let monitor = FnKeyMonitor(
                trigger: .rightCommand,
                sample: { trigger, mouseFilter in
                    lastObservedFilter = mouseFilter
                    return ModifierTriggerHardware.sample(
                        for: trigger,
                        isKeyDown: { $0 == CGKeyCode(kVK_RightCommand) && rightCmdDown },
                        flags: { rightCmdDown ? .maskCommand : [] },
                        isButtonDown: { _ in false },
                        secondsSince: { _ in 100 },
                        uptime: { time },
                        mouseFilter: mouseFilter
                    )
                },
                leftMouseDownCount: { leftDownCount }
            )
            defer { monitor.stop() }

            let state = AppState.fixture(
                settings: settings,
                audioRecorder: recorder,
                transcriber: transcriber,
                maximumRecordingDurationNanoseconds: 50_000_000,
                recordingClock: FastForwardClock(),
                recordingCue: cue
            )
            let controller = HotkeyController(
                appState: state,
                registration: RegistrationSpy(),
                fnKeyMonitor: monitor,
                isTypingInSyrup: { false }
            )
            state.install(controller)

            rightCmdDown = true
            time = 1.0
            monitor.poll()
            time = 1.35
            monitor.poll()
            // Maximum recording duration transitions recordingPhase to .stopping while Right ⌘ is still held!
            await eventually { state.activeRun?.recordingPhase == .stopping }
            #expect(state.pipelineState == .recording)
            leftDownCount += 1
            controller.notifyCueControlPressBegan() // Must be ignored in .stopping!
            time = 1.40
            monitor.poll()
            #expect(lastObservedFilter == .allButtons)

            // Resume finish -> pipelineState == .transcribing while Right ⌘ is still held!
            recorder.resumeFinish()
            await eventually { state.pipelineState == .transcribing }
            leftDownCount += 1
            controller.notifyCueControlPressBegan() // Must be ignored in .transcribing!
            time = 1.45
            monitor.poll()
            #expect(lastObservedFilter == .allButtons)

            state.cancelRequested()
            await state.waitForPendingWork()
        }

        // 3. retireModifierGestureForCueAction() clears fnStartedRun, isFnLatched, fnStartedToggleRun, and isFnDoubleTapArmed
        //    without falsely setting any of them to true!
        do {
            // 3a. Hold mode: latched run -> cue Finish clears isFnLatched immediately while still .recording (.stopping).
            let settings = makeTestSettings()
            settings.modifierTrigger = .rightCommand
            settings.hotkeyMode = .hold
            settings.showRecordingCue = true
            settings.interactiveRecordingCue = true
            let recorder = CueFinishGatedRecorder()
            let cue = PointerSpyRecordingCue()
            var sample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
            let monitor = FnKeyMonitor(trigger: .rightCommand, sample: { _ in sample })
            defer { monitor.stop() }

            let state = AppState.fixture(
                settings: settings,
                audioRecorder: recorder,
                transcriber: FakeTranscriber(.suspended),
                maximumRecordingDurationNanoseconds: 0,
                recordingClock: ManualRecordingClock(),
                recordingCue: cue
            )
            let registration = RegistrationSpy()
            let controller = HotkeyController(
                appState: state,
                registration: registration,
                fnKeyMonitor: monitor,
                isTypingInSyrup: { false }
            )
            state.install(controller)

            func poll(_ t: TimeInterval, down: Bool, others: Bool = false) {
                sample = FnKeySample(isFnDown: down, hasOtherModifiers: others, secondsSinceKeyDown: 100, time: t)
                monitor.poll()
            }

            // 3a. Hold mode: hold-started run (fnStartedRun == true) -> cue Finish enters .stopping (pipelineState stays .recording)
            //     and clears fnStartedRun immediately so a subsequent .combined does NOT cancel the stopping run!
            poll(0.1, down: true)
            poll(0.45, down: true)
            await eventually { recorder.startCount == 1 }
            try #require(cue.latestInteraction).onAction(.finish)
            #expect(state.pipelineState == .recording)
            #expect(state.activeRun?.recordingPhase == .stopping)
            monitor.onEvent?(.combined)
            #expect(state.pipelineState == .recording)
            #expect(state.activeRun?.recordingPhase == .stopping)
            poll(0.50, down: false)
            recorder.resumeFinish()
            await eventually { state.pipelineState == .transcribing }
            state.cancelRequested()
            await state.waitForPendingWork()

            // Double-tap latches recording.
            poll(1.0, down: true); poll(1.05, down: false)
            poll(1.15, down: true); poll(1.20, down: false)
            #expect(state.activeModifierLatchTrigger == .rightCommand)
            await eventually { recorder.startCount == 2 }

            // Cue Finish enters .stopping (pipelineState stays .recording), and latch clears IMMEDIATELY!
            try #require(cue.latestInteraction).onAction(.finish)
            #expect(state.pipelineState == .recording)
            #expect(state.activeRun?.recordingPhase == .stopping)
            #expect(state.activeModifierLatchTrigger == nil)
            recorder.resumeFinish()
            await eventually { state.pipelineState == .transcribing }
            state.cancelRequested()
            await state.waitForPendingWork()

            // 3b. Carbon-started recording: retireModifierGestureForCueAction must NOT set fnStartedRun/isFnLatched/fnStartedToggleRun to true!
            registration.fireKeyDown(.dictate)
            await eventually { recorder.startCount == 3 }
            controller.retireModifierGestureForCueAction()
            #expect(state.activeModifierLatchTrigger == nil)
            // Delivering .combined must NOT cancel the Carbon-started recording (proves fnStartedRun stayed false!).
            monitor.onEvent?(.combined)
            #expect(state.pipelineState == .recording)
            state.cancelRequested()
            await state.waitForPendingWork()

            // 3c. Idle with armed double-tap: retireModifierGestureForCueAction clears isFnDoubleTapArmed so second tap does not start!
            poll(3.0, down: true); poll(3.05, down: false) // arms double-tap
            controller.retireModifierGestureForCueAction()
            monitor.onEvent?(.released(heldFor: 0.05, completesDoubleTap: true))
            #expect(state.pipelineState == .idle)

            // Idle without armed double-tap: retireModifierGestureForCueAction must NOT set isFnDoubleTapArmed = true!
            controller.retireModifierGestureForCueAction()
            monitor.onEvent?(.released(heldFor: 0.05, completesDoubleTap: true))
            #expect(state.pipelineState == .idle)

            // 3d. Toggle mode: retireModifierGestureForCueAction clears fnStartedToggleRun on modifier-started toggle run
            //     AND does not set it true on a Carbon-started toggle run.
            settings.hotkeyMode = .toggle
            poll(5.0, down: true); poll(5.05, down: false)
            poll(5.15, down: true); poll(5.20, down: false)
            await eventually { recorder.startCount == 4 }
            controller.retireModifierGestureForCueAction()
            // Single tap must NOT stop the run because fnStartedToggleRun was cleared!
            poll(6.0, down: true); poll(6.05, down: false)
            #expect(state.activeRun?.recordingPhase == .capturing)
            state.cancelRequested()
            await state.waitForPendingWork()

            registration.fireKeyDown(.dictate)
            await eventually { recorder.startCount == 5 }
            controller.retireModifierGestureForCueAction()
            poll(7.0, down: true); poll(7.05, down: false)
            #expect(state.activeRun?.recordingPhase == .capturing)
            state.cancelRequested()
            await state.waitForPendingWork()
        }
    }
}

@MainActor
private final class CueFinishGatedRecorder: AudioRecording {
    var onFailure: (@MainActor (any Error) -> Void)?
    private(set) var startCount = 0
    private var continuation: AudioBufferSequence.Continuation?
    private var finishWaiter: CheckedContinuation<Void, Never>?
    private var finishResumed = false

    func start() async throws -> AudioBufferSequence {
        startCount += 1
        finishResumed = false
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
        if finishResumed {
            finishResumed = false
            return
        }
        await withCheckedContinuation { waiter in
            finishWaiter = waiter
        }
    }

    func resumeFinish() {
        if let waiter = finishWaiter {
            finishWaiter = nil
            waiter.resume()
        } else {
            finishResumed = true
        }
    }
}

@MainActor
private final class PointerSpyRecordingCue: RecordingCuePresenting {
    var pointerOverControl = false
    private(set) var latestInteraction: RecordingCueInteraction?

    func apply(_ state: RecordingCueState) {}
    func updateLevel(_ level: Double) {}
    func updateTranscript(_ text: String) {}

    func setInteraction(_ interaction: RecordingCueInteraction?) {
        latestInteraction = interaction
    }

    func isPointerOverInteractiveControl() -> Bool {
        pointerOverControl
    }
}

@MainActor
private final class CountingSelectionReader: SelectionReading {
    let selection: SelectionCapture
    private(set) var captureCount = 0

    init(_ selection: SelectionCapture) {
        self.selection = selection
    }

    func captureForRun(processID: pid_t?) async -> RunSelectionCapture {
        captureCount += 1
        return RunSelectionCapture(selection: selection)
    }
}

@MainActor
private final class FnSilentRegistration: HotkeyRegistering {
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func enable(_ name: KeyboardShortcuts.Name) {}
    func disable(_ name: KeyboardShortcuts.Name) {}
}
