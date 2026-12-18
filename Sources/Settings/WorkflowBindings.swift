import SwiftUI

extension WorkflowKind {
    var tone: (preset: TonePreset, customText: String)? {
        switch self {
        case .translation(_, let preset, let customText),
             .polish(_, let preset, let customText):
            (preset, customText)
        case .custom, .transcribeOnly:
            nil
        }
    }

    func replacingTone(preset: TonePreset? = nil, customText: String? = nil) -> Self {
        switch self {
        case .translation(let targetLanguage, let currentPreset, let currentCustomText):
            .translation(
                targetLanguage: targetLanguage,
                tonePreset: preset ?? currentPreset,
                customToneText: customText ?? currentCustomText
            )
        case .polish(let intensity, let currentPreset, let currentCustomText):
            .polish(
                intensity: intensity,
                tonePreset: preset ?? currentPreset,
                customToneText: customText ?? currentCustomText
            )
        case .custom, .transcribeOnly:
            self
        }
    }
}

extension PolishIntensity {
    var caption: String {
        switch self {
        case .light:
            "Fix punctuation, typos, and fillers while keeping your words."
        case .standard:
            "Smooth grammar and phrasing while keeping your voice."
        case .heavy:
            "Restructure sentences and paragraphs for clarity."
        }
    }
}

/// Bindings into one saved workflow, shared by the workflow editor and the workflow sentence.
@MainActor
struct WorkflowBindings {
    let settings: AppSettings
    let workflowID: UUID
    let assetManager: TranscriberAssetManager
    let speechModels: SpeechModelCatalog

