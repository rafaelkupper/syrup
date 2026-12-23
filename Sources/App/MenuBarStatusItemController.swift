import AppKit
import Foundation
import Observation
import Symbols

/// Pure decision for a left-click on the menu bar icon when `menuBarLeftClickRecords` is enabled.
enum MenuBarLeftClickDecision: Equatable, Sendable {
    case startDictation
    case stopRecording
    case ignore
}

enum MenuBarLeftClickPolicy {
    static func decision(
        pipelineState: PipelineState,
        isPaused: Bool,
        recordingPhase: PipelineRun.RecordingPhase?
    ) -> MenuBarLeftClickDecision {
        guard isPaused == false else { return .ignore }
        switch pipelineState {
        case .idle, .error:
            return .startDictation
        case .recording:
            switch recordingPhase {
            case .capturing, .releaseTail:
                return .stopRecording
            case .stopping, nil:
                return .ignore
            }
        case .transcribing, .translating:
            return .ignore
        }
    }
}

/// Pure click classification for the custom `NSStatusItem`.
enum MenuBarStatusItemAction: Equatable, Sendable {
    case toggleDictation
    case openMenu
    case ignore
}

@MainActor
protocol StatusItemHandle: AnyObject {
    func setSymbol(_ symbolName: String, animated: Bool)
    func presentMenu(_ menu: NSMenu)
    func remove()
}

@MainActor
protocol StatusItemProviding: AnyObject {
    func makeStatusItem(
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void
    ) -> any StatusItemHandle
}

/// Non-hit-testing image view hosted inside `NSStatusBarButton` when showing an animated SF Symbol
/// so clicks still reach the button directly while honoring Reduce Motion.
@MainActor
private final class NonHitTestingSymbolImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// AppKit `NSStatusItem` wrapper backing `MenuBarStatusItemController`. Keeps `statusItem.menu`
/// detached except during an explicit right-click/Control-click menu presentation so left-clicks
/// always reach the button action cleanly.
@MainActor
final class SystemStatusItemHandle: NSObject, StatusItemHandle, NSMenuDelegate {
    private let statusBar: NSStatusBar
    private(set) var statusItem: NSStatusItem?
    private var animatedImageView: NonHitTestingSymbolImageView?
    private let reduceMotionProvider: @MainActor () -> Bool
    private let onLeftClick: () -> Void
    private let onRightClick: () -> Void

    init(
        statusBar: NSStatusBar = .system,
        reduceMotionProvider: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void
    ) {
        self.statusBar = statusBar
        self.reduceMotionProvider = reduceMotionProvider
        self.onLeftClick = onLeftClick
        self.onRightClick = onRightClick
        super.init()

        let item = statusBar.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Syrup"
            button.setAccessibilityLabel("Syrup")
        }
        statusItem = item
    }

    func setSymbol(_ symbolName: String, animated: Bool) {
        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Syrup")
        image?.isTemplate = true
        let shouldAnimate = animated && reduceMotionProvider() == false

        if shouldAnimate {
            button.image = nil
            button.contentTintColor = nil
            let imageView: NonHitTestingSymbolImageView
            if let existing = animatedImageView {
                imageView = existing
            } else {
                let created = NonHitTestingSymbolImageView(frame: button.bounds)
                created.autoresizingMask = [.width, .height]
                created.imageScaling = .scaleNone
                created.imageAlignment = .alignCenter
                created.setAccessibilityElement(false)
                button.addSubview(created)
                animatedImageView = created
                imageView = created
            }
            imageView.isHidden = false
            imageView.removeAllSymbolEffects()
            imageView.image = image
            imageView.contentTintColor = nil
            imageView.addSymbolEffect(
                .variableColor.iterative.dimInactiveLayers,
                options: .repeat(.continuous)
            )
        } else {
            animatedImageView?.removeAllSymbolEffects()
            animatedImageView?.image = nil
            animatedImageView?.isHidden = true
            button.image = image
            button.contentTintColor = nil
        }
    }

    func presentMenu(_ menu: NSMenu) {
        guard let statusItem, let button = statusItem.button else { return }
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
    }

    func remove() {
        animatedImageView?.removeAllSymbolEffects()
        animatedImageView?.removeFromSuperview()
        animatedImageView = nil
        guard let statusItem else { return }
        statusItem.menu = nil
        statusBar.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    @objc private func handleButtonClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        let action = MenuBarStatusItemController.clickAction(
            eventType: event?.type ?? .leftMouseUp,
            modifierFlags: event?.modifierFlags ?? []
        )
        switch action {
        case .toggleDictation:
            onLeftClick()
        case .openMenu:
            onRightClick()
        case .ignore:
            break
        }
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            statusItem?.menu = nil
        }
    }
}

