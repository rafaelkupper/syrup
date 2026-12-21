import Foundation
@testable import Syrup

/// A finite model of starting and stopping recordings with standalone modifier triggers (`Fn`,
/// `Right ⌘`, `Right ⌥`) and the dictate Carbon shortcut across all three hotkey modes:
/// `FnKeyGesture` (taps, holds, hold qualification, double-taps, combinations, priming, suppression),
/// `HotkeyController`'s modifier rules (immediate Fn vs delayed Right-⌘/Right-⌥ hold qualification,
/// double-tap latching, toggle-mode arming and ownership, Carbon shortcut priority), the modifier
/// option, pausing shortcuts, typing in Syrup's own fields, and `AppState`'s pipeline as these see it.
///
/// Time moves in ticks of 0.125 s, which is exact in binary and never lands on a threshold, and every
/// age stops counting at 5 ticks, past the longest threshold. Thresholds are the real constants,
/// except `HotkeyController`'s private 0.5 s toggle tap. The pipeline is `PipelineTransitions` as
/// `RunLifecycleModel` checks it, cut down to idle, recording, busy, and error, with stops that are
/// immediate (no release tail) and a run that ends when it finishes or fails.
struct FnShortcutModel: StateMachineModel {
    let hotkeyMode: HotkeyMode
    let trigger: ModifierTrigger
    static let tick = 0.125
    static let ageCap = 5
    /// `HotkeyController.fnToggleMaximumTap`, which is private.
    static let toggleMaximumTap: TimeInterval = 0.5
    /// `AppState.minimumHold`, which is main-actor isolated; a test keeps the two equal.
    static let minimumHold: Duration = .milliseconds(300)

    init(hotkeyMode: HotkeyMode, trigger: ModifierTrigger = .fn) {
        self.hotkeyMode = hotkeyMode
        self.trigger = trigger
    }

    var isDelayedTrigger: Bool {
        trigger == .rightCommand || trigger == .rightOption
    }

    enum Gesture: Hashable {
        case up
        case active(age: Int, followsTap: Bool, holdQualified: Bool)
        case ignoring
    }

    enum App: Hashable {
        case idle
        case recording(age: Int, byFn: Bool, hybridLatched: Bool)
        case busy
        case error

        var pipeline: PipelineState {
            switch self {
            case .idle: .idle
            case .recording: .recording
            case .busy: .transcribing
            case .error: .error("failed")
            }
        }

        var isRecording: Bool { if case .recording = self { true } else { false } }
    }

    struct State: Hashable, CustomStringConvertible {
        var fnEnabled = true
        var paused = false
        var typingInSyrup = false
        var fnHeld = false
        var modifierHeld = false
        var gesture = Gesture.up
        /// Ticks since the last tap ended, while it could still start a double-tap.
        var tapAge: Int?
        var fnStartedRun = false
        var latched = false
        /// A toggle-mode recording the modifier's double-tap started.
        var fnStartedToggleRun = false
        var armed = false
        var app = App.idle
        /// `AppState.activeModifierLatchTrigger != nil` (`isFnRecordingLatched`), which Home reads.
        var latchedMirror = false
        /// `AppState.isHybridRecordingLatched`, which Home and the cue read.
        var hybridLatchedMirror = false

        var monitorRunning: Bool { fnEnabled && paused == false }
        var escapeAvailable: Bool { paused == false && app.pipeline.allowsCancelShortcut }

        var description: String {
            var parts = ["\(app)", "gesture \(gesture)"]
            if let tapAge { parts.append("tap \(tapAge) ticks ago") }
            if fnHeld { parts.append(modifierHeld ? "mod+other held" : "mod held") }
            if fnEnabled == false { parts.append("trigger off") }
            if paused { parts.append("paused") }
            if typingInSyrup { parts.append("typing in Syrup") }
            if fnStartedRun { parts.append("modifier started run") }
            if latched { parts.append("latched") }
            if fnStartedToggleRun { parts.append("modifier toggled run on") }
            if latchedMirror { parts.append("Home shows modifier latched") }
            if hybridLatchedMirror { parts.append("Home shows hybrid latched") }
            if armed { parts.append("armed") }
            return parts.joined(separator: ", ")
        }
    }

    enum Action: String, Hashable, CaseIterable, CustomStringConvertible {
        case fnDown, fnDownWithModifier, fnUp, keyWhileFnDown, tick
        case dictatePress, dictateRelease, escape, cueFinish, cueCancel
        case fnOptionOn, fnOptionOff, pause, resume, focusSyrupField, leaveSyrupField
        case runFinishes, runFails, errorClears, durationLimit

