import SwiftUI

/// Quick controls for the active workflow, shared by the menu bar and Home.
@MainActor
struct ActiveWorkflowBindings {
    let state: AppState

    static let targetLanguages = [
        "English",
        "Portuguese",
        "Portuguese (Brazil)",
        "Spanish",
        "French",
        "German",
        "Italian",
        "Japanese",
    ]

    private static let fixedTonePresets = TonePreset.allCases.filter { $0 != .custom }

    var showsDictationLocale: Bool {
        state.settings.activeWorkflow.input == .voice
    }

    var showsTranslationOptions: Bool {
        if case .translation = state.settings.activeWorkflow.kind { true } else { false }
    }

    var showsPolishOptions: Bool {
        state.settings.activeWorkflow.kind.isPolish
    }

    var showsTone: Bool {
        state.settings.activeWorkflow.kind.tone != nil
    }

    var menuTonePresets: [TonePreset] {
        guard let tone = state.settings.activeWorkflow.kind.tone else { return [] }
        if tone.preset == .custom || tone.customText.isEmpty == false {
            return Self.fixedTonePresets + [.custom]
        }
        return Self.fixedTonePresets
    }

    var microphone: Binding<String> {
        Binding {
            state.settings.selectedMicrophoneID
        } set: { newID in
            state.settings.selectedMicrophoneID = newID
        }
    }

    var workflow: Binding<UUID> {
        Binding {
            state.settings.workflowList.activeWorkflowID
        } set: { id in
            state.settings.setActiveWorkflowID(id)
            state.transcriberAssetManager.prepareSelectedLocale(state.settings.activeWorkflow.dictationLocaleID)
            state.refreshWorkflowHotkeys()
        }
    }

    var dictationLocale: Binding<String> {
        Binding {
            state.settings.activeWorkflow.dictationLocaleID
        } set: { newLocaleID in
            state.settings.updateWorkflow(id: state.settings.activeWorkflow.id) { workflow in
                workflow.dictationLocaleID = newLocaleID
            }
            state.transcriberAssetManager.prepareSelectedLocale(newLocaleID)
        }
    }

    var targetLanguage: Binding<String> {
        Binding {
            activeTargetLanguage
        } set: { newLanguage in
            state.settings.updateWorkflow(id: state.settings.activeWorkflow.id) { workflow in
                guard case .translation(_, let tonePreset, let customToneText) = workflow.kind else { return }
                workflow.kind = .translation(
                    targetLanguage: newLanguage,
                    tonePreset: tonePreset,
                    customToneText: customToneText
                )
            }
        }
    }

    var intensity: Binding<PolishIntensity> {
        Binding {
            guard case .polish(let intensity, _, _) = state.settings.activeWorkflow.kind else {
                return .standard
            }
            return intensity
        } set: { newIntensity in
            state.settings.updateWorkflow(id: state.settings.activeWorkflow.id) { workflow in
                guard case .polish(_, let tonePreset, let customToneText) = workflow.kind else { return }
                workflow.kind = .polish(
                    intensity: newIntensity,
                    tonePreset: tonePreset,
                    customToneText: customToneText
                )
            }
        }
    }

    var tonePreset: Binding<TonePreset> {
        Binding {
            state.settings.activeWorkflow.kind.tone?.preset ?? .neutral
        } set: { newPreset in
            state.settings.updateWorkflow(id: state.settings.activeWorkflow.id) { workflow in
                workflow.kind = workflow.kind.replacingTone(preset: newPreset)
            }
        }
    }

    @ViewBuilder
    var workflowOptions: some View {
        ForEach(state.settings.workflowList.workflows) { workflow in
            Text(workflow.name)
                .tag(workflow.id)
        }
    }

    var dictationLocaleChoices: [MenuChoice<String>] {
        (selectedLocaleIsMissing
            ? [MenuChoice(value: state.settings.activeWorkflow.dictationLocaleID, title: selectedLocaleName)]
            : [])
            + state.transcriberAssetManager.supportedLocales.map { MenuChoice(value: $0.id, title: $0.displayName) }
    }

    @ViewBuilder
    var dictationLocaleOptions: some View {
        if selectedLocaleIsMissing {
            Text(selectedLocaleName)
                .tag(state.settings.activeWorkflow.dictationLocaleID)
        }

        ForEach(state.transcriberAssetManager.supportedLocales) { locale in
            Text(locale.displayName)
                .tag(locale.id)
        }
    }

    @ViewBuilder
    var targetLanguageOptions: some View {
        if targetLanguageIsCustom {
            Text(activeTargetLanguage)
                .tag(activeTargetLanguage)
        }

        ForEach(Self.targetLanguages, id: \.self) { language in
            Text(language)
                .tag(language)
        }
    }

    @ViewBuilder
    var intensityOptions: some View {
        ForEach(PolishIntensity.allCases) { level in
            Text(level.displayName)
                .tag(level)
        }
    }

    @ViewBuilder
    var toneOptions: some View {
        ForEach(menuTonePresets) { preset in
            Text(preset.displayName)
                .tag(preset)
        }
    }

    private var selectedLocaleIsMissing: Bool {
        state.transcriberAssetManager.supportedLocales.isEmpty
            || state.transcriberAssetManager.supportedLocales.contains { $0.id == state.settings.activeWorkflow.dictationLocaleID } == false
    }

    private var selectedLocaleName: String {
        TranscriberAssetManager.displayName(for: Locale(identifier: state.settings.activeWorkflow.dictationLocaleID))
    }

    private var targetLanguageIsCustom: Bool {
        Self.targetLanguages.contains(activeTargetLanguage) == false
    }

    private var activeTargetLanguage: String {
        guard case .translation(let targetLanguage, _, _) = state.settings.activeWorkflow.kind else {
            return ""
        }
        return targetLanguage
    }
}

/// Builds deduplicated microphone picker choices shared by the menu bar and Settings.
enum MicrophoneChoices {
    static let systemDefaultTitle = "System default"
    static let checkingTitle = "Checking microphone…"
    static let missingTitle = "Missing microphone"

    static func choices(devices: [AudioInputDevice]?, selectedID: String) -> [MenuChoice<String>] {
        var uniqueDevices: [AudioInputDevice] = []
        var seenIDs: Set<String> = []
        for device in devices ?? [] {
            guard device.id.isEmpty == false, seenIDs.insert(device.id).inserted else { continue }
            uniqueDevices.append(device)
        }

        var result = [MenuChoice(value: "", title: systemDefaultTitle)]
        if selectedID.isEmpty == false, seenIDs.contains(selectedID) == false {
            result.append(MenuChoice(
                value: selectedID,
                title: devices == nil ? checkingTitle : missingTitle
            ))
        }
        result.append(contentsOf: uniqueDevices.map { MenuChoice(value: $0.id, title: $0.name) })
        return result
    }
}
