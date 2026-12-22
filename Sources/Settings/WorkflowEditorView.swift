import AppKit
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

struct WorkflowEditorView: View {
    let workflowID: UUID
    @Bindable var settings: AppSettings
    @Bindable var assetManager: TranscriberAssetManager
    let speechModels: SpeechModelCatalog
    let permissions: PermissionStatusModel
    let onPasteEnabled: () -> Void
    let shortcutChangeHandler: () -> Void
    @State private var websiteDraft = ""
    @State private var websiteError: String?

    var body: some View {
        Form {
            Section {
                WorkflowSentence(bindings: bindings, showsProvider: true, onPasteEnabled: onPasteEnabled)
                    .font(.title3)
                    .padding(.vertical, 2)
            } header: {
                header
            }
            inputSection
            outputSection
            if workflow.kind.isCustom { examplesSection }
            if workflow.input == .voice { correctionsSection }
            triggersSection
        }
        .formStyle(.grouped)
        .onAppear {
            if workflow.input == .voice {
                assetManager.prepareSelectedLocale(workflow.dictationLocaleID)
                speechModels.manager(for: workflow.speechEngine)?.prepareIfDownloaded()
            }
        }
    }

    private var bindings: WorkflowBindings {
        WorkflowBindings(settings: settings, workflowID: workflowID, assetManager: assetManager, speechModels: speechModels)
    }

    private var workflow: Workflow { bindings.workflow }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            WorkflowTile(style: WorkflowStyle(workflow.kind), size: 38)
            VStack(alignment: .leading, spacing: 1) {
                TextField("Name", text: Binding { workflow.name } set: { name in bindings.update { $0.name = name } })
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Workflow name")
                Text(workflow.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if bindings.isActive {
                StatusPill(text: "Active", tone: .ok)
                    .help("Dictate runs this workflow unless an app is set to another one")
            } else {
                Button("Make Active") {
                    settings.setActiveWorkflowID(workflow.id)
                    shortcutChangeHandler()
                }
            }
        }
        .textCase(nil)
        .padding(.bottom, 6)
    }

    // MARK: - Input