        var description: String { rawValue }

        /// The modifier key and time alone.
        var isFnOrTime: Bool { [.fnDown, .fnDownWithModifier, .fnUp, .keyWhileFnDown, .tick].contains(self) }
        /// Work finishing, with no further input from the person.
        var isCompletion: Bool { [.runFinishes, .runFails, .errorClears].contains(self) }
    }

    var initialStates: [State] { [State(), State(fnEnabled: false)] }

    func successors(of state: State) -> [(action: Action, next: State)] {
        Action.allCases.compactMap { action in
            var transition = FnTransition(model: self, state: state)
            guard transition.apply(action) else { return nil }
            return (action, transition.state)
        }
    }
}

private struct FnTransition {
    let model: FnShortcutModel
    var state: FnShortcutModel.State

    typealias Action = FnShortcutModel.Action

    mutating func apply(_ action: Action) -> Bool {
        switch action {
        case .fnDown, .fnDownWithModifier:
            guard state.fnHeld == false else { return false }
            state.fnHeld = true
            state.modifierHeld = action == .fnDownWithModifier
            poll(keyJustPressed: false)
        case .fnUp:
            guard state.fnHeld else { return false }
            state.fnHeld = false
            state.modifierHeld = false
            poll(keyJustPressed: false)
        case .keyWhileFnDown:
            guard state.fnHeld else { return false }
            poll(keyJustPressed: true)
        case .tick:
            age()
        case .dictatePress:
            guard state.paused == false else { return false }
            suppressModifierForCarbonShortcut()
            triggerPressed(byFn: false)
        case .dictateRelease:
            guard state.paused == false else { return false }
            triggerReleased()
        case .escape:
            guard state.escapeAvailable else { return false }
            cancelRequested()
        case .cueFinish:
            guard state.app.isRecording else { return false }
            retireModifierGestureForCueAction()
            setApp(.busy)
        case .cueCancel:
            guard state.app.isRecording || state.app == .busy else { return false }
            retireModifierGestureForCueAction()
            setApp(.idle)
        case .fnOptionOn, .fnOptionOff:
            guard state.fnEnabled != (action == .fnOptionOn) else { return false }
            let wasRunning = state.monitorRunning
            state.fnEnabled = action == .fnOptionOn
            updateMonitor(wasRunning: wasRunning)
        case .pause:
            guard state.paused == false else { return false }
            let wasRunning = state.monitorRunning
            state.paused = true
            cancelRequested()
            updateMonitor(wasRunning: wasRunning)
        case .resume:
            guard state.paused else { return false }
            let wasRunning = state.monitorRunning
            state.paused = false
            updateMonitor(wasRunning: wasRunning)
        case .focusSyrupField, .leaveSyrupField:
            guard state.typingInSyrup != (action == .focusSyrupField) else { return false }
            state.typingInSyrup = action == .focusSyrupField
        case .runFinishes:
            guard state.app == .busy else { return false }
            setApp(.idle)
        case .runFails:
            guard state.app == .busy else { return false }
            setApp(.error)
        case .errorClears:
            guard state.app == .error else { return false }
            setApp(.idle)
        case .durationLimit:
            guard state.app.isRecording else { return false }
            setApp(.busy)
        }
        return true
    }

    private mutating func age() {
        let cap = FnShortcutModel.ageCap
        if case .active(let age, let follows, let holdQualified) = state.gesture {
            let nextAge = min(age + 1, cap)
            state.gesture = .active(age: nextAge, followsTap: follows, holdQualified: holdQualified)
        }
        state.tapAge = state.tapAge.map { min($0 + 1, cap) }
        if case .recording(let age, let byFn, let hybridLatched) = state.app {
            state.app = .recording(age: min(age + 1, cap), byFn: byFn, hybridLatched: hybridLatched)
        }
        if state.monitorRunning,
           case .active(let currentAge, let follows, holdQualified: false) = state.gesture,
           seconds(currentAge) >= FnKeyGesture.maximumTap {
            state.gesture = .active(age: currentAge, followsTap: follows, holdQualified: true)
            handleFnKey(.holdQualified)
        }
    }

    private func seconds(_ ticks: Int) -> TimeInterval { Double(ticks) * FnShortcutModel.tick }

    // MARK: - FnKeyMonitor and FnKeyGesture