@MainActor
final class SystemStatusItemProvider: StatusItemProviding {
    func makeStatusItem(
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void
    ) -> any StatusItemHandle {
        SystemStatusItemHandle(onLeftClick: onLeftClick, onRightClick: onRightClick)
    }
}

/// Manages Syrup's optional AppKit `NSStatusItem` when `menuBarLeftClickRecords` is enabled.
/// Reactively mirrors `AppState.menuBarSymbol`, routes left-click to start/stop recording, and
/// builds a native menu on right-click (or Control-click).
@MainActor
final class MenuBarStatusItemController {
    private let state: AppState
    private let provider: any StatusItemProviding
    private let menuBuilder: @MainActor () -> NSMenu
    private let onLeftClickAction: @MainActor () -> Void
    private var handle: (any StatusItemHandle)?
    private(set) var isInstalled = false

    init(
        state: AppState,
        provider: any StatusItemProviding = SystemStatusItemProvider(),
        menuBuilder: @escaping @MainActor () -> NSMenu,
        onLeftClick: (@MainActor () -> Void)? = nil
    ) {
        self.state = state
        self.provider = provider
        self.menuBuilder = menuBuilder
        self.onLeftClickAction = onLeftClick ?? { [weak state] in
            _ = state?.handleMenuBarLeftClick()
        }
    }

    static func clickAction(
        eventType: NSEvent.EventType,
        modifierFlags: NSEvent.ModifierFlags
    ) -> MenuBarStatusItemAction {
        switch eventType {
        case .rightMouseUp:
            return .openMenu
        case .leftMouseUp:
            if modifierFlags.contains(.control) {
                return .openMenu
            }
            return .toggleDictation
        default:
            return .ignore
        }
    }

    func setInstalled(_ installed: Bool) {
        if installed {
            guard isInstalled == false else { return }
            isInstalled = true
            handle = provider.makeStatusItem(
                onLeftClick: { [weak self] in
                    self?.onLeftClickAction()
                },
                onRightClick: { [weak self] in
                    guard let self, self.isInstalled, let handle = self.handle else { return }
                    handle.presentMenu(self.menuBuilder())
                }
            )
            observeSymbol()
        } else {
            guard isInstalled || handle != nil else { return }
            isInstalled = false
            handle?.remove()
            handle = nil
        }
    }

    private func observeSymbol() {
        guard isInstalled, let handle else { return }
        let (symbol, animated) = withObservationTracking {
            (state.menuBarSymbol, state.isMenuBarSymbolAnimated)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeSymbol()
            }
        }
        handle.setSymbol(symbol, animated: animated)
    }
}

