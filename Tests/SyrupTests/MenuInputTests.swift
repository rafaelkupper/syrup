import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct MenuInputTests {
    nonisolated private static let builtIn = AudioInputDevice(id: "built-in", name: "MacBook Pro Microphone", sampleRate: 48_000, channelCount: 1)
    nonisolated private static let usbMic = AudioInputDevice(id: "usb-mic", name: "USB Condenser", sampleRate: 48_000, channelCount: 1)

    // MARK: - MicrophoneChoices

    @Test func microphoneChoicesBeforeFirstScanShowCheckingForSelectedDevice() {
        let withDefault = MicrophoneChoices.choices(devices: nil, selectedID: "")
        #expect(withDefault == [
            MenuChoice(value: "", title: MicrophoneChoices.systemDefaultTitle),
        ])

        let withSelected = MicrophoneChoices.choices(devices: nil, selectedID: "usb-mic")
        #expect(withSelected == [
            MenuChoice(value: "", title: MicrophoneChoices.systemDefaultTitle),
            MenuChoice(value: "usb-mic", title: MicrophoneChoices.checkingTitle),
        ])
    }

    @Test func microphoneChoicesAfterScanShowMissingOrConnectedAndDeduplicate() {
        let missing = MicrophoneChoices.choices(devices: [], selectedID: "usb-mic")
        #expect(missing == [
            MenuChoice(value: "", title: MicrophoneChoices.systemDefaultTitle),
            MenuChoice(value: "usb-mic", title: MicrophoneChoices.missingTitle),
        ])

        let devicesWithDuplicates = [
            AudioInputDevice(id: "", name: "Empty ID", sampleRate: 48_000, channelCount: 1),
            Self.builtIn,
            AudioInputDevice(id: "built-in", name: "Duplicate Name", sampleRate: 48_000, channelCount: 1),
            Self.usbMic,
        ]
        let connected = MicrophoneChoices.choices(devices: devicesWithDuplicates, selectedID: "usb-mic")
        #expect(connected == [
            MenuChoice(value: "", title: MicrophoneChoices.systemDefaultTitle),
            MenuChoice(value: "built-in", title: "MacBook Pro Microphone"),
            MenuChoice(value: "usb-mic", title: "USB Condenser"),
        ])

        let unpluggedSelected = MicrophoneChoices.choices(devices: [Self.builtIn], selectedID: "gone-mic")
        #expect(unpluggedSelected == [
            MenuChoice(value: "", title: MicrophoneChoices.systemDefaultTitle),
            MenuChoice(value: "gone-mic", title: MicrophoneChoices.missingTitle),
            MenuChoice(value: "built-in", title: "MacBook Pro Microphone"),
        ])
    }

    @Test func microphoneChoicesOrderStarredFirstHideExcludedAndDetectAllExcluded() {
        let bt = AudioInputDevice(id: "bt-mic", name: "AirPods", sampleRate: 16_000, channelCount: 1)
        let zero = AudioInputDevice(id: "out-only", name: "Output", sampleRate: 48_000, channelCount: 0)
        var prefs = MicrophonePreferences()
        prefs.star(uid: "unplugged-star", name: "Studio")
        prefs.star(uid: "usb-mic", name: "Old USB")
        prefs.exclude(uid: "bt-mic", name: "AirPods")

        let choices = MicrophoneChoices.choices(
            devices: [Self.builtIn, bt, Self.usbMic],
            selectedID: "",
            preferences: prefs
        )
        #expect(choices == [
            MenuChoice(value: "", title: MicrophoneChoices.starredAutomaticTitle),
            MenuChoice(value: "usb-mic", title: "★ USB Condenser"),
            MenuChoice(value: "built-in", title: "MacBook Pro Microphone"),
        ])
        #expect(MicrophoneChoices.accessibilityLabel(for: choices[1]) == "USB Condenser, starred")
        #expect(MicrophoneChoices.accessibilityLabel(for: choices[2]) == "MacBook Pro Microphone")

        // All connected excluded indicator.
        #expect(MicrophoneChoices.allConnectedExcluded(devices: nil, preferences: prefs) == false)
        #expect(MicrophoneChoices.allConnectedExcluded(devices: [], preferences: prefs) == false)
        #expect(MicrophoneChoices.allConnectedExcluded(devices: [zero], preferences: prefs) == false)
        #expect(MicrophoneChoices.allConnectedExcluded(devices: [Self.builtIn, bt], preferences: prefs) == false)
        #expect(MicrophoneChoices.allConnectedExcluded(devices: [bt, zero], preferences: prefs) == true)
    }

    @Test func microphoneRowsOrderStarredConnectedAndExcludedWithAccessibilityAndButtons() {
        let bt = AudioInputDevice(id: "bt-mic", name: "AirPods Live", sampleRate: 16_000, channelCount: 1)
        var prefs = MicrophonePreferences()
        prefs.star(uid: "usb-mic", name: "Old USB")
        prefs.star(uid: "unplugged-star", name: "Shure MV7")
        prefs.exclude(uid: "bt-mic", name: "Old AirPods")
        prefs.exclude(uid: "unplugged-excl", name: "Continuity Mic")

        let rows = MicrophoneRows.rows(
            devices: [
                AudioInputDevice(id: "", name: "Ignored", sampleRate: 48_000, channelCount: 1),
                Self.builtIn,
                Self.builtIn,
                Self.usbMic,
                bt,
            ],
            preferences: prefs
        )
        #expect(rows == [
            MicrophoneRow(uid: "usb-mic", name: "USB Condenser", isConnected: true, state: .starred(rank: 1, canMoveUp: false, canMoveDown: true)),
            MicrophoneRow(uid: "unplugged-star", name: "Shure MV7", isConnected: false, state: .starred(rank: 2, canMoveUp: true, canMoveDown: false)),
            MicrophoneRow(uid: "built-in", name: "MacBook Pro Microphone", isConnected: true, state: .normal),
            MicrophoneRow(uid: "bt-mic", name: "AirPods Live", isConnected: true, state: .excluded),
            MicrophoneRow(uid: "unplugged-excl", name: "Continuity Mic", isConnected: false, state: .excluded),
        ])

        #expect(rows[0].statusText == nil)
        #expect(rows[0].accessibilityValue == "Starred, priority 1")
        #expect(rows[0].starButtonLabel == "Remove star from USB Condenser")
        #expect(rows[0].moveUpLabel == "Move USB Condenser up")
        #expect(rows[0].moveDownLabel == "Move USB Condenser down")
        #expect(rows[0].excludeButtonLabel == "Exclude USB Condenser")

        #expect(rows[1].statusText == "Not connected")
        #expect(rows[1].accessibilityValue == "Starred, priority 2, not connected")

        #expect(rows[2].accessibilityValue == "")
        #expect(rows[2].starButtonLabel == "Star MacBook Pro Microphone")

        #expect(rows[3].accessibilityValue == "Excluded")
        #expect(rows[3].excludeButtonLabel == "Include AirPods Live")

        #expect(rows[4].statusText == "Not connected")
        #expect(rows[4].accessibilityValue == "Excluded, not connected")

        // Before first scan (devices == nil), remembered entries still render as Not connected.
        let beforeScan = MicrophoneRows.rows(devices: nil, preferences: prefs)
        #expect(beforeScan.map(\.uid) == ["usb-mic", "unplugged-star", "bt-mic", "unplugged-excl"])
        #expect(beforeScan.allSatisfy { $0.isConnected == false })
    }

    // MARK: - ActiveWorkflowBindings visibility & microphone binding

    @Test func activeWorkflowBindingsShowDictationForAllVoiceWorkflowsAndSplitTargetIntensityAndTone() {
        let settings = makeTestSettings()
        let state = makeState(settings: settings)
        let controls = ActiveWorkflowBindings(state: state)

        // Default workflow is Translate (voice + translation).
        #expect(controls.showsDictationLocale == true)
        #expect(controls.showsTranslationOptions == true)
        #expect(controls.showsPolishOptions == false)
        #expect(controls.showsTone == true)

        // All voice templates show Dictation; Target is Translate-only, Intensity is Polish-only, Tone is Translate + Polish.
        for template in WorkflowTemplate.templates() where template.input == .voice {
            settings.addWorkflow(from: template)
            #expect(controls.showsDictationLocale == true, "Expected Dictation for \(template.name)")
            switch template.kind {
            case .translation:
                #expect(controls.showsTranslationOptions == true)
                #expect(controls.showsPolishOptions == false)
                #expect(controls.showsTone == true)
            case .polish:
                #expect(controls.showsTranslationOptions == false)
                #expect(controls.showsPolishOptions == true)
                #expect(controls.showsTone == true)
            case .custom, .transcribeOnly:
                #expect(controls.showsTranslationOptions == false)
                #expect(controls.showsPolishOptions == false)
                #expect(controls.showsTone == false)
            }
        }

        // Selection-input custom workflow hides Dictation, Target, Intensity, and Tone.
        let selectionCustom = Workflow(
            id: UUID(),
            name: "Rewrite Selection",
            kind: .custom(instruction: "Make clearer.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        settings.workflowList = WorkflowList(workflows: [selectionCustom])
        #expect(controls.showsDictationLocale == false)
        #expect(controls.showsTranslationOptions == false)
        #expect(controls.showsPolishOptions == false)
        #expect(controls.showsTone == false)

        // Selection-input Polish workflow hides Dictation and Target, but keeps Intensity and Tone.
        let selectionPolish = Workflow(
            id: UUID(),
            name: "Polish Selection",
            kind: .polish(intensity: .light, tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        settings.workflowList = WorkflowList(workflows: [selectionPolish])
        #expect(controls.showsDictationLocale == false)
        #expect(controls.showsTranslationOptions == false)
        #expect(controls.showsPolishOptions == true)
        #expect(controls.showsTone == true)
    }

    @Test func activeWorkflowBindingsIntensityAndTonePreserveCustomDraftAcrossPresetSwitches() {
        let settings = makeTestSettings()
        let state = makeState(settings: settings)
        let controls = ActiveWorkflowBindings(state: state)
        let fixedPresets: [TonePreset] = [.neutral, .professional, .casual, .friendly, .concise]

        // On Translate with empty custom draft: 5 fixed presets, intensity falls back to .standard and ignores writes.
        #expect(controls.intensity.wrappedValue == .standard)
        controls.intensity.wrappedValue = .heavy
        #expect(settings.activeWorkflow.kind == .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""))
        #expect(controls.menuTonePresets == fixedPresets)
        #expect(controls.tonePreset.wrappedValue == .neutral)

        // Translate with .custom and empty draft still includes .custom in menuTonePresets.
        settings.updateWorkflow(id: settings.activeWorkflow.id) {
            $0.kind = .translation(targetLanguage: "English", tonePreset: .custom, customToneText: "")
        }
        #expect(controls.menuTonePresets == fixedPresets + [.custom])
        #expect(controls.tonePreset.wrappedValue == .custom)

        // Translate with saved custom draft preserves draft across switching to fixed preset and back.
        settings.updateWorkflow(id: settings.activeWorkflow.id) {
            $0.kind = .translation(targetLanguage: "English", tonePreset: .custom, customToneText: "Executive memo")
        }
        controls.tonePreset.wrappedValue = .casual
        #expect(settings.activeWorkflow.kind == .translation(targetLanguage: "English", tonePreset: .casual, customToneText: "Executive memo"))
        #expect(controls.menuTonePresets == fixedPresets + [.custom])
        controls.tonePreset.wrappedValue = .custom
        #expect(settings.activeWorkflow.kind == .translation(targetLanguage: "English", tonePreset: .custom, customToneText: "Executive memo"))

        // On Polish: intensity updates preserve tone + draft, and tone switches preserve intensity + draft.
        let polishWorkflow = Workflow(
            id: UUID(),
            name: "Polish",
            kind: .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [polishWorkflow])
        #expect(controls.intensity.wrappedValue == .standard)
        #expect(controls.menuTonePresets == fixedPresets)

        settings.updateWorkflow(id: polishWorkflow.id) {
            $0.kind = .polish(intensity: .light, tonePreset: .custom, customToneText: "Release notes")
        }
        #expect(controls.intensity.wrappedValue == .light)
        #expect(controls.menuTonePresets == fixedPresets + [.custom])

        controls.intensity.wrappedValue = .heavy
        #expect(settings.activeWorkflow.kind == .polish(intensity: .heavy, tonePreset: .custom, customToneText: "Release notes"))

        controls.tonePreset.wrappedValue = .friendly
        #expect(settings.activeWorkflow.kind == .polish(intensity: .heavy, tonePreset: .friendly, customToneText: "Release notes"))
        #expect(controls.menuTonePresets == fixedPresets + [.custom])

        controls.tonePreset.wrappedValue = .custom
        #expect(settings.activeWorkflow.kind == .polish(intensity: .heavy, tonePreset: .custom, customToneText: "Release notes"))

        // On Custom workflow: menuTonePresets is empty and tonePreset falls back to .neutral without mutating.
        let customWorkflow = Workflow(
            id: UUID(),
            name: "Custom",
            kind: .custom(instruction: "Keep exact.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [customWorkflow])
        #expect(controls.menuTonePresets.isEmpty)
        #expect(controls.tonePreset.wrappedValue == .neutral)
        controls.tonePreset.wrappedValue = .concise
        #expect(settings.activeWorkflow.kind == customWorkflow.kind)
    }

    @Test func activeWorkflowBindingsMicrophoneReadsAndWritesSelectedMicrophoneID() {
        let settings = makeTestSettings()
        let state = makeState(settings: settings)
        let controls = ActiveWorkflowBindings(state: state)

        #expect(controls.microphone.wrappedValue == "")
        controls.microphone.wrappedValue = "usb-mic"
        #expect(settings.selectedMicrophoneID == "usb-mic")
        #expect(controls.microphone.wrappedValue == "usb-mic")

        controls.microphone.wrappedValue = ""
        #expect(settings.selectedMicrophoneID == "")
    }

    @Test func activeWorkflowBindingsDictationLocaleUpdatesActiveWorkflowAndPreparesAsset() {
        let settings = makeTestSettings()
        let state = makeState(settings: settings)
        let controls = ActiveWorkflowBindings(state: state)

        controls.dictationLocale.wrappedValue = "pt-BR"
        #expect(settings.activeWorkflow.dictationLocaleID == "pt-BR")
        #expect(controls.dictationLocale.wrappedValue == "pt-BR")
    }

    // MARK: - MicrophoneList monitoring & off-main scanning

    @Test func microphoneListScansOffMainAndRespondsToDeviceChanges() async {
        let catalog = ControlledInputDeviceCatalog(initial: [Self.builtIn])
        var registeredHandler: (@Sendable () -> Void)?
        var registerCount = 0
        var unregisterCount = 0

        let list = MicrophoneList(
            catalog: catalog,
            register: { handler in
                registerCount += 1
                registeredHandler = handler
                return { unregisterCount += 1 }
            }
        )

        #expect(list.devices == nil)
        #expect(list.isMonitoringDeviceChanges == false)

        list.startMonitoring()
        #expect(list.isMonitoringDeviceChanges == true)
        #expect(registerCount == 1)

        // Calling startMonitoring again while active is a no-op.
        list.startMonitoring()
        #expect(registerCount == 1)

        let loadedInitial = await eventually { list.devices == [Self.builtIn] }
        #expect(loadedInitial)
        #expect(catalog.observedMainThreadFlags == [false])

        // Device plugged in -> listener triggers background refresh.
        catalog.setDevices([Self.builtIn, Self.usbMic])
        registeredHandler?()
        let loadedUpdated = await eventually { list.devices == [Self.builtIn, Self.usbMic] }
        #expect(loadedUpdated)

        // Stopping removes listener once, resets state, and lets startMonitoring re-register.
        list.stopMonitoring()
        #expect(list.isMonitoringDeviceChanges == false)
        #expect(unregisterCount == 1)

        list.stopMonitoring()
        #expect(unregisterCount == 1)

        list.startMonitoring()
        #expect(registerCount == 2)
        #expect(list.isMonitoringDeviceChanges == true)
        list.stopMonitoring()
        #expect(unregisterCount == 2)
    }

    @Test func microphoneListHandlesListenerRegistrationFailureAndStillScans() async {
        let catalog = ControlledInputDeviceCatalog(initial: [Self.usbMic])
        let list = MicrophoneList(
            catalog: catalog,
            register: { _ in nil }
        )

        list.startMonitoring()
        #expect(list.isMonitoringDeviceChanges == false)
        let loaded = await eventually { list.devices == [Self.usbMic] }
        #expect(loaded)
    }

    @Test func microphoneListCancelsSupersededScanAndKeepsNewestResult() async {
        let scan1Entered = Mutex(false)
        let releaseScan1 = DispatchSemaphore(value: 0)
        defer { releaseScan1.signal() }
        let scan1ObservedCancelled = Mutex(false)
        let callCounter = Mutex(0)

        let catalog = SequencedInputDeviceCatalog {
            let call = callCounter.withLock { value -> Int in
                value += 1
                return value
            }
            if call == 1 {
                scan1Entered.withLock { $0 = true }
                releaseScan1.wait()
                scan1ObservedCancelled.withLock { $0 = Task.isCancelled }
                return [Self.builtIn]
            }
            return [Self.usbMic]
        }

        let list = MicrophoneList(catalog: catalog, register: { _ in nil })

        list.refresh()
        let entered = await eventually(timeout: .seconds(1)) { scan1Entered.withLock { $0 } }
        #expect(entered)

        // Trigger a second refresh while scan 1 is still blocked; scan 1 must be cancelled
        // and scan 2 must win even after scan 1 completes later.
        list.refresh()
        let scan2Published = await eventually(timeout: .seconds(1)) { list.devices == [Self.usbMic] }
        #expect(scan2Published)

        releaseScan1.signal()
        let scan1Checked = await eventually(timeout: .seconds(1)) { scan1ObservedCancelled.withLock { $0 } }
        #expect(scan1Checked)

        // Give any stale MainActor hop a chance to land; devices must stay scan 2's result.
        try? await Task.sleep(for: .milliseconds(20))
        #expect(list.devices == [Self.usbMic])
    }

    @Test func microphoneListStopMonitoringCancelsInFlightScan() async {
        let scanEntered = Mutex(false)
        let releaseScan = DispatchSemaphore(value: 0)
        defer { releaseScan.signal() }
        let scanFinished = Mutex(false)

        let catalog = SequencedInputDeviceCatalog {
            scanEntered.withLock { $0 = true }
            releaseScan.wait()
            scanFinished.withLock { $0 = true }
            return [Self.builtIn]
        }

        let list = MicrophoneList(catalog: catalog, register: { _ in { } })
        list.startMonitoring()
        let entered = await eventually(timeout: .seconds(1)) { scanEntered.withLock { $0 } }
        #expect(entered)

        list.stopMonitoring()
        releaseScan.signal()

        let finished = await eventually(timeout: .seconds(1)) { scanFinished.withLock { $0 } }
        #expect(finished)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(list.devices == nil)
    }

    @Test func coreAudioObserveDeviceListRegistersAndCleansUp() {
        let cleanup = CoreAudioInputDeviceCatalog.observeDeviceList {}
        #expect(cleanup != nil)
        cleanup?()
    }
}

private final class ControlledInputDeviceCatalog: AudioInputDeviceCataloging, Sendable {
    private let state: Mutex<(devices: [AudioInputDevice], mainThreadFlags: [Bool])>

    init(initial: [AudioInputDevice]) {
        state = Mutex((initial, []))
    }

    func setDevices(_ devices: [AudioInputDevice]) {
        state.withLock { $0.devices = devices }
    }

    var observedMainThreadFlags: [Bool] {
        state.withLock { $0.mainThreadFlags }
    }

    func inputDevices() -> [AudioInputDevice] {
        let onMain = Thread.isMainThread
        return state.withLock { state in
            state.mainThreadFlags.append(onMain)
            return state.devices
        }
    }

    func inputDevice(for uid: String) -> AudioInputDevice? {
        inputDevices().first { $0.id == uid }
    }

    func defaultInputDevice() -> AudioInputDevice? {
        inputDevices().first
    }
}

private final class SequencedInputDeviceCatalog: AudioInputDeviceCataloging, Sendable {
    private let scan: @Sendable () -> [AudioInputDevice]

    init(scan: @escaping @Sendable () -> [AudioInputDevice]) {
        self.scan = scan
    }

    func inputDevices() -> [AudioInputDevice] { scan() }
    func inputDevice(for uid: String) -> AudioInputDevice? { nil }
    func defaultInputDevice() -> AudioInputDevice? { nil }
}
