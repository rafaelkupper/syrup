import Foundation

/// Pure, testable copy for background audio controls in Settings and the workflow editor.
enum BackgroundAudioCopy {
    static func caption(_ mode: BackgroundAudioMode) -> String {
        switch mode {
        case .keepPlaying:
            "Other audio is left alone"
        case .lower:
            "Turns the Mac down to 30%, then restores it"
        case .mute:
            "Mutes the Mac, then restores it. Syrup's start sound is muted too."
        }
    }

    static func defaultTitle(global: BackgroundAudioMode) -> String {
        "Default (\(global.displayName))"
    }

    static let workflowCaption = "Only while this workflow records"
}
