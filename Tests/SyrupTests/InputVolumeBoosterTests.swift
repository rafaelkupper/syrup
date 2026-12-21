import Foundation
import Synchronization
import Testing
@testable import Syrup

struct InputVolumeBoosterTests {
    @Test func raiseSavesRecordBeforeFirstWriteAndRestoresExactOriginal() async throws {
        let fixture = try Fixture(devices: ["usb-mic": [1: 0.4, 2: 0.65]])
        defer { fixture.cleanUp() }

        fixture.controller.beforeWrite.withLock { callback in
            callback = { [suite = fixture.suite] in
                let saved = TestDefaults(suiteName: suite)?.dictionary(forKey: "inputVolumeRestore")
                #expect(saved?["deviceUID"] as? String == "usb-mic")
                #expect((saved?["original"] as? [String: Float32]) == ["1": 0.4, "2": 0.65])
                #expect((saved?["raised"] as? [String: Float32]) == ["1": 1.0, "2": 1.0])
            }
        }
        let syncBefore = fixture.defaults.synchronizeCount
        try await fixture.booster.raise(deviceUID: "usb-mic")
        fixture.controller.beforeWrite.withLock { $0 = nil }
        #expect(fixture.controller.current("usb-mic")?.channels == [1: 1.0, 2: 1.0])
        #expect(fixture.defaults.synchronizeCount == syncBefore + 1)

        // Second raise keeps the original saved levels and does not write again.
        try await fixture.booster.raise(deviceUID: "usb-mic")
        #expect(fixture.controller.writeCount == 1)

        try await fixture.booster.restore()
        #expect(fixture.controller.current("usb-mic")?.channels == [1: 0.4, 2: 0.65])
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)
        #expect(fixture.defaults.synchronizeCount == syncBefore + 2)
    }

    @Test func fullVolumeAndNonSettableDevicesAreZeroWriteNoOps() async throws {
        let full = try Fixture(devices: ["full-mic": [0: 1.0]])
        defer { full.cleanUp() }
        try await full.booster.raise(deviceUID: "full-mic")
        try await full.booster.restore()
        #expect(full.controller.writeCount == 0)
        #expect(full.defaults.object(forKey: "inputVolumeRestore") == nil)

        let nonSettable = try Fixture(devices: [:])
        defer { nonSettable.cleanUp() }
        try await nonSettable.booster.raise(deviceUID: "fixed-gain")
        try await nonSettable.booster.restore()
        #expect(nonSettable.controller.writeCount == 0)
        #expect(nonSettable.defaults.object(forKey: "inputVolumeRestore") == nil)
    }

    @Test func mixedChannelsRaiseOnlyThoseBelowFullAndUserEditsSurvivePerChannel() async throws {
        let fixture = try Fixture(devices: ["stereo": [1: 0.3, 2: 1.0, 3: 0.5]])
        defer { fixture.cleanUp() }

        try await fixture.booster.raise(deviceUID: "stereo")
        #expect(fixture.controller.lastWrite == [1: 1.0, 3: 1.0])
        #expect(fixture.controller.current("stereo")?.channels == [1: 1.0, 2: 1.0, 3: 1.0])

        // Channel 1 edited by exact 1/64 step (0.984375) survives; channel 3 quantized slightly below 1.0 still restores.
        let exactStep: Float32 = 1.0 - 1.0 / 64.0
        fixture.controller.change("stereo", channels: [1: exactStep, 3: exactStep.nextUp])
        try await fixture.booster.restore()
        #expect(fixture.controller.current("stereo")?.channels == [1: exactStep, 2: 1.0, 3: 0.5])
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)
    }

    @Test func crashRecoveryDeviceGoneSynchronizeFailureWriteFailureAndCorruptRecord() async throws {
        let fixture = try Fixture(devices: ["usb-mic": [0: 0.35]])
        defer { fixture.cleanUp() }

        // Synchronize failure writes nothing and removes the key.
        fixture.defaults.failSynchronize = true
        await #expect(throws: InputVolumeError.self) { try await fixture.booster.raise(deviceUID: "usb-mic") }
        #expect(fixture.controller.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)
        fixture.defaults.failSynchronize = false

        // Partial write failure restores changed channel and clears record.
        let partial = try Fixture(devices: ["multi": [1: 0.2, 2: 0.4]])
        defer { partial.cleanUp() }
        partial.controller.failNextWrite()
        await #expect(throws: InputVolumeError.self) { try await partial.booster.raise(deviceUID: "multi") }
        #expect(partial.controller.current("multi")?.channels == [1: 0.2, 2: 0.4])
        #expect(partial.defaults.object(forKey: "inputVolumeRestore") == nil)

        // Crash recovery across actor instances restores original.
        try await fixture.booster.raise(deviceUID: "usb-mic")
        let recovered = InputVolumeBooster(
            controller: fixture.controller,
            userDefaults: CountingTestDefaults(suiteName: fixture.suite)!
        )
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.current("usb-mic")?.channels == [0: 0.35])
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)

        // Failed restore keeps record for subsequent crash recovery.
        try await fixture.booster.raise(deviceUID: "usb-mic")
        fixture.controller.failNextWrite()
        await #expect(throws: InputVolumeError.self) { try await fixture.booster.restore() }
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") != nil)
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.current("usb-mic")?.channels == [0: 0.35])
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)

        // Unplugged device removes record without writing.
        try await fixture.booster.raise(deviceUID: "usb-mic")
        let writesBeforeRemove = fixture.controller.writeCount
        fixture.controller.remove("usb-mic")
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.writeCount == writesBeforeRemove)
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)

        // Corrupt record is deleted on read.
        fixture.defaults.set(["deviceUID": ""], forKey: "inputVolumeRestore")
        try await fixture.booster.restore()
        #expect(fixture.defaults.object(forKey: "inputVolumeRestore") == nil)
    }

    @Test func systemAudioHardwareIsConstructedOnlyInSyrupAppAndNeverInTests() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sourcesDir = root.appending(path: "Sources")
        let testsDir = root.appending(path: "Tests")
        let needle = "SystemAudioHardware("

        var sourceMatches: [String] = []
        if let enumerator = FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(needle) {
                    sourceMatches.append(url.lastPathComponent)
                }
            }
        }
        #expect(sourceMatches == ["SyrupApp.swift"])

        let selfFile = URL(filePath: #filePath).lastPathComponent
        var testMatches: [String] = []
        if let enumerator = FileManager.default.enumerator(at: testsDir, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.pathExtension == "swift" && url.lastPathComponent != selfFile {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(needle) {
                    testMatches.append(url.lastPathComponent)
                }
            }
        }
        #expect(testMatches.isEmpty)
    }

    private struct Fixture {
        let suite = testDomainName("SyrupInputVolumeBoosterTests")
        let defaults: CountingTestDefaults
        let controller: FakeInputVolumeController
        let booster: InputVolumeBooster

        init(devices: [String: [UInt32: Float32]]) throws {
            defaults = try #require(CountingTestDefaults(suiteName: suite))
            controller = FakeInputVolumeController(devices: devices)
            booster = InputVolumeBooster(
                controller: controller,
                userDefaults: CountingTestDefaults(suiteName: suite)!
            )
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

@MainActor
struct MicrophoneVolumeRunTests {
    @Test func raiseUsesActiveInputDeviceRestoresOnSuccessCancelFailureShortHoldAndSupersede() async throws {
        let suite = testDomainName("MicVolumeRun")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.raiseMicrophoneVolumeWhileRecording = true

        // 1. Success restores once after finish.
        let successRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { successRig.cleanUp() }
        let recorder = FakeRecorder()
        recorder.activeInputDeviceUID = "usb-mic"
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: successRig.makeBooster()
        )
        state.triggerPressed()
        await eventually { successRig.writes == [[0: 1.0]] }
        state.triggerReleased()
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(successRig.writes == [[0: 1.0], [0: 0.4]])

        // 2. Cancel restores once.
        let cancelRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { cancelRig.cleanUp() }
        let cancelState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: cancelRig.makeBooster()
        )
        cancelState.triggerPressed()
        await eventually { cancelRig.writes == [[0: 1.0]] }
        cancelState.cancelRequested()
        await cancelState.waitForPendingWork()
        #expect(cancelRig.writes == [[0: 1.0], [0: 0.4]])

        // 3. Failure restores once.
        let failRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { failRig.cleanUp() }
        let failState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.failure(.transcriber)),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: failRig.makeBooster()
        )
        failState.triggerPressed()
        await settleRun(failState)
        await failState.waitForPendingWork()
        #expect(failRig.writes == [[0: 1.0], [0: 0.4]])

        // 4. Short hold (<300ms discard) restores once.
        let shortHoldRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { shortHoldRig.cleanUp() }
        let clock = FixedInstantClock()
        let shortState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            inputVolumeBooster: shortHoldRig.makeBooster()
        )
        shortState.triggerPressed()
        await eventually { shortHoldRig.writes == [[0: 1.0]] }
        shortState.triggerReleased()
        await shortState.waitForPendingWork()
        #expect(shortHoldRig.writes == [[0: 1.0], [0: 0.4]])
    }

    @Test func disabledSettingNoUIDFreezingMidRunQuitAndStuckWriteBehaveSafely() async throws {
        let suite = testDomainName("MicVolumeSafety")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.raiseMicrophoneVolumeWhileRecording = false

        // Off never touches controller; turning on mid-run does not apply.
        let offRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { offRig.cleanUp() }
        let recorder = FakeRecorder()
        recorder.activeInputDeviceUID = "usb-mic"
        let offState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: offRig.makeBooster()
        )
        offState.triggerPressed()
        settings.raiseMicrophoneVolumeWhileRecording = true
        await Task.yield()
        offState.triggerReleased()
        await settleRun(offState)
        await offState.waitForPendingWork()
        #expect(offState.inputVolume.pending == nil)
        #expect(offRig.writes.isEmpty)

        // Turning off mid-run still restores.
        settings.raiseMicrophoneVolumeWhileRecording = true
        let freezeRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { freezeRig.cleanUp() }
        let freezeState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: freezeRig.makeBooster()
        )
        freezeState.triggerPressed()
        await eventually { freezeRig.writes == [[0: 1.0]] }
        settings.raiseMicrophoneVolumeWhileRecording = false
        freezeState.triggerReleased()
        await settleRun(freezeState)
        await freezeState.waitForPendingWork()
        #expect(freezeRig.writes == [[0: 1.0], [0: 0.4]])

        // No UID means no raise.
        settings.raiseMicrophoneVolumeWhileRecording = true
        let noUIDRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { noUIDRig.cleanUp() }
        let noUIDRecorder = FakeRecorder()
        noUIDRecorder.activeInputDeviceUID = nil
        let noUIDState = AppState.fixture(
            settings: settings,
            audioRecorder: noUIDRecorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: noUIDRig.makeBooster()
        )
        noUIDState.triggerPressed()
        await Task.yield()
        noUIDState.triggerReleased()
        await settleRun(noUIDState)
        await noUIDState.waitForPendingWork()
        #expect(noUIDRig.writes.isEmpty)

        // Stuck write never delays dictation delivery, and quit waits for restore.
        let stuckRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]], holdsFirstWrite: true)
        defer { stuckRig.cleanUp() }
        let clipboard = SpyPasteboard()
        let stuckState = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Delivered")),
            pasteboard: clipboard,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            inputVolumeBooster: stuckRig.makeBooster()
        )
        stuckState.triggerPressed()
        await eventually { stuckRig.isHoldingWrite }
        stuckState.triggerReleased()
        await settleRun(stuckState)
        #expect(clipboard.writes == ["Delivered"])
        #expect(stuckRig.writes.isEmpty)

        let quitTask = Task { await stuckState.prepareForTermination() }
        try await Task.sleep(for: .milliseconds(50))
        stuckRig.releaseHeldWrite()
        await quitTask.value
        #expect(stuckRig.writes == [[0: 1.0], [0: 0.4]])

        // Crash recovery runs through AppState.restoreOutputVolumeAfterCrash().
        let crashRig = InputVolumeRig(devices: ["usb-mic": [0: 0.4]])
        defer { crashRig.cleanUp() }
        try await crashRig.makeBooster().raise(deviceUID: "usb-mic")
        #expect(crashRig.writes == [[0: 1.0]])
        let recoveredState = AppState.fixture(settings: settings, inputVolumeBooster: crashRig.makeBooster())
        recoveredState.restoreOutputVolumeAfterCrash()
        await recoveredState.waitForPendingWork()
        #expect(crashRig.writes == [[0: 1.0], [0: 0.4]])
    }
}