/// Builds the native AppKit right-click menu mirroring `MenuBarView`.
@MainActor
enum MenuBarStatusMenuBuilder {
    static func buildMenu(
        state: AppState,
        updates: UpdateController,
        microphones: MicrophoneList,
        settingsNavigation: SettingsNavigation,
        openSettingsWindow: @escaping @MainActor () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let controls = ActiveWorkflowBindings(state: state)

        let statusItem = NSMenuItem(title: MenuBarView.statusText(for: state), action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        // Workflow submenu
        let workflowSubmenu = NSMenu(title: "Workflow")
        workflowSubmenu.autoenablesItems = false
        for workflow in state.settings.workflowList.workflows {
            let item = MenuActionItem(title: workflow.name) {
                state.selectDefaultWorkflow(id: workflow.id)
            }
            item.state = workflow.id == state.settings.workflowList.activeWorkflowID ? .on : .off
            workflowSubmenu.addItem(item)
        }
        menu.addItem(submenuItem(title: "Workflow", submenu: workflowSubmenu))

        let switchItem = MenuActionItem(title: "Switch workflow…") {
            state.toggleWorkflowSwitcher()
        }
        switchItem.isEnabled = state.canToggleWorkflowSwitcher
        menu.addItem(switchItem)

        let transcribeFileItem = MenuActionItem(title: "Transcribe File…") {
            Task { @MainActor in state.requestTranscribeFile() }
        }
        transcribeFileItem.isEnabled = state.canStartFileTranscription
        menu.addItem(transcribeFileItem)

        if let fileRunID = state.activeFileTranscriptionRunID {
            let cancelFileItem = MenuActionItem(title: "Cancel file transcription") {
                state.cancelFileTranscription(runID: fileRunID)
            }
            cancelFileItem.isEnabled = true
            menu.addItem(cancelFileItem)
        }

        // Microphone submenu
        let micSubmenu = NSMenu(title: "Microphone")
        micSubmenu.autoenablesItems = false
        let micChoices = MicrophoneChoices.choices(
            devices: microphones.devices,
            selectedID: state.settings.selectedMicrophoneID,
            preferences: state.settings.microphonePreferences
        )
        for choice in micChoices {
            let item = MenuActionItem(title: choice.title) {
                state.settings.selectedMicrophoneID = choice.value
            }
            item.state = choice.value == state.settings.selectedMicrophoneID ? .on : .off
            micSubmenu.addItem(item)
        }
        menu.addItem(submenuItem(title: "Microphone", submenu: micSubmenu))

        if MicrophoneChoices.allConnectedExcluded(
            devices: microphones.devices,
            preferences: state.settings.microphonePreferences
        ) {
            let excludedItem = NSMenuItem(title: MicrophoneChoices.allExcludedTitle, action: nil, keyEquivalent: "")
            excludedItem.isEnabled = false
            menu.addItem(excludedItem)
        }

        if microphones.isMonitoringDeviceChanges == false {
            menu.addItem(MenuActionItem(title: "Refresh Microphones") {
                microphones.refresh()
            })
        }

        if controls.showsDictationLocale {
            let localeSubmenu = NSMenu(title: "Dictation")
            localeSubmenu.autoenablesItems = false
            let currentLocale = controls.dictationLocale.wrappedValue
            for choice in controls.dictationLocaleChoices {
                let item = MenuActionItem(title: choice.title) {
                    controls.dictationLocale.wrappedValue = choice.value
                }
                item.state = choice.value == currentLocale ? .on : .off
                localeSubmenu.addItem(item)
            }
            menu.addItem(submenuItem(title: "Dictation", submenu: localeSubmenu))
        }

        if controls.showsTranslationOptions {
            let targetSubmenu = NSMenu(title: "Target")
            targetSubmenu.autoenablesItems = false
            let currentTarget = controls.targetLanguage.wrappedValue
            var targets = ActiveWorkflowBindings.targetLanguages
            if currentTarget.isEmpty == false, targets.contains(currentTarget) == false {
                targets.insert(currentTarget, at: 0)
            }
            for language in targets {
                let item = MenuActionItem(title: language) {
                    controls.targetLanguage.wrappedValue = language
                }
                item.state = language == currentTarget ? .on : .off
                targetSubmenu.addItem(item)
            }
            menu.addItem(submenuItem(title: "Target", submenu: targetSubmenu))
        }

        if controls.showsPolishOptions {
            let intensitySubmenu = NSMenu(title: "Intensity")
            intensitySubmenu.autoenablesItems = false
            let currentIntensity = controls.intensity.wrappedValue
            for level in PolishIntensity.allCases {
                let item = MenuActionItem(title: level.displayName) {
                    controls.intensity.wrappedValue = level
                }
                item.state = level == currentIntensity ? .on : .off
                intensitySubmenu.addItem(item)
            }
            menu.addItem(submenuItem(title: "Intensity", submenu: intensitySubmenu))
        }

        if controls.showsTone {
            let toneSubmenu = NSMenu(title: "Tone")
            toneSubmenu.autoenablesItems = false
            let currentTone = controls.tonePreset.wrappedValue
            for preset in controls.menuTonePresets {
                let item = MenuActionItem(title: preset.displayName) {
                    controls.tonePreset.wrappedValue = preset
                }
                item.state = preset == currentTone ? .on : .off
                toneSubmenu.addItem(item)
            }
            menu.addItem(submenuItem(title: "Tone", submenu: toneSubmenu))
        }

        let pauseItem = MenuActionItem(title: "Pause Shortcuts") {
            state.isHotkeyPaused.toggle()
        }
        pauseItem.state = state.isHotkeyPaused ? .on : .off
        menu.addItem(pauseItem)

        if state.canCopyPendingResult {
            menu.addItem(MenuActionItem(title: "Copy result again") {
                state.copyPendingResult()
            })
        }

        let copyLastItem = MenuActionItem(title: "Copy last result") {
            state.copyLastResult()
        }
        copyLastItem.isEnabled = state.canCopyLastResult
        menu.addItem(copyLastItem)

        let pasteLastItem = MenuActionItem(title: "Paste last result") {
            Task { @MainActor in await state.pasteLastResult() }
        }
        pasteLastItem.isEnabled = state.canCopyLastResult
        menu.addItem(pasteLastItem)

        let reviseItem = MenuActionItem(title: state.revisionMenuActionTitle) {
            state.performRevisionMenuAction()
        }
        reviseItem.isEnabled = state.canPerformRevisionMenuAction
        menu.addItem(reviseItem)

        if state.canCopyTranscriptFallback {
            menu.addItem(MenuActionItem(title: "Copy transcript instead") {
                state.copyTranscriptFallback()
            })
        }

        if state.history.records.isEmpty == false {
            menu.addItem(.separator())
            let recentHeader = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
            recentHeader.isEnabled = false
            menu.addItem(recentHeader)

            for record in state.history.records.prefix(5) {
                let title = MenuBarView.recordTitle(for: record)
                if record.canCopyFromHistory {
                    let recordItem = MenuActionItem(title: title) {
                        state.copyHistoryRecord(recordID: record.id)
                    }
                    recordItem.isEnabled = state.pipelineState.isActive == false
                    menu.addItem(recordItem)
                } else {
                    let recordItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    recordItem.isEnabled = false
                    menu.addItem(recordItem)
                }

                if record.canRetry {
                    let canRetryOriginal = state.settings.canRetryWithOriginalProvider(for: record)
                    if canRetryOriginal {
                        let retryItem = MenuActionItem(title: "Retry \(record.transformation.displayName)") {
                            state.retryTranslation(recordID: record.id)
                        }
                        retryItem.isEnabled = state.pipelineState.isActive == false
                        menu.addItem(retryItem)
                    }
                    let retryTitle = canRetryOriginal ? "Retry with another provider" : "Retry with provider"
                    let retrySubmenu = NSMenu(title: retryTitle)
                    retrySubmenu.autoenablesItems = false
                    for target in state.settings.retryTargets(for: record) {
                        let targetItem = MenuActionItem(title: target.label) {
                            state.retryTranslation(
                                recordID: record.id,
                                using: target.provider,
                                openAIProfileID: target.openAIProfileID
                            )
                        }
                        targetItem.isEnabled = state.pipelineState.isActive == false
                        retrySubmenu.addItem(targetItem)
                    }
                    let retryParent = submenuItem(title: retryTitle, submenu: retrySubmenu)
                    retryParent.isEnabled = state.pipelineState.isActive == false
                    menu.addItem(retryParent)
                }
            }

            menu.addItem(MenuActionItem(title: "Clear History…") {
                let count = state.history.records.count
                guard confirmDestructiveAction(
                    message: count == 1 ? "Clear 1 result from History?" : "Clear \(count) results from History?",
                    detail: "This can't be undone.",
                    confirmTitle: "Clear History"
                ) else { return }
                Task { @MainActor in await state.history.clear() }
            })
        }

        if let message = state.history.persistenceError {
            let errorItem = NSMenuItem(title: message, action: nil, keyEquivalent: "")
            errorItem.isEnabled = false
            menu.addItem(errorItem)
        }

        menu.addItem(.separator())
        menu.addItem(MenuActionItem(title: "Show History…") {
            settingsNavigation.selectedTab = .history
            openSettingsWindow()
        })
        menu.addItem(MenuActionItem(title: "Add Glossary Term…") {
            settingsNavigation.openGlossary(draftTerm: MenuBarView.glossaryDraftFromClipboard())
            openSettingsWindow()
        })
        let openItem = MenuActionItem(title: "Open Syrup…", keyEquivalent: ",") {
            openSettingsWindow()
        }
        menu.addItem(openItem)

        let updateTitle = updates.updateAvailable ? "Update available…" : "Check for Updates…"
        let updateItem = MenuActionItem(title: updateTitle) {
            updates.checkForUpdates()
        }
        updateItem.isEnabled = updates.canCheckForUpdates
        menu.addItem(updateItem)

        menu.addItem(MenuActionItem(title: "Quit") {
            NSApplication.shared.terminate(nil)
        })

        return menu
    }

    private static func submenuItem(title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }
}

@MainActor
private final class MenuActionItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(performAction(_:)), keyEquivalent: keyEquivalent)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func performAction(_ sender: Any?) {
        handler()
    }
}

