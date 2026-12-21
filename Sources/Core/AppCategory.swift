import Foundation

/// Curated macOS application categories for automatic workflow routing using only the frontmost
/// bundle identifier (zero new TCC permissions; app identity stays on this Mac).
enum AppCategory: String, CaseIterable, Identifiable, Hashable, Sendable, Codable, CodingKeyRepresentable {
    case mail
    case messaging
    case coding
    case terminal
    case browsers
    case notesAndDocs

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mail: "Mail"
        case .messaging: "Messaging"
        case .coding: "Coding"
        case .terminal: "Terminal"
        case .browsers: "Browsers"
        case .notesAndDocs: "Notes & Docs"
        }
    }

    var systemImage: String {
        switch self {
        case .mail: "envelope"
        case .messaging: "bubble.left.and.bubble.right"
        case .coding: "chevron.left.forwardslash.chevron.right"
        case .terminal: "terminal"
        case .browsers: "globe"
        case .notesAndDocs: "doc.text"
        }
    }

    var exampleAppsSummary: String {
        switch self {
        case .mail:
            "Mail, Mimestream, Spark, Thunderbird, Outlook, Superhuman, …"
        case .messaging:
            "Messages, Slack, Discord, WhatsApp, Telegram, Signal, Teams, …"
        case .coding:
            "Xcode, VS Code, Cursor, Windsurf, Zed, Nova, Sublime Text, JetBrains, …"
        case .terminal:
            "Terminal, iTerm2, Ghostty, Warp, Alacritty, Kitty, WezTerm, …"
        case .browsers:
            "Safari, Chrome, Arc, Firefox, Brave, Edge, Orion, Vivaldi, Zen, …"
        case .notesAndDocs:
            "Notes, Obsidian, Notion, Bear, Craft, Pages, Word, Ulysses, Linear, …"
        }
    }

    /// Lowercased bundle identifiers belonging to this category. Disjoint across all cases.
    var bundleIDs: Set<String> {
        switch self {
        case .mail:
            [
                "com.apple.mail",
                "com.mimestream.mimestream",
                "com.readdle.smartemail-mac",
                "com.readdle.sparkdesktop",
                "com.readdle.sparkdesktop.appstore",
                "org.mozilla.thunderbird",
                "com.microsoft.outlook",
                "com.superhuman.electron",
                "com.superhuman.mail",
                "io.canarymail.canarymail",
                "io.canarymail.canarymail-setapp",
                "com.hey.app.desktop",
                "com.fastmail.mac.fastmail",
                "com.fastmail.fastmail",
                "it.bloop.airmail2",
                "it.bloop.airmail3",
                "it.bloop.airmail-setapp",
            ]
        case .messaging:
            [
                "com.apple.mobilesms",
                "com.tinyspeck.slackmacgap",
                "com.hnc.discord",
                "com.hnc.discordptb",
                "com.hnc.discordcanary",
                "net.whatsapp.whatsapp",
                "desktop.whatsapp",
                "ru.keepcoder.telegram",
                "org.telegram.desktop",
                "org.whispersystems.signal-desktop",
                "com.microsoft.teams2",
                "com.microsoft.teams",
                "org.zulip.zulip-electron",
                "im.riot.app",
                "im.beeper",
                "com.automattic.beeper.desktop",
            ]
        case .coding:
            [
                "com.apple.dt.xcode",
                "com.microsoft.vscode",
                "com.microsoft.vscodeinsiders",
                "com.todesktop.230313mzl4w4u92",
                "com.exafunction.windsurf",
                "com.codeium.windsurf",
                "dev.zed.zed",
                "dev.zed.zed-preview",
                "com.panic.nova",
                "com.sublimetext.4",
                "com.sublimetext.3",
                "com.jetbrains.intellij",
                "com.jetbrains.intellij.ce",
                "com.jetbrains.webstorm",
                "com.jetbrains.pycharm",
                "com.jetbrains.pycharm.ce",
                "com.jetbrains.goland",
                "com.jetbrains.clion",
                "com.jetbrains.rider",
                "com.jetbrains.rustrover",
                "com.jetbrains.phpstorm",
                "com.jetbrains.rubymine",
                "com.jetbrains.datagrip",
                "com.google.android.studio",
            ]
        case .terminal:
            [
                "com.apple.terminal",
                "com.googlecode.iterm2",
                "com.mitchellh.ghostty",
                "dev.warp.warp-stable",
                "dev.warp.warp-preview",
                "org.alacritty",
                "io.alacritty",
                "net.kovidgoyal.kitty",
                "com.github.wez.wezterm",
                "com.raphaelamorim.rio",
                "co.zeit.hyper",
            ]
        case .browsers:
            [
                "com.apple.safari",
                "com.apple.safaritechnologypreview",
                "com.google.chrome",
                "com.google.chrome.beta",
                "com.google.chrome.canary",
                "com.google.chrome.dev",
                "company.thebrowser.browser",
                "org.mozilla.firefox",
                "org.mozilla.firefoxdeveloperedition",
                "org.mozilla.nightly",
                "com.brave.browser",
                "com.brave.browser.beta",
                "com.brave.browser.nightly",
                "com.microsoft.edgemac",
                "com.microsoft.edgemac.beta",
                "com.microsoft.edgemac.dev",
                "com.microsoft.edgemac.canary",
                "com.kagi.kagimacos",
                "com.kagi.kagimacos.rc",
                "com.vivaldi.vivaldi",
                "app.zen-browser.zen",
                "io.github.zen-browser.zen",
                "company.thebrowser.dia",
                "com.sigmaos.sigmaos.macos",
            ]
        case .notesAndDocs:
            [
                "com.apple.notes",
                "md.obsidian",
                "notion.id",
                "net.shinyfrog.bear",
                "com.lukilabs.lukiapp",
                "com.apple.iwork.pages",
                "com.microsoft.word",
                "com.ulyssesapp.mac",
                "com.ulyssesapp.mac-setapp",
                "pro.writer.mac",
                "com.linear",
                "com.electron.logseq",
            ]
        }
    }

    private static let bundleIDLookup: [String: AppCategory] = {
        var lookup: [String: AppCategory] = [:]
        for category in allCases {
            for bundleID in category.bundleIDs {
                lookup[bundleID.lowercased()] = category
            }
        }
        return lookup
    }()

    /// Case-insensitive, deterministic category lookup for a macOS bundle identifier.
    static func category(forBundleID bundleID: String) -> AppCategory? {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.isEmpty == false else { return nil }
        return bundleIDLookup[normalized]
    }
}
