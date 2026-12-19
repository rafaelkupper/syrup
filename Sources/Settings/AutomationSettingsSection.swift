import AppKit
import SwiftUI

struct AutomationSettingsSection: View {
    @Bindable var settings: AppSettings
    let helperPath: String
    let copyToClipboard: (String) -> Void

    init(
        settings: AppSettings,
        helperPath: String = CommandLineInstall.helperPath(),
        copyToClipboard: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        self.settings = settings
        self.helperPath = helperPath
        self.copyToClipboard = copyToClipboard
    }

    var body: some View {
        Section {
            LabeledContent {
                Text("Available")
                    .foregroundStyle(.secondary)
            } label: {
                Text(AutomationSettingsCopy.shortcutsTitle)
                Text(AutomationSettingsCopy.shortcutsDetail)
            }

            LabeledContent {
                Toggle(AutomationSettingsCopy.deepLinksTitle, isOn: $settings.allowDeepLinks)
                    .labelsHidden()
            } label: {
                Text(AutomationSettingsCopy.deepLinksTitle)
                Text(AutomationSettingsCopy.deepLinksDetail)
            }

            LabeledContent {
                Toggle(
                    AutomationSettingsCopy.deepLinksStartDictationTitle,
                    isOn: $settings.allowDeepLinksToStartDictation
                )
                .labelsHidden()
                .disabled(settings.allowDeepLinks == false)
            } label: {
                Text(AutomationSettingsCopy.deepLinksStartDictationTitle)
                Text(AutomationSettingsCopy.deepLinksStartDictationDetail)
            }
            .padding(.leading, 16)
            .opacity(settings.allowDeepLinks ? 1.0 : 0.6)

            LabeledContent {
                Toggle(AutomationSettingsCopy.commandLineTitle, isOn: $settings.allowCommandLine)
                    .labelsHidden()
            } label: {
                Text(AutomationSettingsCopy.commandLineTitle)
                Text(AutomationSettingsCopy.commandLineDetail)
            }

            if let installCommand = CommandLineInstall.installCommand(helperPath: helperPath) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button(AutomationSettingsCopy.copyPathButton) {
                            copyToClipboard(helperPath)
                        }
                        Button(AutomationSettingsCopy.copyInstallCommandButton) {
                            copyToClipboard(installCommand)
                        }
                    }
                } label: {
                    Text(AutomationSettingsCopy.helperPathTitle)
                    Text(helperPath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            } else {
                Text(AutomationSettingsCopy.translocationNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text(AutomationSettingsCopy.sectionTitle)
        } footer: {
            Text(AutomationSettingsCopy.footer)
                .font(.caption)
        }
    }
}
