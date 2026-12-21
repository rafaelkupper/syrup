import SwiftUI

/// What happens to a result.
struct DeliverySettingsPane: View {
    @Bindable var settings: AppSettings
    let autoPaster: any AutoPasting
    let permissions: PermissionStatusModel
    let navigation: SettingsNavigation
    let isRecording: Bool
    let onPreviewSound: (FeedbackSound) -> Void
    let onPermissionAction: () -> Void

    var body: some View {
        Form {
            Section {
                route
            }
            resultSection
            soundSection
        }
        .formStyle(.grouped)
    }

    /// Where a result goes, in one line.
    private var route: some View {
        let summary = DeliveryRouteCopy.summary(
            globalPastes: settings.autoPasteEnabled,
            anyWorkflowPastes: settings.pastesForAnyWorkflow,
            pinDeliveryTarget: settings.pinDeliveryTarget,
            accessibility: permissions.accessibility
        )
        return HStack(spacing: 10) {
            Label("Clipboard, always", systemImage: "doc.on.clipboard")
            Image(systemName: "arrow.right")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Label(summary.text, systemImage: "text.insert")
                .foregroundStyle(summary.isPrimary ? .primary : .secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private var resultSection: some View {
        let needsAccessibility = WorkflowDeliveryRow.needsAccessibility(
            pastes: settings.pastesForAnyWorkflow,
            accessibility: permissions.accessibility
        )
        return Section {
            caretFitRow

            LabeledContent {
                Toggle("Ask clipboard managers to skip Syrup copies", isOn: $settings.markClipboardTransient)
                    .labelsHidden()
            } label: {
                Text("Ask clipboard managers to skip Syrup copies")
                Text("Applies to results and manual copies. You can still paste. Some apps may ignore this request.")
            }

            LabeledContent {
                HStack(spacing: 8) {
                    if needsAccessibility {
                        Button("Allow…") {
                            autoPaster.requestTrust()
                            onPermissionAction()
                        }
                    }
                    Toggle("Paste into the active app", isOn: autoPasteBinding)
                        .labelsHidden()
                }
            } label: {
                Text("Paste into the active app")
                if needsAccessibility {
                    Text(WorkflowDeliveryRow.accessibilityCue)
                        .foregroundStyle(.orange)
                } else {
                    Text("The result is also copied")
                }
            }

            pasteOption(
                "Type it as it arrives",
                detail: "For providers that stream. Others paste when done.",
                isOn: $settings.streamingDeliveryEnabled
            )
            pasteOption(
                "Type instead of pasting",
                detail: "Types characters directly instead of pressing ⌘V. Always skips password fields.",
                isOn: $settings.typeInsteadOfPaste
            )
            pasteOption(
                "Add a space after a word",
                detail: "Only when the cursor follows a word. The space isn't copied.",
                isOn: $settings.smartSpacingEnabled
            )
            pasteOption(
                "Stay in the original editor",
                detail: "If you switch apps before the result arrives, it's only copied",
                isOn: $settings.pinDeliveryTarget
            )
        } header: {
            Text("The result")
        } footer: {
            Text("Workflows set to Default follow this switch. Workflows can always paste or only copy under Workflows.")
                .font(.caption)
        }
    }

    /// Applies to what's copied as well as what's pasted, so it doesn't depend on paste.
    @ViewBuilder
    private var caretFitRow: some View {
        let isAvailable = CaretFitRow.isAvailable(permissions.accessibility)
        LabeledContent {
            Toggle(CaretFitRow.title, isOn: caretFitBinding(isAvailable: isAvailable))
                .labelsHidden()
                .accessibilityHint(isAvailable ? "" : CaretFitRow.accessibilityCue)
        } label: {
            Text(CaretFitRow.title)
            Text(CaretFitRow.detail)
        }
        .disabled(isAvailable == false)
        .help(isAvailable ? "" : CaretFitRow.accessibilityCue)

        if isAvailable == false {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(CaretFitRow.accessibilityCue)
                Spacer()
                Button("Open Privacy") {
                    navigation.selectedTab = .privacy
                }
            }
            .font(.callout)
        }
    }

    /// Off while Accessibility is missing, without writing to the stored preference.
    private func caretFitBinding(isAvailable: Bool) -> Binding<Bool> {
        Binding {
            isAvailable && settings.matchesSentenceAtCaret
        } set: { isOn in
            settings.matchesSentenceAtCaret = isOn
        }
    }

    private func pasteOption(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        LabeledContent {
            Toggle(title, isOn: isOn)
                .labelsHidden()
        } label: {
            Text(title)
            Text(detail)
        }
        .padding(.leading, 20)
        .disabled(settings.pastesForAnyWorkflow == false)
    }

    private var soundSection: some View {
        Section {
            LabeledContent("When recording starts") {
                HStack(spacing: 8) {
                    Toggle("When recording starts", isOn: $settings.playStartSound)
                        .labelsHidden()
                    Button {
                        onPreviewSound(.recordingStarted)
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isRecording || settings.soundVolume == 0)
                    .help("Play start sound")
                    .accessibilityLabel("Play start sound")
                }
            }

            LabeledContent("When recording stops") {
                HStack(spacing: 8) {
                    Toggle("When recording stops", isOn: $settings.playStopSound)
                        .labelsHidden()
                    Button {
                        onPreviewSound(.recordingStopped)
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isRecording || settings.soundVolume == 0)
                    .help("Play stop sound")
                    .accessibilityLabel("Play stop sound")
                }
            }

            LabeledContent("When a result is ready") {
                HStack(spacing: 8) {
                    Picker("When a result is ready", selection: soundBinding) {
                        Text("No sound")
                            .tag(SuccessSound?.none)
                        Divider()
                        ForEach(SuccessSound.allCases) { sound in
                            Text(sound.displayName)
                                .tag(SuccessSound?.some(sound))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()

                    Button {
                        onPreviewSound(.success(settings.successSound))
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isRecording || settings.playSounds == false || settings.soundVolume == 0)
                    .help("Play sound")
                    .accessibilityLabel("Play sound")
                }
            }

            LabeledContent("Sound volume") {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $settings.soundVolume, in: 0...1)
                        .labelsHidden()
                        .frame(width: 180)
                        .accessibilityLabel("Sound volume")
                        .accessibilityValue("\(Int((settings.soundVolume * 100).rounded()))%")
                    Image(systemName: "speaker.wave.3.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .disabled(
                SoundGating.volumeIsAdjustable(
                    start: settings.playStartSound,
                    stop: settings.playStopSound,
                    completion: settings.playSounds
                ) == false
            )
        } header: {
            Text("Sound")
        } footer: {
            Text("Errors show a notification when macOS allows Syrup to send them.")
                .font(.caption)
        }
    }

    private var soundBinding: Binding<SuccessSound?> {
        Binding {
            settings.playSounds ? settings.successSound : nil
        } set: { sound in
            settings.playSounds = sound != nil
            if let sound {
                settings.successSound = sound
                onPreviewSound(.success(sound))
            }
        }
    }

    private var autoPasteBinding: Binding<Bool> {
        Binding {
            settings.autoPasteEnabled
        } set: { isEnabled in
            settings.autoPasteEnabled = isEnabled
            if isEnabled, autoPaster.isTrusted == false {
                autoPaster.requestTrust()
                onPermissionAction()
            }
        }
    }
}

/// One-line summary of where results go in Delivery settings.
enum DeliveryRouteCopy {
    struct Summary: Equatable {
        let text: String
        let isPrimary: Bool
    }

    static func summary(
        globalPastes: Bool,
        anyWorkflowPastes: Bool,
        pinDeliveryTarget: Bool,
        accessibility: PermissionStatusModel.Status
    ) -> Summary {
        if globalPastes && accessibility == .granted {
            return Summary(
                text: pinDeliveryTarget ? "Pasted into the editor you started in" : "Pasted into the app in front",
                isPrimary: true
            )
        }
        if anyWorkflowPastes && accessibility != .granted {
            return Summary(text: "Not pasted until Accessibility is allowed", isPrimary: false)
        }
        if anyWorkflowPastes {
            return Summary(text: "Pasted only by workflows set to Paste", isPrimary: true)
        }
        return Summary(text: "Not pasted. Press ⌘V yourself.", isPrimary: false)
    }
}

/// "Match the sentence at the cursor" reads the text around the cursor with Accessibility.
enum CaretFitRow {
    static let title = "Match the sentence at the cursor"
    static let detail = "Starts lowercase mid-sentence and drops the final period before more text, in what Syrup copies and pastes."
    static let accessibilityCue = "Needs Accessibility to read the text around the cursor."

    static func isAvailable(_ accessibility: PermissionStatusModel.Status) -> Bool {
        accessibility == .granted
    }
}
