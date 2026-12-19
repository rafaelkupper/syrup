import Foundation

/// Task-local host override for isolated unit tests of AppIntents without mutating global state.
enum AutomationScope {
    @TaskLocal static var host: (any AutomationHost)?
}

/// Connects in-process AppIntents to the running `AutomationHost`.
@MainActor
final class AutomationRegistry {
    static let live = AutomationRegistry()

    private weak var registeredHost: (any AutomationHost)?

    func register(_ host: any AutomationHost) {
        registeredHost = host
    }

    func unregister(_ host: any AutomationHost) {
        guard let registeredHost, ObjectIdentifier(registeredHost) == ObjectIdentifier(host) else { return }
        self.registeredHost = nil
    }

    func currentHost() -> (any AutomationHost)? {
        AutomationScope.host ?? registeredHost
    }

    func requireHost() throws(AutomationError) -> any AutomationHost {
        guard let host = currentHost() else {
            throw .unavailable
        }
        return host
    }
}