/// Opens and focuses the SwiftUI Settings scene from AppKit or `MenuBarExtra`,
/// even on the first click while Syrup is an inactive `.accessory` app.
@MainActor
enum SettingsWindowLauncher {
    static let swiftUISettingsWindowIdentifier = "com_apple_SwiftUI_Settings_window"

    static func openSettingsWindow() {
        activateApp()
        triggerSystemSettingsAction()
        bringSettingsWindowToFront()
    }

    static func activateApp() {
        // Cooperative `NSApp.activate()` can be ignored for `.accessory` menu bar apps
        // while another app is frontmost; force activation so Settings comes to front.
        NSApp.activate(ignoringOtherApps: true)
    }

    static func triggerSystemSettingsAction() {
        if let appMenu = NSApp.mainMenu?.items.first?.submenu,
           let settingsItem = appMenu.items.first(where: {
               $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.contains(.command)
           }),
           let action = settingsItem.action {
            NSApp.sendAction(action, to: settingsItem.target, from: settingsItem)
            return
        }
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }

    struct WindowCandidate: Equatable, Sendable {
        let isVisible: Bool
        let isMiniaturized: Bool
        let canBecomeKey: Bool
        let isPanel: Bool
        let levelRawValue: Int
        let identifier: String?

        @MainActor
        init(_ window: NSWindow) {
            isVisible = window.isVisible
            isMiniaturized = window.isMiniaturized
            canBecomeKey = window.canBecomeKey
            isPanel = window is NSPanel
            levelRawValue = window.level.rawValue
            identifier = window.identifier?.rawValue
        }

