import Foundation

/// Owns live automation lifecycle for the running app: registers the host with `AutomationRegistry`
/// on install, buffers at most one parsed deep-link command across cold launch (never raw URLs),
/// and cleanly unregisters on shutdown.
@MainActor
final class AutomationRuntime {
    static let shared = AutomationRuntime()

    private let registry: AutomationRegistry
    private weak var host: (any AutomationHost)?
    private var pendingDeepLinkCommand: AutomationCommand?

    init(registry: AutomationRegistry = .live) {
        self.registry = registry
    }

    func install(host: any AutomationHost) {
        self.host = host
        registry.register(host)
        if let pending = pendingDeepLinkCommand {
            pendingDeepLinkCommand = nil
            executeDeepLink(pending, on: host)
        }
    }

    func shutdown() {
        pendingDeepLinkCommand = nil
        guard let host else { return }
        registry.unregister(host)
        self.host = nil
    }

    /// Handles incoming `syrup://` URLs from LaunchServices. Processes only the first URL, parses
    /// strictly before buffering or running, and silently drops gated/invalid links with a
    /// content-free reason code only.
    func handleIncomingURLs(_ urls: [URL]) {
        guard let url = urls.first else { return }
        guard let command = DeepLinkParser.parse(url) else {
            AutomationLog.record(.deepLinkRejected)
            return
        }
        guard let host else {
            pendingDeepLinkCommand = command
            AutomationLog.record(.deepLinkQueued)
            return
        }
        executeDeepLink(command, on: host)
    }

    private func executeDeepLink(_ command: AutomationCommand, on host: any AutomationHost) {
        do {
            _ = try AutomationCenter.performDeepLink(command, on: host)
        } catch .disabled {
            // `AutomationCenter` already recorded the specific disabled reason code.
        } catch {
            AutomationLog.record(.deepLinkCommandFailed)
        }
    }
}
