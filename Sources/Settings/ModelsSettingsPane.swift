import SwiftUI

/// The two things that do the work: speech recognition on this Mac, and the writing provider.
struct ModelsSettingsPane: View {
    @Bindable var settings: AppSettings
    let speechModels: SpeechModelCatalog
    let keychainStore: KeychainStore

    var body: some View {
        Form {
            SpeechModelsSection(speechModels: speechModels, workflows: settings.workflowList.workflows)
            Section("Downloaded speech models") {
                LabeledContent {
                    Picker("Unload idle speech models after", selection: $settings.speechModelIdleTimeout) {
                        ForEach(SpeechModelIdleTimeout.allCases) { timeout in
                            Text(timeout.displayName).tag(timeout)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Unload idle speech models after")
                    Text("Keeps downloads on this Mac. The next dictation uses Apple speech while the model reloads.")
                }
            }
            ProviderSections(settings: settings, keychainStore: keychainStore)
            ProviderProfilesSection(settings: settings, keychainStore: keychainStore)
            EarlyTransformationSection(settings: settings)
        }
        .formStyle(.grouped)
    }
}