    private mutating func poll(keyJustPressed: Bool) {
        guard state.monitorRunning, let event = advanceGesture(keyJustPressed: keyJustPressed) else { return }
        handleFnKey(event)
    }

    private mutating func advanceGesture(keyJustPressed: Bool) -> FnKeyEvent? {
        switch state.gesture {
        case .up:
            guard state.fnHeld else { return nil }
            let followsTap = state.tapAge.map { seconds($0) <= FnKeyGesture.doubleTapWindow } ?? false
            state.tapAge = nil
            guard state.modifierHeld == false else {
                state.gesture = .ignoring
                return nil
            }
            state.gesture = .active(age: 0, followsTap: followsTap, holdQualified: false)
            return .pressed
        case .active(let age, let followsTap, let holdQualified):
            if state.modifierHeld || keyJustPressed {
                state.gesture = state.fnHeld ? .ignoring : .up
                return .combined
            }
            guard state.fnHeld else {
                state.gesture = .up
                let heldFor = seconds(age)
                let isTap = heldFor < FnKeyGesture.maximumTap
                let completesDoubleTap = followsTap && isTap
                state.tapAge = isTap && completesDoubleTap == false ? 0 : nil
                return .released(heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            }
            if holdQualified == false, seconds(age) >= FnKeyGesture.maximumTap {
                state.gesture = .active(age: age, followsTap: followsTap, holdQualified: true)
                return .holdQualified
            }
            return nil
        case .ignoring:
            if state.fnHeld == false { state.gesture = .up }
            return nil
        }
    }

    // MARK: - HotkeyController

    private mutating func retireModifierGestureForCueAction() {
        state.tapAge = nil
        switch state.gesture {
        case .active:
            state.gesture = .ignoring
        case .up:
            if state.fnHeld { state.gesture = .ignoring }
        case .ignoring:
            break
        }
        state.fnStartedRun = false
        setLatched(false)
        state.fnStartedToggleRun = false
        state.armed = false
    }

    private mutating func suppressModifierForCarbonShortcut() {
        state.tapAge = nil
        switch state.gesture {
        case .active:
            state.gesture = .ignoring
        case .up:
            if state.fnHeld { state.gesture = .ignoring }
        case .ignoring:
            break
        }
        state.armed = false
        if state.fnStartedRun, state.app.isRecording {
            state.fnStartedRun = false
            cancelRequested()
        }
    }

    private mutating func updateMonitor(wasRunning: Bool) {
        if state.monitorRunning {
            if wasRunning == false {
                // FnKeyMonitor.start primes the gesture from the current physical key state so an
                // already-held key never misfires a press.
                state.gesture = state.fnHeld ? .ignoring : .up
                state.tapAge = nil
            }
        } else {
            // The modifier could no longer end a recording it started, so it must not keep the mic open.
            let fnHoldsRecording = state.fnStartedRun || state.latched || state.fnStartedToggleRun
            state.fnStartedRun = false
            state.fnStartedToggleRun = false
            state.armed = false
            setLatched(false)
            if fnHoldsRecording, state.app.isRecording { cancelRequested() }
        }
    }

    private mutating func setLatched(_ latched: Bool) {
        state.latched = latched
        state.latchedMirror = latched
    }

    private mutating func handleFnKey(_ event: FnKeyEvent) {
        if state.latched, state.app.isRecording == false {
            setLatched(false)
        }
        switch event {
        case .pressed:
            guard model.trigger == .fn, model.hotkeyMode != .toggle, state.latched == false,
                  state.typingInSyrup == false, state.app == .idle || state.app == .error else { return }
            state.fnStartedRun = true
            triggerPressed(byFn: true)
        case .holdQualified:
            guard model.isDelayedTrigger, model.hotkeyMode != .toggle, state.latched == false,
                  state.typingInSyrup == false, state.app == .idle || state.app == .error else { return }
            state.armed = false
            state.fnStartedRun = true
            triggerPressed(byFn: true)
        case .released(let heldFor, let completesDoubleTap):
            if state.fnStartedRun {
                state.fnStartedRun = false
                if completesDoubleTap {
                    // Only a recording can be kept open.
                    setLatched(state.app.isRecording)
                } else {
                    triggerReleased()
                }
            } else if state.latched {
                if completesDoubleTap {
                    setLatched(false)
                    triggerReleased()
                }
            } else if model.hotkeyMode == .toggle {
                toggleTap(heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            } else if model.isDelayedTrigger {
                delayedDoubleTap(heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            }
        case .combined:
            if state.fnStartedRun {
                state.fnStartedRun = false
                cancelRequested()
            }
        }
    }

    private mutating func delayedDoubleTap(heldFor: TimeInterval, completesDoubleTap: Bool) {
        let wasArmed = state.armed
        state.armed = false
        guard state.app == .idle || state.app == .error else { return }
        if completesDoubleTap {
            if wasArmed, state.typingInSyrup == false {
                triggerPressed(byFn: true)
                setLatched(state.app.isRecording)
            }
        } else {
            state.armed = heldFor < FnKeyGesture.maximumTap
        }
    }

    private mutating func toggleTap(heldFor: TimeInterval, completesDoubleTap: Bool) {
        let wasArmed = state.armed
        state.armed = false
        switch state.app {
        case .recording:
            let canStopRecording = model.trigger == .fn || state.fnStartedToggleRun
            if canStopRecording, heldFor < FnShortcutModel.toggleMaximumTap { triggerPressed(byFn: true) }
        case .idle, .error:
            if completesDoubleTap {
                if wasArmed, state.typingInSyrup == false {
                    state.fnStartedToggleRun = true
                    triggerPressed(byFn: true)
                }
            } else {
                state.armed = heldFor < FnKeyGesture.maximumTap
            }
        case .busy:
            break
        }
    }

    // MARK: - AppState

    private func activeRunMode(byFn: Bool) -> HotkeyMode {
        if byFn, model.hotkeyMode != .toggle {
            return .hold
        }
        return model.hotkeyMode
    }

    private func isPreQualified(byFn: Bool) -> Bool {
        byFn && model.isDelayedTrigger && model.hotkeyMode != .toggle
    }

    private mutating func setApp(_ app: FnShortcutModel.App) {
        if app.isRecording == false {
            state.latchedMirror = false
            state.hybridLatchedMirror = false
        }
        state.app = app
        if app.isRecording == false {
            setLatched(false)
            state.fnStartedToggleRun = false
        }
        if app == .idle || app == .error { state.fnStartedRun = false }
    }

    private func command(for event: PipelineEvent) -> PipelineCommand {
        let traits: ActiveRunTraits? = switch state.app {
        case .recording(_, let byFn, let hybridLatched):
            ActiveRunTraits(
                isRevision: false,
                hotkeyMode: activeRunMode(byFn: byFn),
                triggerWorkflowID: nil,
                deliveryCommitted: false,
                isLatched: hybridLatched
            )
        case .busy:
            ActiveRunTraits(
                isRevision: false,
                hotkeyMode: model.hotkeyMode,
                triggerWorkflowID: nil,
                deliveryCommitted: false,
                isLatched: false
            )
        case .idle, .error:
            nil
        }
        return PipelineTransitions.command(for: event, in: state.app.pipeline, run: traits, hasLastResult: false)
    }

    private mutating func triggerPressed(byFn: Bool) {
        guard state.paused == false else { return }
        perform(command(for: .triggerPressed(workflowID: nil)), byFn: byFn)
    }

    private mutating func triggerReleased() {
        guard state.paused == false else { return }
        perform(command(for: .triggerReleased(workflowID: nil)), byFn: false)
    }

    private mutating func cancelRequested() {
        perform(command(for: .cancel), byFn: false)
    }

    private mutating func perform(_ command: PipelineCommand, byFn: Bool) {
        switch command {
        case .ignore, .startRevision, .startDictateAndSend:
            break
        case .startRun:
            setApp(.recording(age: 0, byFn: byFn, hybridLatched: false))
        case .latchOrStopRecording:
            guard case .recording(let age, let startedByFn, _) = state.app else { return }
            if Duration.milliseconds(Int(seconds(age) * 1000)) < FnShortcutModel.minimumHold {
                state.app = .recording(age: age, byFn: startedByFn, hybridLatched: true)
                state.hybridLatchedMirror = true
            } else {
                setApp(.busy)
            }
        case .stopRecording:
            guard case .recording(let age, let startedByFn, _) = state.app else { return }
            let runMode = activeRunMode(byFn: startedByFn)
            let preQualified = isPreQualified(byFn: startedByFn)
            if runMode == .hold, preQualified == false,
               Duration.milliseconds(Int(seconds(age) * 1000)) < FnShortcutModel.minimumHold {
                cancelRequested()
            } else {
                setApp(.busy)
            }
        case .cancelRun:
            setApp(.idle)
        }
    }
}
