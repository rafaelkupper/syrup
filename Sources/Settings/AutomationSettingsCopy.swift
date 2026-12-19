import Foundation

/// Pure user-facing copy for **General > Automation**. Kept outside SwiftUI views so wording and
/// security disclosures stay directly testable.
enum AutomationSettingsCopy {
    static let sectionTitle = "Automation"
    static let shortcutsTitle = "Shortcuts & Spotlight"
    static let shortcutsDetail =
        "Start, stop, toggle, or cancel dictation, switch workflows, pause shortcuts, set a Focus filter, or transform text in Apple Shortcuts without touching your clipboard or history."

    static let deepLinksTitle = "Allow syrup:// links"
    static let deepLinksDetail =
        "Any webpage or app can open a syrup:// link to switch workflows, pause or resume link pauses, open Settings, or stop a link-started dictation. Links cannot stop or cancel a dictation started with a shortcut."

    static let deepLinksStartDictationTitle = "Let links start dictation"
    static let deepLinksStartDictationDetail =
        "Allows syrup://start and syrup://toggle links to record with your microphone. Link-started dictations always copy to the clipboard instead of pasting, and macOS shows the microphone indicator."

    static let commandLineTitle = "Allow the syrup command"
    static let commandLineDetail =
        "Listens on a local same-user socket while turned on so the bundled syrup command can inspect status, control dictation, switch workflows, and transform text."

    static let helperPathTitle = "Command path"
    static let copyPathButton = "Copy Path"
    static let copyInstallCommandButton = "Copy Install Command"
    static let translocationNotice =
        "Move Syrup.app into Applications before linking the syrup command. macOS is currently running Syrup from a temporary App Translocation path."

    static let footer =
        "Link and command-line switches stay on this Mac and are never included in exported configurations."
}
