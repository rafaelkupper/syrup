import AppKit
import SwiftUI

/// Reusable live-editing endpoint controls (Base URL, HTTP warning, Model, API key, Test Connection),
/// shared by the default OpenAI-compatible server and each named provider profile.
struct EndpointFields: View {
    @Binding var baseURL: String
    @Binding var modelName: String
    let account: KeychainStore.Account
    let keychainStore: KeychainStore
    let endpointTester = OpenAICompatibleEndpointTester()

    @State private var apiKeyInput = ""
    @State private var hasStoredAPIKey = false
    @State private var isEditingAPIKey = false
    @State private var connectionTest = EndpointConnectionTest()

    var body: some View {
        LabeledContent("Base URL") {
            TextField("Base URL", text: $baseURL)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: 260)
        }

        if EndpointPolicy.isUnencryptedRemote(baseURL) {
            Label(
                "This server uses http, so your API key and text travel unencrypted. Use https unless the server is on a network you trust.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.callout)
            .foregroundStyle(.orange)
        }

        LabeledContent("Model") {
            TextField("Model", text: $modelName)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: 260)
        }

        if isEditingAPIKey {
            LabeledContent("New API key") {
                HStack(spacing: 8) {
                    SecureField("sk-…", text: $apiKeyInput)
                        .labelsHidden()
                        .frame(width: 220)
                        .onSubmit(saveAPIKey)
                    Button("Save", action: saveAPIKey)
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") {
                        apiKeyInput = ""
                        isEditingAPIKey = false
                    }
                }
            }
        } else {
            LabeledContent {
                HStack(spacing: 8) {
                    StatusPill(
                        text: hasStoredAPIKey ? "Saved" : "Not set",
                        tone: hasStoredAPIKey ? .ok : .neutral
                    )
                    Button(hasStoredAPIKey ? "Change…" : "Add…") {
                        isEditingAPIKey = true
                    }
                    if hasStoredAPIKey {
                        Button("Remove", action: deleteAPIKey)
                    }
                }
            } label: {
                Text("API key")
                Text("Kept in Syrup's own store on this Mac")
            }
        }

        LabeledContent {
            Button("Test Connection", action: testEndpoint)
                .disabled(connectionTest.status == .testing)
        } label: {
            Text("Connection")
            endpointStatusText
        }
        .onChange(of: baseURL) { connectionTest.invalidate() }
        .onChange(of: modelName) { connectionTest.invalidate() }
        .onChange(of: apiKeyInput) { connectionTest.invalidate() }
        .onAppear(perform: loadAPIKeyState)
    }

    @ViewBuilder
    private var endpointStatusText: some View {
        switch connectionTest.status {
        case .idle:
            Text("Checks that the URL, model, and key work together")
        case .saved(let message):
            Label(message, systemImage: "checkmark")
                .foregroundStyle(.green)
        case .testing:
            Text("Testing…")
        case .success:
            Label("The server answered", systemImage: "checkmark")
                .foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "xmark")
                .foregroundStyle(.red)
        }
    }

    private func loadAPIKeyState() {
        let account = account
        Task { @MainActor in
            do {
                hasStoredAPIKey = try await Task.detached(priority: .userInitiated) { [keychainStore] in
                    try keychainStore.load(for: account)?.isEmpty == false
                }.value
            } catch {
                connectionTest.show(.failure(userMessage(for: error)))
            }
        }
    }

    private func saveAPIKey() {
        let trimmedAPIKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedAPIKey.isEmpty == false else { return }
        let account = account
        connectionTest.invalidate()
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) { [keychainStore] in
                    try keychainStore.save(trimmedAPIKey, for: account)
                }.value
                hasStoredAPIKey = true
                apiKeyInput = ""
                isEditingAPIKey = false
                connectionTest.show(.saved("API key saved"))
            } catch {
                connectionTest.show(.failure(userMessage(for: error)))
            }
        }
    }

    private func deleteAPIKey() {
        let account = account
        connectionTest.invalidate()
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) { [keychainStore] in
                    try keychainStore.delete(for: account)
                }.value
                hasStoredAPIKey = false
                apiKeyInput = ""
                connectionTest.show(.saved("API key removed"))
            } catch {
                connectionTest.show(.failure(userMessage(for: error)))
            }
        }
    }

    private func testEndpoint() {
        let baseURL = baseURL
        let modelName = modelName
        let typedAPIKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = account
        let request = connectionTest.begin()
        Task { @MainActor in
            await connectionTest.run(request) {
                let configuration = try await OpenAICompatibleSettingsConfigurationResolver.configuration(
                    baseURLString: baseURL,
                    modelName: modelName,
                    typedAPIKey: typedAPIKey,
                    keychainStore: keychainStore,
                    account: account
                )
                try await endpointTester.testConnection(configuration: configuration)
            }
        }
    }
}

