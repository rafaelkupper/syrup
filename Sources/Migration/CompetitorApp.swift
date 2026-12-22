import Foundation

/// Supported dictation apps for user-initiated, read-only migration of personal vocabulary,
/// replacements, and text-only dictation history (audio is never read or copied).
enum CompetitorApp: String, CaseIterable, Identifiable, Hashable, Sendable {
    case superwhisper
    case wisprFlow
    case aquaVoice
    case typeless
    case willowVoice

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .superwhisper: "Superwhisper"
        case .wisprFlow: "Wispr Flow"
        case .aquaVoice: "Aqua Voice"
        case .typeless: "Typeless"
        case .willowVoice: "Willow Voice"
        }
    }

    func candidateDirectories(homeDirectory: URL) -> [URL] {
        let appSupport = homeDirectory
            .appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: "Application Support", directoryHint: .isDirectory)
        switch self {
        case .superwhisper:
            return [
                homeDirectory.appending(path: "superwhisper", directoryHint: .isDirectory),
                homeDirectory
                    .appending(path: "Documents", directoryHint: .isDirectory)
                    .appending(path: "superwhisper", directoryHint: .isDirectory),
            ]
        case .wisprFlow:
            return [
                appSupport.appending(path: "Wispr Flow", directoryHint: .isDirectory),
            ]
        case .aquaVoice:
            return [
                appSupport.appending(path: "Aqua Voice", directoryHint: .isDirectory),
                appSupport.appending(path: "AquaVoice", directoryHint: .isDirectory),
                appSupport.appending(path: "com.aquavoice.aqua", directoryHint: .isDirectory),
            ]
        case .typeless:
            return [
                appSupport.appending(path: "Typeless", directoryHint: .isDirectory),
                appSupport.appending(path: "com.typeless.app", directoryHint: .isDirectory),
            ]
        case .willowVoice:
            return [
                appSupport.appending(path: "Willow Voice", directoryHint: .isDirectory),
                appSupport.appending(path: "WillowVoice", directoryHint: .isDirectory),
                appSupport.appending(path: "Willow", directoryHint: .isDirectory),
            ]
        }
    }

    /// Only for a scan the user asked for: one candidate is in Documents, and looking there can make
    /// macOS ask for permission.
    static func detectInstalled(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [DetectedCompetitorApp] {
        var detected: [DetectedCompetitorApp] = []
        for app in allCases {
            for directory in app.candidateDirectories(homeDirectory: homeDirectory) {
                if directoryLooksPopulated(directory, fileManager: fileManager) {
                    detected.append(DetectedCompetitorApp(app: app, rootURL: directory))
                    break
                }
            }
        }
        return detected
    }

    private static func directoryLooksPopulated(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return false
        }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return entries.contains { entry in
            let ext = entry.pathExtension.lowercased()
            if ["sqlite", "sqlite3", "db", "json"].contains(ext) {
                return true
            }
            let name = entry.lastPathComponent.lowercased()
            if name == "settings" || name == "recordings" {
                return (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            return false
        }
    }
}

struct DetectedCompetitorApp: Identifiable, Equatable, Sendable {
    let app: CompetitorApp
    let rootURL: URL

    var id: String { app.id }
}