        init(
            isVisible: Bool,
            isMiniaturized: Bool = false,
            canBecomeKey: Bool = true,
            isPanel: Bool = false,
            levelRawValue: Int = NSWindow.Level.normal.rawValue,
            identifier: String? = nil
        ) {
            self.isVisible = isVisible
            self.isMiniaturized = isMiniaturized
            self.canBecomeKey = canBecomeKey
            self.isPanel = isPanel
            self.levelRawValue = levelRawValue
            self.identifier = identifier
        }
    }

    static func existingSettingsWindowIndex(in candidates: [WindowCandidate]) -> Int? {
        if let exact = candidates.firstIndex(where: {
            ($0.isVisible || $0.isMiniaturized)
                && $0.identifier == swiftUISettingsWindowIdentifier
        }) {
            return exact
        }
        return candidates.firstIndex(where: isCandidateSettingsWindow)
    }

    static func isCandidateSettingsWindow(_ candidate: WindowCandidate) -> Bool {
        guard candidate.isVisible || candidate.isMiniaturized,
              candidate.canBecomeKey,
              candidate.isPanel == false,
              candidate.levelRawValue == NSWindow.Level.normal.rawValue
        else {
            return false
        }
        if candidate.identifier == OnboardingWindow.id {
            return false
        }
        return true
    }

