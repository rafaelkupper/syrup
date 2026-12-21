import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

@MainActor
struct RebindableCancelShortcutTests {
    @Test func cancelDictationNameIsUnassignedAndTreatsLegacyBareEscapeAsDefault() {
        #expect(KeyboardShortcuts.Name.cancelDictation.defaultShortcut == nil)

        #expect(HotkeyController.customCancelShortcut(reading: { _ in nil }) == nil)
        #expect(HotkeyController.cancelShortcutLabel(reading: { _ in nil }) == "Esc")

        let legacyEscape = KeyboardShortcuts.Shortcut(.escape)
        #expect(HotkeyController.customCancelShortcut(reading: { _ in legacyEscape }) == nil)
        #expect(HotkeyController.customCancelShortcutDescription(for: legacyEscape) == nil)
        #expect(HotkeyController.cancelShortcutLabel(reading: { _ in legacyEscape }) == "Esc")

        let custom = KeyboardShortcuts.Shortcut(.period, modifiers: [.command])
        #expect(HotkeyController.customCancelShortcut(reading: { _ in custom }) == custom)
        #expect(HotkeyController.customCancelShortcutDescription(for: custom) == custom.description)
        #expect(HotkeyController.cancelShortcutLabel(reading: { _ in custom }) == custom.description)
    }

    @Test func defaultUnsetCancelUsesScopedEscapeMonitorAndPreservesDoublePressGuard() async {
        let escapeMonitor = SpyEscapeKeyMonitor()
        let carbon = SpyCarbonCallbacks()
        let registration = SystemHotkeyRegistration(
            escapeMonitor: escapeMonitor,
            customCancelShortcutProvider: { nil },
            registerCarbonKeyDown: carbon.registerKeyDown,
            registerCarbonKeyUp: carbon.registerKeyUp,
            removeCarbonHandlers: carbon.removeHandlers,
            migrateLegacyEscapeDefault: false
        )

        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelHintCueSpy()
        let state = AppState.fixture(
            settings: makeTestSettings(),
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.success("ok")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            errorResetDelayNanoseconds: 0,
            feedbackFlashDurationNanoseconds: 0,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )
        let controller = HotkeyController(
            appState: state,
            registration: registration,
            cancelShortcutDescriptionProvider: { nil }
        )
        state.install(controller)

        // Idle: Escape monitor is NOT installed and no custom Carbon cancel handler exists.
        #expect(escapeMonitor.isRunning == false)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)

        // Active recording under 30s: Escape monitor IS installed; custom Carbon cancel is NOT.
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        #expect(escapeMonitor.isRunning == true)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
        #expect(cue.cancelShortcutLabels.last == .some(nil))

        // Escape under 30s cancels immediately and tears down Escape monitor.
        clock.advance(by: .seconds(10))
        escapeMonitor.simulatePress()
        await eventually { state.pipelineState == .idle }
        #expect(escapeMonitor.isRunning == false)
        await state.waitForPendingWork()

        // Active recording >= 30s: first Escape arms confirmation, second Escape cancels.
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        #expect(escapeMonitor.isRunning == true)
        clock.advance(by: .seconds(31))

        escapeMonitor.simulatePress()
        await eventually { state.isConfirmingCancel == true }
        #expect(state.pipelineState == .recording)
        #expect(escapeMonitor.isRunning == true)

        clock.advance(by: .seconds(1))
        escapeMonitor.simulatePress()
        await eventually { state.pipelineState == .idle }
        #expect(state.isConfirmingCancel == false)
        #expect(escapeMonitor.isRunning == false)
        await state.waitForPendingWork()
    }

