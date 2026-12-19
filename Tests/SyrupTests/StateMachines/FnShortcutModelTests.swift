import Testing
@testable import Syrup

/// Model checking of standalone modifier triggers (`Fn`, `Right ⌘`) and the dictate shortcut across
/// hold, toggle, and hybrid modes, against the rule AGENTS.md sets for shortcuts: a recording must
/// never be left running because the key that would end it can no longer be seen.
struct FnShortcutModelTests {
    typealias Model = FnShortcutModel

    static let configurations: [Model] = [ModifierTrigger.fn, .rightCommand].flatMap { trigger in
        HotkeyMode.allCases.map { Model(hotkeyMode: $0, trigger: trigger) }
    }

    @MainActor @Test func theModelUsesTheAppsMinimumHold() {
        #expect(Model.minimumHold == AppState.minimumHold)
    }

    @Test(arguments: configurations)
    func theFnKeyCanAlwaysEndARecordingItStarted(model: Model) {
        let checker = ModelChecker(model)
        print("FnShortcutModel \(model.testDescription): \(checker.stateCount) states, \(checker.transitionCount) transitions")
        // Finding F1 (2026-11-14, fixed 2026-11-15): turning the modifier option off left an ordinary
        // hold, or a toggle run the modifier started, recording with no modifier way to end it.
        checker.expect("a recording the modifier started ends with the modifier, time, and completions alone",
                       canAlwaysReach: { state in
                           if case .recording(_, byFn: true, _) = state.app { return false }
                           return true
                       },
                       using: { $0.isFnOrTime || $0.isCompletion })
    }

    @Test(arguments: configurations)
    func everyReachableStateKeepsTheShortcutRules(model: Model) {
        let checker = ModelChecker(model)
        checker.expect("nothing records while shortcuts are paused", holdsIn: { state in
            state.paused == false || state.app.isRecording == false
        })
        // Finding F2 (2026-11-14, fixed 2026-11-15): Home shows a modifier latch only while a latched run records.
        checker.expect("Home shows a latch only while a latched run records", holdsIn: { state in
            state.latchedMirror == false || (state.latched && state.app.isRecording)
        })
        checker.expect("Home shows a hybrid latch only while a Carbon hybrid run is latched", holdsIn: { state in
            if case .recording(_, byFn: false, hybridLatched: true) = state.app {
                return state.hybridLatchedMirror
            }
            return state.hybridLatchedMirror == false
        })
        checker.expect("the modifier latch never outlives its run", holdsIn: { state in
            state.latched == false || state.app.isRecording
        })
        checker.expect("modifier flags belong only to a run the modifier started, and end with it", holdsIn: { state in
            switch state.app {
            case .idle, .error:
                state.fnStartedRun == false && state.latched == false && state.fnStartedToggleRun == false
            case .busy:
                state.latched == false && state.fnStartedToggleRun == false
            case .recording(_, let byFn, _):
                byFn || (state.fnStartedRun == false && state.latched == false && state.fnStartedToggleRun == false)
            }
        })
        checker.expect("idle is always reachable", canAlwaysReach: { $0.app == .idle })
    }

    @Test(arguments: configurations)
    func everyStepKeepsTheShortcutRules(model: Model) {
        let checker = ModelChecker(model)
        checker.expect("the modifier never starts a recording while typing in Syrup", holdsOnEveryStep: { from, action, to in
            guard from.typingInSyrup, from.app.isRecording == false, case .recording(_, byFn: true, _) = to.app else { return true }
            return [.dictatePress].contains(action)
        })
        checker.expect("turning the modifier off never touches work in flight or a recording it did not start",
                       holdsOnEveryStep: { from, action, to in
            guard action == .fnOptionOff else { return true }
            switch from.app {
            case .recording(_, byFn: true, _): return to.app == .idle
            default: return to.app == from.app
            }
        })
        if model.isDelayedTrigger {
            checker.expect("Right ⌘ never starts recording on initial key down", holdsOnEveryStep: { from, action, to in
                guard action == .fnDown, from.app.isRecording == false else { return true }
                return to.app.isRecording == false
            })
        }
        if model.hotkeyMode != .toggle {
            checker.expect("a single short modifier tap never leaves a recording open", holdsOnEveryStep: { from, action, to in
                guard action == .fnUp, case .active(let age, followsTap: false, _) = from.gesture,
                      Double(age) * Model.tick < FnKeyGesture.maximumTap,
                      from.app.isRecording == false || from.fnStartedRun else { return true }
                return to.app.isRecording == false
            })
        } else {
            checker.expect("in toggle mode only an armed double-tap starts a modifier recording", holdsOnEveryStep: { from, action, to in
                guard from.app.isRecording == false, case .recording(_, byFn: true, _) = to.app else { return true }
                return action == .fnUp && from.armed
            })
        }
        checker.expect("cue Finish and cue Cancel retire modifier ownership without leaking flags", holdsOnEveryStep: { _, action, to in
            guard action == .cueFinish || action == .cueCancel else { return true }
            return to.fnStartedRun == false
                && to.latched == false
                && to.latchedMirror == false
                && to.fnStartedToggleRun == false
                && to.armed == false
                && (to.fnHeld == false || to.gesture == .ignoring)
        })
        if model.hotkeyMode != .toggle || model.isDelayedTrigger {
            // Finding F3 (2026-11-14, fixed 2026-11-15) + Right-⌘ toggle ownership:
            // never stop or cancel a recording the Carbon shortcut started.
            checker.expect("modifier never stops or cancels a recording the shortcut started", holdsOnEveryStep: { from, action, to in
                guard case .recording(_, byFn: false, _) = from.app, action.isFnOrTime, action != .tick else { return true }
                return to.app == from.app
            })
        }
    }
}

extension FnShortcutModel: CustomTestStringConvertible {
    var testDescription: String { "\(trigger.rawValue)/\(hotkeyMode)" }
}
