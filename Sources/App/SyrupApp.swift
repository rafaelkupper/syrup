import AppKit
import SwiftUI

/// Chooses the app before any production service starts. A unit-test host gets an inert app,
/// so `xcodebuild test` never registers hotkeys, starts downloads, or runs retention cleanup.
@main
enum SyrupMain {
    @MainActor static func main() {
        if TestHost.isActive {
            TestHostApp.main()
        } else {
            SyrupApp.main()
        }
    }
}

enum TestHost {
    static var isActive: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

private struct TestHostApp: App {
    var body: some Scene { Settings { EmptyView() } }
}

final class SyrupAppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?
    var prepareForTermination: (@MainActor () async -> Void)?

    /// Opening Syrup while it is already running shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow?()
        return true
    }

    /// Opt-in `syrup://` deep links enter through `AutomationRuntime` without hiding or activating
    /// the app on its own; only `syrup://settings` opens the Settings window.
    func application(_ application: NSApplication, open urls: [URL]) {
        AutomationRuntime.shared.handleIncomingURLs(urls)
    }

    /// Every quit path (menu, Command-Q, logout, an update relaunch) ends the run, restores the
    /// output volume, and writes pending history before the process exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let prepareForTermination else { return .terminateNow }
        self.prepareForTermination = nil
        Task { @MainActor in
            await prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Always on screen, so it is where the app delegate gets a way to open the window.
private struct MenuBarLabel: View {
    @Environment(\.openSettings) private var openSettings
    let state: AppState
    let delegate: SyrupAppDelegate
    let microphones: MicrophoneList

    var body: some View {
        Image(systemName: state.menuBarSymbol)
            .symbolEffect(
                .variableColor.iterative.dimInactiveLayers,
                options: .repeat(.continuous),
                isActive: state.isMenuBarSymbolAnimated
            )
            .accessibilityLabel("Syrup")
            .onAppear {
                let openMain: () -> Void = {
                    NSApp.activate()
                    openSettings()
                }
                delegate.openMainWindow = openMain
                state.showSettingsWindow = openMain
                delegate.prepareForTermination = { [state] in
                    await state.prepareForTermination()
                }
            }
            .task {
                microphones.startMonitoring()
                defer { microphones.stopMonitoring() }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(86_400))
                }
            }
            .task {
                while !Task.isCancelled {
                    state.history.prune()
                    try? await Task.sleep(for: .seconds(3_600))
                }
            }
            .task(id: state.settings.speechModelIdleTimeout) {
                guard let interval = state.settings.speechModelIdleTimeout.interval else { return }
                state.unloadIdleSpeechModels(after: interval)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                    guard !Task.isCancelled else { break }
                    state.unloadIdleSpeechModels(after: interval)
                }
            }
    }
}

struct SyrupApp: App {
    @NSApplicationDelegateAdaptor(SyrupAppDelegate.self) private var appDelegate
    @State private var appState: AppState
    @State private var microphones = MicrophoneList()
    @State private var settingsNavigation = SettingsNavigation()
    private let speechModels: SpeechModelCatalog
    private let updates: UpdateController
    private let mishearingSuggestions: MishearingSuggestionModel
    private let showsOnboardingAtLaunch: Bool

    init() {
        showsOnboardingAtLaunch = OnboardingGate.resolve()
        let speechModels = SpeechModelCatalog.live()
        speechModels.replaceRetiredParakeetV3()
        let appState = AppState.production(
            settings: AppSettings(defaultMicrophoneIDProvider: AudioInputDevice.defaultSelectionID),
            speechModels: speechModels.installed
        )
        appState.restoreOutputVolumeAfterCrash()
        _appState = State(initialValue: appState)
        self.speechModels = speechModels
        mishearingSuggestions = MishearingSuggestionModel(
            settings: appState.settings,
            engine: MishearingProbeEngine(
                synthesizer: SystemMishearingSynthesizer(),
                recognizer: AppleMishearingRecognizer(assetManager: appState.transcriberAssetManager),
                wordChecker: SystemMishearingWordChecker()
            )
        )
        let updates = UpdateController(isRunActive: { appState.pipelineState.allowsCancelShortcut })
        self.updates = updates
        appState.foregroundActivityChanged = { [mishearingSuggestions, updates] active in
            if !active {
                Task { @MainActor in updates.resumeDeferredInstallation() }
            }
            mishearingSuggestions.setForegroundActive(active)
        }
        Task { @MainActor in
            await appState.history.deleteLeftoverFileIfPersistenceIsOff()
        }
        RetiredGlossaryLearning.launchCleanup = Task.detached(priority: .utility) {
            RetiredGlossaryLearning.removeLeftovers()
        }
        Task { @MainActor in
            await appState.refreshDictationLocales()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                updates: updates,
                state: appState,
                microphones: microphones,
                settingsNavigation: settingsNavigation
            )
        } label: {
            MenuBarLabel(state: appState, delegate: appDelegate, microphones: microphones)
        }

