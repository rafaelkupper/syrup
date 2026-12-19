import Foundation

/// Owns live automation lifecycle for the running app: registers the host with `AutomationRegistry`
/// on install and cleanly unregisters on shutdown. Deep-link buffering and the local control socket
/// plug into this single runtime.
@MainActor
final class AutomationRuntime {
    static let shared = AutomationRuntime()

    private let registry: AutomationRegistry
    private weak var host: (any AutomationHost)?

    init(registry: AutomationRegistry = .live) {
        self.registry = registry
    }

    func install(host: any AutomationHost) {
        self.host = host
        registry.register(host)
    }

    func shutdown() {
        guard let host else { return }
        registry.unregister(host)
        self.host = nil
    }
}
