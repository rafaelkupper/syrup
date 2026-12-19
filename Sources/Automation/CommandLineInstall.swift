import Foundation

/// Resolves the embedded `Contents/Helpers/syrup` binary path and builds a safe, non-overwriting
/// symlink command for `~/.local/bin/syrup`.
enum CommandLineInstall {
    static let translocationMarker = "/AppTranslocation/"

    static func helperURL(bundleURL: URL = Bundle.main.bundleURL) -> URL {
        bundleURL.appending(path: "Contents/Helpers/syrup", directoryHint: .notDirectory)
    }

    static func helperPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        helperURL(bundleURL: bundleURL).path(percentEncoded: false)
    }

    static func isTranslocated(path: String) -> Bool {
        path.contains(translocationMarker)
    }

    static func shellSingleQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Returns a non-overwriting `ln -s` command with no `sudo`, or `nil` when running from an
    /// App Translocation path or when the helper path is empty.
    static func installCommand(helperPath: String) -> String? {
        let trimmed = helperPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, isTranslocated(path: trimmed) == false else {
            return nil
        }
        return #"mkdir -p "$HOME/.local/bin" && ln -s \#(shellSingleQuoted(trimmed)) "$HOME/.local/bin/syrup""#
    }
}