    static func existingSettingsWindow(in windows: [NSWindow] = NSApp.windows) -> NSWindow? {
        guard let index = existingSettingsWindowIndex(in: windows.map(WindowCandidate.init)) else {
            return nil
        }
        return windows[index]
    }

    @discardableResult
    static func bringSettingsWindowToFront(in windows: [NSWindow] = NSApp.windows) -> Bool {
        guard let window = existingSettingsWindow(in: windows) else {
            return false
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        activateApp()
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        return true
    }
}

/// Owns app-level lifecycle hooks and background tasks independently of whether SwiftUI's
/// `MenuBarExtra` is inserted, so toggling `menuBarLeftClickRecords` never drops Settings opening,
/// termination cleanup, microphone monitoring, history pruning, or idle speech-model unloading.
@MainActor
final class AppLifecycleCoordinator {
    let state: AppState
    let microphones: MicrophoneList
    let statusItemController: MenuBarStatusItemController

    private let updates: UpdateController
    private let openSettingsFallback: @MainActor () -> Void
    private let activateApp: @MainActor () -> Void
    private let bringSettingsWindowToFront: @MainActor () -> Bool
    private let scheduleOpenFollowUp: @Sendable (Duration) async throws -> Void
    private let applyAppearance: @MainActor (AppAppearance) -> Void
    private let applyDockPolicy: @MainActor (_ policy: NSApplication.ActivationPolicy, _ refocuses: Bool) -> Void
    private let historyPruneInterval: Duration
    private let idleUnloadInterval: Duration
    private weak var delegate: SyrupAppDelegate?
    private var registeredOpenSettings: (@MainActor () -> Void)?
    private(set) var isStarted = false
    private(set) var isStopped = false
    private var pruneTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var openSettingsTask: Task<Void, Never>?

    var hasActivePruneTask: Bool { pruneTask != nil && pruneTask?.isCancelled == false }
    var hasActiveIdleUnloadTask: Bool { idleUnloadTask != nil && idleUnloadTask?.isCancelled == false }
    var menuBarExtraIsInserted: Bool { state.settings.menuBarLeftClickRecords == false }

