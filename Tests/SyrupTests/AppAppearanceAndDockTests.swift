import AppKit
import Foundation
import Testing
@testable import Syrup

@MainActor
struct AppAppearanceAndDockTests {
    @Test func appearanceMappingMatchesNSAppearanceNames() {
        #expect(AppAppearance.system.displayName == "System")
        #expect(AppAppearance.light.displayName == "Light")
        #expect(AppAppearance.dark.displayName == "Dark")
        #expect(AppAppearance.system.nsAppearance == nil)
        #expect(AppAppearance.light.nsAppearance?.name == .aqua)
        #expect(AppAppearance.dark.nsAppearance?.name == .darkAqua)
    }

    @Test func appAppearanceDefaultsPersistsNotifiesAndIgnoresInvalidValuesWithoutInitWriteBack() throws {
        let suite = testDomainName("AppAppearanceSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.appAppearance == .system)
        #expect(defaults.object(forKey: "appAppearance") == nil)

        var notifications = 0
        initial.onAppAppearanceChanged = { notifications += 1 }
        initial.appAppearance = .system
        #expect(notifications == 0)

        initial.appAppearance = .dark
        #expect(notifications == 1)
        #expect(defaults.string(forKey: "appAppearance") == "dark")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).appAppearance == .dark)

        initial.appAppearance = .light
        #expect(notifications == 2)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).appAppearance == .light)

        // Unknown persisted strings fall back to .system without overwriting the key on init.
        defaults.set("sepia", forKey: "appAppearance")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).appAppearance == .system)
        #expect(defaults.string(forKey: "appAppearance") == "sepia")
    }

    @Test func showInDockDefaultsPersistsStrictBoolWithoutInitWriteBack() throws {
        let suite = testDomainName("ShowInDockSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.showInDock == false)
        #expect(defaults.object(forKey: "showInDock") == nil)

        var notifications = 0
        initial.onShowInDockChanged = { notifications += 1 }
        initial.showInDock = false
        #expect(notifications == 0)

        initial.showInDock = true
        #expect(notifications == 1)
        let stored = try #require(defaults.object(forKey: "showInDock") as? NSNumber)
        #expect(CFGetTypeID(stored) == CFBooleanGetTypeID())
        #expect(stored.boolValue == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).showInDock == true)

        defaults.set(1, forKey: "showInDock")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).showInDock == false)
        let storedOne = try #require(defaults.object(forKey: "showInDock") as? NSNumber)
        #expect(CFGetTypeID(storedOne) != CFBooleanGetTypeID())
    }

    @Test func lifecycleCoordinatorAppliesAppearanceAndDockPolicyOnStartAndLiveToggle() async {
        let settings = makeTestSettings()
        settings.appAppearance = .dark
        settings.showInDock = true
        let app = LaunchedCoordinator(settings: settings)
        #expect(app.appliedAppearances == [.dark])
        #expect(app.dockChanges == [DockChange(policy: .regular, refocuses: true)])

        settings.appAppearance = .light
        settings.showInDock = false
        #expect(app.appliedAppearances == [.dark, .light])
        #expect(app.dockChanges == [
            DockChange(policy: .regular, refocuses: true),
            DockChange(policy: .accessory, refocuses: false),
        ])

        // Stop detaches callbacks so later edits and update sessions do not reapply.
        await app.terminate()
        settings.appAppearance = .system
        settings.showInDock = true
        app.updates.updateSessionDidOpen(userInitiated: true)
        app.updates.standardUserDriverWillFinishUpdateSession()
        #expect(app.appliedAppearances == [.dark, .light])
        #expect(app.dockChanges.count == 2)
    }

    @Test func dockPolicyIsRegularWhileTheSettingOrAnUpdateSessionNeedsIt() {
        #expect(AppLifecycleCoordinator.dockPolicy(userWantsDock: false, updateSessionOpen: false) == .accessory)
        #expect(AppLifecycleCoordinator.dockPolicy(userWantsDock: true, updateSessionOpen: false) == .regular)
        #expect(AppLifecycleCoordinator.dockPolicy(userWantsDock: false, updateSessionOpen: true) == .regular)
        #expect(AppLifecycleCoordinator.dockPolicy(userWantsDock: true, updateSessionOpen: true) == .regular)
    }

    @Test(arguments: [true, false])
    func closingAnUpdateWindowReturnsToTheDockSettingWithoutTakingFocus(showInDock: Bool) async {
        let settings = makeTestSettings()
        settings.showInDock = showInDock
        let app = LaunchedCoordinator(settings: settings)

        app.updates.updateSessionDidOpen(userInitiated: false)
        #expect(app.updates.updateAvailable)
        #expect(NSApp.dockTile.badgeLabel == "Update")
        app.updates.standardUserDriverWillFinishUpdateSession()
        #expect(app.updates.updateAvailable == false)
        #expect(NSApp.dockTile.badgeLabel == nil)
        // Sparkle also ends a session that found no update, which must leave the Dock icon alone.
        app.updates.standardUserDriverWillFinishUpdateSession()

        let chosen: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        #expect(app.dockChanges == [
            DockChange(policy: chosen, refocuses: showInDock),
            DockChange(policy: .regular, refocuses: false),
            DockChange(policy: chosen, refocuses: false),
        ])
        await app.terminate()
    }

    @Test func changingShowInDockDuringAnUpdateSessionAppliesWhenTheSessionEnds() async {
        let settings = makeTestSettings()
        settings.showInDock = true
        let app = LaunchedCoordinator(settings: settings)

        app.updates.updateSessionDidOpen(userInitiated: true)
        settings.showInDock = false
        #expect(app.dockChanges.last?.policy == .regular)
        app.updates.standardUserDriverWillFinishUpdateSession()
        #expect(app.dockChanges.last?.policy == .accessory)

        app.updates.updateSessionDidOpen(userInitiated: true)
        settings.showInDock = true
        app.updates.standardUserDriverWillFinishUpdateSession()
        #expect(app.dockChanges.last?.policy == .regular)
        await app.terminate()
    }

    @Test func closingTheLastWindowNeverTerminatesTheMenuBarApp() {
        let delegate = SyrupAppDelegate()
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)
    }
}