    enum KindOption: String, CaseIterable, Identifiable {
        case translation
        case polish
        case custom
        case transcribeOnly

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .translation:
                "Translate"
            case .polish:
                "Polish"
            case .custom:
                "Custom instruction"
            case .transcribeOnly:
                "Transcribe"
            }
        }
    }

    var workflow: Workflow {
        settings.workflowList.workflows.first { $0.id == workflowID } ?? settings.activeWorkflow
    }

    var isActive: Bool {
        workflow.id == settings.workflowList.activeWorkflowID
    }

    func update(_ change: (inout Workflow) -> Void) {
        settings.updateWorkflow(id: workflowID, change)
    }

    // MARK: Input

    var input: Binding<WorkflowInput> {
        Binding { workflow.input } set: { input in update { $0.input = input } }
    }

    var includeSelectionContext: Binding<Bool> {
        Binding { workflow.includeSelectionContext } set: { isOn in update { $0.includeSelectionContext = isOn } }
    }

    var dictationLocale: Binding<String> {
        Binding {
            workflow.dictationLocaleID
        } set: { localeID in
            update { $0.dictationLocaleID = localeID }
            assetManager.prepareSelectedLocale(localeID)
        }
    }

    var speechEngine: Binding<SpeechEngine> {
        Binding {
            workflow.speechEngine
        } set: { engine in
            update { $0.speechEngine = engine }
            speechModels.manager(for: engine)?.loadIfDownloaded()
        }
    }

    /// Speech models that can run this workflow's language on this Mac.
    var availableSpeechEngines: [SpeechEngine] {
        SpeechEngine.allCases.filter { engine in
            engine.supports(localeID: workflow.dictationLocaleID)
                && (engine == .apple || speechModels.manager(for: engine)?.state != .unsupported)
        }
    }

    var localeIsMissing: Bool {
        assetManager.supportedLocales.contains { $0.id == workflow.dictationLocaleID } == false
    }

    var localeName: String {
        TranscriberAssetManager.displayName(for: Locale(identifier: workflow.dictationLocaleID))
    }

    var dictationLocaleChoices: [MenuChoice<String>] {
        (localeIsMissing ? [MenuChoice(value: workflow.dictationLocaleID, title: localeName)] : [])
            + assetManager.supportedLocales.map { MenuChoice(value: $0.id, title: $0.displayName) }
    }

    @ViewBuilder
    var dictationLocaleOptions: some View {
        if localeIsMissing {
            Text(localeName)
                .tag(workflow.dictationLocaleID)
        }
        ForEach(assetManager.supportedLocales) { locale in
            Text(locale.displayName)
                .tag(locale.id)
        }
    }

    // MARK: Output

    private static func kindOption(for kind: WorkflowKind) -> KindOption {
        switch kind {
        case .translation: .translation
        case .polish: .polish
        case .custom: .custom
        case .transcribeOnly: .transcribeOnly
        }
    }

    var kind: Binding<KindOption> {
        Binding {
            Self.kindOption(for: workflow.kind)
        } set: { option in
            update { workflow in
                guard Self.kindOption(for: workflow.kind) != option else { return }
                let existingTone = workflow.kind.tone
                switch option {
                case .translation:
                    workflow.kind = .translation(
                        targetLanguage: settings.targetLanguage,
                        tonePreset: existingTone?.preset ?? settings.tonePreset,
                        customToneText: existingTone?.customText ?? settings.customToneText
                    )
                case .polish:
                    workflow.kind = .polish(
                        intensity: .standard,
                        tonePreset: existingTone?.preset ?? .neutral,
                        customToneText: existingTone?.customText ?? ""
                    )
                case .custom:
                    workflow.kind = .custom(instruction: "", enforceOutputContract: true)
                case .transcribeOnly:
                    workflow.kind = .transcribeOnly(cleanup: true)
                }
            }
        }
    }

    var intensity: Binding<PolishIntensity> {
        Binding {
            guard case .polish(let intensity, _, _) = workflow.kind else { return .standard }
            return intensity
        } set: { intensity in
            update { workflow in
                guard case .polish(_, let tone, let customTone) = workflow.kind else { return }
                workflow.kind = .polish(intensity: intensity, tonePreset: tone, customToneText: customTone)
            }
        }
    }

    var showsSpokenEdits: Bool {
        workflow.input == .voice && workflow.kind.tone != nil
    }

    var targetLanguage: Binding<String> {
        Binding {
            guard case .translation(let targetLanguage, _, _) = workflow.kind else { return "" }
            return targetLanguage
        } set: { targetLanguage in
            update { workflow in
                guard case .translation(_, let tone, let customTone) = workflow.kind else { return }
                workflow.kind = .translation(targetLanguage: targetLanguage, tonePreset: tone, customToneText: customTone)
            }
        }
    }

    var tonePreset: Binding<TonePreset> {
        Binding {
            workflow.kind.tone?.preset ?? .neutral
        } set: { tone in
            update { $0.kind = $0.kind.replacingTone(preset: tone) }
        }
    }

    var customToneText: Binding<String> {
        Binding {
            workflow.kind.tone?.customText ?? ""
        } set: { customTone in
            update { $0.kind = $0.kind.replacingTone(customText: customTone) }
        }
    }

    var customInstruction: Binding<String> {
        Binding {
            guard case .custom(let instruction, _) = workflow.kind else { return "" }
            return instruction
        } set: { instruction in
            update { workflow in
                guard case .custom(_, let enforce) = workflow.kind else { return }
                workflow.kind = .custom(instruction: instruction, enforceOutputContract: enforce)
            }
        }
    }

    var outputContract: Binding<Bool> {
        Binding {
            guard case .custom(_, let enforce) = workflow.kind else { return true }
            return enforce
        } set: { enforce in
            update { workflow in
                guard case .custom(let instruction, _) = workflow.kind else { return }
                workflow.kind = .custom(instruction: instruction, enforceOutputContract: enforce)
            }
        }
    }

    var cleanup: Binding<Bool> {
        Binding {
            guard case .transcribeOnly(let cleanup, _) = workflow.kind else { return true }
            return cleanup
        } set: { cleanup in
            update {
                guard case .transcribeOnly(_, let symbols) = $0.kind else { return }
                $0.kind = .transcribeOnly(cleanup: cleanup, spokenSymbols: symbols)
            }
        }
    }

    var spokenSymbols: Binding<Bool> {
        Binding {
            guard case .transcribeOnly(_, let symbols) = workflow.kind else { return false }
            return symbols
        } set: { symbols in
            update {
                guard case .transcribeOnly(let cleanup, _) = $0.kind else { return }
                $0.kind = .transcribeOnly(cleanup: cleanup, spokenSymbols: symbols)
            }
        }
    }

    /// Empty string means the default provider.
    var providerOverride: Binding<String> {
        Binding {
            workflow.translationProvider?.rawValue ?? ""
        } set: { rawValue in
            update { $0.translationProvider = rawValue.isEmpty ? nil : TranslationProvider(rawValue: rawValue) }
        }
    }

    var effectiveProvider: TranslationProvider {
        workflow.translationProvider ?? settings.translationProvider
    }

    var providerChoices: [MenuChoice<String>] {
        [MenuChoice(value: "", title: "Default (\(settings.translationProvider.displayName))")]
            + settings.offeredProviders().enumerated().map { index, provider in
                MenuChoice(value: provider.rawValue, title: provider.displayName, startsGroup: index == 0)
            }
    }

    @ViewBuilder
    var providerOptions: some View {
        Text("Default (\(settings.translationProvider.displayName))")
            .tag("")
        Divider()
        ForEach(settings.offeredProviders()) { provider in
            Text(provider.displayName)
                .tag(provider.rawValue)
        }
    }

    // MARK: Delivery

    var pastesResult: Bool {
        settings.pastesResult(workflowID: workflow.id)
    }

    func deliveryOverride(onPasteEnabled: @escaping () -> Void) -> Binding<WorkflowDeliveryOverride> {
        Binding {
            workflow.deliveryOverride
        } set: { override in
            guard let existing = settings.workflowList.workflows.first(where: { $0.id == workflowID }),
                  override != existing.deliveryOverride
            else { return }
            settings.updateWorkflow(id: workflowID) { $0.deliveryOverride = override }
            if override == .paste
                || (override == .inherit && settings.autoPasteEnabled
                    && existing.deliveryOverride.resolvesPaste(global: settings.autoPasteEnabled) == false) {
                onPasteEnabled()
            }
        }
    }

    static let targetLanguages = ActiveWorkflowBindings.targetLanguages

    var targetLanguageChoices: [MenuChoice<String>] {
        let current = targetLanguage.wrappedValue
        let custom = Self.targetLanguages.contains(current) == false && current.isEmpty == false
        return (custom ? [MenuChoice(value: current, title: current)] : [])
            + Self.targetLanguages.map { MenuChoice(value: $0, title: $0) }
    }
}