    private var inputSection: some View {
        Section("Input") {
            if workflow.kind.isTranscribeOnly == false {
                LabeledContent("Source") {
                    Picker("Source", selection: bindings.input) {
                        Text("Voice").tag(WorkflowInput.voice)
                        Text("Selected text").tag(WorkflowInput.selection)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            switch workflow.input {
            case .voice:
                LabeledContent {
                    Picker("Dictation language", selection: bindings.dictationLocale) {
                        bindings.dictationLocaleOptions
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Dictation language")
                    Text(assetManager.selectedLocaleAssetMessage)
                }
                if let progress = assetManager.selectedLocaleProgress {
                    ProgressView(value: progress)
                }

                LabeledContent {
                    Picker("Speech model", selection: bindings.speechEngine) {
                        ForEach(bindings.availableSpeechEngines) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Speech model")
                    Text(speechModelCaption)
                }
                if let model = speechModels.manager(for: workflow.speechEngine), model.state != .ready {
                    LabeledContent {
                        SpeechModelControls(model: model)
                    } label: {
                        Text("Until \(model.engine.displayName) is ready, this workflow uses Apple speech")
                            .foregroundStyle(.secondary)
                    }
                }

                if workflow.kind.isTranscribeOnly == false {
                    LabeledContent {
                        Toggle("Include selected text", isOn: bindings.includeSelectionContext)
                            .labelsHidden()
                    } label: {
                        Text("Include selected text")
                        Text("So you can say “reply to this”. It goes to this workflow's AI provider.")
                    }
                }

                LabeledContent {
                    Picker("Other audio", selection: bindings.backgroundAudio) {
                        Text(BackgroundAudioCopy.defaultTitle(global: settings.backgroundAudioMode))
                            .tag(BackgroundAudioMode?.none)
                        Divider()
                        ForEach(BackgroundAudioMode.allCases) { mode in
                            Text(mode.displayName).tag(Optional(mode))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Other audio")
                    Text(BackgroundAudioCopy.workflowCaption)
                }
            case .selection:
                LabeledContent {
                    EmptyView()
                } label: {
                    Text("Selected text")
                    Text("Read with Accessibility when you press the shortcut, up to 20,000 characters. Never saved.")
                }
            }
        }
    }

    private var speechModelCaption: String {
        let engine = workflow.speechEngine
        let manager = speechModels.manager(for: engine)
        return SpeechModelStatusCopy.workflowCaption(
            engine: engine,
            state: manager?.state,
            unloadedWhileIdle: manager?.unloadedWhileIdle == true,
            allUnsupported: speechModels.manager(for: .parakeetUltra)?.state == .unsupported,
            onlyAppleAvailable: bindings.availableSpeechEngines == [.apple]
        )
    }

    // MARK: - Output

    private var outputSection: some View {
        Section {
            LabeledContent {
                Picker("Action", selection: bindings.kind) {
                    ForEach(WorkflowBindings.KindOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Action")
                if workflow.kind.isPolish {
                    Text("Polishes text in its original language, without translating.")
                } else if workflow.kind.isTranscribeOnly {
                    Text("No AI provider. Nothing leaves this Mac.")
                }
            }

            switch workflow.kind {
            case .translation(_, let tone, _):
                LabeledContent("Translate to") {
                    TextField("Translate to", text: bindings.targetLanguage)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 200)
                }
                toneAndSpokenEditsRows(tone: tone)
            case .polish(let intensity, let tone, _):
                LabeledContent {
                    Picker("Intensity", selection: bindings.intensity) {
                        ForEach(PolishIntensity.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Intensity")
                    Text(intensity.caption)
                }
                toneAndSpokenEditsRows(tone: tone)
            case .custom:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Instruction")
                    TextEditor(text: bindings.customInstruction)
                        .font(.body)
                        .frame(minHeight: 72)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                        .accessibilityLabel("Instruction")
                }
                LabeledContent {
                    Toggle("Output only the result", isOn: bindings.outputContract)
                        .labelsHidden()
                } label: {
                    Text("Output only the result")
                    Text("Adds: “\(PromptBuilder.outputContract)”")
                }
            case .transcribeOnly:
                LabeledContent {
                    Toggle("Clean up fillers and spoken formatting", isOn: bindings.cleanup)
                        .labelsHidden()
                } label: {
                    Text("Clean up fillers and spoken formatting")
                    Text("English and Portuguese, with rules on this Mac")
                }
                LabeledContent {
                    Toggle("Replace spoken symbols", isOn: bindings.spokenSymbols)
                        .labelsHidden()
                } label: {
                    Text("Replace spoken symbols")
                    Text("Replaces words like “hashtag” and “arroba” even in ordinary sentences")
                }
                DisclosureGroup("Words it replaces") {
                    Text("English: hashtag, hash sign, at sign, underscore, hyphen, slash, comma, semicolon, colon. Portuguese: hashtag, jogo da velha, arroba, sinal de arroba, sublinhado, underscore, hífen, barra, vírgula, ponto e vírgula, dois pontos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }

            if workflow.kind.isTranscribeOnly == false {
                LabeledContent {
                    Picker("AI provider", selection: bindings.providerOverride) {
                        bindings.providerOptions
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("AI provider")
                    Text(providerCaption)
                }
            }

            deliveryRow
        } header: {
            Text("Output")
        } footer: {
            if bindings.showsSpokenEdits {
                Text("Self-corrections and formatting commands are shared by every Translate and Polish workflow whose provider can do them.")
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func toneAndSpokenEditsRows(tone: TonePreset) -> some View {
        LabeledContent("Tone") {
            Picker("Tone", selection: bindings.tonePreset) {
                ForEach(TonePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        if tone == .custom {
            LabeledContent("Custom tone") {
                TextField("Custom tone", text: bindings.customToneText)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
        }
        if bindings.showsSpokenEdits {
            SpokenEditsRows(
                settings: settings,
                provider: bindings.effectiveProvider,
                openAIProfileID: workflow.openAIProfileID
            )
        }
    }

    private var deliveryRow: some View {
        let needsAccessibility = WorkflowDeliveryRow.needsAccessibility(
            pastes: bindings.pastesResult,
            accessibility: permissions.accessibility
        )
        return LabeledContent {
            HStack(spacing: 8) {
                if needsAccessibility {
                    Button("Allow…", action: onPasteEnabled)
                }
                Picker("Delivery", selection: bindings.deliveryOverride(onPasteEnabled: onPasteEnabled)) {
                    Text(WorkflowDeliveryRow.defaultTitle(globalPastes: settings.autoPasteEnabled))
                        .tag(WorkflowDeliveryOverride.inherit)
                    Divider()
                    Text("Paste")
                        .tag(WorkflowDeliveryOverride.paste)
                    Text("Copy only")
                        .tag(WorkflowDeliveryOverride.copyOnly)
                }
                .labelsHidden()
                .fixedSize()
            }
        } label: {
            Text("Delivery")
            if needsAccessibility {
                Text(WorkflowDeliveryRow.accessibilityCue)
                    .foregroundStyle(.orange)
            } else {
                Text(WorkflowDeliveryRow.caption(
                    workflow.deliveryOverride,
                    replacesSelection: workflow.input == .selection || workflow.includeSelectionContext,
                    pastes: bindings.pastesResult
                ))
            }
        }
    }

    private var providerCaption: String {
        if bindings.hasUnavailableProfile {
            return "This profile was removed. Choose another provider or profile."
        }
        if workflow.input == .selection || workflow.includeSelectionContext,
           bindings.effectiveProvider != .appleOnDevice {
            return "Apple On-Device keeps selected text on this Mac"
        }
        return bindings.effectiveProvider.latencyHint
    }

    // MARK: - Examples

    private var hasIncompleteExamples: Bool {
        workflow.examples.contains { $0.isValidForPrompt == false }
    }

    private var examplesSection: some View {
        Section {
            if workflow.examples.isEmpty == false {
                ForEach(workflow.examples) { example in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField(
                                "Spoken input",
                                text: exampleBinding(example.id, \.input),
                                axis: .vertical
                            )
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Spoken input")

                            TextField(
                                "Expected output",
                                text: exampleBinding(example.id, \.output),
                                axis: .vertical
                            )
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Expected output")
                        }

                        Button {
                            bindings.update { workflow in
                                workflow.examples.removeAll { $0.id == example.id }
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .padding(.top, 4)
                        .help("Remove example")
                        .accessibilityLabel("Remove example")
                    }
                    .padding(.vertical, 2)
                }
            }

            Button(workflow.examples.isEmpty ? "Add an Example Pair" : "Add Example") {
                bindings.update { workflow in
                    guard workflow.examples.count < FewShotExample.maximumPerWorkflow else { return }
                    workflow.examples.append(FewShotExample(input: "", output: ""))
                }
            }
            .buttonStyle(.link)
            .disabled(workflow.examples.count >= FewShotExample.maximumPerWorkflow)
        } header: {
            HStack {
                Text("Examples")
                Spacer()
                if workflow.examples.isEmpty {
                    Text("Shows the AI how to shape your output")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(workflow.examples.count) of \(FewShotExample.maximumPerWorkflow)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            if hasIncompleteExamples {
                Text("Examples need both a spoken input and an expected output; incomplete rows are skipped.")
                    .font(.caption)
            }
        }
    }

    private func exampleBinding(
        _ exampleID: UUID,
        _ keyPath: WritableKeyPath<FewShotExample, String>
    ) -> Binding<String> {
        Binding {
            workflow.examples.first(where: { $0.id == exampleID })?[keyPath: keyPath] ?? ""
        } set: { value in
            bindings.update { workflow in
                guard let index = workflow.examples.firstIndex(where: { $0.id == exampleID }) else { return }
                workflow.examples[index][keyPath: keyPath] = value
            }
        }
    }

    // MARK: - Corrections

    private var correctionsSection: some View {
        Section {
            if workflow.corrections.isEmpty == false {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Heard")
                        Color.clear.frame(width: 12, height: 1)
                        Text("Replace with")
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    ForEach(workflow.corrections.indices, id: \.self) { index in
                        GridRow {
                            TextField("Heard", text: correctionBinding(index, \.heard))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            TextField("Replace with", text: correctionBinding(index, \.replacement))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Button {
                                bindings.update { $0.corrections.remove(at: index) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove correction")
                            .accessibilityLabel("Remove correction")
                        }
                    }
                }
            }
            Button(workflow.corrections.isEmpty ? "Add a Correction for a Word It Keeps Mishearing" : "Add Correction") {
                bindings.update { $0.corrections.append(Correction(heard: "", replacement: "")) }
            }
            .buttonStyle(.link)
        } header: {
            HStack {
                Text("Corrections")
                Spacer()
                Text("Fixes a word ahead of Glossary replacements")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func correctionBinding(_ index: Int, _ keyPath: WritableKeyPath<Correction, String>) -> Binding<String> {
        Binding {
            workflow.corrections.indices.contains(index) ? workflow.corrections[index][keyPath: keyPath] : ""
        } set: { value in
            bindings.update {
                guard $0.corrections.indices.contains(index) else { return }
                $0.corrections[index][keyPath: keyPath] = value
            }
        }
    }

    // MARK: - When it runs

    private var routedBundleIDs: [String] {
        settings.workflowList.appRouting.keys.filter { settings.workflowList.appRouting[$0] == workflow.id }.sorted()
    }

    private var routedWebsites: [String] {
        settings.workflowList.routedWebsites(for: workflow.id)
    }

    private var triggersSection: some View {
        Section("When it runs") {
            LabeledContent {
                ShortcutRecorder(
                    name: .dictateWorkflow(workflow.id), settings: settings, onChange: shortcutChangeHandler
                )
            } label: {
                Text("Its own shortcut")
                Text("Runs this workflow from any app")
            }

            LabeledContent {
                HStack(spacing: 6) {
                    TextField("mail.google.com or github.com/acme", text: $websiteDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit(addWebsiteRoute)
                        .onChange(of: websiteDraft) { _, _ in
                            websiteError = nil
                        }
                    Button("Add", action: addWebsiteRoute)
                        .disabled(websiteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } label: {
                Text("On these websites")
                Text("Matches the active browser tab via Accessibility (no URL is logged or sent). Takes priority over app and category routes.")
            }
            if let websiteError {
                Text(websiteError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 12)
            }
            if routedWebsites.isEmpty == false, permissions.accessibility != .granted {
                LabeledContent {
                    Button("Open Accessibility Settings") {
                        PermissionActions.open(.accessibility)
                    }
                } label: {
                    Text("Accessibility is required to read the active browser tab’s URL.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .padding(.leading, 12)
            }
            ForEach(routedWebsites, id: \.self) { pattern in
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(pattern)
                    Spacer()
                    Button {
                        settings.workflowList.routeWebsite(pattern, to: nil)
                        shortcutChangeHandler()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \(pattern)")
                    .accessibilityLabel("Remove \(pattern)")
                }
                .padding(.leading, 12)
            }

            LabeledContent {
                Button("Add App…", action: addApp)
            } label: {
                Text("In these apps")
                Text("Dictate uses this workflow while one of them is in front")
            }
            ForEach(routedBundleIDs, id: \.self) { bundleID in
                HStack(spacing: 8) {
                    AppIcon(bundleID: bundleID, size: 20)
                    Text(AppInfoCache.name(for: bundleID))
                    Spacer()
                    Button {
                        settings.workflowList.routeApplication(bundleID, to: nil)
                        shortcutChangeHandler()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \(AppInfoCache.name(for: bundleID))")
                    .accessibilityLabel("Remove \(AppInfoCache.name(for: bundleID))")
                }
                .padding(.leading, 12)
            }

            LabeledContent {
                EmptyView()
            } label: {
                Text("In these app categories")
                Text("Dictate uses this workflow in apps of that category. Specific apps above take priority.")
            }
            ForEach(AppCategory.allCases) { category in
                let otherWorkflowName = otherRoutedWorkflowName(for: category)
                LabeledContent {
                    Toggle(category.displayName, isOn: categoryRoutingBinding(for: category))
                        .labelsHidden()
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: category.systemImage)
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(category.displayName)
                            if let otherWorkflowName {
                                Text("Currently routed to \(otherWorkflowName) — turning on moves it here")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else {
                                Text(category.exampleAppsSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.leading, 12)
            }
        }
    }

    private func otherRoutedWorkflowName(for category: AppCategory) -> String? {
        guard let routedID = settings.workflowList.categoryRouting[category],
              routedID != workflow.id,
              let other = settings.workflowList.workflows.first(where: { $0.id == routedID }) else {
            return nil
        }
        return other.name.isEmpty ? "Untitled" : other.name
    }

    private func categoryRoutingBinding(for category: AppCategory) -> Binding<Bool> {
        Binding {
            settings.workflowList.categoryRouting[category] == workflow.id
        } set: { isOn in
            if isOn {
                settings.workflowList.routeCategory(category, to: workflow.id)
                shortcutChangeHandler()
            } else if settings.workflowList.categoryRouting[category] == workflow.id {
                settings.workflowList.routeCategory(category, to: nil)
                shortcutChangeHandler()
            }
        }
    }

    private func addWebsiteRoute() {
        let draft = websiteDraft
        guard let normalized = settings.workflowList.routeWebsite(draft, to: workflow.id) else {
            websiteError = "Enter a website domain or URL path, like mail.google.com or github.com/org."
            return
        }
        _ = normalized
        websiteDraft = ""
        websiteError = nil
        shortcutChangeHandler()
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                  let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
            settings.workflowList.routeApplication(bundleID, to: workflow.id)
            shortcutChangeHandler()
        }
    }
}
