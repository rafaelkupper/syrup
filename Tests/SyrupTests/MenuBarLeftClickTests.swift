import AppKit
import Foundation
import Testing
@testable import Syrup

@MainActor
struct MenuBarLeftClickTests {
    @Test func menuBarLeftClickRecordsSettingDefaultsPersistsStrictBoolWithoutInitWriteBack() throws {
        let suite = testDomainName("MenuBarLeftClickSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.menuBarLeftClickRecords == false)
        #expect(defaults.object(forKey: "menuBarLeftClickRecords") == nil)

        var changeNotifications = 0
        initial.onMenuBarLeftClickRecordsChanged = { changeNotifications += 1 }
        initial.menuBarLeftClickRecords = false
        #expect(changeNotifications == 0)

        initial.menuBarLeftClickRecords = true
        #expect(changeNotifications == 1)
        let storedTrue = try #require(defaults.object(forKey: "menuBarLeftClickRecords") as? NSNumber)
        #expect(CFGetTypeID(storedTrue) == CFBooleanGetTypeID())
        #expect(storedTrue.boolValue == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).menuBarLeftClickRecords == true)

        initial.menuBarLeftClickRecords = false
        #expect(changeNotifications == 2)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).menuBarLeftClickRecords == false)

        // Rejects non-bool persisted values without writing back.
        defaults.set(1, forKey: "menuBarLeftClickRecords")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).menuBarLeftClickRecords == false)
        let storedOne = try #require(defaults.object(forKey: "menuBarLeftClickRecords") as? NSNumber)
        #expect(CFGetTypeID(storedOne) != CFBooleanGetTypeID())

