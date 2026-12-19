import Foundation

/// Fixed privacy-safe copy for portable configuration export/import dialogs and alerts.
/// Never interpolates raw error descriptions, profile names, endpoint URLs, or file paths.
enum ConfigurationCopy {
    struct Alert: Equatable, Sendable {
        let title: String
        let message: String
    }

    struct Confirmation: Equatable, Sendable {
        let message: String
        let detail: String
        let confirmTitle: String
    }

    static func importConfirmation(for summary: ConfigurationImportSummary) -> Confirmation {
        let counts = countSummary(for: summary)
        let detail = "This file contains \(counts). Importing replaces your current workflows, glossary, replacements, provider profiles, app routing, delivery, shortcut mode, modifier key, and endpoint settings. Your saved API keys, history, usage stats, privacy settings, recorded keyboard shortcuts, and microphone stay untouched."
        return Confirmation(
            message: "Replace your Syrup configuration?",
            detail: detail,
            confirmTitle: "Replace Configuration"
        )
    }

    static func importSuccessAlert(for summary: ConfigurationImportSummary) -> Alert {
        var message = "Imported \(countSummary(for: summary))."
        if summary.profilesNeedingKeysCount > 0 {
            if summary.profilesNeedingKeysCount == 1 {
                message += " 1 imported provider profile has no saved API key yet — add it in Models if its server requires one."
            } else {
                message += " \(summary.profilesNeedingKeysCount) imported provider profiles have no saved API keys yet — add them in Models if their servers require one."
            }
        }
        return Alert(title: "Configuration imported", message: message)
    }

    static func importErrorAlert(for error: ConfigurationTransferError) -> Alert {
        Alert(title: "Couldn't import configuration", message: message(for: error))
    }

    static func exportErrorAlert(for error: ConfigurationTransferError) -> Alert {
        let text: String = switch error {
        case .protectedByNewerVersion:
            "Your saved settings were written by a newer version of Syrup and can't be exported by this build."
        case .codec(.invalidEndpoint):
            "Check your OpenAI-compatible server URL and model settings in Models before exporting."
        default:
            message(for: error)
        }
        return Alert(title: "Couldn't export configuration", message: text)
    }

    static func message(for error: ConfigurationTransferError) -> String {
        switch error {
        case .codec(.unreadableFile):
            "The file couldn't be read."
        case .codec(.tooLarge):
            "The file is larger than 4 MB."
        case .codec(.notAConfigurationFile):
            "This looks like a glossary export, not a Syrup configuration file. Import it in the Glossary tab instead."
        case .codec(.invalidDocument):
            "The file isn't a valid Syrup configuration."
        case .codec(.newerVersion):
            "This file was exported by a newer version of Syrup."
        case .codec(.tooManyRecords):
            "The file has more entries than Syrup allows."
        case .codec(.invalidEndpoint):
            "The file contains an invalid server URL or model name."
        case .protectedByNewerVersion:
            "Your saved settings were written by a newer version of Syrup and can't be replaced by this build."
        case .credentialConflict:
            "This configuration changes the server URL of an endpoint that already has a saved API key. Remove that key in Models first so Syrup never sends it to a different server."
        case .secretCheckFailed:
            "Syrup couldn't check your local secret store, so the import was stopped."
        case .runInProgress:
            "Wait for the current dictation to finish before importing a configuration."
        }
    }

    private static func countSummary(for summary: ConfigurationImportSummary) -> String {
        [
            pluralized(summary.workflowCount, singular: "workflow", plural: "workflows"),
            pluralized(summary.glossaryTermCount, singular: "glossary term", plural: "glossary terms"),
            pluralized(summary.replacementCount, singular: "replacement", plural: "replacements"),
            pluralized(summary.providerProfileCount, singular: "provider profile", plural: "provider profiles"),
        ].formatted(.list(type: .and))
    }

    private static func pluralized(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}