/// Copy and Accessibility checks for per-workflow delivery controls.
enum WorkflowDeliveryRow {
    static let accessibilityCue = "Needs Accessibility. Until it's allowed, results are only copied."
    static let selectionReplaceNote = "Pasting can replace highlighted text."

    static func sentenceLabel(_ override: WorkflowDeliveryOverride, globalPastes: Bool) -> String {
        switch override {
        case .inherit:
            globalPastes ? "paste it" : "copy it"
        case .paste:
            "always paste it"
        case .copyOnly:
            "only copy it"
        }
    }

    static func sentenceChoices(globalPastes: Bool) -> [MenuChoice<WorkflowDeliveryOverride>] {
        [
            MenuChoice(value: .inherit, title: globalPastes ? "Default (paste it)" : "Default (copy it)"),
            MenuChoice(value: .paste, title: "always paste it", startsGroup: true),
            MenuChoice(value: .copyOnly, title: "only copy it"),
        ]
    }

    static func defaultTitle(globalPastes: Bool) -> String {
        globalPastes ? "Default (Paste)" : "Default (Copy only)"
    }

    static func caption(_ override: WorkflowDeliveryOverride, replacesSelection: Bool, pastes: Bool) -> String {
        let base = switch override {
        case .inherit:
            "Follows the Delivery tab"
        case .paste:
            "Pastes even when the Delivery tab only copies"
        case .copyOnly:
            "Only copied, even when the Delivery tab pastes"
        }
        guard replacesSelection && pastes else { return base }
        return "\(base). \(selectionReplaceNote)"
    }

    static func needsAccessibility(pastes: Bool, accessibility: PermissionStatusModel.Status) -> Bool {
        pastes && accessibility != .granted
    }
}
