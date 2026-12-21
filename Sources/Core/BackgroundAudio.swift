import Foundation

/// How Syrup treats other audio playing on this Mac while recording dictation.
enum BackgroundAudioMode: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case keepPlaying
    case lower
    case mute

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .keepPlaying: "Keep playing"
        case .lower: "Lower"
        case .mute: "Mute"
        }
    }

    /// Reconciles canonical `"backgroundAudioMode"` with legacy `"lowerOtherAudioWhileRecording"` Bool on load (read-only).
    /// The legacy Bool is the authority on on/off so downgrade edits in older builds take effect cleanly;
    /// the string refines "on" between `.lower` and `.mute`. Unknown future values load without writing back.
    static func stored(raw: String?, legacyLowers: Bool) -> Self {
        guard legacyLowers else { return .keepPlaying }
        guard let raw, let parsed = Self(rawValue: raw), parsed != .keepPlaying else {
            return .lower
        }
        return parsed
    }
}
