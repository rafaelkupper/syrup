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

        let state = AppState.fixture(settings: settings)
        let microphones = MicrophoneList(
            catalog: EmptyAppearanceMicCatalog(),
            register: { _ in {} }
        )
        let updates = UpdateController(isRunActive: { false })
        let navigation = SettingsNavigation()
        var appliedAppearances: [AppAppearance] = []
        var appliedDockStates: [Bool] = []

        let coordinator = AppLifecycleCoordinator(
            state: state,
            microphones: microphones,
            updates: updates,
            settingsNavigation: navigation,
            statusItemProvider: StubAppearanceStatusItemProvider(),
            openSettingsFallback: {},
            activateApp: {},
            applyAppearance: { appliedAppearances.append($0) },
            applyShowInDock: { appliedDockStates.append($0) },
            historyPruneInterval: .seconds(3_600),
            idleUnloadInterval: .seconds(60)
        )
        let delegate = SyrupAppDelegate()
        coordinator.bind(delegate: delegate)

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(appliedAppearances == [.dark])
        #expect(appliedDockStates == [true])

        settings.appAppearance = .light
        settings.showInDock = false
        #expect(appliedAppearances == [.dark, .light])
        #expect(appliedDockStates == [true, false])

        // Stop detaches callbacks so later edits do not reapply.
        await delegate.prepareForTermination?()
        settings.appAppearance = .system
        settings.showInDock = true
        #expect(appliedAppearances == [.dark, .light])
        #expect(appliedDockStates == [true, false])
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
