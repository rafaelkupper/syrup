import Foundation
import Testing
@testable import Syrup

struct ConfigurationCopyTests {
    @Test
    func importConfirmationFormatsCountsAndSafetyBoundary() {
        let singular = ConfigurationCopy.importConfirmation(for: ConfigurationImportSummary(
            workflowCount: 1,
            glossaryTermCount: 1,
            replacementCount: 1,
            providerProfileCount: 1,
            profilesNeedingKeysCount: 1
        ))
        #expect(singular.message == "Replace your Syrup configuration?")
        #expect(singular.confirmTitle == "Replace Configuration")
        #expect(singular.detail.contains("1 workflow, 1 glossary term, 1 replacement, and 1 provider profile"))
        #expect(singular.detail.contains("app routing, delivery, shortcut mode, modifier key, and endpoint settings"))
        #expect(singular.detail.contains("saved API keys, history, usage stats, privacy settings, recorded keyboard shortcuts, and microphone stay untouched"))

        let plural = ConfigurationCopy.importConfirmation(for: ConfigurationImportSummary(
            workflowCount: 3,
            glossaryTermCount: 0,
            replacementCount: 2,
            providerProfileCount: 4,
            profilesNeedingKeysCount: 2
        ))
        #expect(plural.detail.contains("3 workflows, 0 glossary terms, 2 replacements, and 4 provider profiles"))
    }

    @Test
    func importSuccessAlertHandlesZeroOneAndMultipleProfilesNeedingKeys() {
        let none = ConfigurationCopy.importSuccessAlert(for: ConfigurationImportSummary(
            workflowCount: 2,
            glossaryTermCount: 1,
            replacementCount: 0,
            providerProfileCount: 1,
            profilesNeedingKeysCount: 0
        ))
        #expect(none.title == "Configuration imported")
        #expect(none.message.contains("2 workflows"))
        #expect(none.message.contains("API key") == false)

        let one = ConfigurationCopy.importSuccessAlert(for: ConfigurationImportSummary(
            workflowCount: 1,
            glossaryTermCount: 0,
            replacementCount: 0,
            providerProfileCount: 1,
            profilesNeedingKeysCount: 1
        ))
        #expect(one.message.contains("1 imported provider profile has no saved API key yet"))

        let multiple = ConfigurationCopy.importSuccessAlert(for: ConfigurationImportSummary(
            workflowCount: 1,
            glossaryTermCount: 0,
            replacementCount: 0,
            providerProfileCount: 3,
            profilesNeedingKeysCount: 2
        ))
        #expect(multiple.message.contains("2 imported provider profiles have no saved API keys yet"))
    }

    @Test
    func everyTransferErrorMapsToFixedPrivacySafeImportAndExportAlerts() {
        let cases: [(ConfigurationTransferError, String)] = [
            (.codec(.unreadableFile), "The file couldn't be read."),
            (.codec(.tooLarge), "The file is larger than 4 MB."),
            (.codec(.notAConfigurationFile), "This looks like a glossary export, not a Syrup configuration file. Import it in the Glossary tab instead."),
            (.codec(.invalidDocument), "The file isn't a valid Syrup configuration."),
            (.codec(.newerVersion), "This file was exported by a newer version of Syrup."),
            (.codec(.tooManyRecords), "The file has more entries than Syrup allows."),
            (.codec(.invalidEndpoint), "The file contains an invalid server URL or model name."),
            (.protectedByNewerVersion, "Your saved settings were written by a newer version of Syrup and can't be replaced by this build."),
            (.credentialConflict, "This configuration changes the server URL of an endpoint that already has a saved API key. Remove that key in Models first so Syrup never sends it to a different server."),
            (.secretCheckFailed, "Syrup couldn't check your local secret store, so the import was stopped."),
            (.runInProgress, "Wait for the current dictation to finish before importing a configuration."),
        ]

        for (error, expectedMessage) in cases {
            #expect(
                ConfigurationCopy.importErrorAlert(for: error)
                    == .init(title: "Couldn't import configuration", message: expectedMessage)
            )
        }

        #expect(
            ConfigurationCopy.exportErrorAlert(for: .protectedByNewerVersion)
                == .init(
                    title: "Couldn't export configuration",
                    message: "Your saved settings were written by a newer version of Syrup and can't be exported by this build."
                )
        )
        #expect(
            ConfigurationCopy.exportErrorAlert(for: .codec(.invalidEndpoint))
                == .init(
                    title: "Couldn't export configuration",
                    message: "Check your OpenAI-compatible server URL and model settings in Models before exporting."
                )
        )
        #expect(
            ConfigurationCopy.exportErrorAlert(for: .codec(.tooLarge))
                == .init(
                    title: "Couldn't export configuration",
                    message: "The file is larger than 4 MB."
                )
        )
    }
}