        defaults.set("true", forKey: "menuBarLeftClickRecords")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).menuBarLeftClickRecords == false)
        #expect(defaults.object(forKey: "menuBarLeftClickRecords") as? String == "true")
    }

    @Test func leftClickPolicyCoversAllPipelineStatesPauseAndRecordingPhases() {
        // Paused always ignores regardless of state or phase.
        for state in [PipelineState.idle, .recording, .transcribing, .translating, .error("err")] {
            for phase: PipelineRun.RecordingPhase? in [nil, .capturing, .releaseTail, .stopping] {
                #expect(MenuBarLeftClickPolicy.decision(
                    pipelineState: state, isPaused: true, recordingPhase: phase
                ) == .ignore)
            }
        }

        // Unpaused idle & error start dictation.
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .idle, isPaused: false, recordingPhase: nil) == .startDictation)
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .error("Oops"), isPaused: false, recordingPhase: nil) == .startDictation)

        // Unpaused recording stops while capturing or releaseTail, ignores while already stopping.
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .recording, isPaused: false, recordingPhase: .capturing) == .stopRecording)
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .recording, isPaused: false, recordingPhase: .releaseTail) == .stopRecording)
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .recording, isPaused: false, recordingPhase: .stopping) == .ignore)
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .recording, isPaused: false, recordingPhase: nil) == .ignore)

        // Active processing ignores left-click.
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .transcribing, isPaused: false, recordingPhase: .stopping) == .ignore)
        #expect(MenuBarLeftClickPolicy.decision(pipelineState: .translating, isPaused: false, recordingPhase: .stopping) == .ignore)
    }

    @Test func statusItemClickActionDistinguishesLeftRightAndControlClick() {
        #expect(MenuBarStatusItemController.clickAction(eventType: .leftMouseUp, modifierFlags: []) == .toggleDictation)
        #expect(MenuBarStatusItemController.clickAction(eventType: .leftMouseUp, modifierFlags: [.control]) == .openMenu)
        #expect(MenuBarStatusItemController.clickAction(eventType: .rightMouseUp, modifierFlags: []) == .openMenu)
        #expect(MenuBarStatusItemController.clickAction(eventType: .rightMouseUp, modifierFlags: [.control]) == .openMenu)
        #expect(MenuBarStatusItemController.clickAction(eventType: .otherMouseUp, modifierFlags: []) == .ignore)
    }

    @Test func appStateLeftClickTogglesDictationEvenInHoldModeAndRespectsPauseAndBusyStates() async {
        let settings = makeTestSettings()
        settings.hotkeyMode = .hold
        let recorder = LevelRecorder()
        let transcriber = FakeTranscriber(.suspended)
        let clipboard = SpyPasteboard()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: FakeTextTransformer(.success("Clicked result")),
            pasteboard: clipboard,
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(isTrusted: false),
            errorResetDelayNanoseconds: 0,
            feedbackFlashDurationNanoseconds: 0,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: ManualRecordingClock()
        )

        // Paused ignores left-click.
        state.isHotkeyPaused = true
        #expect(state.handleMenuBarLeftClick() == .ignore)
        #expect(state.pipelineState == .idle)
        state.isHotkeyPaused = false

        // Idle -> starts recording in toggle mode (even though global mode is hold).
        #expect(state.handleMenuBarLeftClick() == .startDictation)
        await eventually { recorder.startCount == 1 }
        #expect(state.pipelineState == .recording)
        #expect(state.activeRun?.hotkeyMode == .toggle)

        // Second left-click stops immediately (even at 0ms elapsed, no short-hold discard) and enters transcribing.
        #expect(state.handleMenuBarLeftClick() == .stopRecording)
        await eventually { state.pipelineState == .transcribing }

        // Clicking during transcribing is ignored (does not cancel).
        #expect(state.handleMenuBarLeftClick() == .ignore)
        #expect(state.pipelineState == .transcribing)

        await transcriber.succeed("oi")
        await settleRun(state)
        #expect(clipboard.writes == ["Clicked result"])
    }

    @Test func statusItemControllerAvoidsDuplicatesMirrorsMenuBarSymbolReactivelyAndRoutesClicks() async {
        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let transcriber = FakeTranscriber(.suspended)
        let state = AppState.fixture(
            settings: makeTestSettings(),
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: FakeTextTransformer(.success("Done")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            errorResetDelayNanoseconds: 0,
            feedbackFlashDurationNanoseconds: 0,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock
        )
        let provider = SpyStatusItemProvider()
        var menuBuildCount = 0
        var leftClickCount = 0
        let controller = MenuBarStatusItemController(
            state: state,
            provider: provider,
            menuBuilder: {
                menuBuildCount += 1
                return NSMenu(title: "Test")
            },
            onLeftClick: { leftClickCount += 1 }
        )

        // Initially not installed.
        #expect(controller.isInstalled == false)
        #expect(provider.activeHandles.isEmpty)

        // Installing twice creates ONLY one status item (idempotent).
        controller.setInstalled(true)
        controller.setInstalled(true)
        #expect(controller.isInstalled == true)
        #expect(provider.createdCount == 1)
        #expect(provider.activeHandles.count == 1)
        let handle = provider.activeHandles[0]
        #expect(handle.symbols == ["waveform"])

        // Reactive symbol updates follow AppState.menuBarSymbol.
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        await eventually { handle.symbols.last == "waveform.badge.microphone" }

        // Arm >30s cancel confirmation -> "escape".
        clock.advance(by: .seconds(31))
        state.escapePressed()
        await eventually { handle.symbols.last == "escape" }

        // Stop -> "ellipsis" during transcribing.
        state.finishRecordingExternally()
        await eventually { handle.symbols.last == "ellipsis" }

        // Cancel -> back to "waveform".
        state.cancelRequested()
        await state.waitForPendingWork()
        await eventually { handle.symbols.last == "waveform" }

        // Click routing.
        handle.simulateLeftClick()
        #expect(leftClickCount == 1)
        handle.simulateRightClick()
        #expect(menuBuildCount == 1)
        #expect(handle.presentedMenus.count == 1)

        // Uninstalling removes the handle cleanly and ignores further state changes.
        controller.setInstalled(false)
        #expect(controller.isInstalled == false)
        #expect(provider.activeHandles.isEmpty)
        #expect(handle.removedCount == 1)
        let symbolCountAfterRemove = handle.symbols.count
        state.triggerPressed()
        await eventually { recorder.startCount == 2 }
        state.cancelRequested()
        await state.waitForPendingWork()
        #expect(handle.symbols.count == symbolCountAfterRemove)
    }

    @Test func lifecycleCoordinatorPreservesAllHooksAndBackgroundTasksAcrossMenuBarModeToggles() async {
        let settings = makeTestSettings()
        settings.menuBarLeftClickRecords = false
        settings.speechModelIdleTimeout = .fiveMinutes

        var monitorRegistrations = 0
        var monitorRemovals = 0
        let microphones = MicrophoneList(
            catalog: EmptyMicCatalog(),
            register: { _ in
                monitorRegistrations += 1
                return { monitorRemovals += 1 }
            }
        )

        let state = AppState.fixture(settings: settings)
        let updates = UpdateController(isRunActive: { false })
        let navigation = SettingsNavigation()
        let statusProvider = SpyStatusItemProvider()
        var fallbackOpens = 0
        var registeredOpens = 0
        var activateCount = 0

        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: updates,
            settingsNavigation: navigation,
            statusItemProvider: statusProvider,
            openSettingsFallback: { fallbackOpens += 1 },
            activateApp: { activateCount += 1 },
            bringSettingsWindowToFront: { true },
            scheduleOpenFollowUp: { _ in },
            historyPruneInterval: .seconds(3_600),
            idleUnloadInterval: .seconds(60)
        )
        let delegate = SyrupAppDelegate()
        coordinator.bind(delegate: delegate)

        // Delegate and AppState hooks are wired before launch finishes.
        #expect(delegate.openMainWindow != nil)
        #expect(state.showSettingsWindow != nil)
        #expect(delegate.prepareForTermination != nil)

        // Simulate app launch with menuBarLeftClickRecords == false.
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(coordinator.isStarted == true)
        #expect(monitorRegistrations == 1)
        #expect(monitorRemovals == 0)
        #expect(microphones.isMonitoringDeviceChanges == true)
        #expect(coordinator.hasActivePruneTask == true)
        #expect(coordinator.hasActiveIdleUnloadTask == true)
        #expect(coordinator.menuBarExtraIsInserted == true)
        #expect(coordinator.statusItemController.isInstalled == false)
        #expect(statusProvider.activeHandles.isEmpty)

        // Cold-launch fallback opens Settings before SwiftUI registers openSettings.
        delegate.openMainWindow?()
        #expect(activateCount == 1)
        #expect(fallbackOpens == 1)

        // Once SwiftUI registers openSettings, openMainWindow prefers it.
        coordinator.registerOpenSettings { registeredOpens += 1 }
        state.requestShowSettingsWindow()
        #expect(activateCount == 2)
        #expect(registeredOpens == 1)

        // Toggling menuBarLeftClickRecords false -> true -> false -> true NEVER drops lifecycle hooks or tasks,
        // and ALWAYS keeps exact mutual exclusion between MenuBarExtra and NSStatusItem.
        for enabled in [true, false, true] {
            settings.menuBarLeftClickRecords = enabled
            #expect(coordinator.menuBarExtraIsInserted == !enabled)
            #expect(coordinator.statusItemController.isInstalled == enabled)
            #expect(statusProvider.activeHandles.count == (enabled ? 1 : 0))
            #expect(delegate.openMainWindow != nil)
            #expect(state.showSettingsWindow != nil)
            #expect(delegate.prepareForTermination != nil)
            #expect(monitorRegistrations == 1)
            #expect(monitorRemovals == 0)
            #expect(microphones.isMonitoringDeviceChanges == true)
            #expect(coordinator.hasActivePruneTask == true)
            #expect(coordinator.hasActiveIdleUnloadTask == true)
        }

        // Changing idle timeout while menuBarLeftClickRecords == true updates the background task cleanly.
        settings.speechModelIdleTimeout = .never
        #expect(coordinator.hasActiveIdleUnloadTask == false)
        settings.speechModelIdleTimeout = .fifteenMinutes
        #expect(coordinator.hasActiveIdleUnloadTask == true)

        // Settings opening still works while MenuBarExtra is hidden.
        delegate.openMainWindow?()
        #expect(registeredOpens == 2)

        // Termination cleanly stops monitoring, tasks, and custom status item.
        await delegate.prepareForTermination?()
        #expect(coordinator.isStopped == true)
        #expect(coordinator.statusItemController.isInstalled == false)
        #expect(statusProvider.activeHandles.isEmpty)
        #expect(monitorRemovals == 1)
        #expect(microphones.isMonitoringDeviceChanges == false)
        #expect(coordinator.hasActivePruneTask == false)
        #expect(coordinator.hasActiveIdleUnloadTask == false)
    }

    @Test func coldLaunchWithMenuBarLeftClickRecordsEnabledInstallsSingleStatusItemAndWiresLifecycle() async {
        let settings = makeTestSettings()
        settings.menuBarLeftClickRecords = true

        var monitorRegistrations = 0
        let microphones = MicrophoneList(
            catalog: EmptyMicCatalog(),
            register: { _ in
                monitorRegistrations += 1
                return {}
            }
        )
        let state = AppState.fixture(settings: settings)
        let statusProvider = SpyStatusItemProvider()
        var fallbackOpens = 0
        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: UpdateController(isRunActive: { false }),
            settingsNavigation: SettingsNavigation(),
            statusItemProvider: statusProvider,
            openSettingsFallback: { fallbackOpens += 1 },
            activateApp: {},
            bringSettingsWindowToFront: { true },
            scheduleOpenFollowUp: { _ in }
        )
        let delegate = SyrupAppDelegate()
        coordinator.bind(delegate: delegate)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        #expect(coordinator.menuBarExtraIsInserted == false)
        #expect(coordinator.statusItemController.isInstalled == true)
        #expect(statusProvider.activeHandles.count == 1)
        #expect(monitorRegistrations == 1)
        #expect(coordinator.hasActivePruneTask == true)

        // Right-clicking builds native menu with Open Syrup… wired to openSettingsFallback.
        let handle = statusProvider.activeHandles[0]
        handle.simulateRightClick()
        #expect(handle.presentedMenus.count == 1)
        let menu = handle.presentedMenus[0]
        let titles = menu.items.map(\.title)
        #expect(titles.contains("Ready"))
        #expect(titles.contains("Workflow"))
        #expect(titles.contains("Microphone"))
        #expect(titles.contains("Pause Shortcuts"))
        #expect(titles.contains("Open Syrup…"))
        #expect(titles.contains("Quit"))

        if let openItem = menu.items.first(where: { $0.title == "Open Syrup…" }),
           let action = openItem.action {
            _ = (openItem.target as? NSObject)?.perform(action, with: openItem)
        }
        #expect(fallbackOpens == 1)

        await delegate.prepareForTermination?()
    }

    @Test func systemStatusItemHandleReusesResizingAnimatedSubviewAndRestoresVisibility() throws {
        let handle = SystemStatusItemHandle(
            reduceMotionProvider: { false },
            onLeftClick: {},
            onRightClick: {}
        )
        defer { handle.remove() }

        let button = try #require(handle.statusItem?.button)

        handle.setSymbol("waveform.badge.microphone", animated: true)
        #expect(button.subviews.count == 1)
        let imageView = try #require(button.subviews.first as? NSImageView)
        #expect(imageView.autoresizingMask == [.width, .height])
        #expect(imageView.isHidden == false)

        // Second animated symbol reuses the stored subview instead of stacking duplicates.
        handle.setSymbol("ellipsis", animated: true)
        #expect(button.subviews.count == 1)

        // Static symbol hides the animated subview; returning to animated unhides and reuses it.
        handle.setSymbol("waveform", animated: false)
        #expect(imageView.isHidden == true)

        handle.setSymbol("waveform.badge.microphone", animated: true)
        #expect(button.subviews.count == 1)
        #expect(imageView.isHidden == false)
    }

    @Test func openSettingsRetriesAfterMenuDismissalWhenFirstCallDoesNotMaterializeWindow() async {
        let settings = makeTestSettings()
        let state = AppState.fixture(settings: settings)
        let microphones = MicrophoneList(catalog: EmptyMicCatalog(), register: { _ in {} })
        var registeredCalls = 0
        var fallbackCalls = 0
        var activations = 0
        var focusChecks = 0
        var windowVisible = false

        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: UpdateController(isRunActive: { false }),
            settingsNavigation: SettingsNavigation(),
            statusItemProvider: SpyStatusItemProvider(),
            openSettingsFallback: { fallbackCalls += 1 },
            activateApp: { activations += 1 },
            bringSettingsWindowToFront: {
                focusChecks += 1
                return windowVisible
            },
            scheduleOpenFollowUp: { _ in }
        )
        coordinator.registerOpenSettings {
            registeredCalls += 1
            // First call during menu dismissal is dropped; retry after yield materializes the window.
            if registeredCalls >= 2 {
                windowVisible = true
            }
        }

        coordinator.openSettingsWindow()
        #expect(registeredCalls == 1)
        #expect(fallbackCalls == 0)

        for _ in 0..<10 {
            await Task.yield()
        }

        #expect(registeredCalls == 2)
        #expect(fallbackCalls == 0)
        #expect(activations >= 2)
        #expect(focusChecks >= 3)
        coordinator.stop()
    }

    @Test func openSettingsFallsBackToAppKitActionWhenSwiftUIRetryStillLeavesNoWindow() async {
        let settings = makeTestSettings()
        let state = AppState.fixture(settings: settings)
        let microphones = MicrophoneList(catalog: EmptyMicCatalog(), register: { _ in {} })
        var registeredCalls = 0
        var fallbackCalls = 0
        var windowVisible = false

        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: UpdateController(isRunActive: { false }),
            settingsNavigation: SettingsNavigation(),
            statusItemProvider: SpyStatusItemProvider(),
            openSettingsFallback: {
                fallbackCalls += 1
                windowVisible = true
            },
            activateApp: {},
            bringSettingsWindowToFront: { windowVisible },
            scheduleOpenFollowUp: { _ in }
        )
        coordinator.registerOpenSettings {
            registeredCalls += 1
        }

        coordinator.openSettingsWindow()
        for _ in 0..<10 {
            await Task.yield()
        }

        #expect(registeredCalls == 2)
        #expect(fallbackCalls == 1)
        coordinator.stop()
    }

    @Test func openSettingsDoesNotRetryWhenWindowIsAlreadyVisible() async {
        let settings = makeTestSettings()
        let state = AppState.fixture(settings: settings)
        let microphones = MicrophoneList(catalog: EmptyMicCatalog(), register: { _ in {} })
        var registeredCalls = 0
        var fallbackCalls = 0
        var focusChecks = 0

        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: UpdateController(isRunActive: { false }),
            settingsNavigation: SettingsNavigation(),
            statusItemProvider: SpyStatusItemProvider(),
            openSettingsFallback: { fallbackCalls += 1 },
            activateApp: {},
            bringSettingsWindowToFront: {
                focusChecks += 1
                return true
            },
            scheduleOpenFollowUp: { _ in }
        )
        coordinator.registerOpenSettings { registeredCalls += 1 }

        coordinator.openSettingsWindow()
        for _ in 0..<10 {
            await Task.yield()
        }

        #expect(registeredCalls == 1)
        #expect(fallbackCalls == 0)
        #expect(focusChecks >= 2)
        coordinator.stop()
    }

    @Test func settingsWindowLauncherCandidateFilterExcludesPanelsAndOnboarding() {
        let settingsWindow = SettingsWindowLauncher.WindowCandidate(
            isVisible: true,
            identifier: SettingsWindowLauncher.swiftUISettingsWindowIdentifier
        )
        let miniaturizedSettings = SettingsWindowLauncher.WindowCandidate(
            isVisible: false,
            isMiniaturized: true,
            identifier: SettingsWindowLauncher.swiftUISettingsWindowIdentifier
        )
        let onboardingWindow = SettingsWindowLauncher.WindowCandidate(
            isVisible: true,
            identifier: OnboardingWindow.id
        )
        let panel = SettingsWindowLauncher.WindowCandidate(
            isVisible: true,
            isPanel: true
        )
        let statusBar = SettingsWindowLauncher.WindowCandidate(
            isVisible: true,
            canBecomeKey: false,
            levelRawValue: NSWindow.Level.statusBar.rawValue
        )

        #expect(SettingsWindowLauncher.isCandidateSettingsWindow(onboardingWindow) == false)
        #expect(SettingsWindowLauncher.isCandidateSettingsWindow(panel) == false)
        #expect(SettingsWindowLauncher.isCandidateSettingsWindow(statusBar) == false)
        #expect(SettingsWindowLauncher.isCandidateSettingsWindow(settingsWindow) == true)
        #expect(SettingsWindowLauncher.isCandidateSettingsWindow(miniaturizedSettings) == true)
        #expect(SettingsWindowLauncher.existingSettingsWindowIndex(in: [onboardingWindow, panel, statusBar, settingsWindow]) == 3)
        #expect(SettingsWindowLauncher.existingSettingsWindowIndex(in: [onboardingWindow, panel, statusBar]) == nil)
        #expect(SettingsWindowLauncher.existingSettingsWindowIndex(in: [onboardingWindow, miniaturizedSettings]) == 1)
    }
}

