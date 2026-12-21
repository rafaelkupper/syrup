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
    private static let muteRestoreKey = "outputMuteRestore"
    private static let changedKey = "lowered"
    /// Devices round the level they are given. This stays below the smallest keyboard volume step (1/64), so a real user change still wins.
    private static let unchangedLevelTolerance: Float32 = 0.015
    private let controller: any OutputVolumeControlling
    private let muteController: (any OutputMuteControlling)?
    private let userDefaults: UserDefaults

    init(
        controller: any OutputVolumeControlling = CoreAudioOutputVolumeController(),
        muteController: (any OutputMuteControlling)? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.controller = controller
        self.muteController = muteController
        self.userDefaults = userDefaults
    }

    func lower() throws {
        try scale(by: 0.3)
    }

    func mute() throws {
        guard restoreRecord() == nil, muteRestoreRecord() == nil else { return }
        guard let current = try muteController?.defaultOutputMute() else {
            try scale(by: 0)
            return
        }
        let elementsToMute = current.elements.keys.filter { current.elements[$0] == false }.sorted()
        guard elementsToMute.isEmpty == false else { return }
        try saveMute(MuteRestoreRecord(deviceUID: current.deviceUID, elements: elementsToMute))
        let muted = Dictionary(uniqueKeysWithValues: elementsToMute.map { ($0, true) })
        do {
            try muteController?.setMute(OutputMute(deviceUID: current.deviceUID, elements: muted))
        } catch {
            try? restore()
            throw error
        }
    }

    func restore() throws {
        try restoreMute()
        try restoreVolume()
    }

    func restoreAfterCrash() throws {
        try restore()
    }

    private func scale(by factor: Float32) throws {
        guard restoreRecord() == nil,
              muteRestoreRecord() == nil,
              let original = try controller.defaultOutputVolume(),
              original.channels.isEmpty == false else { return }
        let lowered = OutputVolume(
            deviceUID: original.deviceUID,
            channels: original.channels.mapValues { $0 * factor }
        )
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

    private func restoreVolume() throws {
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

    private func restoreMute() throws {
        guard let record = muteRestoreRecord() else { return }
        if let current = try muteController?.mute(for: record.deviceUID) {
            let stillMuted = record.elements.filter { current.elements[$0] == true }
            if stillMuted.isEmpty == false {
                let unmuted = Dictionary(uniqueKeysWithValues: stillMuted.map { ($0, false) })
                try muteController?.setMute(OutputMute(deviceUID: record.deviceUID, elements: unmuted))
            }
        }
        userDefaults.removeObject(forKey: Self.muteRestoreKey)
        userDefaults.synchronize()
    }

    private struct MuteRestoreRecord {
        let deviceUID: String
        let elements: [UInt32]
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

    private func saveMute(_ record: MuteRestoreRecord) throws {
        userDefaults.set([
            "deviceUID": record.deviceUID,
            "elements": record.elements.map { Int($0) },
        ], forKey: Self.muteRestoreKey)
        guard userDefaults.synchronize() else {
            userDefaults.removeObject(forKey: Self.muteRestoreKey)
            throw OutputVolumeError.restoreRecordNotSaved
        }
    }

    private func muteRestoreRecord() -> MuteRestoreRecord? {
        guard let raw = userDefaults.dictionary(forKey: Self.muteRestoreKey) else { return nil }
        guard let uid = raw["deviceUID"] as? String, uid.isEmpty == false,
              let rawElements = raw["elements"] as? [NSNumber], rawElements.isEmpty == false else {
            userDefaults.removeObject(forKey: Self.muteRestoreKey)
            return nil
        }
        var elements: [UInt32] = []
        var seen: Set<UInt32> = []
        for number in rawElements {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let element = UInt32(exactly: number.int64Value) else {
                userDefaults.removeObject(forKey: Self.muteRestoreKey)
                return nil
            }
            if seen.insert(element).inserted {
                elements.append(element)
            }
        }
        return MuteRestoreRecord(deviceUID: uid, elements: elements)
    }
}
