import Foundation

/// Persisted snapshot of per-channel audio levels before Syrup temporarily lowered or raised them.
/// Stored in UserDefaults as a property-list dictionary `{deviceUID, original, <changedKey>}` so a
/// crash mid-recording can be recovered on the next launch.
struct LevelRestoreRecord: Equatable, Sendable {
    let deviceUID: String
    let original: [UInt32: Float32]
    let changed: [UInt32: Float32]

    init(deviceUID: String, original: [UInt32: Float32], changed: [UInt32: Float32]) {
        self.deviceUID = deviceUID
        self.original = original
        self.changed = changed
    }

    init?(propertyList raw: [String: Any], changedKey: String) {
        guard let uid = raw["deviceUID"] as? String, uid.isEmpty == false,
              let original = Self.channels(raw["original"]),
              let changed = Self.channels(raw[changedKey]),
              original.keys.sorted() == changed.keys.sorted() else {
            return nil
        }
        self.deviceUID = uid
        self.original = original
        self.changed = changed
    }

    func propertyList(changedKey: String) -> [String: Any] {
        [
            "deviceUID": deviceUID,
            "original": Self.encodeChannels(original),
            changedKey: Self.encodeChannels(changed),
        ]
    }

    /// Original levels for the channels whose current level is still within `tolerance` of what
    /// Syrup wrote. Channels missing from `current` or edited by the user or another app are omitted.
    func untouchedOriginals(current: [UInt32: Float32], tolerance: Float32) -> [UInt32: Float32] {
        original.filter { channel, _ in
            guard let level = current[channel], let expected = changed[channel] else { return false }
            return abs(level - expected) < tolerance
        }
    }

    private static func encodeChannels(_ channels: [UInt32: Float32]) -> [String: Float32] {
        Dictionary(uniqueKeysWithValues: channels.map { (String($0.key), $0.value) })
    }

    private static func channels(_ raw: Any?) -> [UInt32: Float32]? {
        guard let values = raw as? [String: NSNumber], values.isEmpty == false else { return nil }
        var channels: [UInt32: Float32] = [:]
        for (key, value) in values {
            guard let channel = UInt32(key), value.floatValue.isFinite,
                  (0...1).contains(value.floatValue) else { return nil }
            channels[channel] = value.floatValue
        }
        return channels
    }
}