private struct EmptyMicCatalog: AudioInputDeviceCataloging {
    func inputDevices() -> [AudioInputDevice] { [] }
    func inputDevice(for uid: String) -> AudioInputDevice? { nil }
    func defaultInputDevice() -> AudioInputDevice? { nil }
}

@MainActor
private final class SpyStatusItemHandle: StatusItemHandle {
    private let onLeftClick: () -> Void
    private let onRightClick: () -> Void
    private let onRemove: (SpyStatusItemHandle) -> Void
    private(set) var symbols: [String] = []
    private(set) var presentedMenus: [NSMenu] = []
    private(set) var removedCount = 0

    init(
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void,
        onRemove: @escaping (SpyStatusItemHandle) -> Void
    ) {
        self.onLeftClick = onLeftClick
        self.onRightClick = onRightClick
        self.onRemove = onRemove
    }

    func setSymbol(_ symbolName: String, animated: Bool) {
        symbols.append(symbolName)
    }

    func presentMenu(_ menu: NSMenu) {
        presentedMenus.append(menu)
    }

    func remove() {
        removedCount += 1
        onRemove(self)
    }

    func simulateLeftClick() {
        onLeftClick()
    }

    func simulateRightClick() {
        onRightClick()
    }
}

@MainActor
private final class SpyStatusItemProvider: StatusItemProviding {
    private(set) var createdCount = 0
    private(set) var activeHandles: [SpyStatusItemHandle] = []

    func makeStatusItem(
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void
    ) -> any StatusItemHandle {
        createdCount += 1
        let handle = SpyStatusItemHandle(
            onLeftClick: onLeftClick,
            onRightClick: onRightClick,
            onRemove: { [weak self] removed in
                self?.activeHandles.removeAll { $0 === removed }
            }
        )
        activeHandles.append(handle)
        return handle
    }
}
