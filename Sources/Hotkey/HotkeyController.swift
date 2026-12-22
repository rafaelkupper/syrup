import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let dictate = Self(
        "dictate",
        default: .init(.backtick, modifiers: [.option])
    )

    static let dictateAndSend = Self("dictateAndSend")

    static let revise = Self(
        "revise",
        default: .init(.backtick, modifiers: [.option, .shift])
    )

    static let pasteLast = Self("pasteLast")

    static let switchWorkflow = Self("switchWorkflow")

    static let cancelDictation = Self("cancelDictation")

    static func dictateWorkflow(_ id: UUID) -> Self {
        Self("dictateWorkflow-\(id.uuidString)")
    }
}

@MainActor
protocol HotkeyRegistering {
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void)
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void)
    func enable(_ name: KeyboardShortcuts.Name)
    func disable(_ name: KeyboardShortcuts.Name)
}

final class SystemHotkeyRegistration: HotkeyRegistering {
    private var keyDownActions: [KeyboardShortcuts.Name: () -> Void] = [:]
    private var keyUpActions: [KeyboardShortcuts.Name: () -> Void] = [:]
    private let escapeMonitor: any EscapeKeyMonitoring
    private let customCancelShortcutProvider: () -> KeyboardShortcuts.Shortcut?
    private let registerCarbonKeyDown: (KeyboardShortcuts.Name, @escaping () -> Void) -> Void
    private let registerCarbonKeyUp: (KeyboardShortcuts.Name, @escaping () -> Void) -> Void
    private let removeCarbonHandlers: (KeyboardShortcuts.Name) -> Void

    init(
        escapeMonitor: any EscapeKeyMonitoring = CarbonEscapeKeyMonitor(),
        customCancelShortcutProvider: @escaping () -> KeyboardShortcuts.Shortcut? = {
            HotkeyController.customCancelShortcut()
        },
        registerCarbonKeyDown: @escaping (KeyboardShortcuts.Name, @escaping () -> Void) -> Void = { name, action in
            KeyboardShortcuts.onKeyDown(for: name, action: action)
        },
        registerCarbonKeyUp: @escaping (KeyboardShortcuts.Name, @escaping () -> Void) -> Void = { name, action in
            KeyboardShortcuts.onKeyUp(for: name, action: action)
        },
        removeCarbonHandlers: @escaping (KeyboardShortcuts.Name) -> Void = { name in
            KeyboardShortcuts.removeHandler(for: name)
        },
        migrateLegacyEscapeDefault: Bool = true
    ) {
        self.escapeMonitor = escapeMonitor
        self.customCancelShortcutProvider = customCancelShortcutProvider
        self.registerCarbonKeyDown = registerCarbonKeyDown
        self.registerCarbonKeyUp = registerCarbonKeyUp
        self.removeCarbonHandlers = removeCarbonHandlers
        if migrateLegacyEscapeDefault,
           KeyboardShortcuts.getShortcut(for: .cancelDictation) == .init(.escape) {
            KeyboardShortcuts.setShortcut(nil, for: .cancelDictation)
        }
    }

    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {
        keyDownActions[name] = action
    }
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {
        keyUpActions[name] = action
    }
    func enable(_ name: KeyboardShortcuts.Name) {
        if name == .cancelDictation {
            removeCarbonHandlers(.cancelDictation)
            if customCancelShortcutProvider() != nil {
                escapeMonitor.stop()
                if let action = keyDownActions[.cancelDictation] {
                    registerCarbonKeyDown(.cancelDictation, action)
                }
            } else {
                if let action = keyDownActions[.cancelDictation] {
                    escapeMonitor.start(onPress: action)
                }
            }
            return
        }
        removeCarbonHandlers(name)
        if let action = keyDownActions[name] { registerCarbonKeyDown(name, action) }
        if let action = keyUpActions[name] { registerCarbonKeyUp(name, action) }
    }
    func disable(_ name: KeyboardShortcuts.Name) {
        if name == .cancelDictation {
            escapeMonitor.stop()
        }
        removeCarbonHandlers(name)
    }
}

