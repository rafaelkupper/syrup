import AppKit
import KeyboardShortcuts
import SwiftUI

/// Pure, testable copy for hotkey mode and standalone modifier key settings.
enum HotkeySettingsCopy {
    static func modeCaption(_ mode: HotkeyMode) -> String {
        switch mode {
        case .hold:
            "Hold to record, release to finish"
        case .toggle:
            "Press once to start, again to finish"
        case .hybrid:
            "Tap to toggle hands-free, or hold to talk"
        }
    }

    static func modifierCaption(trigger: ModifierTrigger, mode: HotkeyMode) -> String {
        switch trigger {
        case .off:
            "Use a modifier key on its own to start dictating"
        case .fn:
            mode == .toggle
                ? "Double-tap Fn to start, and tap once to stop"
                : "Hold Fn to talk, or double-tap to start and again to stop"
        case .rightCommand, .rightOption:
            mode == .toggle
                ? "Double-tap \(trigger.displayName) to start, and tap once to stop"
                : "Hold \(trigger.displayName) briefly to talk, or double-tap for hands-free"
        }
    }

    static let fnTipTitle = "Fn does something else too?"
    static let fnTipBody = "In Keyboard Settings, set “Press globe key to” to Do Nothing and turn off Press Fn Twice for Dictation, or macOS reacts too. Some third-party keyboards never send Fn to macOS, so Fn can't work on them."

    static func rightModifierTipTitle(for trigger: ModifierTrigger) -> String {
        "How \(trigger.displayName) avoids normal shortcuts"
    }

    static func rightModifierTipBody(for trigger: ModifierTrigger) -> String {
        "Hold \(trigger.displayName) briefly until the recording indicator appears, or double-tap for hands-free. Chords like \(trigger.displayName)+C stay normal shortcuts. Some third-party keyboards merge \(trigger.displayName) with the left key or map AltGr to Control+Option, so \(trigger.displayName) may not work on them."
    }

    static func tryItPrefix(for mode: HotkeyMode) -> String {
        switch mode {
        case .hold:
            "Try it now. Hold"
        case .toggle:
            "Try it now. Press"
        case .hybrid:
            "Try it now. Tap or hold"
        }
    }

    static func readyDetail(modifierTrigger: ModifierTrigger, mode: HotkeyMode) -> String {
        switch modifierTrigger {
        case .off:
            "Ready."
        case .fn, .rightCommand, .rightOption:
            mode == .toggle
                ? "Ready. \(modifierTrigger.displayName) works too: double-tap to start."
                : "Ready. \(modifierTrigger.displayName) works too: hold it, or double-tap to start."
        }
    }

    static func pausedDetail(modifierTrigger: ModifierTrigger) -> String {
        switch modifierTrigger {
        case .off:
            "Dictate and Revise do nothing until you resume."
        case .fn, .rightCommand, .rightOption:
            "Dictate, Revise, and \(modifierTrigger.displayName) do nothing until you resume."
        }
    }

    static func refusedShortcut(_ shortcut: String, usedBy title: String) -> String {
        "\(shortcut) is already used by \(title)."
    }

    static func sharedShortcut(with title: String) -> String {
        "Also used by \(title). Change one of them."
    }

    static func cancelCaption(hasCustomShortcut: Bool) -> String {
        if hasCustomShortcut {
            "Replaces Esc while recording or processing so Esc stays free for other apps. Clear to return to Esc."
        } else {
            "Defaults to Esc while recording or processing. Set a custom shortcut to keep Esc free for other apps."
        }
    }
}

/// How you start a dictation and how Syrup listens.
struct DictationSettingsPane: View {
    @Bindable var settings: AppSettings
    let microphones: MicrophoneList
    let shortcutChangeHandler: () -> Void
    @State private var customCancelShortcutDescription: String? = HotkeyController.customCancelShortcut()?.description

    var body: some View {
        Form {
            shortcutsSection
            microphoneSection
            whileSpeakingSection
            limitsSection
        }
        .formStyle(.grouped)
        .onAppear {
            customCancelShortcutDescription = HotkeyController.customCancelShortcut()?.description
            if let devices = microphones.devices {
                settings.refreshRememberedMicrophoneNames(from: devices)
            }
            microphones.refresh()
        }
        .onChange(of: microphones.devices) { _, devices in
            if let devices {
                settings.refreshRememberedMicrophoneNames(from: devices)
            }
        }
        .onChange(of: settings.modifierTrigger) { shortcutChangeHandler() }
    }

    // MARK: - Shortcuts

