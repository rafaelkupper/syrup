import Foundation

struct OutputVolume: Equatable, Sendable {
    let deviceUID: String
    let channels: [UInt32: Float32]
}

protocol OutputVolumeControlling: Sendable {
    func defaultOutputVolume() throws -> OutputVolume?
    func volume(for deviceUID: String) throws -> OutputVolume?
    func setVolume(_ volume: OutputVolume) throws
}

enum OutputVolumeError: Error {
    case readFailed(Int32)
    case writeFailed(Int32)
    case restoreRecordNotSaved
}

actor OutputDucker {
    private static let restoreKey = "outputVolumeRestore"
    private static let changedKey = "lowered"
    /// Devices round the level they are given. This stays below the smallest keyboard volume step (1/64), so a real user change still wins.
    private static let unchangedLevelTolerance: Float32 = 0.015
    private let controller: any OutputVolumeControlling
    private let userDefaults: UserDefaults

    init(
        controller: any OutputVolumeControlling = CoreAudioOutputVolumeController(),
        userDefaults: UserDefaults = .standard
    ) {
        self.controller = controller
        self.userDefaults = userDefaults
    }

    func lower() throws {
        guard restoreRecord() == nil,
              let original = try controller.defaultOutputVolume(),
              original.channels.isEmpty == false else { return }
        let lowered = OutputVolume(deviceUID: original.deviceUID,
            channels: original.channels.mapValues { $0 * 0.3 })
        try save(LevelRestoreRecord(
            deviceUID: original.deviceUID,
            original: original.channels,
            changed: lowered.channels
        ))
        do {
            try controller.setVolume(lowered)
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
                try controller.setVolume(OutputVolume(deviceUID: record.deviceUID, channels: unchanged))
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
            throw OutputVolumeError.restoreRecordNotSaved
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
