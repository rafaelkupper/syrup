import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsPane: View {
    @Environment(\.openWindow) private var openWindow
    let updates: UpdateController
    @Bindable var settings: AppSettings
    let keychainStore: KeychainStore
    let canImportConfiguration: () -> Bool
    let onConfigurationImported: () -> Void
    @State private var launchAtLogin = LaunchAtLoginController()
    @State private var isExportingConfiguration = false
    @State private var exportDocument = ConfigurationExportDocument(data: Data())
    @State private var isImportingConfiguration = false
    @State private var isReadingImport = false
    @State private var transferAlert: ConfigurationCopy.Alert?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Toggle(
                        "Open Syrup at login",
                        isOn: Binding(
                            get: { launchAtLogin.isEnabled },
                            set: { launchAtLogin.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                } label: {
                    Text("Open Syrup at login")
                    if let errorMessage = launchAtLogin.errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }

            Section("Appearance") {
                LabeledContent("Theme") {
                    Picker("Theme", selection: $settings.appAppearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.displayName).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                LabeledContent {
                    Toggle("Show Syrup in Dock", isOn: $settings.showInDock)
                        .labelsHidden()
                } label: {
                    Text("Show Syrup in Dock")
                    Text("Also show Syrup in the Dock and Command-Tab switcher alongside the menu bar icon.")
                }
            }

            Section {
                LabeledContent {
                    Toggle(
                        "Check for updates automatically",
                        isOn: Binding(
                            get: { updates.automaticallyChecksForUpdates },
                            set: { updates.automaticallyChecksForUpdates = $0 }
                        )
                    )
                    .labelsHidden()
                } label: {
                    Text("Check for updates automatically")
                }

                LabeledContent {
                    Button(updates.updateAvailable ? "Update Available…" : "Check Now") {
                        updates.checkForUpdates()
                    }
                    .disabled(updates.canCheckForUpdates == false)
                } label: {
                    Text(Self.versionLabel)
                    Text(lastCheckText)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("Updates wait until a dictation finishes.")
                    .font(.caption)
            }

            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Export Configuration…", action: beginExport)
                        Button("Import Configuration…") {
                            isImportingConfiguration = true
                        }
                        .disabled(canImportConfiguration() == false || isReadingImport)
                    }
                } label: {
                    Text("Portable settings")
                    Text("Workflows, glossary, replacements, provider profiles, and preferences.")
                }
            } header: {
                Text("Configuration")
            } footer: {
                Text("Exports never include API keys, history, usage stats, privacy settings, shortcuts, or your microphone.")
                    .font(.caption)
            }

            AutomationSettingsSection(settings: settings)

            Section("Setup") {
                LabeledContent {
                    Button("Show Welcome Again") {
                        openWindow(id: OnboardingWindow.id)
                        NSApp.activate()
                    }
                } label: {
                    Text("Welcome guide")
                    Text("Goes through permissions, language, and AI provider again. Keeps your current settings.")
                }
            }
        }
        .formStyle(.grouped)
        .fileExporter(
            isPresented: $isExportingConfiguration,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "syrup-configuration",
            onCompletion: handleExportCompletion
        )
        .background {
            Color.clear
                .fileImporter(
                    isPresented: $isImportingConfiguration,
                    allowedContentTypes: [.json],
                    onCompletion: handleImportCompletion
                )
        }
        .alert(
            transferAlert?.title ?? "",
            isPresented: Binding(
                get: { transferAlert != nil },
                set: { if $0 == false { transferAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                transferAlert = nil
            }
        } message: {
            Text(transferAlert?.message ?? "")
        }
        .onAppear {
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private func beginExport() {
        do {
            let data = try settings.exportConfigurationData()
            exportDocument = ConfigurationExportDocument(data: data)
            isExportingConfiguration = true
        } catch let error as ConfigurationTransferError {
            transferAlert = ConfigurationCopy.exportErrorAlert(for: error)
        } catch {
            transferAlert = ConfigurationCopy.exportErrorAlert(for: .codec(.invalidDocument))
        }
    }

    private func handleExportCompletion(_ result: Result<URL, any Error>) {
        if case .failure(let error) = result,
           (error as? CocoaError)?.code != .userCancelled {
            transferAlert = ConfigurationCopy.exportErrorAlert(for: .codec(.unreadableFile))
        }
    }

    private func handleImportCompletion(_ result: Result<URL, any Error>) {
        switch result {
        case .failure:
            transferAlert = ConfigurationCopy.importErrorAlert(for: .codec(.unreadableFile))
        case .success(let url):
            guard canImportConfiguration() else {
                transferAlert = ConfigurationCopy.importErrorAlert(for: .runInProgress)
                return
            }
            isReadingImport = true
            Task { @MainActor in
                defer { isReadingImport = false }
                let decoded = await Task.detached(priority: .userInitiated) { () -> Result<PortableConfiguration, ConfigurationTransferError> in
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    do {
                        return .success(try ConfigurationCodec.decode(fileAt: url))
                    } catch let error as ConfigurationCodecError {
                        return .failure(.codec(error))
                    } catch {
                        return .failure(.codec(.unreadableFile))
                    }
                }.value

                switch decoded {
                case .failure(let error):
                    transferAlert = ConfigurationCopy.importErrorAlert(for: error)
                case .success(let configuration):
                    guard canImportConfiguration() else {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: .runInProgress)
                        return
                    }
                    let preview: ConfigurationImportSummary
                    do {
                        preview = try settings.preflightConfigurationImport(
                            configuration,
                            keychainStore: keychainStore
                        )
                    } catch let error as ConfigurationTransferError {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: error)
                        return
                    } catch {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: .codec(.invalidDocument))
                        return
                    }

                    let confirmation = ConfigurationCopy.importConfirmation(for: preview)
                    guard confirmDestructiveAction(
                        message: confirmation.message,
                        detail: confirmation.detail,
                        confirmTitle: confirmation.confirmTitle
                    ) else { return }

                    guard canImportConfiguration() else {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: .runInProgress)
                        return
                    }

                    do {
                        let applied = try settings.applyConfiguration(
                            configuration,
                            keychainStore: keychainStore
                        )
                        onConfigurationImported()
                        transferAlert = ConfigurationCopy.importSuccessAlert(for: applied)
                    } catch let error as ConfigurationTransferError {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: error)
                    } catch {
                        transferAlert = ConfigurationCopy.importErrorAlert(for: .codec(.invalidDocument))
                    }
                }
            }
        }
    }

    private var lastCheckText: String {
        if updates.updateAvailable { return "A new version is ready to install" }
        guard let date = updates.lastUpdateCheckDate else { return "Not checked yet" }
        return "Last checked \(date.formatted(.relative(presentation: .named)))"
    }

    private static var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Syrup \(version) (\(build))"
    }
}