    @Test func customCancelShortcutSkipsEscapeMonitorRoutesThroughDoublePressGuardAndDetachesWhenIdleOrPaused() async {
        let custom = KeyboardShortcuts.Shortcut(.period, modifiers: [.command])
        var activeCustomShortcut: KeyboardShortcuts.Shortcut? = custom
        let escapeMonitor = SpyEscapeKeyMonitor()
        let carbon = SpyCarbonCallbacks()
        let registration = SystemHotkeyRegistration(
            escapeMonitor: escapeMonitor,
            customCancelShortcutProvider: { activeCustomShortcut },
            registerCarbonKeyDown: carbon.registerKeyDown,
            registerCarbonKeyUp: carbon.registerKeyUp,
            removeCarbonHandlers: carbon.removeHandlers,
            migrateLegacyEscapeDefault: false
        )

        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let cue = CancelHintCueSpy()
        let state = AppState.fixture(
            settings: makeTestSettings(),
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.success("ok")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            errorResetDelayNanoseconds: 0,
            feedbackFlashDurationNanoseconds: 0,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )
        let controller = HotkeyController(
            appState: state,
            registration: registration,
            cancelShortcutDescriptionProvider: { activeCustomShortcut?.description }
        )
        state.install(controller)

        // Idle: neither Escape monitor nor custom Carbon cancel shortcut is registered.
        #expect(escapeMonitor.isRunning == false)
        #expect(escapeMonitor.startCount == 0)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
        #expect(state.customCancelShortcutLabel == custom.description)
        #expect(cue.cancelShortcutLabels.last == custom.description)

        // Recording starts: custom Carbon shortcut IS registered; Escape monitor is NEVER started!
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        #expect(escapeMonitor.isRunning == false)
        #expect(escapeMonitor.startCount == 0)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == true)

        // >= 30s double-press confirmation guard works identically with custom Cancel shortcut.
        clock.advance(by: .seconds(32))
        carbon.fireKeyDown(.cancelDictation)
        await eventually { state.isConfirmingCancel == true }
        #expect(state.pipelineState == .recording)

        clock.advance(by: .seconds(1))
        carbon.fireKeyDown(.cancelDictation)
        await eventually { state.pipelineState == .idle }
        #expect(state.isConfirmingCancel == false)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
        #expect(escapeMonitor.startCount == 0)
        await state.waitForPendingWork()

        // Pausing detaches custom Carbon cancel shortcut and cancels active run.
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == true)
        state.isHotkeyPaused = true
        #expect(state.pipelineState == .idle)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
        #expect(escapeMonitor.isRunning == false)
        state.isHotkeyPaused = false
        await state.waitForPendingWork()

        // Clearing custom shortcut back to nil switches seamlessly back to Escape monitor on next run.
        activeCustomShortcut = nil
        state.refreshWorkflowHotkeys()
        #expect(state.customCancelShortcutLabel == nil)
        #expect(cue.cancelShortcutLabels.last == .some(nil))
        #expect(escapeMonitor.isRunning == false)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)

        state.triggerPressed()
        await eventually { recorder.startCount == 3 }
        #expect(escapeMonitor.isRunning == true)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)

        // Setting a custom shortcut mid-run immediately tears down Escape monitor and installs Carbon shortcut.
        activeCustomShortcut = custom
        state.refreshWorkflowHotkeys()
        #expect(escapeMonitor.isRunning == false)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == true)
        #expect(state.customCancelShortcutLabel == custom.description)

        state.cancelRequested()
        await state.waitForPendingWork()
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
        #expect(escapeMonitor.isRunning == false)

