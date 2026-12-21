import Foundation

/// Pure, testable presentation model for the Microphones management list in Dictation settings.
struct MicrophoneRow: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case starred(rank: Int, canMoveUp: Bool, canMoveDown: Bool)
        case normal
        case excluded
    }

    let uid: String
    let name: String
    let isConnected: Bool
    let state: State

    var id: String { uid }

    var statusText: String? {
        isConnected ? nil : "Not connected"
    }

    var accessibilityValue: String {
        let base: String = switch state {
        case .starred(let rank, _, _):
            "Starred, priority \(rank)"
        case .normal:
            ""
        case .excluded:
            "Excluded"
        }
        if isConnected {
            return base
        }
        return base.isEmpty ? "Not connected" : "\(base), not connected"
    }

    var starButtonLabel: String {
        if case .starred = state {
            "Remove star from \(name)"
        } else {
            "Star \(name)"
        }
    }

    var moveUpLabel: String { "Move \(name) up" }
    var moveDownLabel: String { "Move \(name) down" }

    var excludeButtonLabel: String {
        state == .excluded ? "Include \(name)" : "Exclude \(name)"
    }
}

enum MicrophoneRows {
    /// Builds ordered rows: starred by priority, other connected, excluded.
    /// Connected mics use their live name; disconnected remembered entries keep their last-seen name.
    static func rows(
        devices: [AudioInputDevice]?,
        preferences: MicrophonePreferences
    ) -> [MicrophoneRow] {
        var connected: [AudioInputDevice] = []
        var connectedByUID: [String: AudioInputDevice] = [:]
        for device in devices ?? [] {
            guard device.id.isEmpty == false, connectedByUID[device.id] == nil else { continue }
            connectedByUID[device.id] = device
            connected.append(device)
        }

        let starredUIDs = Set(preferences.starredUIDs)
        let excludedUIDs = preferences.excludedUIDs
        let starredCount = preferences.starred.count
        var result: [MicrophoneRow] = []

        for (index, entry) in preferences.starred.enumerated() {
            let live = connectedByUID[entry.uid]
            result.append(MicrophoneRow(
                uid: entry.uid,
                name: live?.name ?? entry.name,
                isConnected: live != nil,
                state: .starred(
                    rank: index + 1,
                    canMoveUp: index > 0,
                    canMoveDown: index + 1 < starredCount
                )
            ))
        }

        for device in connected
        where starredUIDs.contains(device.id) == false && excludedUIDs.contains(device.id) == false {
            result.append(MicrophoneRow(
                uid: device.id,
                name: device.name,
                isConnected: true,
                state: .normal
            ))
        }

        for entry in preferences.excluded {
            let live = connectedByUID[entry.uid]
            result.append(MicrophoneRow(
                uid: entry.uid,
                name: live?.name ?? entry.name,
                isConnected: live != nil,
                state: .excluded
            ))
        }

        return result
    }
}