    private var shortcutsSection: some View {
        Section {
            LabeledContent {
                ShortcutRecorder(name: .dictate, settings: settings, onChange: shortcutChangeHandler)
            } label: {
                Text("Dictate")
                Text("Runs the workflow set for the app in front, or \(settings.activeWorkflow.name)")
            }

            LabeledContent {
                ShortcutRecorder(name: .dictateAndSend, settings: settings, onChange: shortcutChangeHandler)
            } label: {
                Text("Dictate & Send")
                Text("Pastes into the same active app and presses Return. Requires auto-paste and Accessibility.")
            }

            LabeledContent {
                ShortcutRecorder(name: .revise, settings: settings, onChange: shortcutChangeHandler)
            } label: {
                Text("Revise last result")
                Text("Say one change, like “shorter” or “more formal”")
            }

            LabeledContent("Paste last result") {
                ShortcutRecorder(name: .pasteLast, settings: settings, onChange: shortcutChangeHandler)
            }

            LabeledContent {
                ShortcutRecorder(name: .switchWorkflow, settings: settings, onChange: shortcutChangeHandler)
            } label: {
                Text("Switch default workflow")
                Text("Choose without starting dictation")
            }

            LabeledContent {
                HStack(spacing: 8) {
                    if customCancelShortcutDescription == nil {
                        Text("Default: Esc")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ShortcutRecorder(name: .cancelDictation, settings: settings) {
                        customCancelShortcutDescription = HotkeyController.customCancelShortcut()?.description
                        shortcutChangeHandler()
                    }
                }
            } label: {
                Text("Cancel")
                Text(HotkeySettingsCopy.cancelCaption(hasCustomShortcut: customCancelShortcutDescription != nil))
            }

            LabeledContent {
                Picker("Shortcuts work by", selection: $settings.hotkeyMode) {
                    Text("Holding").tag(HotkeyMode.hold)
                    Text("Pressing twice").tag(HotkeyMode.toggle)
                    Text("Hybrid").tag(HotkeyMode.hybrid)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Shortcuts work by")
                Text(HotkeySettingsCopy.modeCaption(settings.hotkeyMode))
            }

            LabeledContent {
                Picker("Also use a modifier key", selection: $settings.modifierTrigger) {
                    ForEach(ModifierTrigger.allCases) { trigger in
                        Text(trigger.displayName).tag(trigger)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Also use a modifier key")
                Text(HotkeySettingsCopy.modifierCaption(trigger: settings.modifierTrigger, mode: settings.hotkeyMode))
            }

            if settings.modifierTrigger == .fn {
                DisclosureGroup(HotkeySettingsCopy.fnTipTitle) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(HotkeySettingsCopy.fnTipBody)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Keyboard Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.callout)
            } else if settings.modifierTrigger == .rightCommand || settings.modifierTrigger == .rightOption {
                DisclosureGroup(HotkeySettingsCopy.rightModifierTipTitle(for: settings.modifierTrigger)) {
                    Text(HotkeySettingsCopy.rightModifierTipBody(for: settings.modifierTrigger))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                .font(.callout)
            }

            LabeledContent {
                Toggle("Click menu bar icon to record", isOn: $settings.menuBarLeftClickRecords)
                    .labelsHidden()
            } label: {
                Text("Click menu bar icon to record")
                Text("Left-click the menu bar icon to start or stop recording. Right-click to open the menu.")
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("Each workflow can also have its own shortcut, set in Workflows.")
                .font(.caption)
        }
    }

    // MARK: - Microphone

    private var microphoneSection: some View {
        let rows = MicrophoneRows.rows(
            devices: microphones.devices,
            preferences: settings.microphonePreferences
        )
        return Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Picker("Input", selection: $settings.selectedMicrophoneID) {
                        ForEach(
                            MicrophoneChoices.choices(
                                devices: microphones.devices,
                                selectedID: settings.selectedMicrophoneID,
                                preferences: settings.microphonePreferences
                            ),
                            id: \.value
                        ) { choice in
                            Text(choice.title)
                                .accessibilityLabel(MicrophoneChoices.accessibilityLabel(for: choice))
                                .tag(choice.value)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()

                    Button {
                        microphones.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh microphones")
                    .accessibilityLabel("Refresh microphones")
                }
            } label: {
                Text("Input")
            }

            if rows.isEmpty == false {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Microphones")
                        .font(.callout.weight(.medium))
                    ForEach(rows) { row in
                        microphoneManagementRow(row)
                    }
                }
            }

            LabeledContent {
                Toggle("Avoid Bluetooth microphones", isOn: $settings.avoidBluetoothMicrophone)
                    .labelsHidden()
            } label: {
                Text("Avoid Bluetooth microphones")
                Text("With System default, uses the built-in or another non-Bluetooth mic when there is one. A Bluetooth mic you picked or starred is kept.")
            }

            LabeledContent {
                Toggle("Raise microphone volume while recording", isOn: $settings.raiseMicrophoneVolumeWhileRecording)
                    .labelsHidden()
            } label: {
                Text("Raise microphone volume while recording")
                Text("Sets the recording microphone's input volume to 100%, then restores it. On this Mac.")
            }

            LabeledContent {
                Toggle("Enhance quiet audio and trim silence", isOn: $settings.enhanceBatchAudio)
                    .labelsHidden()
            } label: {
                Text("Enhance quiet audio and trim silence")
                Text("Boosts quiet speech and trims silence at the edges for downloaded models without live text. Apple speech and live-text models stay unchanged.")
            }
        } header: {
            Text("Microphone")
        } footer: {
            Text("Excluded microphones are never used. If every available microphone is excluded, dictation stops with a message.")
                .font(.caption)
        }
    }

    @ViewBuilder
    private func microphoneManagementRow(_ row: MicrophoneRow) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .foregroundStyle(row.state == .excluded ? .secondary : .primary)
                if let status = row.statusText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if case .starred(_, let canMoveUp, let canMoveDown) = row.state {
                Button {
                    settings.moveStarredMicrophone(uid: row.uid, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(canMoveUp == false)
                .help(row.moveUpLabel)
                .accessibilityLabel(row.moveUpLabel)

                Button {
                    settings.moveStarredMicrophone(uid: row.uid, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(canMoveDown == false)
                .help(row.moveDownLabel)
                .accessibilityLabel(row.moveDownLabel)
            }

            Button {
                if case .starred = row.state {
                    settings.unstarMicrophone(uid: row.uid)
                } else {
                    settings.starMicrophone(uid: row.uid, name: row.name)
                }
            } label: {
                if case .starred = row.state {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                } else {
                    Image(systemName: "star")
                }
            }
            .buttonStyle(.borderless)
            .help(row.starButtonLabel)
            .accessibilityLabel(row.starButtonLabel)

            Button {
                if row.state == .excluded {
                    settings.includeMicrophone(uid: row.uid)
                } else {
                    settings.excludeMicrophone(uid: row.uid, name: row.name)
                }
            } label: {
                Image(systemName: row.state == .excluded ? "mic.slash.fill" : "mic.slash")
                    .foregroundStyle(row.state == .excluded ? .red : .secondary)
            }
            .buttonStyle(.borderless)
            .help(row.excludeButtonLabel)
            .accessibilityLabel(row.excludeButtonLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(row.accessibilityValue)
    }

    // MARK: - While you speak

    private var whileSpeakingSection: some View {
        Section("While you speak") {
            LabeledContent {
                Picker("Other audio", selection: $settings.backgroundAudioMode) {
                    ForEach(BackgroundAudioMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Other audio")
                Text(BackgroundAudioCopy.caption(settings.backgroundAudioMode))
            }

            LabeledContent {
                Toggle("Show the recording wave", isOn: $settings.showRecordingCue)
                    .labelsHidden()
            } label: {
                Text("Show the recording wave")
                Text("At the bottom of the screen")
            }

            LabeledContent {
                Toggle("Show words as they're heard", isOn: $settings.showLiveTranscript)
                    .labelsHidden()
            } label: {
                Text("Show words as they're heard")
                Text("A preview only. The result doesn't change.")
            }
            .padding(.leading, 20)
            .disabled(settings.showRecordingCue == false)

            LabeledContent {
                Toggle("Show Finish and Cancel on the recording wave", isOn: $settings.interactiveRecordingCue)
                    .labelsHidden()
            } label: {
                Text("Show Finish and Cancel on the recording wave")
                Text("On this Mac. Cancel discards immediately, even on long recordings.")
            }
            .padding(.leading, 20)
            .disabled(settings.showRecordingCue == false)
        }
    }

    // MARK: - Limits

    private var limitsSection: some View {
        Section("Limits") {
            LabeledContent {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 1) {
                        Slider(
                            value: durationDetentBinding,
                            in: 0...Double(RecordingDurationDetents.seconds.count - 1),
                            step: 1
                        )
                        .labelsHidden()
                        .accessibilityLabel("Stop recording after")
                        .accessibilityValue(RecordingDurationDetents.label(for: settings.maximumRecordingDurationSeconds))

                        GeometryReader { geometry in
                            ForEach(RecordingDurationDetents.scaleMarks) { mark in
                                Text(mark.label)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .position(x: geometry.size.width * mark.fraction, y: 6)
                            }
                        }
                        .frame(height: 12)
                        .accessibilityHidden(true)
                    }
                    .frame(width: 240)

                    Text(RecordingDurationDetents.label(for: settings.maximumRecordingDurationSeconds))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            } label: {
                Text("Stop recording after")
            }

            LabeledContent {
                Toggle("Prefer faster recognition", isOn: $settings.preferFastTranscription)
                    .labelsHidden()
            } label: {
                Text("Prefer faster recognition")
                Text("Uses less context, so it can be less accurate")
            }
        }
    }

    private var durationDetentBinding: Binding<Double> {
        Binding {
            Double(RecordingDurationDetents.nearestIndex(to: settings.maximumRecordingDurationSeconds))
        } set: { value in
            let index = min(max(Int(value.rounded()), 0), RecordingDurationDetents.seconds.count - 1)
            settings.maximumRecordingDurationSeconds = RecordingDurationDetents.seconds[index]
        }
    }
}
