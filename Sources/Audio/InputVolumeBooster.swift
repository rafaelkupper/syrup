import Foundation

actor InputVolumeBooster {
    private static let restoreKey = "inputVolumeRestore"
    private static let changedKey = "raised"
    /// Exact IEEE-754 power-of-two tolerance (1/64 = 0.015625) so a single 1/64 volume step away
    /// from 1.0 counts as an intentional user edit while smaller hardware quantization still restores.
    private static let unchangedLevelTolerance: Float32 = 1.0 / 64.0
    private let controller: any InputVolumeControlling
    private let userDefaults: UserDefaults

    init(
        controller: any InputVolumeControlling,
        userDefaults: UserDefaults
    ) {
        self.controller = controller
        self.userDefaults = userDefaults
    }

    func raise(deviceUID: String) throws {
        guard restoreRecord() == nil,
              let original = try controller.volume(for: deviceUID) else { return }
        let channelsToRaise = original.channels.filter { $0.value < 1.0 }
        guard channelsToRaise.isEmpty == false else { return }
        let raised = channelsToRaise.mapValues { _ in Float32(1.0) }
        try save(LevelRestoreRecord(
            deviceUID: original.deviceUID,
            original: channelsToRaise,
            changed: raised
        ))
        do {
            try controller.setVolume(InputVolume(deviceUID: original.deviceUID, channels: raised))
        } catch {
            try? restore()
            throw error
        }
    }

    func restore() throws {
        guard let record = restoreRecord() else { return }
        if let current = try controller.volume(for: record.deviceUID) {
            let unchanged = record.untouchedOriginals(
                current: current.channels,
                tolerance: Self.unchangedLevelTolerance
            )
            if unchanged.isEmpty == false {
                try controller.setVolume(InputVolume(deviceUID: record.deviceUID, channels: unchanged))
            }
        }
        userDefaults.removeObject(forKey: Self.restoreKey)
        userDefaults.synchronize()
    }

    func restoreAfterCrash() throws {
        try restore()
    }

    private func save(_ record: LevelRestoreRecord) throws {
        userDefaults.set(record.propertyList(changedKey: Self.changedKey), forKey: Self.restoreKey)
        guard userDefaults.synchronize() else {
            userDefaults.removeObject(forKey: Self.restoreKey)
            throw InputVolumeError.restoreRecordNotSaved
        }
    }

    private func restoreRecord() -> LevelRestoreRecord? {
        guard let raw = userDefaults.dictionary(forKey: Self.restoreKey) else { return nil }
        guard let record = LevelRestoreRecord(propertyList: raw, changedKey: Self.changedKey) else {
            userDefaults.removeObject(forKey: Self.restoreKey)
            return nil
        }
        return record
    }
}