        // Refreshing while idle after a recorder save removes any registered custom Carbon handler immediately.
        let removalsBefore = carbon.removalCount(for: .cancelDictation)
        state.refreshWorkflowHotkeys()
        #expect(carbon.removalCount(for: .cancelDictation) == removalsBefore + 1)
        #expect(carbon.activeKeyDownNames.contains(.cancelDictation) == false)
    }

    @Test func recordingCueCaptionReflectsCustomCancelShortcutAndFallsBackToEsc() {
        // Default / nil / blank / "Esc" / "⎋" all preserve exact Esc copy.
        for fallback: String? in [nil, "", "   ", "Esc", "⎋"] {
            #expect(RecordingCueCaption.text(
                phase: .recording(caption: "Polish"), isOutputPreview: false,
                confirmsCancel: false, recordingFor: 6, cancelShortcut: fallback
            ) == "esc to cancel")
            #expect(RecordingCueCaption.text(
                phase: .recording(caption: "Polish"), isOutputPreview: false,
                confirmsCancel: false, recordingFor: 30, cancelShortcut: fallback
            ) == "Esc twice to cancel")
            #expect(RecordingCueCaption.text(
                phase: .recording(caption: "Polish"), isOutputPreview: false,
                confirmsCancel: true, recordingFor: 35, cancelShortcut: fallback
            ) == "Press Esc again to cancel")
        }

        // Custom shortcut description drives all three recording cue hints.
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"), isOutputPreview: false,
            confirmsCancel: false, recordingFor: 4, cancelShortcut: "⌘."
        ) == "Polish")
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"), isOutputPreview: false,
            confirmsCancel: false, recordingFor: 6, cancelShortcut: "⌘."
        ) == "⌘. to cancel")
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"), isOutputPreview: false,
            confirmsCancel: false, recordingFor: 30, cancelShortcut: "⌘."
        ) == "⌘. twice to cancel")
        #expect(RecordingCueCaption.text(
            phase: .recording(caption: "Polish"), isOutputPreview: false,
            confirmsCancel: true, recordingFor: 35, cancelShortcut: "⌘."
        ) == "Press ⌘. again to cancel")
        #expect(RecordingCueCaption.text(
            phase: .processing, isOutputPreview: true,
            confirmsCancel: false, recordingFor: 35, cancelShortcut: "⌘."
        ) == RecordingCueCaption.outputPreview)
    }

    @Test func recordingCueControllerUpdatesCancelShortcutLabelWithoutDisturbingRunState() {
        let model = RecordingCueModel()
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        model.phase = .recording(caption: "Mail")
        model.transcript = "draft text"
        model.level = 0.5
        model.recordingStartedAt = startedAt

        let controller = RecordingCueController(model: model)
        controller.setCancelShortcutLabel("⌃C")
        #expect(model.cancelShortcutLabel == "⌃C")
        #expect(model.transcript == "draft text")
        #expect(model.level == 0.5)
        #expect(model.recordingStartedAt == startedAt)

        controller.setCancelShortcutLabel(nil)
        #expect(model.cancelShortcutLabel == nil)
    }

    @Test func dictationCancelCaptionCopyExplainsDefaultAndCustomStates() {
        let defaultCopy = HotkeySettingsCopy.cancelCaption(hasCustomShortcut: false)
        let customCopy = HotkeySettingsCopy.cancelCaption(hasCustomShortcut: true)
        #expect(defaultCopy.contains("Esc"))
        #expect(customCopy.contains("Clear to return to Esc"))
    }
}

@MainActor
private final class SpyEscapeKeyMonitor: EscapeKeyMonitoring {
    private(set) var isRunning = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: (() -> Void)?

    func start(onPress: @escaping () -> Void) {
        startCount += 1
        handler = onPress
        isRunning = true
    }

    func stop() {
        stopCount += 1
        handler = nil
        isRunning = false
    }

    func simulatePress() {
        guard isRunning else { return }
        handler?()
    }
}

@MainActor
private final class SpyCarbonCallbacks {
    private(set) var activeKeyDownNames: Set<KeyboardShortcuts.Name> = []
    private var keyDownHandlers: [KeyboardShortcuts.Name: () -> Void] = [:]
    private var removals: [KeyboardShortcuts.Name: Int] = [:]

    func registerKeyDown(_ name: KeyboardShortcuts.Name, _ action: @escaping () -> Void) {
        activeKeyDownNames.insert(name)
        keyDownHandlers[name] = action
    }

    func registerKeyUp(_ name: KeyboardShortcuts.Name, _ action: @escaping () -> Void) {}

    func removeHandlers(_ name: KeyboardShortcuts.Name) {
        activeKeyDownNames.remove(name)
        keyDownHandlers[name] = nil
        removals[name, default: 0] += 1
    }

    func fireKeyDown(_ name: KeyboardShortcuts.Name) {
        guard activeKeyDownNames.contains(name) else { return }
        keyDownHandlers[name]?()
    }

    func removalCount(for name: KeyboardShortcuts.Name) -> Int {
        removals[name, default: 0]
    }
}

@MainActor
private final class CancelHintCueSpy: RecordingCuePresenting {
    private(set) var cancelShortcutLabels: [String?] = []

    func apply(_ state: RecordingCueState) {}
    func updateLevel(_ level: Double) {}
    func updateTranscript(_ text: String) {}
    func setCancelShortcutLabel(_ label: String?) {
        cancelShortcutLabels.append(label)
    }
}
