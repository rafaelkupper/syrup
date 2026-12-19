import Foundation

/// Owns live automation lifecycle for the running app: registers the host with `AutomationRegistry`
/// on install, buffers at most one parsed deep-link command across cold launch (never raw URLs),
/// runs the opt-in same-UID local control socket while `allowCommandLine == true`, and shuts down
/// cleanly on termination.
@MainActor
final class AutomationRuntime {
    static let shared = AutomationRuntime()

    private let registry: AutomationRegistry
    private let socketPathProvider: () -> String
    private weak var host: (any AutomationHost)?
    private var pendingDeepLinkCommand: AutomationCommand?
    private var controlServer: ControlSocketServer?

    init(
        registry: AutomationRegistry = .live,
        socketPathProvider: @escaping () -> String = { ControlSocketAddress.defaultSocketPath() }
    ) {
        self.registry = registry
        self.socketPathProvider = socketPathProvider
    }

    var isControlServerRunning: Bool {
        controlServer?.isRunning == true
    }

    func install(host: any AutomationHost) {
        self.host = host
        registry.register(host)
        syncAccess()
        if let pending = pendingDeepLinkCommand {
            pendingDeepLinkCommand = nil
            executeDeepLink(pending, on: host)
        }
    }

    func syncAccess() {
        guard let host else { return }
        if host.automationSnapshot().access.commandLine {
            startControlServerIfNeeded(for: host)
        } else {
            stopControlServer()
        }
    }

    func shutdown() {
        pendingDeepLinkCommand = nil
        stopControlServer()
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

    private func startControlServerIfNeeded(for host: any AutomationHost) {
        guard controlServer == nil else { return }
        let server = ControlSocketServer(socketPath: socketPathProvider()) { [weak host] request in
            guard let host else {
                return ControlResponse.failure(
                    code: AutomationError.unavailable.code,
                    message: AutomationError.unavailable.message
                )
            }
            return await ControlRequestHandler.handle(request, on: host)
        }
        do {
            try server.start()
            controlServer = server
            AutomationLog.record(.controlServerStarted)
        } catch {
            AutomationLog.record(.controlServerStartFailed)
        }
    }

    private func stopControlServer() {
        guard let server = controlServer else { return }
        controlServer = nil
        server.stop()
        AutomationLog.record(.controlServerStopped)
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