    init(
        state: AppState,
        microphones: MicrophoneList,
        updates: UpdateController,
        settingsNavigation: SettingsNavigation,
        statusItemProvider: any StatusItemProviding = SystemStatusItemProvider(),
        openSettingsFallback: @escaping @MainActor () -> Void = SettingsWindowLauncher.triggerSystemSettingsAction,
        activateApp: @escaping @MainActor () -> Void = SettingsWindowLauncher.activateApp,
        bringSettingsWindowToFront: @escaping @MainActor () -> Bool = {
            SettingsWindowLauncher.bringSettingsWindowToFront()
        },
        scheduleOpenFollowUp: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        applyAppearance: @escaping @MainActor (AppAppearance) -> Void = { appearance in
            NSApp.appearance = appearance.nsAppearance
        },
        applyDockPolicy: @escaping @MainActor (
            _ policy: NSApplication.ActivationPolicy, _ refocuses: Bool
        ) -> Void = { policy, refocuses in
            if NSApp.activationPolicy() != policy {
                NSApp.setActivationPolicy(policy)
            }
            if refocuses, NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) {
                SettingsWindowLauncher.activateApp()
            }
        },
        historyPruneInterval: Duration = .seconds(3_600),
        idleUnloadInterval: Duration = .seconds(60)
    ) {
        self.state = state
        self.microphones = microphones
        self.updates = updates
        self.openSettingsFallback = openSettingsFallback
        self.activateApp = activateApp
        self.bringSettingsWindowToFront = bringSettingsWindowToFront
        self.scheduleOpenFollowUp = scheduleOpenFollowUp
        self.applyAppearance = applyAppearance
        self.applyDockPolicy = applyDockPolicy
        self.historyPruneInterval = historyPruneInterval
        self.idleUnloadInterval = idleUnloadInterval

        var openSettingsClosure: @MainActor () -> Void = {}
        self.statusItemController = MenuBarStatusItemController(
            state: state,
            provider: statusItemProvider,
            menuBuilder: {
                MenuBarStatusMenuBuilder.buildMenu(
                    state: state,
                    updates: updates,
                    microphones: microphones,
                    settingsNavigation: settingsNavigation,
                    openSettingsWindow: { openSettingsClosure() }
                )
            }
        )
        openSettingsClosure = { [weak self] in
            self?.openSettingsWindow()
        }
    }

    func bind(delegate: SyrupAppDelegate) {
        guard self.delegate !== delegate else { return }
        self.delegate = delegate

        let openMain: () -> Void = { [weak self] in
            self?.openSettingsWindow()
        }
        delegate.openMainWindow = openMain
        state.showSettingsWindow = openMain
        delegate.prepareForTermination = { [weak self, state] in
            self?.stop()
            await state.prepareForTermination()
        }
        delegate.onDidFinishLaunching = { [weak self] in
            self?.start()
        }
        if delegate.didFinishLaunching {
            Task { @MainActor [weak self] in
                self?.start()
            }
        }
    }

    func registerOpenSettings(_ action: @escaping @MainActor () -> Void) {
        registeredOpenSettings = action
    }

    func openSettingsWindow() {
        openSettingsTask?.cancel()
        openSettingsTask = nil

        activateApp()
        let openAction = registeredOpenSettings ?? openSettingsFallback
        openAction()
        let visibleImmediately = bringSettingsWindowToFront()

        guard isStopped == false else { return }
        let scheduleFollowUp = scheduleOpenFollowUp
        openSettingsTask = Task { @MainActor [weak self] in
            // Let MenuBarExtra / NSMenu finish dismissing and SwiftUI create the Settings window.
            await Task.yield()
            guard !Task.isCancelled, let self, self.isStopped == false else { return }

            var visible = visibleImmediately || self.bringSettingsWindowToFront()
            if !visible {
                // On macOS 14+, the first SwiftUI `openSettings()` fired during `MenuBarExtra`
                // menu dismissal while Syrup is an inactive `.accessory` app can be dropped.
                // Retry once after dismissal, falling back to AppKit's Settings action if needed.
                self.activateApp()
                let retryAction = self.registeredOpenSettings ?? self.openSettingsFallback
                retryAction()
                visible = self.bringSettingsWindowToFront()
                if !visible, self.registeredOpenSettings != nil {
                    self.openSettingsFallback()
                    visible = self.bringSettingsWindowToFront()
                }
            }

            try? await scheduleFollowUp(.milliseconds(80))
            guard !Task.isCancelled, self.isStopped == false else { return }
            if !visible {
                visible = self.bringSettingsWindowToFront()
                if !visible {
                    self.activateApp()
                    (self.registeredOpenSettings ?? self.openSettingsFallback)()
                    visible = self.bringSettingsWindowToFront()
                    if !visible, self.registeredOpenSettings != nil {
                        self.openSettingsFallback()
                        _ = self.bringSettingsWindowToFront()
                    }
                }
            } else {
                _ = self.bringSettingsWindowToFront()
            }
            self.openSettingsTask = nil
        }
    }

