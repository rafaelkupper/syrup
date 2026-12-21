import Foundation

/// A microphone remembered by its CoreAudio device UID together with its last-seen display name
/// so unplugged starred or excluded devices stay visible and manageable in Settings.
struct RememberedMicrophone: Equatable, Sendable, Codable {
    let uid: String
    var name: String
}

/// Machine-local ordered starred priority list and excluded microphone list.
/// Lives in `Sources/Audio/` so Core and portable configuration exports can never reference hardware UIDs.
struct MicrophonePreferences: Equatable, Sendable, Codable {
    static let currentVersion = 1
    static let maximumEntriesPerList = 200

    let version: Int
    private(set) var starred: [RememberedMicrophone]
    private(set) var excluded: [RememberedMicrophone]

    init(
        version: Int = Self.currentVersion,
        starred: [RememberedMicrophone] = [],
        excluded: [RememberedMicrophone] = []
    ) {
        self.version = version
        let normalized = Self.normalize(starred: starred, excluded: excluded)
        self.starred = normalized.starred
        self.excluded = normalized.excluded
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        let rawStarred = try container.decodeIfPresent([RememberedMicrophone].self, forKey: .starred) ?? []
        let rawExcluded = try container.decodeIfPresent([RememberedMicrophone].self, forKey: .excluded) ?? []
        let normalized = Self.normalize(starred: rawStarred, excluded: rawExcluded)
        starred = normalized.starred
        excluded = normalized.excluded
    }

    var starredUIDs: [String] { starred.map(\.uid) }
    var excludedUIDs: Set<String> { Set(excluded.map(\.uid)) }

    mutating func star(uid: String, name: String) {
        guard uid.isEmpty == false else { return }
        if let index = starred.firstIndex(where: { $0.uid == uid }) {
            starred[index].name = name
            return
        }
        guard starred.count < Self.maximumEntriesPerList else { return }
        excluded.removeAll { $0.uid == uid }
        starred.append(RememberedMicrophone(uid: uid, name: name))
    }

    mutating func unstar(uid: String) {
        starred.removeAll { $0.uid == uid }
    }

    mutating func moveStarred(uid: String, by offset: Int) {
        guard offset != 0, let index = starred.firstIndex(where: { $0.uid == uid }) else { return }
        let destination = index + offset
        guard starred.indices.contains(destination) else { return }
        let item = starred.remove(at: index)
        starred.insert(item, at: destination)
    }

    mutating func exclude(uid: String, name: String) {
        guard uid.isEmpty == false else { return }
        if let index = excluded.firstIndex(where: { $0.uid == uid }) {
            excluded[index].name = name
            return
        }
        guard excluded.count < Self.maximumEntriesPerList else { return }
        starred.removeAll { $0.uid == uid }
        excluded.append(RememberedMicrophone(uid: uid, name: name))
    }

    mutating func include(uid: String) {
        excluded.removeAll { $0.uid == uid }
    }

    /// Refreshes last-seen display names for currently connected microphones without pruning unplugged entries.
    /// Returns `true` only when at least one stored name actually changed.
    @discardableResult
    mutating func refreshNames(from devices: [AudioInputDevice]) -> Bool {
        let namesByUID = Dictionary(
            devices.compactMap { device -> (String, String)? in
                guard device.id.isEmpty == false, device.name.isEmpty == false else { return nil }
                return (device.id, device.name)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var changed = false
        for index in starred.indices {
            if let liveName = namesByUID[starred[index].uid], starred[index].name != liveName {
                starred[index].name = liveName
                changed = true
            }
        }
        for index in excluded.indices {
            if let liveName = namesByUID[excluded[index].uid], excluded[index].name != liveName {
                excluded[index].name = liveName
                changed = true
            }
        }
        return changed
    }

    private static func normalize(
        starred rawStarred: [RememberedMicrophone],
        excluded rawExcluded: [RememberedMicrophone]
    ) -> (starred: [RememberedMicrophone], excluded: [RememberedMicrophone]) {
        var excludedList: [RememberedMicrophone] = []
        var excludedSet: Set<String> = []
        for entry in rawExcluded {
            guard entry.uid.isEmpty == false,
                  excludedList.count < maximumEntriesPerList,
                  excludedSet.insert(entry.uid).inserted else { continue }
            excludedList.append(entry)
        }

        var starredList: [RememberedMicrophone] = []
        var starredSet: Set<String> = []
        for entry in rawStarred {
            guard entry.uid.isEmpty == false,
                  excludedSet.contains(entry.uid) == false,
                  starredList.count < maximumEntriesPerList,
                  starredSet.insert(entry.uid).inserted else { continue }
            starredList.append(entry)
        }

        return (starredList, excludedList)
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case starred
        case excluded
    }
}