@MainActor
private final class FixedInstantClock: RecordingClock {
    let now = ContinuousClock.now
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
    }
}

private final class FakeInputVolumeController: InputVolumeControlling {
    struct State {
        var devices: [String: [UInt32: Float32]]
        var writeCount = 0
        var lastWrite: [UInt32: Float32]?
        var failNextWrite = false
    }

    let state: Mutex<State>
    let beforeWrite = Mutex<(@Sendable () -> Void)?>(nil)
    var writeCount: Int { state.withLock { $0.writeCount } }
    var lastWrite: [UInt32: Float32]? { state.withLock { $0.lastWrite } }

    init(devices: [String: [UInt32: Float32]]) {
        state = Mutex(State(devices: devices))
    }

    func current(_ uid: String) -> InputVolume? {
        state.withLock { s in
            guard let channels = s.devices[uid], channels.isEmpty == false else { return nil }
            return InputVolume(deviceUID: uid, channels: channels)
        }
    }

    func volume(for deviceUID: String) -> InputVolume? { current(deviceUID) }

    func setVolume(_ volume: InputVolume) throws {
        beforeWrite.withLock { $0?() }
        try state.withLock { s in
            s.writeCount += 1
            s.lastWrite = volume.channels
            let fail = s.failNextWrite
            s.failNextWrite = false
            for channel in volume.channels.keys.sorted() {
                s.devices[volume.deviceUID, default: [:]][channel] = volume.channels[channel]!
                if fail { throw InputVolumeError.writeFailed(-1) }
            }
        }
    }

