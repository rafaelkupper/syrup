import Foundation
import Synchronization
import Testing
@testable import Syrup

struct OutputDuckerTests {
    @Test
    func loweringTwiceRestoresOriginalLevelsExactly() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = fixture.controller.current()
        try await fixture.ducker.lower()
        #expect(fixture.controller.current()?.channels == [1: 0.24000001, 2: 0.120000005])
        try await fixture.ducker.lower()
        #expect(fixture.controller.current()?.channels == [1: 0.24000001, 2: 0.120000005])
        try await fixture.ducker.restore()
        #expect(fixture.controller.current() == original)
        #expect(fixture.defaults.dictionary(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func restoreWithoutLoweringDoesNothing() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = fixture.controller.current()
        try await fixture.ducker.restore()
        #expect(fixture.controller.current() == original)
        #expect(fixture.controller.writeCount == 0)
    }

    @Test
    func userChangesSurviveRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.change("speakers", channels: [1: 0.55, 2: 0.55])
        try await fixture.ducker.restore()
        #expect(fixture.controller.current()?.channels == [1: 0.55, 2: 0.55])
        #expect(fixture.defaults.dictionary(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func restoresWhenTheDeviceRoundsTheLoweredLevel() async throws {
        let fixture = try Fixture(channels: [0: 0.7012586])
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.change("speakers", channels: [0: 0.21037757])
        try await fixture.ducker.restore()
        #expect(fixture.controller.current()?.channels == [0: 0.7012586])
    }

    @Test
    func theSmallestKeyboardVolumeStepCountsAsAUserChange() async throws {
        let fixture = try Fixture(channels: [0: 0.8])
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        let changed = try #require(fixture.controller.current()?.channels[0]) + 1.0 / 64
        fixture.controller.change("speakers", channels: [0: changed])
        try await fixture.ducker.restore()
        #expect(fixture.controller.current()?.channels == [0: changed])
    }

    @Test
    func aChangedChannelIsPreservedWhileOtherChannelRestores() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.change("speakers", channels: [1: 0.55])
        try await fixture.ducker.restore()
        #expect(fixture.controller.current()?.channels == [1: 0.55, 2: 0.4])
    }

    @Test
    func devicesWithoutSettableVolumeAreSilentNoOps() async throws {
        let fixture = try Fixture(channels: [:])
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        try await fixture.ducker.restore()
        #expect(fixture.controller.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func crashRecoveryRestoresRecordedDeviceDespiteDefaultChangeAndRunsOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = fixture.controller.current()
        try await fixture.ducker.lower()
        fixture.controller.change("headphones", channels: [0: 0.9])
        fixture.controller.selectDefault("headphones")
        let recovered = OutputDucker(controller: fixture.controller, userDefaults: TestDefaults(suiteName: fixture.suite)!)
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.current("speakers") == original)
        #expect(fixture.controller.current("headphones")?.channels == [0: 0.9])
        fixture.controller.change("speakers", channels: [1: 0.7])
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.current("speakers")?.channels[1] == 0.7)
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func crashRecoveryPreservesUserVolumeChange() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.change("speakers", channels: [1: 0.9, 2: 0.9])
        let recovered = OutputDucker(controller: fixture.controller, userDefaults: TestDefaults(suiteName: fixture.suite)!)
        try await recovered.restoreAfterCrash()
        #expect(fixture.controller.current()?.channels == [1: 0.9, 2: 0.9])
    }

    @Test
    func missingRecordedDeviceClearsRecoveryRecord() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.remove("speakers")
        let recovered = OutputDucker(controller: fixture.controller, userDefaults: TestDefaults(suiteName: fixture.suite)!)
        try await recovered.restoreAfterCrash()
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
        #expect(fixture.controller.writeCount == 1)
    }

    @Test
    func savesOriginalAndLoweredValuesBeforeTouchingVolume() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.controller.beforeWrite.withLock { callback in
            callback = { [suite = fixture.suite] in
                let saved = TestDefaults(suiteName: suite)?.dictionary(forKey: "outputVolumeRestore")
                #expect(saved?["deviceUID"] as? String == "speakers")
                #expect((saved?["original"] as? [String: Float32]) == ["1": 0.8, "2": 0.4])
                #expect((saved?["lowered"] as? [String: Float32]) == ["1": 0.24000001, "2": 0.120000005])
            }
        }
        try await fixture.ducker.lower()
        fixture.controller.beforeWrite.withLock { $0 = nil }
        try await fixture.ducker.restore()
    }

    @Test
    func virtualMainVolumeAndZeroVolumeRestore() async throws {
        for level: Float32 in [0, 0.75] {
            let fixture = try Fixture(channels: [0: level])
            defer { fixture.cleanUp() }
            try await fixture.ducker.lower()
            #expect(fixture.controller.current()?.channels == [0: level == 0 ? 0 : 0.22500001])
            try await fixture.ducker.restore()
            #expect(fixture.controller.current()?.channels == [0: level])
        }
    }

    @Test
    func partiallyFailedLowerRestoresChangedChannel() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = fixture.controller.current()
        fixture.controller.failNextWrite()
        await #expect(throws: OutputVolumeError.self) { try await fixture.ducker.lower() }
        #expect(fixture.controller.current() == original)
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func recoveryAfterCrashBeforeLoweringLeavesOriginalVolumeAlone() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.defaults.set([
            "deviceUID": "speakers",
            "original": ["1": Float32(0.8), "2": Float32(0.4)],
            "lowered": ["1": Float32(0.24000001), "2": Float32(0.120000005)]
        ], forKey: "outputVolumeRestore")
        try await fixture.ducker.restoreAfterCrash()
        #expect(fixture.controller.current()?.channels == [1: 0.8, 2: 0.4])
        #expect(fixture.controller.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
    }

    @Test
    func failedRestoreRetainsRecordForRecovery() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.ducker.lower()
        fixture.controller.failNextWrite()
        await #expect(throws: OutputVolumeError.self) { try await fixture.ducker.restore() }
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") != nil)
        try await fixture.ducker.restoreAfterCrash()
        #expect(fixture.controller.current()?.channels == [1: 0.8, 2: 0.4])
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
    }

    private struct Fixture {
        let suite = testDomainName("SyrupOutputDuckerTests")
        let defaults: UserDefaults
        let controller: FakeOutputVolumeController
        let ducker: OutputDucker

        init(channels: [UInt32: Float32] = [1: 0.8, 2: 0.4]) throws {
            defaults = try #require(TestDefaults(suiteName: suite))
            controller = FakeOutputVolumeController(channels: channels)
            ducker = OutputDucker(controller: controller, userDefaults: TestDefaults(suiteName: suite)!)
        }
        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

private final class FakeOutputVolumeController: OutputVolumeControlling {
    struct State {
        var defaultUID = "speakers"
        var volumes: [String: [UInt32: Float32]]
        var writeCount = 0
        var failNextWrite = false
    }
    let state: Mutex<State>
    let beforeWrite = Mutex<(@Sendable () -> Void)?>(nil)
    var writeCount: Int { state.withLock { $0.writeCount } }

    init(channels: [UInt32: Float32]) {
        state = Mutex(State(volumes: ["speakers": channels]))
    }
    func current(_ uid: String? = nil) -> OutputVolume? {
        state.withLock { state in
            let uid = uid ?? state.defaultUID
            guard let channels = state.volumes[uid], channels.isEmpty == false else { return nil }
            return OutputVolume(deviceUID: uid, channels: channels)
        }
    }
    func defaultOutputVolume() -> OutputVolume? { current() }
    func volume(for deviceUID: String) -> OutputVolume? { current(deviceUID) }
    func setVolume(_ volume: OutputVolume) throws {
        beforeWrite.withLock { $0?() }
        try state.withLock { state in
            state.writeCount += 1
            let fail = state.failNextWrite
            state.failNextWrite = false
            for (channel, value) in volume.channels.sorted(by: { $0.key < $1.key }) {
                state.volumes[volume.deviceUID, default: [:]][channel] = value
                if fail { throw OutputVolumeError.writeFailed(-1) }
            }
        }
    }
    func failNextWrite() { state.withLock { $0.failNextWrite = true } }
    func change(_ uid: String, channels: [UInt32: Float32]) {
        state.withLock { $0.volumes[uid, default: [:]].merge(channels) { _, new in new } }
    }
    func selectDefault(_ uid: String) { state.withLock { $0.defaultUID = uid } }
    func remove(_ uid: String) { state.withLock { $0.volumes[uid] = nil } }
}

struct OutputDuckerMuteTests {
    @Test func mutePrefersNativeMuteWithoutTouchingVolumeAndRestoresOnce() async throws {
        let fixture = try MuteFixture(volume: [0: 0.7], mute: [0: false])
        defer { fixture.cleanUp() }

        let beforeSync = fixture.defaults.synchronizeCount
        try await fixture.ducker.mute()
        #expect(fixture.muteController.current()?.elements == [0: true])
        #expect(fixture.volumeController.writeCount == 0)
        #expect(fixture.defaults.dictionary(forKey: "outputVolumeRestore") == nil)
        let saved = try #require(fixture.defaults.dictionary(forKey: "outputMuteRestore"))
        #expect(saved["deviceUID"] as? String == "speakers")
        #expect((saved["elements"] as? [Int]) == [0])
        #expect(fixture.defaults.synchronizeCount == beforeSync + 1)

        // Second mute and lower while muted are no-ops.
        try await fixture.ducker.mute()
        try await fixture.ducker.lower()
        #expect(fixture.muteController.writeCount == 1)
        #expect(fixture.volumeController.writeCount == 0)

        // Volume edited while muted stays intact; restore unmutes and synchronizes removal.
        fixture.volumeController.change("speakers", channels: [0: 0.35])
        try await fixture.ducker.restore()
        #expect(fixture.muteController.current()?.elements == [0: false])
        #expect(fixture.volumeController.current()?.channels == [0: 0.35])
        #expect(fixture.volumeController.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
        #expect(fixture.defaults.synchronizeCount == beforeSync + 2)
    }

    @Test func alreadyMutedDeviceIsZeroWriteNoOpAndNeverUnmuted() async throws {
        let fixture = try MuteFixture(volume: [0: 0.7], mute: [0: true])
        defer { fixture.cleanUp() }

        try await fixture.ducker.mute()
        try await fixture.ducker.restore()
        #expect(fixture.muteController.writeCount == 0)
        #expect(fixture.volumeController.writeCount == 0)
        #expect(fixture.muteController.current()?.elements == [0: true])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func userUnmuteMidRecordingSurvivesRestore() async throws {
        let fixture = try MuteFixture(volume: [0: 0.7], mute: [0: false])
        defer { fixture.cleanUp() }

        try await fixture.ducker.mute()
        fixture.muteController.change("speakers", elements: [0: false])
        try await fixture.ducker.restore()
        #expect(fixture.muteController.writeCount == 1)
        #expect(fixture.muteController.current()?.elements == [0: false])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func partialChannelMuteOnlyTouchesUnmutedChannels() async throws {
        let fixture = try MuteFixture(volume: [1: 0.8, 2: 0.8], mute: [1: true, 2: false])
        defer { fixture.cleanUp() }

        try await fixture.ducker.mute()
        #expect(fixture.muteController.current()?.elements == [1: true, 2: true])
        #expect(fixture.muteController.lastWrite == [2: true])

        try await fixture.ducker.restore()
        #expect(fixture.muteController.current()?.elements == [1: true, 2: false])
        #expect(fixture.muteController.lastWrite == [2: false])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func muteCrashRecoveryRestoresRecordedDeviceDespiteDefaultSwitchAndHandlesUnplug() async throws {
        let fixture = try MuteFixture(volume: [0: 0.7], mute: [0: false])
        defer { fixture.cleanUp() }

        try await fixture.ducker.mute()
        fixture.muteController.change("headphones", elements: [0: true])
        fixture.muteController.selectDefault("headphones")

        let recovered = OutputDucker(
            controller: fixture.volumeController,
            muteController: fixture.muteController,
            userDefaults: CountingTestDefaults(suiteName: fixture.suite)!
        )
        try await recovered.restoreAfterCrash()
        #expect(fixture.muteController.current("speakers")?.elements == [0: false])
        #expect(fixture.muteController.current("headphones")?.elements == [0: true])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)

        // Unplugged device clears record without writing.
        fixture.muteController.selectDefault("speakers")
        try await fixture.ducker.mute()
        let writesBeforeUnplug = fixture.muteController.writeCount
        fixture.muteController.remove("speakers")
        try await recovered.restoreAfterCrash()
        #expect(fixture.muteController.writeCount == writesBeforeUnplug)
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func muteFallsBackToVolumeZeroOnlyWithoutSettableMuteControl() async throws {
        let fixture = try MuteFixture(volume: [1: 0.8, 2: 0.4], mute: nil)
        defer { fixture.cleanUp() }

        try await fixture.ducker.mute()
        #expect(fixture.volumeController.current()?.channels == [1: 0, 2: 0])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
        let saved = try #require(fixture.defaults.dictionary(forKey: "outputVolumeRestore"))
        #expect((saved["lowered"] as? [String: Float32]) == ["1": 0, "2": 0])

        // Mute while lowered (or volume-0 fallback active) is a no-op.
        try await fixture.ducker.mute()
        #expect(fixture.volumeController.writeCount == 1)

        try await fixture.ducker.restore()
        #expect(fixture.volumeController.current()?.channels == [1: 0.8, 2: 0.4])
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)

        // Device with neither mute nor volume is a silent no-op.
        let silentFixture = try MuteFixture(volume: [:], mute: nil)
        defer { silentFixture.cleanUp() }
        try await silentFixture.ducker.mute()
        try await silentFixture.ducker.restore()
        #expect(silentFixture.volumeController.writeCount == 0)
        #expect(silentFixture.defaults.object(forKey: "outputVolumeRestore") == nil)
        #expect(silentFixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func muteAfterLowerIsNoOpAndPartialWriteFailureRestoresAndRethrows() async throws {
        let lowerFirst = try MuteFixture(volume: [0: 0.8], mute: [0: false])
        defer { lowerFirst.cleanUp() }
        try await lowerFirst.ducker.lower()
        try await lowerFirst.ducker.mute()
        #expect(lowerFirst.muteController.writeCount == 0)
        #expect(lowerFirst.defaults.object(forKey: "outputMuteRestore") == nil)
        try await lowerFirst.ducker.restore()

        // Partial write failure restores the channel that succeeded and clears the record.
        let failFixture = try MuteFixture(volume: [1: 0.8], mute: [1: false, 2: false])
        defer { failFixture.cleanUp() }
        failFixture.muteController.failNextWrite()
        await #expect(throws: OutputVolumeError.self) { try await failFixture.ducker.mute() }
        #expect(failFixture.muteController.current()?.elements == [1: false, 2: false])
        #expect(failFixture.defaults.object(forKey: "outputMuteRestore") == nil)

        // Failed restore retains record for next recovery.
        try await failFixture.ducker.mute()
        failFixture.muteController.failNextWrite()
        await #expect(throws: OutputVolumeError.self) { try await failFixture.ducker.restore() }
        #expect(failFixture.defaults.object(forKey: "outputMuteRestore") != nil)
        try await failFixture.ducker.restoreAfterCrash()
        #expect(failFixture.muteController.current()?.elements == [1: false, 2: false])
        #expect(failFixture.defaults.object(forKey: "outputMuteRestore") == nil)
    }

    @Test func muteHandlesSynchronizeFailureAndCorruptOrDuplicateRecords() async throws {
        let fixture = try MuteFixture(volume: [0: 0.8], mute: [0: false])
        defer { fixture.cleanUp() }

        // Failed synchronize on saveMute writes nothing to hardware and removes the key.
        fixture.defaults.failSynchronize = true
        await #expect(throws: OutputVolumeError.self) { try await fixture.ducker.mute() }
        #expect(fixture.muteController.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)

        // Failed synchronize on save (volume) removes key and writes nothing.
        await #expect(throws: OutputVolumeError.self) { try await fixture.ducker.lower() }
        #expect(fixture.volumeController.writeCount == 0)
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)
        fixture.defaults.failSynchronize = false

        // Corrupt mute records are deleted on read without touching hardware.
        let corruptRecords: [[String: Any]] = [
            [:],
            ["deviceUID": "", "elements": [0]],
            ["deviceUID": "speakers", "elements": [Int]()],
            ["deviceUID": "speakers", "elements": "bad"],
            ["deviceUID": "speakers", "elements": [true]],
            ["deviceUID": "speakers", "elements": [-1]],
        ]
        for bad in corruptRecords {
            fixture.defaults.set(bad, forKey: "outputMuteRestore")
            try await fixture.ducker.restore()
            #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)
            #expect(fixture.muteController.writeCount == 0)
        }

        // Duplicate elements in a persisted record deduplicate cleanly and unmute without crashing.
        fixture.muteController.change("speakers", elements: [0: true])
        fixture.defaults.set(["deviceUID": "speakers", "elements": [0, 0]], forKey: "outputMuteRestore")
        try await fixture.ducker.restore()
        #expect(fixture.muteController.current()?.elements == [0: false])
        #expect(fixture.defaults.object(forKey: "outputMuteRestore") == nil)

        // Corrupt volume record is deleted on read.
        fixture.defaults.set(["deviceUID": ""], forKey: "outputVolumeRestore")
        try await fixture.ducker.restore()
        #expect(fixture.defaults.object(forKey: "outputVolumeRestore") == nil)

        // Volume restore calls synchronize() after removing the record.
        let syncBefore = fixture.defaults.synchronizeCount
        try await fixture.ducker.lower()
        try await fixture.ducker.restore()
        #expect(fixture.defaults.synchronizeCount == syncBefore + 2)
    }

    private struct MuteFixture {
        let suite = testDomainName("SyrupOutputDuckerMuteTests")
        let defaults: CountingTestDefaults
        let volumeController: FakeOutputVolumeController
        let muteController: FakeOutputMuteController
        let ducker: OutputDucker

        init(volume: [UInt32: Float32], mute: [UInt32: Bool]?) throws {
            defaults = try #require(CountingTestDefaults(suiteName: suite))
            volumeController = FakeOutputVolumeController(channels: volume)
            muteController = FakeOutputMuteController(elements: mute)
            ducker = OutputDucker(
                controller: volumeController,
                muteController: muteController,
                userDefaults: CountingTestDefaults(suiteName: suite)!
            )
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

final class CountingTestDefaults: UserDefaults {
    private struct SuiteMetrics {
        var synchronizeCount = 0
        var failSynchronize = false
    }

    private static let metrics = Mutex<[String: SuiteMetrics]>([:])
    private let suite: String
    private let backing: TestDefaults

    var synchronizeCount: Int {
        Self.metrics.withLock { $0[suite]?.synchronizeCount ?? 0 }
    }
    var failSynchronize: Bool {
        get { Self.metrics.withLock { $0[suite]?.failSynchronize ?? false } }
        set { Self.metrics.withLock { $0[suite, default: .init()].failSynchronize = newValue } }
    }

    override init?(suiteName: String?) {
        guard let backing = TestDefaults(suiteName: suiteName) else { return nil }
        self.suite = suiteName ?? ""
        self.backing = backing
        super.init(suiteName: "\(TestRun.domainNamespace).counting-unused-backing-store")
    }

    override func object(forKey defaultName: String) -> Any? { backing.object(forKey: defaultName) }
    override func set(_ value: Any?, forKey defaultName: String) { backing.set(value, forKey: defaultName) }
    override func removeObject(forKey defaultName: String) { backing.removeObject(forKey: defaultName) }
    override func dictionaryRepresentation() -> [String: Any] { backing.dictionaryRepresentation() }
    override func removePersistentDomain(forName domainName: String) {
        Self.metrics.withLock { _ = $0.removeValue(forKey: domainName) }
        backing.removePersistentDomain(forName: domainName)
    }
    override func synchronize() -> Bool {
        Self.metrics.withLock { map in
            map[suite, default: .init()].synchronizeCount += 1
            return !map[suite, default: .init()].failSynchronize
        }
    }
}

private final class FakeOutputMuteController: OutputMuteControlling {
    struct State {
        var defaultUID = "speakers"
        var mutes: [String: [UInt32: Bool]]
        var writeCount = 0
        var lastWrite: [UInt32: Bool]?
        var failNextWrite = false
    }

    let state: Mutex<State>
    var writeCount: Int { state.withLock { $0.writeCount } }
    var lastWrite: [UInt32: Bool]? { state.withLock { $0.lastWrite } }

    init(elements: [UInt32: Bool]?) {
        var map: [String: [UInt32: Bool]] = [:]
        if let elements { map["speakers"] = elements }
        state = Mutex(State(mutes: map))
    }

    func current(_ uid: String? = nil) -> OutputMute? {
        state.withLock { s in
            let uid = uid ?? s.defaultUID
            guard let elements = s.mutes[uid], elements.isEmpty == false else { return nil }
            return OutputMute(deviceUID: uid, elements: elements)
        }
    }

    func defaultOutputMute() -> OutputMute? { current() }
    func mute(for deviceUID: String) -> OutputMute? { current(deviceUID) }

    func setMute(_ mute: OutputMute) throws {
        try state.withLock { s in
            s.writeCount += 1
            s.lastWrite = mute.elements
            let fail = s.failNextWrite
            s.failNextWrite = false
            for element in mute.elements.keys.sorted() {
                s.mutes[mute.deviceUID, default: [:]][element] = mute.elements[element]!
                if fail { throw OutputVolumeError.writeFailed(-1) }
            }
        }
    }

    func failNextWrite() { state.withLock { $0.failNextWrite = true } }
    func change(_ uid: String, elements: [UInt32: Bool]) {
        state.withLock { $0.mutes[uid, default: [:]].merge(elements) { _, new in new } }
    }
    func selectDefault(_ uid: String) { state.withLock { $0.defaultUID = uid } }
    func remove(_ uid: String) { state.withLock { $0.mutes[uid] = nil } }
}