        Settings {
            SettingsView(
                state: appState,
                settings: appState.settings,
                updates: updates,
                microphones: microphones,
                assetManager: appState.transcriberAssetManager,
                speechModels: speechModels,
                history: appState.history,
                navigation: settingsNavigation,
                keychainStore: appState.keychainStore,
                autoPaster: appState.autoPaster,
                workflowChangeHandler: {
                    appState.refreshWorkflowHotkeys()
                }
            )
            .environment(mishearingSuggestions)
        }

        Window("Welcome to Syrup", id: OnboardingWindow.id) {
            OnboardingView(
                state: appState,
                settings: appState.settings,
                assetManager: appState.transcriberAssetManager,
                autoPaster: appState.autoPaster,
                keychainStore: appState.keychainStore
            )
            .windowResizeBehavior(.disabled)
            .windowMinimizeBehavior(.disabled)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(showsOnboardingAtLaunch ? .presented : .suppressed)
        .restorationBehavior(.disabled)
    }
}

extension AppState {
    /// The production services. Only the app entry point builds them; tests inject their own.
    static func production(
        settings: AppSettings,
        speechModels: [SpeechEngine: InstalledSpeechModel]
    ) -> AppState {
        let transcriberAssetManager = TranscriberAssetManager()
        let keychainStore = KeychainStore()
        let audioHardware = SystemAudioHardware()
        return AppState(
            settings: settings,
            transcriberAssetManager: transcriberAssetManager,
            history: HistoryStore(
                capacity: settings.historyLimits.capacity,
                retentionDays: settings.historyLimits.retentionDays,
                persistenceEnabled: settings.persistHistory
            ),
            keychainStore: keychainStore,
            audioRecorder: AudioRecorder(settings: settings),
            transcriber: AppleTranscriber(assetManager: transcriberAssetManager),
            speechModels: speechModels,
            usageStats: UsageStatsStore(fileURL: UsageStatsStore.defaultFileURL()),
            transformerProvider: AppSettingsTransformerProvider(settings: settings, keychainStore: keychainStore),
            pasteboard: ClipboardWriter(marksTransient: { settings.markClipboardTransient }),
            feedback: AppFeedback(),
            metrics: PipelineMetricsRecorder(),
            autoPaster: AutoPaster(),
            streamingTypistFactory: { StreamingTypist() },
            selectionReader: SelectionReader(),
            processActivity: ProcessInfo.processInfo,
            recordingCue: RecordingCueController(),
            workflowSwitcher: WorkflowSwitcherController(),
            automation: .shared,
            outputDucker: OutputDucker(
                controller: CoreAudioOutputVolumeController(),
                muteController: CoreAudioOutputMuteController(hardware: audioHardware),
                userDefaults: .standard
            ),
            inputVolumeBooster: InputVolumeBooster(
                controller: CoreAudioInputVolumeController(hardware: audioHardware),
                userDefaults: .standard
            ),
            frontmostApplication: { includeBundleID in
                let app = NSWorkspace.shared.frontmostApplication
                return (includeBundleID ? app?.bundleIdentifier : nil, app?.processIdentifier)
            },
            captureDeliveryTarget: { await DeliveryTarget.capture(processID: $0) },
            installHotkeys: true
        )
    }
}
