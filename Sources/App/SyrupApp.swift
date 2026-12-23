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

private final class TestHostAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private struct TestHostApp: App {
    @NSApplicationDelegateAdaptor(TestHostAppDelegate.self) private var appDelegate
    var body: some Scene { Settings { EmptyView() } }
}

final class SyrupAppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?
    var prepareForTermination: (@MainActor () async -> Void)?
    var onDidFinishLaunching: (@MainActor () -> Void)?
    @MainActor var handleDeepLinks: @MainActor ([URL]) -> Void = { AutomationRuntime.shared.handleIncomingURLs($0) }
    private(set) var didFinishLaunching = false
    @MainActor private var fileOpenHandler: (@MainActor (PendingFileOpenRequest) -> Void)?
    @MainActor private var pendingFileOpenRequest: PendingFileOpenRequest?
    @MainActor private var acceptsFileOpens = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        onDidFinishLaunching?()
    }

    /// Opening Syrup while it is already running shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow?()
        return true
    }

    /// Syrup is a menu bar app: closing Settings or Welcome must keep the process running.
    /// Without this override, SwiftUI's `Window` scene causes AppKit to terminate the app
    /// when the last window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Classifies the full LaunchServices URL batch before doing any work:
    /// - Pure `syrup://` batches forward unchanged to `AutomationRuntime.shared.handleIncomingURLs`.
    /// - One supported local media file opens directly (or buffers across cold launch).
    /// - Mixed or multi-file batches are rejected as a whole with a typed content-free error.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            handleOpenURLs(urls)
        }
    }

    @MainActor
    func handleOpenURLs(_ urls: [URL]) {
        switch IncomingURLBatch.classify(urls) {
        case .empty:
            return
        case .deepLinks(let links):
            handleDeepLinks(links)
        case .file(let url):
            dispatchFileOpen(.file(url))
        case .rejected(let error):
            dispatchFileOpen(.rejected(error))
        }
    }

    @MainActor
    func installFileOpenHandler(_ handler: @escaping @MainActor (PendingFileOpenRequest) -> Void) {
        guard acceptsFileOpens else { return }
        fileOpenHandler = handler
        if let pending = pendingFileOpenRequest {
            pendingFileOpenRequest = nil
            handler(pending)
        }
    }

    @MainActor
    func disableFileOpens() {
        acceptsFileOpens = false
        fileOpenHandler = nil
        pendingFileOpenRequest = nil
    }

    @MainActor
    private func dispatchFileOpen(_ request: PendingFileOpenRequest) {
        guard acceptsFileOpens else { return }
        if let fileOpenHandler {
            fileOpenHandler(request)
            return
        }
        if pendingFileOpenRequest == nil {
            pendingFileOpenRequest = request
        } else {
            // Multiple pre-bind file opens coalesce to a single typed rejection, discarding URLs.
            pendingFileOpenRequest = .rejected(.multipleOrMixedItems)
        }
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

/// Renders the standard SwiftUI menu bar icon when `menuBarLeftClickRecords` is off.
/// App-level lifecycle tasks live in `AppLifecycleCoordinator` so hiding `MenuBarExtra` never drops them.
private struct MenuBarLabel: View {
    @Environment(\.openSettings) private var openSettings
    let state: AppState
    let onRegisterOpenSettings: (@escaping @MainActor () -> Void) -> Void

    var body: some View {
        Image(systemName: state.menuBarSymbol)
            .symbolEffect(
                .variableColor.iterative.dimInactiveLayers,
                options: .repeat(.continuous),
                isActive: state.isMenuBarSymbolAnimated
            )
            .accessibilityLabel("Syrup")
            .onAppear {
                onRegisterOpenSettings { openSettings() }
            }
    }
}

private struct OpenSettingsRegistrar: ViewModifier {
    @Environment(\.openSettings) private var openSettings
    let onRegister: (@escaping @MainActor () -> Void) -> Void

    func body(content: Content) -> some View {
        content.onAppear {
            onRegister { openSettings() }
        }
    }
}

struct SyrupApp: App {
    @NSApplicationDelegateAdaptor(SyrupAppDelegate.self) private var appDelegate
    @State private var appState: AppState
    @State private var microphones: MicrophoneList
    @State private var settingsNavigation: SettingsNavigation
    private let speechModels: SpeechModelCatalog
    private let updates: UpdateController
    private let mishearingSuggestions: MishearingSuggestionModel
    private let lifecycle: AppLifecycleCoordinator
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
        let microphones = MicrophoneList()
        let settingsNavigation = SettingsNavigation()
        _appState = State(initialValue: appState)
        _microphones = State(initialValue: microphones)
        _settingsNavigation = State(initialValue: settingsNavigation)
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
        self.lifecycle = AppLifecycleCoordinator(
            state: appState,
            microphones: microphones,
            updates: updates,
            settingsNavigation: settingsNavigation
        )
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

    private var menuBarExtraInserted: Binding<Bool> {
        Binding(
            get: { appState.settings.menuBarLeftClickRecords == false },
            set: { _ in }
        )
    }

    var body: some Scene {
        let _ = lifecycle.bind(delegate: appDelegate)
        MenuBarExtra(isInserted: menuBarExtraInserted) {
            MenuBarView(
                updates: updates,
                state: appState,
                microphones: microphones,
                settingsNavigation: settingsNavigation,
                openSettingsWindow: { action in
                    lifecycle.registerOpenSettings(action)
                    lifecycle.openSettingsWindow()
                }
            )
        } label: {
            MenuBarLabel(state: appState) { action in
                lifecycle.registerOpenSettings(action)
            }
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
            .modifier(OpenSettingsRegistrar { action in
                lifecycle.registerOpenSettings(action)
            })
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
            mediaAudioReaderFactory: AssetAudioReaderFactory(),
            mediaFileChooser: SystemMediaFileChooser(),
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
            frontmostBrowserURL: { BrowserURLReader.liveURL(for: $0) },
            captureDeliveryTarget: { await DeliveryTarget.capture(processID: $0) },
            installHotkeys: true
        )
    }
}