/// Sections for the writing provider, shown in Models.
struct ProviderSections: View {
    @Bindable var settings: AppSettings
    let keychainStore: KeychainStore
    let codexStatusChecker = CodexCLIStatusChecker()
    let codexModelCatalog = CodexModelCatalog()
    let claudeStatusChecker = ClaudeCLIStatusChecker()
    @State private var codexStatus: CodexCLIStatus?
    @State private var isCheckingCodexStatus = false
    @State private var codexModels: [CodexModel]?
    @State private var claudeStatus: ClaudeCLIStatus?
    @State private var isCheckingClaudeStatus = false

    var body: some View {
        Group {
            providerSection

            switch settings.translationProvider {
            case .openAICompatible:
                endpointSection
            case .codexCLI:
                codexSection
            case .claudeCLI:
                claudeSection
            case .appleOnDevice:
                appleSection
            }
        }
        .onAppear {
            refreshCodexStatusIfNeeded()
            refreshClaudeStatusIfNeeded()
        }
        .onChange(of: settings.claudeConfigDirectory) { claudeStatus = nil }
    }

    // MARK: - Provider choice

    private var providerSection: some View {
        Section {
            providerRow(
                .openAICompatible,
                tag: TagBadge(text: "Cloud or local server", color: .secondary),
                description: "Fastest. OpenAI, OpenRouter, Cerebras, Ollama, LM Studio, and others."
            )
            providerRow(
                .appleOnDevice,
                tag: TagBadge(text: "Private · Offline", color: .green),
                description: "Runs on this Mac with Apple Intelligence. Nothing leaves the Mac."
            )
            providerRow(
                .codexCLI,
                tag: TagBadge(text: "Slower", color: .orange),
                description: "Uses your ChatGPT plan through the Codex CLI, with no API key."
            )
            if settings.isClaudeCodeOffered {
                providerRow(
                    .claudeCLI,
                    tag: TagBadge(text: "Slower", color: .orange),
                    description: "Uses your Claude plan through Claude Code, with no API key."
                )
            }
        } header: {
            HStack {
                Text("Writing")
                Spacer()
                Text("Translates and rewrites. Workflows use this unless they pick another.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func providerRow(
        _ provider: TranslationProvider,
        tag: TagBadge,
        description: String
    ) -> some View {
        let isSelected = settings.translationProvider == provider
        return Button {
            settings.translationProvider = provider
            refreshCodexStatusIfNeeded()
            refreshClaudeStatusIfNeeded()
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: isSelected ? "inset.filled.circle" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(provider.displayName)
                        tag
                    }
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - OpenAI-compatible

    @ViewBuilder
    private var endpointSection: some View {
        Section("OpenAI-compatible server") {
            EndpointFields(
                baseURL: $settings.baseURL,
                modelName: $settings.modelName,
                account: .defaultServer,
                keychainStore: keychainStore
            )
            .id(settings.configurationImportGeneration)
        }
    }

    // MARK: - Codex CLI

    private var codexSection: some View {
        Section("Codex CLI") {
            LabeledContent("Executable") {
                HStack(spacing: 8) {
                    TextField("Codex path", text: $settings.codexPath)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 260)
                    Button("Detect", action: detectCodexCLI)
                }
            }

            CLIModelPicker(
                defaultTitle: "Codex default",
                choices: codexModelChoices,
                model: $settings.codexModel
            )
            if let codexModelChoices, CLIModelChoice.isCustom(settings.codexModel, in: codexModelChoices) {
                Label(
                    "Your Codex account doesn't list this model, so Codex may reject it. Pick one from the list or use Codex default.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            LabeledContent {
                Button("Check Status", action: refreshCodexStatus)
                    .disabled(isCheckingCodexStatus)
            } label: {
                Text("Status")
                codexStatusText
            }
        }
    }

    private var codexModelChoices: [CLIModelPicker.Choice]? {
        codexModels?.map { CLIModelPicker.Choice(id: $0.slug, title: $0.displayName) }
    }

    @ViewBuilder
    private var codexStatusText: some View {
        if isCheckingCodexStatus {
            Text("Checking Codex CLI…")
        } else if let codexStatus {
            switch codexStatus.kind {
            case .ready:
                Label(codexStatus.message, systemImage: "checkmark")
                    .foregroundStyle(.green)
            case .notFound, .notSignedIn, .failed:
                Label(codexStatus.message, systemImage: "xmark")
                    .foregroundStyle(.red)
            }
        } else {
            Text("Not checked yet")
        }
    }

    // MARK: - Claude Code

    private var claudeSection: some View {
        Section("Claude Code") {
            LabeledContent("Executable") {
                HStack(spacing: 8) {
                    TextField("Claude path", text: $settings.claudePath, prompt: Text("Detected automatically"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 260)
                    Button("Detect", action: detectClaudeCLI)
                }
            }

            CLIModelPicker(
                defaultTitle: "Claude default",
                choices: ClaudeCLIStatusChecker.modelAliases.map { CLIModelPicker.Choice(id: $0.alias, title: $0.name) },
                model: $settings.claudeModel
            )

            LabeledContent {
                TextField("Account folder", text: $settings.claudeConfigDirectory, prompt: Text("~/.claude"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .frame(width: 260)
            } label: {
                Text("Account folder")
                Text("Only if you sign in with CLAUDE_CONFIG_DIR")
            }

            LabeledContent {
                Button("Check Status", action: refreshClaudeStatus)
                    .disabled(isCheckingClaudeStatus)
            } label: {
                Text("Status")
                claudeStatusText
            }
        }
    }

    @ViewBuilder
    private var claudeStatusText: some View {
        if isCheckingClaudeStatus {
            Text("Checking Claude Code…")
        } else if let claudeStatus {
            switch claudeStatus.kind {
            case .ready:
                Label(claudeStatus.message, systemImage: "checkmark")
                    .foregroundStyle(.green)
            case .notFound, .notSignedIn, .failed:
                Label(claudeStatus.message, systemImage: "xmark")
                    .foregroundStyle(.red)
            }
        } else {
            Text("Not checked yet")
        }
    }

    // MARK: - Apple On-Device

    private var appleSection: some View {
        Section("Apple Intelligence") {
            LabeledContent {
                Button("Open Apple Intelligence Settings…") {
                    openSystemSettings("x-apple.systempreferences:com.apple.Apple-Intelligence-Settings.extension")
                }
            } label: {
                Text("Availability")
                Text(AppleOnDeviceTransformer.availabilityMessage())
            }
        }
    }

    // MARK: - Actions

    private func detectCodexCLI() {
        do {
            let homeDirectory = URL(
                filePath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                directoryHint: .isDirectory
            )
            let executableURL = try CodexCLIConfigurationResolver.executableURL(
                configuredPath: "",
                homeDirectory: homeDirectory
            )
            settings.codexPath = executableURL.path(percentEncoded: false)
            refreshCodexStatus()
        } catch {
            codexStatus = CodexCLIStatus(kind: .notFound, message: "not found")
        }
    }

    private func detectClaudeCLI() {
        let home = URL(filePath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(), directoryHint: .isDirectory)
        if let url = try? ClaudeCLIConfigurationResolver.executableURL(configuredPath: "", homeDirectory: home) {
            settings.claudePath = url.path(percentEncoded: false)
            refreshClaudeStatus()
        } else {
            claudeStatus = ClaudeCLIStatus(kind: .notFound, message: "not found")
        }
    }

    private func refreshClaudeStatusIfNeeded() {
        guard settings.translationProvider == .claudeCLI else { return }
        refreshClaudeStatus()
    }

    private func refreshClaudeStatus() {
        guard isCheckingClaudeStatus == false else { return }
        let path = settings.claudePath
        let folder = settings.claudeConfigDirectory
        isCheckingClaudeStatus = true
        Task { @MainActor in
            claudeStatus = await claudeStatusChecker.status(configuredPath: path, configDirectory: folder)
            isCheckingClaudeStatus = false
        }
    }

    private func refreshCodexStatusIfNeeded() {
        guard settings.translationProvider == .codexCLI else { return }
        refreshCodexStatus()
    }

    private func refreshCodexStatus() {
        guard isCheckingCodexStatus == false else { return }

        let codexPath = settings.codexPath
        let codexModel = settings.codexModel
        isCheckingCodexStatus = true

        Task { @MainActor in
            codexStatus = await codexStatusChecker.status(
                configuredPath: codexPath,
                modelName: codexModel
            )
            isCheckingCodexStatus = false
            if let configuration = try? CodexCLIConfigurationResolver.configuration(
                configuredPath: codexPath, modelName: ""
            ) {
                codexModels = await codexModelCatalog.models(configuration: configuration)
            }
        }
    }

    private func openSystemSettings(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