    func failNextWrite() { state.withLock { $0.failNextWrite = true } }
    func change(_ uid: String, channels: [UInt32: Float32]) {
        state.withLock { $0.devices[uid, default: [:]].merge(channels) { _, new in new } }
    }
    func remove(_ uid: String) { state.withLock { $0.devices[uid] = nil } }
}

private final class InputVolumeRig: InputVolumeControlling {
    struct State {
        var devices: [String: [UInt32: Float32]]
        var writes: [[UInt32: Float32]] = []
    }

    private let state: Mutex<State>
    private let suite = testDomainName("InputVolumeRig")
    private let writeGate: DispatchSemaphore?
    private let holding = Mutex(false)

    var writes: [[UInt32: Float32]] { state.withLock { $0.writes } }
    var isHoldingWrite: Bool { holding.withLock { $0 } }

    init(devices: [String: [UInt32: Float32]], holdsFirstWrite: Bool = false) {
        state = Mutex(State(devices: devices))
        writeGate = holdsFirstWrite ? DispatchSemaphore(value: 0) : nil
    }

    func volume(for deviceUID: String) -> InputVolume? {
        state.withLock { s in
            guard let channels = s.devices[deviceUID] else { return nil }
            return InputVolume(deviceUID: deviceUID, channels: channels)
        }
    }

    func setVolume(_ volume: InputVolume) {
        if let writeGate, state.withLock({ $0.writes.isEmpty }) {
            holding.withLock { $0 = true }
            writeGate.wait()
            holding.withLock { $0 = false }
        }
        state.withLock { s in
            s.writes.append(volume.channels)
            s.devices[volume.deviceUID, default: [:]].merge(volume.channels) { _, new in new }
        }
    }

    func releaseHeldWrite() { writeGate?.signal() }

    func makeBooster() -> InputVolumeBooster {
        InputVolumeBooster(controller: self, userDefaults: TestDefaults(suiteName: suite)!)
    }

    func cleanUp() { TestDefaults.removeSuite(suite) }
}