    func start() {
        guard isStarted == false, isStopped == false else { return }
        isStarted = true

        microphones.startMonitoring()

        let pruneInterval = historyPruneInterval
        pruneTask = Task { [weak state] in
            while !Task.isCancelled {
                state?.history.prune()
                try? await Task.sleep(for: pruneInterval)
            }
        }

        state.settings.onSpeechModelIdleTimeoutChanged = { [weak self] in
            self?.restartIdleUnloadTask()
        }
        restartIdleUnloadTask()

        state.settings.onMenuBarLeftClickRecordsChanged = { [weak self] in
            self?.syncStatusItem()
        }
        syncStatusItem()

        state.settings.onAppAppearanceChanged = { [weak self] in
            self?.syncAppearance()
        }
        syncAppearance()

        state.settings.onShowInDockChanged = { [weak self] in
            self?.syncShowInDock()
        }
        updates.onUpdateAvailableChanged = { [weak self] in
            self?.syncDockPolicy(refocuses: false)
        }
        syncShowInDock()

        delegate?.installFileOpenHandler { [weak self] request in
            self?.state.handleIncomingFileOpen(request)
        }
    }

    func stop() {
        guard isStopped == false else { return }
        isStopped = true
        delegate?.disableFileOpens()
        state.cancelPendingFileOpenUI()
        state.settings.onSpeechModelIdleTimeoutChanged = nil
        state.settings.onMenuBarLeftClickRecordsChanged = nil
        state.settings.onAppAppearanceChanged = nil
        state.settings.onShowInDockChanged = nil
        updates.onUpdateAvailableChanged = nil
        pruneTask?.cancel()
        pruneTask = nil
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        openSettingsTask?.cancel()
        openSettingsTask = nil
        statusItemController.setInstalled(false)
        if isStarted {
            microphones.stopMonitoring()
        }
    }

    private func syncStatusItem() {
        guard isStarted, isStopped == false else { return }
        statusItemController.setInstalled(state.settings.menuBarLeftClickRecords)
    }

    private func syncAppearance() {
        guard isStarted, isStopped == false else { return }
        applyAppearance(state.settings.appAppearance)
    }

    /// Joining the Dock takes focus from the window the setting was changed in, so this gives it back.
    /// An update session does not: a scheduled reminder must not pull anyone out of another app.
    private func syncShowInDock() {
        syncDockPolicy(refocuses: state.settings.showInDock)
    }

    /// The only place the app's activation policy is set.
    private func syncDockPolicy(refocuses: Bool) {
        guard isStarted, isStopped == false else { return }
        applyDockPolicy(
            Self.dockPolicy(userWantsDock: state.settings.showInDock, updateSessionOpen: updates.updateAvailable),
            refocuses
        )
    }

    static func dockPolicy(userWantsDock: Bool, updateSessionOpen: Bool) -> NSApplication.ActivationPolicy {
        userWantsDock || updateSessionOpen ? .regular : .accessory
    }

    private func restartIdleUnloadTask() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        guard isStarted, isStopped == false,
              let interval = state.settings.speechModelIdleTimeout.interval
        else {
            return
        }
        let sweepInterval = idleUnloadInterval
        idleUnloadTask = Task { [weak state] in
            state?.unloadIdleSpeechModels(after: interval)
            while !Task.isCancelled {
                try? await Task.sleep(for: sweepInterval, tolerance: .seconds(10))
                guard !Task.isCancelled else { break }
                state?.unloadIdleSpeechModels(after: interval)
            }
        }
    }
}
