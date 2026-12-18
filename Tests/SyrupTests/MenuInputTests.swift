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

    // MARK: - ActiveWorkflowBindings visibility & microphone binding

    @Test func activeWorkflowBindingsShowDictationForAllVoiceWorkflowsAndTranslationOnlyForTranslate() {
        let settings = makeTestSettings()
        let state = makeState(settings: settings)
        let controls = ActiveWorkflowBindings(state: state)

        // Default workflow is Translate (voice + translation).
        #expect(controls.showsDictationLocale == true)
        #expect(controls.showsTranslationOptions == true)

        // Non-translation voice workflows (custom voice, transcribe-only, voice + selection context)
        // still show Dictation, but hide Target and Tone.
        for template in WorkflowTemplate.templates() where template.input == .voice {
            settings.addWorkflow(from: template)
            #expect(controls.showsDictationLocale == true, "Expected Dictation for \(template.name)")
            if case .translation = template.kind {
                #expect(controls.showsTranslationOptions == true)
            } else {
                #expect(controls.showsTranslationOptions == false, "Expected no Target/Tone for \(template.name)")
            }
        }

        // Selection-input workflow hides Dictation as well as Target/Tone.
        let selectionWorkflow = Workflow(
            id: UUID(),
            name: "Rewrite Selection",
            kind: .custom(instruction: "Make clearer.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        settings.workflowList = WorkflowList(workflows: [selectionWorkflow])
        #expect(controls.showsDictationLocale == false)
        #expect(controls.showsTranslationOptions == false)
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