@MainActor
final class HotkeyController {
    private static let fnToggleMaximumTap: TimeInterval = 0.5
    private var isCancelShortcutEnabled = false
    private var isListening = false
    private let registration: any HotkeyRegistering
    private var registeredWorkflowIDs: Set<UUID> = []
    private weak var appState: AppState?
    private let fnKeyMonitor: FnKeyMonitor
    private let isTypingInSyrup: () -> Bool
    private let cancelShortcutDescriptionProvider: () -> String?
    private var activeModifierTrigger: ModifierTrigger = .off
    private var isFnKeyEnabled: Bool { activeModifierTrigger != .off }
    private var isDelayedHoldTrigger: Bool {
        activeModifierTrigger == .rightCommand || activeModifierTrigger == .rightOption
    }
    /// The modifier press started the run and is still held: releasing stops it, and combining with
    /// another key cancels it. Ends with the run (`pipelineStateChanged`).
    private var fnStartedRun = false
    /// A double-tap in hold or hybrid mode keeps recording after release, until the next double-tap.
    /// Ends with the recording.
    private var isFnLatched = false {
        didSet { appState?.activeModifierLatchTrigger = isFnLatched ? activeModifierTrigger : nil }
    }
    /// A toggle-mode recording that Fn's double-tap started. Ends with the recording.
    private var fnStartedToggleRun = false
    /// The first tap of a possible double-tap landed while nothing was running.
    private var isFnDoubleTapArmed = false
    /// Arbitrates left-clicks on interactive recording cue buttons while Right ⌘ / Right ⌥ is held.
    private var cueClickArbitrator = CueLeftClickArbitrator()

    init(
        appState: AppState,
        registration: any HotkeyRegistering = SystemHotkeyRegistration(),
        fnKeyMonitor: FnKeyMonitor = FnKeyMonitor(),
        isTypingInSyrup: @escaping () -> Bool = { NSApp.isActive && NSApp.keyWindow?.firstResponder is NSText },
        cancelShortcutDescriptionProvider: @escaping () -> String? = {
            HotkeyController.customCancelShortcut()?.description
        }
    ) {
        self.appState = appState
        self.registration = registration
        self.fnKeyMonitor = fnKeyMonitor
        self.isTypingInSyrup = isTypingInSyrup
        self.cancelShortcutDescriptionProvider = cancelShortcutDescriptionProvider

        fnKeyMonitor.onEvent = { [weak self] event in
            self?.handleFnKey(event)
        }
        fnKeyMonitor.mouseFilterForPoll = { [weak self] leftDownCount in
            self?.mouseFilterForPoll(leftDownCount: leftDownCount) ?? .allButtons
        }

        // Each press is timed here, before the hop and the setup that follows it.
        registration.onKeyDown(for: .dictate) { [weak self] in
            let pressedAt = self?.now
            Task { @MainActor in
                self?.handleDictatePress(at: pressedAt)
            }
        }

        registration.onKeyUp(for: .dictate) { [weak appState] in
            Task { @MainActor in
                appState?.triggerReleased()
            }
        }

        registration.onKeyDown(for: .dictateAndSend) { [weak self] in
            let pressedAt = self?.now
            Task { @MainActor in
                self?.handleDictateAndSendPress(at: pressedAt)
            }
        }

        registration.onKeyUp(for: .dictateAndSend) { [weak appState] in
            Task { @MainActor in
                appState?.dictateAndSendTriggerReleased()
            }
        }

        registration.onKeyDown(for: .revise) { [weak self] in
            let pressedAt = self?.now
            Task { @MainActor in
                self?.handleRevisePress(at: pressedAt)
            }
        }

        registration.onKeyUp(for: .revise) { [weak appState] in
            Task { @MainActor in
                appState?.revisionTriggerReleased()
            }
        }

        registration.onKeyDown(for: .pasteLast) { [weak self] in
            Task { @MainActor in
                await self?.handlePasteLastPress()
            }
        }

        registration.onKeyDown(for: .switchWorkflow) { [weak self] in
            Task { @MainActor in
                self?.handleSwitchWorkflowPress()
            }
        }

        registration.onKeyDown(for: .cancelDictation) { [weak appState] in
            Task { @MainActor in
                appState?.escapePressed()
            }
        }

        registration.disable(.cancelDictation)
        setListening(appState.isHotkeyPaused == false)
    }

    /// Whether the person assigned a shortcut to this workflow. Shortcut storage stays behind this type.
    static func hasShortcut(forWorkflow id: UUID) -> Bool {
        KeyboardShortcuts.getShortcut(for: .dictateWorkflow(id)) != nil
    }