private struct DockChange: Equatable {
    let policy: NSApplication.ActivationPolicy
    let refocuses: Bool
}

/// A coordinator past `applicationDidFinishLaunching` that records what it would apply to `NSApp`.
@MainActor
private final class LaunchedCoordinator {
    let updates = UpdateController(isRunActive: { false })
    private(set) var appliedAppearances: [AppAppearance] = []
    private(set) var dockChanges: [DockChange] = []
    private let delegate = SyrupAppDelegate()
    private var coordinator: AppLifecycleCoordinator?

    init(settings: AppSettings) {
        let coordinator = AppLifecycleCoordinator(
            state: AppState.fixture(settings: settings),
            microphones: MicrophoneList(catalog: EmptyAppearanceMicCatalog(), register: { _ in {} }),
            updates: updates,
            settingsNavigation: SettingsNavigation(),
            statusItemProvider: StubAppearanceStatusItemProvider(),
            openSettingsFallback: {},
            activateApp: {},
            applyAppearance: { [weak self] in self?.appliedAppearances.append($0) },
            applyDockPolicy: { [weak self] in
                self?.dockChanges.append(DockChange(policy: $0, refocuses: $1))
            },
            historyPruneInterval: .seconds(3_600),
            idleUnloadInterval: .seconds(60)
        )
        self.coordinator = coordinator
        coordinator.bind(delegate: delegate)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    func terminate() async {
        await delegate.prepareForTermination?()
    }
}

private struct EmptyAppearanceMicCatalog: AudioInputDeviceCataloging {
    func inputDevices() -> [AudioInputDevice] { [] }
    func inputDevice(for uid: String) -> AudioInputDevice? { nil }
    func defaultInputDevice() -> AudioInputDevice? { nil }
}

@MainActor
private final class StubAppearanceStatusItemHandle: StatusItemHandle {
    func setSymbol(_ symbolName: String, animated: Bool) {}
    func presentMenu(_ menu: NSMenu) {}
    func remove() {}
}

@MainActor
private final class StubAppearanceStatusItemProvider: StatusItemProviding {
    func makeStatusItem(
        onLeftClick: @escaping () -> Void,
        onRightClick: @escaping () -> Void
    ) -> any StatusItemHandle {
        StubAppearanceStatusItemHandle()
    }
}
