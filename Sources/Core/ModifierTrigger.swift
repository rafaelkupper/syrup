import Foundation

/// Optional standalone modifier key that triggers dictation without a Carbon shortcut.
enum ModifierTrigger: String, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case fn = "fn"
    case rightCommand = "rightCommand"
    case rightOption = "rightOption"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: "Off"
        case .fn: "Fn"
        case .rightCommand: "Right ⌘"
        case .rightOption: "Right ⌥"
        }
    }

    var spokenName: String {
        switch self {
        case .off: "Off"
        case .fn: "Fn"
        case .rightCommand: "Right Command"
        case .rightOption: "Right Option"
        }
    }

    /// Reconciles canonical `"modifierTrigger"` with legacy `"dictateWithFnKey"` Bool on load (read-only).
    /// Preserves upgrades (missing string + legacy true -> .fn), downgrade edits (toggling Fn on/off in Syrup 1.1),
    /// and unknown future values (reads as .off without overwriting UserDefaults).
    static func stored(raw: String?, legacyFn: Bool) -> Self {
        guard let raw else { return legacyFn ? .fn : .off }
        guard let parsed = Self(rawValue: raw) else { return .off }
        switch parsed {
        case .fn:
            return legacyFn ? .fn : .off
        case .off, .rightCommand, .rightOption:
            return legacyFn ? .fn : parsed
        }
    }
}