    /// Returns the user's custom Cancel shortcut, or `nil` when using the default Escape key.
    /// Legacy builds persisted bare Escape as a default; treat bare Escape as default/unset.
    static func customCancelShortcut(
        reading: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = KeyboardShortcuts.getShortcut(for:)
    ) -> KeyboardShortcuts.Shortcut? {
        guard let shortcut = reading(.cancelDictation),
              shortcut != .init(.escape) else {
            return nil
        }
        return shortcut
    }

    /// Active Cancel shortcut display label (`"Esc"` when default, or the custom shortcut description).
    static func cancelShortcutLabel(
        reading: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = KeyboardShortcuts.getShortcut(for:)
    ) -> String {
        customCancelShortcut(reading: reading)?.description ?? "Esc"
    }

    var customCancelShortcutDescription: String? {
        cancelShortcutDescriptionProvider()
    }

    /// Re-applies the active Cancel binding (scoped Escape vs custom Carbon shortcut) and ensures
    /// a shortcut just recorded while idle or paused is immediately unregistered until a run starts.
    func refreshCancelShortcut() {
        if isListening && isCancelShortcutEnabled {
            registration.enable(.cancelDictation)
        } else {
            registration.disable(.cancelDictation)
        }
    }

    func rebuildWorkflowShortcuts(workflowIDs: [UUID]) {
        let nextIDs = Set(workflowIDs)
        let removedIDs = registeredWorkflowIDs.subtracting(nextIDs)
        let addedIDs = nextIDs.subtracting(registeredWorkflowIDs)

        for id in removedIDs {
            registration.disable(.dictateWorkflow(id))
        }

        for id in addedIDs {
            let name = KeyboardShortcuts.Name.dictateWorkflow(id)
            registration.onKeyDown(for: name) { [weak self] in
                let pressedAt = self?.now
                Task { @MainActor in
                    guard self?.registeredWorkflowIDs.contains(id) == true else { return }
                    self?.handleWorkflowPress(id, at: pressedAt)
                }
            }
            registration.onKeyUp(for: name) { [weak self] in
                Task { @MainActor in
                    guard self?.registeredWorkflowIDs.contains(id) == true else { return }
                    self?.handleWorkflowRelease(id)
                }
            }
            if isListening { registration.enable(name) } else { registration.disable(name) }
        }

        registeredWorkflowIDs = nextIDs
        setListening(isListening)
    }

    private var now: ContinuousClock.Instant? { appState?.recordingClock.now }

    private func handleDictatePress(at pressedAt: ContinuousClock.Instant?) {
        suppressModifierForCarbonShortcut()
        appState?.triggerPressed(pressedAt: pressedAt)
    }

    private func handleDictateAndSendPress(at pressedAt: ContinuousClock.Instant?) {
        suppressModifierForCarbonShortcut()
        appState?.dictateAndSendTriggerPressed(pressedAt: pressedAt)
    }

    private func handleRevisePress(at pressedAt: ContinuousClock.Instant?) {
        suppressModifierForCarbonShortcut()
        appState?.revisionTriggerPressed(pressedAt: pressedAt)
    }

    private func handlePasteLastPress() async {
        suppressModifierForCarbonShortcut()
        await appState?.pasteLastResult()
    }

    private func handleSwitchWorkflowPress() {
        // Gate eligibility BEFORE suppressing the modifier so pressing the switcher shortcut
        // while a Right-⌘ / Right-⌥ dictation is active never cancels the active recording.
        guard let appState, appState.canToggleWorkflowSwitcher else { return }
        suppressModifierForCarbonShortcut()
        appState.toggleWorkflowSwitcher()
    }

    private func handleWorkflowPress(_ id: UUID, at pressedAt: ContinuousClock.Instant?) {
        suppressModifierForCarbonShortcut()
        appState?.triggerPressed(workflowID: id, pressedAt: pressedAt)
    }

    private func handleWorkflowRelease(_ id: UUID) {
        appState?.triggerReleased(workflowID: id)
    }

    private var delayedModifierOwnsCapturingRun: Bool {
        guard isDelayedHoldTrigger,
              fnStartedRun,
              let appState,
              appState.pipelineState == .recording,
              appState.activeRun?.recordingPhase == .capturing
        else { return false }
        return true
    }

