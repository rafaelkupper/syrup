import AppKit
import KeyboardShortcuts
import SwiftUI

struct MenuBarView: View {
    @Environment(\.openSettings) private var openSettings
    let updates: UpdateController
    let state: AppState
    let microphones: MicrophoneList
    let settingsNavigation: SettingsNavigation
    let openSettingsWindow: @MainActor (@escaping @MainActor () -> Void) -> Void

    var body: some View {
        Text(statusText)

        Picker("Workflow", selection: controls.workflow) { controls.workflowOptions }

        Button("Switch workflow…") {
            Task { @MainActor in state.toggleWorkflowSwitcher() }
        }
        .globalKeyboardShortcut(.switchWorkflow)
        .disabled(state.canToggleWorkflowSwitcher == false)

        Button("Transcribe File…") {
            Task { @MainActor in state.requestTranscribeFile() }
        }
        .disabled(state.canStartFileTranscription == false)

        if let fileRunID = state.activeFileTranscriptionRunID {
            Button("Cancel file transcription") {
                state.cancelFileTranscription(runID: fileRunID)
            }
        }

        Picker("Microphone", selection: controls.microphone) {
            ForEach(
                MicrophoneChoices.choices(
                    devices: microphones.devices,
                    selectedID: state.settings.selectedMicrophoneID,
                    preferences: state.settings.microphonePreferences
                ),
                id: \.value
            ) { choice in
                Text(choice.title)
                    .accessibilityLabel(MicrophoneChoices.accessibilityLabel(for: choice))
                    .tag(choice.value)
            }
        }

        if MicrophoneChoices.allConnectedExcluded(
            devices: microphones.devices,
            preferences: state.settings.microphonePreferences
        ) {
            Text(MicrophoneChoices.allExcludedTitle)
        }

        if microphones.isMonitoringDeviceChanges == false {
            Button("Refresh Microphones") {
                microphones.refresh()
            }
        }

        if controls.showsDictationLocale {
            Picker("Dictation", selection: controls.dictationLocale) { controls.dictationLocaleOptions }
        }

        if controls.showsTranslationOptions {
            Picker("Target", selection: controls.targetLanguage) { controls.targetLanguageOptions }
        }

        if controls.showsPolishOptions {
            Picker("Intensity", selection: controls.intensity) { controls.intensityOptions }
        }

        if controls.showsTone {
            Picker("Tone", selection: controls.tonePreset) { controls.toneOptions }
        }

        Toggle("Pause Shortcuts", isOn: pauseHotkeyBinding)

        if state.canCopyPendingResult {
            Button("Copy result again") {
                state.copyPendingResult()
            }
        }

        Button("Copy last result") {
            state.copyLastResult()
        }
        .disabled(state.canCopyLastResult == false)

        Button("Paste last result") {
            Task { await state.pasteLastResult() }
        }
        .globalKeyboardShortcut(.pasteLast)
        .disabled(!state.canCopyLastResult)

        Button(state.revisionMenuActionTitle, action: state.performRevisionMenuAction)
            .globalKeyboardShortcut(.revise)
            .disabled(state.canPerformRevisionMenuAction == false)

        if state.canCopyTranscriptFallback {
            Button("Copy transcript instead") {
                state.copyTranscriptFallback()
            }
        }

        if state.history.records.isEmpty == false {
            Divider()
            Text("Recent")
            ForEach(Array(state.history.records.prefix(5))) { record in
                if record.canCopyFromHistory {
                    Button(Self.recordTitle(for: record)) {
                        state.copyHistoryRecord(recordID: record.id)
                    }
                    .disabled(state.pipelineState.isActive)
                } else {
                    Text(Self.recordTitle(for: record))
                }

                if record.canRetry {
                    let canRetryOriginal = state.settings.canRetryWithOriginalProvider(for: record)
                    if canRetryOriginal {
                        Button("Retry \(record.transformation.displayName)") {
                            state.retryTranslation(recordID: record.id)
                        }
                        .disabled(state.pipelineState.isActive)
                    }
                    Menu(canRetryOriginal ? "Retry with another provider" : "Retry with provider") {
                        ForEach(state.settings.retryTargets(for: record)) { target in
                            Button(target.label) {
                                state.retryTranslation(
                                    recordID: record.id,
                                    using: target.provider,
                                    openAIProfileID: target.openAIProfileID
                                )
                            }
                        }
                    }
                    .disabled(state.pipelineState.isActive)
                }
            }

            Button("Clear History…") {
                let count = state.history.records.count
                guard confirmDestructiveAction(
                    message: count == 1 ? "Clear 1 result from History?" : "Clear \(count) results from History?",
                    detail: "This can't be undone.",
                    confirmTitle: "Clear History"
                ) else { return }
                Task { await state.history.clear() }
            }
        }

        if let message = state.history.persistenceError { Text(message) }
        Divider()
        Button("Show History…", action: openHistory)
        Button("Add Glossary Term…", action: openGlossary)
        Button("Open Syrup…", action: openSyrupWindow)
            .keyboardShortcut(",")
        Button(updates.updateAvailable ? "Update available…" : "Check for Updates…") {
            updates.checkForUpdates()
        }
        .disabled(!updates.canCheckForUpdates)
        Button("Quit") {
            // The app delegate flushes history and restores volume on every quit path.
            NSApplication.shared.terminate(nil)
        }
    }

    private var controls: ActiveWorkflowBindings { ActiveWorkflowBindings(state: state) }

    private var statusText: String {
        Self.statusText(for: state)
    }

    static func statusText(for state: AppState) -> String {
        if state.isHotkeyPaused, state.pipelineState == .idle {
            return "Paused"
        }

        return switch state.pipelineState {
        case .idle:
            "Ready"
        case .recording:
            state.isConfirmingCancel
                ? RecordingCueCaption.cancelConfirmationText(for: state.customCancelShortcutLabel)
                : "Recording"
        case .transcribing:
            state.activeRun?.isFileInput == true ? "Transcribing file…" : "Transcribing"
        case .translating:
            HomeStatus.processingLabel(for: state.activeRun?.configuration.transformation)
        case .error(let message):
            message
        }
    }

    private func openHistory() {
        settingsNavigation.selectedTab = .history
        openSyrupWindow()
    }

    private func openGlossary() {
        settingsNavigation.openGlossary(draftTerm: Self.glossaryDraftFromClipboard())
        openSyrupWindow()
    }

    private func openSyrupWindow() {
        openSettingsWindow { openSettings() }
    }

    static func glossaryDraftFromClipboard() -> String {
        guard let clipboardText = NSPasteboard.general.string(forType: .string) else {
            return ""
        }

        let trimmedText = clipboardText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false,
              trimmedText.count <= 60,
              trimmedText.rangeOfCharacter(from: .newlines) == nil else {
            return ""
        }

        return trimmedText
    }

    private var pauseHotkeyBinding: Binding<Bool> {
        Binding {
            state.isHotkeyPaused
        } set: { isPaused in
            state.isHotkeyPaused = isPaused
        }
    }

    static func recordTitle(for record: DictationRecord) -> String {
        let marker: String
        if case .failed = record.outcome {
            marker = "Failed: "
        } else {
            marker = ""
        }

        let title: String
        let revisionMarker: String
        if case .revision(let adjustment, _) = record.transformation {
            title = adjustment
            revisionMarker = "↻ "
        } else {
            title = record.output ?? record.transcript
            revisionMarker = ""
        }

        let text = title.replacing("\n", with: " ")
        let prefix = text.count > 40 ? "\(text.prefix(40))..." : text
        return "\(marker)\(revisionMarker)\(prefix)"
    }
}

extension AppState.PipelineState {
    var isActive: Bool {
        switch self {
        case .recording, .transcribing, .translating:
            true
        case .idle, .error:
            false
        }
    }
}