    private func mouseFilterForPoll(leftDownCount: UInt32) -> ModifierMouseFilter {
        guard delayedModifierOwnsCapturingRun, let appState else { return .allButtons }
        let ignoreLeft = cueClickArbitrator.shouldIgnoreLeftMouse(
            leftDownCount: leftDownCount,
            isPointerOverControl: { appState.isPointerOverInteractiveRecordingCueControl() }
        )
        return ignoreLeft ? .ignoreLeftClick : .allButtons
    }

    /// Claims the current HID left-mouse-down count when AppKit `mouseDown` lands on an
    /// interactive recording cue control during a Right ⌘ / Right ⌥ hold.
    func notifyCueControlPressBegan() {
        guard delayedModifierOwnsCapturingRun else { return }
        cueClickArbitrator.claimClick(leftDownCount: fnKeyMonitor.currentLeftMouseDownCount())
    }

    /// Retires modifier ownership when Finish or Cancel is triggered from the interactive cue,
    /// suppressing any still-held physical modifier until physical up without cancelling the run.
    func retireModifierGestureForCueAction() {
        fnKeyMonitor.suppressCurrentPress()
        fnStartedRun = false
        isFnLatched = false
        fnStartedToggleRun = false
        isFnDoubleTapArmed = false
    }

    private func suppressModifierForCarbonShortcut() {
        fnKeyMonitor.suppressCurrentPress()
        isFnDoubleTapArmed = false
        if fnStartedRun,
           let appState,
           appState.pipelineState == .recording,
           appState.activeRun?.recordingPhase == .capturing {
            appState.cancelRequested()
        }
    }

    func setListening(_ listening: Bool) {
        if listening, isListening { return }
        isListening = listening
        let names: [KeyboardShortcuts.Name] = [.dictate, .dictateAndSend, .revise, .pasteLast, .switchWorkflow]
            + registeredWorkflowIDs.map { .dictateWorkflow($0) }
        for name in names {
            if listening { registration.enable(name) } else { registration.disable(name) }
        }
        if listening && isCancelShortcutEnabled {
            registration.enable(.cancelDictation)
        } else {
            registration.disable(.cancelDictation)
        }
        updateFnKeyMonitor()
    }

    func setModifierTrigger(_ trigger: ModifierTrigger) {
        guard trigger != activeModifierTrigger else { return }
        if activeModifierTrigger != .off {
            activeModifierTrigger = .off
            updateFnKeyMonitor()
        }
        activeModifierTrigger = trigger
        fnKeyMonitor.setTargetTrigger(trigger)
        updateFnKeyMonitor()
    }

    func setFnKeyEnabled(_ isEnabled: Bool) {
        setModifierTrigger(isEnabled ? .fn : .off)
    }

    private func updateFnKeyMonitor() {
        if isFnKeyEnabled, isListening {
            fnKeyMonitor.start()
        } else {
            fnKeyMonitor.stop()
            let fnHoldsRecording = fnStartedRun || isFnLatched || fnStartedToggleRun
            fnStartedRun = false
            isFnLatched = false
            fnStartedToggleRun = false
            isFnDoubleTapArmed = false
            // Fn could no longer stop a recording it started, so it must not keep the microphone
            // open. A recording already stopping, or a run past recording, finishes as it would.
            if fnHoldsRecording, let appState, appState.pipelineState == .recording,
               appState.activeRun?.recordingPhase == .capturing {
                appState.cancelRequested()
            }
        }
    }

    /// Called by `AppState` on every pipeline change. Esc is attached while a run can be cancelled.
    /// Fn's flags end with the run Fn started, before any later run can begin, so Fn never stops or
    /// cancels a run it did not start: every run starts from idle or error. Fn's press flag lasts
    /// until then, so Fn with another key still cancels its run while it is transcribed or transformed.
    func pipelineStateChanged() {
        guard let state = appState?.pipelineState else { return }
        setCancelShortcutEnabled(state.allowsCancelShortcut)
        if state != .recording {
            isFnLatched = false
            fnStartedToggleRun = false
        }
        if state.acceptsNewRun {
            fnStartedRun = false
        }
    }

    private func handleFnKey(_ event: FnKeyEvent) {
        guard let appState else { return }
        if isFnLatched, appState.pipelineState != .recording {
            isFnLatched = false
        }
        switch event {
        case .pressed:
            // Delayed triggers wait for .holdQualified; toggle mode acts on release so chords never start a run.
            guard activeModifierTrigger == .fn,
                  appState.settings.hotkeyMode != .toggle,
                  isFnLatched == false,
                  isTypingInSyrup() == false,
                  appState.pipelineState.acceptsNewRun
            else { return }
            fnStartedRun = true
            appState.triggerPressed(runMode: .hold)
        case .holdQualified:
            guard isDelayedHoldTrigger,
                  appState.settings.hotkeyMode != .toggle,
                  isFnLatched == false,
                  isTypingInSyrup() == false,
                  appState.pipelineState.acceptsNewRun
            else { return }
            let pressedAt = now
            appState.dismissWorkflowSwitcher()
            var context = appState.resolvedWorkflow()
            guard context.possibleInputs.contains(.voice) else { return }
            context.recordsOnly = true
            isFnDoubleTapArmed = false
            fnStartedRun = true
            cueClickArbitrator.seed(leftDownCount: fnKeyMonitor.currentLeftMouseDownCount())
            appState.triggerPressed(
                runMode: .hold, preQualifiedModifierHold: true, pressedAt: pressedAt, context: context
            )
        case .released(let heldFor, let completesDoubleTap):
            if fnStartedRun {
                fnStartedRun = false
                if completesDoubleTap {
                    // Only a recording can be kept open; the shortcut or Esc may have ended it.
                    isFnLatched = appState.pipelineState == .recording
                } else {
                    appState.triggerReleased()
                }
            } else if isFnLatched {
                if completesDoubleTap {
                    isFnLatched = false
                    appState.triggerReleased()
                }
            } else if appState.settings.hotkeyMode == .toggle {
                handleFnToggleTap(appState, heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            } else if isDelayedHoldTrigger {
                handleDelayedModifierDoubleTap(appState, heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            }
        case .combined:
            if fnStartedRun {
                fnStartedRun = false
                appState.cancelRequested()
            }
        }
    }

    /// Double-tap on Right ⌘ / Right ⌥ in hold or hybrid mode latches hands-free recording (or runs a
    /// selection workflow once without latching), while a single tap only arms the double-tap.
    private func handleDelayedModifierDoubleTap(
        _ appState: AppState,
        heldFor: TimeInterval,
        completesDoubleTap: Bool
    ) {
        let wasArmed = isFnDoubleTapArmed
        isFnDoubleTapArmed = false
        guard appState.pipelineState.acceptsNewRun else { return }
        if completesDoubleTap {
            if wasArmed, isTypingInSyrup() == false {
                appState.triggerPressed(runMode: .hold, preQualifiedModifierHold: true)
                isFnLatched = appState.pipelineState == .recording
            }
        } else {
            isFnDoubleTapArmed = heldFor < FnKeyGesture.maximumTap
        }
    }

    /// A double-tap starts and a single tap stops, so a stray tap can never start a recording.
    private func handleFnToggleTap(_ appState: AppState, heldFor: TimeInterval, completesDoubleTap: Bool) {
        let wasArmed = isFnDoubleTapArmed
        isFnDoubleTapArmed = false
        switch appState.pipelineState {
        case .recording:
            let canStopRecording = activeModifierTrigger == .fn || fnStartedToggleRun
            if canStopRecording, heldFor < Self.fnToggleMaximumTap {
                appState.triggerPressed()
            }
        case .idle, .error:
            // Without the arming check, a double-tap meant to stop would start a new recording once the result landed.
            if completesDoubleTap {
                if wasArmed, isTypingInSyrup() == false {
                    // Cleared again by `pipelineStateChanged` if the run does not record.
                    fnStartedToggleRun = true
                    appState.triggerPressed()
                }
            } else {
                isFnDoubleTapArmed = heldFor < FnKeyGesture.maximumTap
            }
        case .transcribing, .translating:
            // A stray tap must not cancel a result that is on its way.
            break
        }
    }

    func setCancelShortcutEnabled(_ isEnabled: Bool) {
        guard isEnabled != isCancelShortcutEnabled else { return }

        isCancelShortcutEnabled = isEnabled
        if isEnabled && isListening {
            registration.enable(.cancelDictation)
        } else {
            registration.disable(.cancelDictation)
        }
    }
}
