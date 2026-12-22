import Darwin
import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct ControlSocketAndBundleTests {
    private func makeShortTempDir() throws -> URL {
        // Keep path well under AF_UNIX's 103-byte sun_path limit.
        let shortID = String(UUID().uuidString.prefix(8))
        let dir = URL(filePath: "/tmp/syrup-ctl-\(shortID)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Runs a blocking socket call or helper process on a thread of its own. On one of the few threads
    /// tasks share, it can hold the thread the server needs to answer it, and then it times out.
    private func onOwnThread<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            Thread { continuation.resume(with: Result(catching: work)) }.start()
        }
    }

    // MARK: - ControlRequestHandler

    @Test func requestHandlerMapsAllCommandsValidatesVersionAndLogsFailures() async {
        let first = FakeAutomationHost.makeWorkflow(name: "Translate", isActive: true)
        let second = FakeAutomationHost.makeWorkflow(name: "Polish", isActive: false)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            phase: .idle,
            pauseReasons: [.link],
            workflows: [first, second],
            activeWorkflowID: first.id,
            access: AutomationAccess(deepLinks: false, deepLinksStartDictation: false, commandLine: true)
        ))
        let events = Mutex<[AutomationLogEvent]>([])

        await AutomationLog.$sink.withValue({ event in events.withLock { $0.append(event) } }) {
            let badVersion = await ControlRequestHandler.handle(
                ControlRequest(version: 99, action: .status),
                on: host
            )
            #expect(badVersion.ok == false)
            #expect(badVersion.error?.code == "protocol_error")

            let missingSwitchTarget = await ControlRequestHandler.handle(
                ControlRequest(action: .switch, workflow: nil),
                on: host
            )
            #expect(missingSwitchTarget.error?.code == "usage")
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .start, workflow: "   "), on: host).error?.code == "usage")
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .toggle, workflow: "   "), on: host).error?.code == "usage")
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .transform, text: nil), on: host).error?.code == "usage")
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .transform, workflow: "  ", text: "hi"), on: host).error?.code == "usage")

            let status = await ControlRequestHandler.handle(ControlRequest(action: .status), on: host)
            #expect(status.ok)
            #expect(status.status?.pauseReasons == ["link"])
            #expect(status.status?.activeWorkflowID == first.id.uuidString)

            let workflows = await ControlRequestHandler.handle(ControlRequest(action: .workflows), on: host)
            #expect(workflows.workflows?.map(\.id) == [first.id.uuidString, second.id.uuidString])

            let switchedByID = await ControlRequestHandler.handle(
                ControlRequest(action: .switch, workflow: second.id.uuidString),
                on: host
            )
            #expect(switchedByID.workflow?.id == second.id.uuidString)

            let switchedByName = await ControlRequestHandler.handle(
                ControlRequest(action: .switch, workflow: "polish"),
                on: host
            )
            #expect(switchedByName.workflow?.name == "Polish")

            host.snapshot = FakeAutomationHost.makeSnapshot(
                phase: .idle,
                workflows: [first, second],
                activeWorkflowID: first.id,
                access: AutomationAccess(deepLinks: false, deepLinksStartDictation: false, commandLine: true)
            )
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .start, workflow: "Polish"), on: host).ok)
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .stop), on: host).ok)
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .toggle), on: host).ok)
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .cancel), on: host).ok)
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .pause), on: host).ok)
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .resume), on: host).ok)
            #expect(host.pauseCalls == [
                FakeAutomationHost.PauseCall(paused: true, reason: .manual),
                FakeAutomationHost.PauseCall(paused: false, reason: .manual),
            ])
            #expect(await ControlRequestHandler.handle(ControlRequest(action: .settings), on: host).ok)

            let transformed = await ControlRequestHandler.handle(
                ControlRequest(action: .transform, workflow: second.id.uuidString, text: "hi"),
                on: host
            )
            #expect(transformed.text == "transformed:hi")

            // Disabled gate returns disabled and logs .controlRequestFailed.
            host.snapshot = FakeAutomationHost.makeSnapshot(access: .none)
            let disabled = await ControlRequestHandler.handle(ControlRequest(action: .status), on: host)
            #expect(disabled.ok == false)
            #expect(disabled.error?.code == "disabled")
            #expect(events.withLock { $0 } == [.controlRequestFailed])
        }
    }

    // MARK: - Hardened Unix domain socket server & client

    @Test func socketServerEnforcesPermissionsHardeningStaleCleanupLiveInUseAndPeerUID() throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Symlink at Control/ directory fails closed without following.
        let symlinkDir = root.appending(path: "SymlinkControl", directoryHint: .notDirectory)
        let targetDir = root.appending(path: "RealTarget", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)
        let symlinkServer = ControlSocketServer(socketPath: symlinkDir.appending(path: "control.sock").path(percentEncoded: false)) { _ in .success }
        #expect(throws: ControlSocketError.unsafeDirectory) {
            try symlinkServer.start()
        }

        // 2. Non-socket regular file at socket path fails closed WITHOUT deleting it.
        let controlDir = root.appending(path: "Control", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: controlDir, withIntermediateDirectories: true)
        let regularFile = controlDir.appending(path: "regular.sock")
        try Data("keep-me".utf8).write(to: regularFile)
        let regularServer = ControlSocketServer(socketPath: regularFile.path(percentEncoded: false)) { _ in .success }
        #expect(throws: ControlSocketError.nonSocketAtPath) {
            try regularServer.start()
        }
        #expect(try Data(contentsOf: regularFile) == Data("keep-me".utf8))

        // 3. Stale dead socket file is cleaned up and replaced cleanly.
        let socketPath = controlDir.appending(path: "control.sock").path(percentEncoded: false)
        do {
            var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
            let staleFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(staleFD >= 0)
            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(staleFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(bound == 0)
            Darwin.close(staleFD)
        }

        let server = ControlSocketServer(socketPath: socketPath) { request in
            .transformed("echo:\(request.action.rawValue)")
        }
        try server.start()
        defer { server.stop() }

        // Directory is 0700 and socket is 0600.
        var dirStat = stat()
        try #require(Darwin.lstat(controlDir.path(percentEncoded: false), &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)
        var sockStat = stat()
        try #require(Darwin.lstat(socketPath, &sockStat) == 0)
        #expect((sockStat.st_mode & 0o777) == 0o600)

        // Second server on live socket fails with .inUse and does NOT unlink the live socket.
        let competing = ControlSocketServer(socketPath: socketPath) { _ in .success }
        #expect(throws: ControlSocketError.inUse) {
            try competing.start()
        }
        let client = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 5, writeTimeoutSeconds: 5)
        #expect(try client.send(ControlRequest(action: .status)) == .transformed("echo:status"))

        // Bidirectional peer UID check: client rejects wrong server UID.
        let wrongUIDClient = ControlSocketClient(
            socketPath: socketPath,
            readTimeoutSeconds: 2,
            writeTimeoutSeconds: 2,
            expectedPeerUID: geteuid() &+ 1
        )
        #expect(throws: ControlSocketError.peerRejected) {
            _ = try wrongUIDClient.send(ControlRequest(action: .status))
        }

        // Invalid JSON frame returns protocol_error response cleanly.
        do {
            var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
            let rawFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(rawFD >= 0)
            defer { Darwin.close(rawFD) }
            try ControlSocketAddress.configureSocket(rawFD, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
            let ok = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(rawFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(ok == 0)
            try ControlSocketIO.writeFrame(Data("not-json".utf8), to: rawFD)
            let reply = try ControlWire.decode(ControlResponse.self, from: try ControlSocketIO.readFrame(from: rawFD))
            #expect(reply.ok == false)
            #expect(reply.error?.code == "protocol_error")
        }

        // Oversized > 1 MiB frame header returns text_too_long response cleanly.
        do {
            var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
            let rawFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(rawFD >= 0)
            defer { Darwin.close(rawFD) }
            try ControlSocketAddress.configureSocket(rawFD, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
            let ok = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(rawFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(ok == 0)
            var tooBig = UInt32(ControlWire.maximumFrameBytes + 1).bigEndian
            _ = withUnsafeBytes(of: &tooBig) { Darwin.write(rawFD, $0.baseAddress, 4) }
            let reply = try ControlWire.decode(ControlResponse.self, from: try ControlSocketIO.readFrame(from: rawFD))
            #expect(reply.ok == false)
            #expect(reply.error?.code == "text_too_long")
        }

        // Stop unlinks socket immediately.
        server.stop()
        #expect(FileManager.default.fileExists(atPath: socketPath) == false)
        #expect(throws: ControlSocketError.unreachable) {
            _ = try client.send(ControlRequest(action: .status))
        }

        // Wrong directory owner fails closed with .unsafeDirectory.
        let wrongOwnerPath = controlDir.appending(path: "wrong-owner.sock").path(percentEncoded: false)
        let wrongOwnerServer = ControlSocketServer(
            socketPath: wrongOwnerPath,
            expectedDirectoryUID: geteuid() &+ 1
        ) { _ in .success }
        #expect(throws: ControlSocketError.unsafeDirectory) {
            try wrongOwnerServer.start()
        }

        // Server rejects mismatched peer UID on accepted connection without invoking handler and logs event.
        let peerRejectPath = controlDir.appending(path: "peer-reject.sock").path(percentEncoded: false)
        let handlerCalled = Mutex(false)
        let rejectServer = ControlSocketServer(
            socketPath: peerRejectPath,
            expectedPeerUID: geteuid() &+ 1
        ) { _ in
            handlerCalled.withLock { $0 = true }
            return .success
        }
        try rejectServer.start()
        defer { rejectServer.stop() }
        let rejectClient = ControlSocketClient(socketPath: peerRejectPath, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
        #expect(throws: ControlSocketError.self) {
            _ = try rejectClient.send(ControlRequest(action: .status))
        }
        #expect(handlerCalled.withLock { $0 } == false)

        // Direct handleConnection invocation on a socketpair runs inside the TaskLocal log sink so
        // peer-UID rejection logging (.controlPeerRejected) is deterministically observed.
        var pair: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { Darwin.close(pair[1]) }
        let rejectEvents = Mutex<[AutomationLogEvent]>([])
        AutomationLog.$sink.withValue({ event in rejectEvents.withLock { $0.append(event) } }) {
            let directServer = ControlSocketServer(
                socketPath: peerRejectPath,
                expectedPeerUID: geteuid() &+ 1
            ) { _ in .success }
            directServer.handleConnection(pair[0], id: UUID())
        }
        #expect(rejectEvents.withLock { $0 } == [.controlPeerRejected])
    }

    @Test func serverCancelsInFlightTransformImmediatelyOnClientDisconnectAndCapsConcurrentConnections() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)

        let started = Mutex(0)
        let cancelled = Mutex(0)
        let releaseGate = DispatchSemaphore(value: 0)

        let server = ControlSocketServer(socketPath: socketPath, maximumConcurrentConnections: 1) { _ in
            started.withLock { $0 += 1 }
            return await withTaskCancellationHandler {
                do {
                    try await Task.sleep(for: .seconds(10))
                    return .transformed("late")
                } catch {
                    cancelled.withLock { $0 += 1 }
                    releaseGate.signal()
                    return .failure(code: "cancelled", message: "Canceled.")
                }
            } onCancel: {
                // Cancellation wakes Task.sleep immediately.
            }
        }
        try server.start()
        defer { server.stop() }

        // Open client #1 and send a transform request, leaving connection open while handler sleeps.
        var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
        let clientFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(clientFD >= 0)
        try ControlSocketAddress.configureSocket(clientFD, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(clientFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        try ControlSocketIO.writeFrame(
            try ControlWire.encode(ControlRequest(action: .transform, text: "slow")),
            to: clientFD
        )
        #expect(await eventually { started.withLock { $0 } == 1 })

        // While connection #1 occupies the cap (1), connection #2 receives immediate busy error.
        let secondClient = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
        let busyReply = try await onOwnThread {
            try secondClient.send(ControlRequest(action: .status))
        }
        #expect(busyReply.ok == false)
        #expect(busyReply.error?.code == "busy")

        // Closing client #1 cancels the in-flight handler immediately via poll disconnect detection.
        Darwin.close(clientFD)
        #expect(await eventually { cancelled.withLock { $0 } == 1 })
    }

    @Test func automationRuntimeStartsAndStopsControlServerWithSettingAndTermination() async throws {
        let suite = testDomainName("ControlRuntimeLifecycle")
        let defaults = try #require(TestDefaults(suiteName: suite))
        let root = try makeShortTempDir()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let runtime = AutomationRuntime(
            registry: AutomationRegistry(),
            socketPathProvider: { socketPath }
        )
        let state = AppState.fixture(
            settings: settings,
            transformer: FakeTextTransformer(.success("CLI Transformed")),
            automation: runtime
        )

        // Default off: socket does not exist.
        #expect(runtime.isControlServerRunning == false)
        #expect(FileManager.default.fileExists(atPath: socketPath) == false)

        let events = Mutex<[AutomationLogEvent]>([])
        let socketExistedAtStopLog = Mutex<[Bool]>([])
        try await AutomationLog.$sink.withValue({ event in
            events.withLock { $0.append(event) }
            if event == .controlServerStopped {
                let exists = FileManager.default.fileExists(atPath: socketPath)
                socketExistedAtStopLog.withLock { $0.append(exists) }
            }
        }) {
            // Turning allowCommandLine on starts the server immediately and logs .controlServerStarted.
            settings.allowCommandLine = true
            #expect(runtime.isControlServerRunning)
            #expect(FileManager.default.fileExists(atPath: socketPath))

            let client = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 5, writeTimeoutSeconds: 5)
            let status = try await onOwnThread {
                try client.send(ControlRequest(action: .status))
            }
            #expect(status.ok)
            #expect(status.status?.phase == "idle")

            // Turning allowCommandLine off stops and unlinks socket immediately and logs .controlServerStopped.
            settings.allowCommandLine = false
            #expect(runtime.isControlServerRunning == false)
            #expect(FileManager.default.fileExists(atPath: socketPath) == false)

            // Re-enable, then prepareForTermination stops and unlinks socket.
            settings.allowCommandLine = true
            #expect(runtime.isControlServerRunning)
            await state.prepareForTermination()
            #expect(runtime.isControlServerRunning == false)
            #expect(FileManager.default.fileExists(atPath: socketPath) == false)

            // Failing start (regular file at socket path) logs .controlServerStartFailed cleanly.
            let blockedPath = root.appending(path: "Control/blocked.sock")
            try Data("occupied".utf8).write(to: blockedPath)
            let failSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
            failSettings.allowCommandLine = true
            let failRuntime = AutomationRuntime(
                registry: AutomationRegistry(),
                socketPathProvider: { blockedPath.path(percentEncoded: false) }
            )
            let failState = AppState.fixture(settings: failSettings, automation: failRuntime)
            #expect(failRuntime.isControlServerRunning == false)
            await failState.prepareForTermination()
        }

        #expect(events.withLock { $0 } == [
            .controlServerStarted,
            .controlServerStopped,
            .controlServerStarted,
            .controlServerStopped,
            .controlServerStartFailed,
        ])
        #expect(socketExistedAtStopLog.withLock { $0 } == [false, false])
    }

    @Test func socketServerLifecycleDeinitSlotReuseAndStopCancellation() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let controlDir = root.appending(path: "Control", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: controlDir, withIntermediateDirectories: true)

        // 1. Stopping a never-started server leaves existing files at socketPath untouched.
        let untouchedFile = controlDir.appending(path: "untouched.sock")
        try Data("keep".utf8).write(to: untouchedFile)
        let neverStarted = ControlSocketServer(socketPath: untouchedFile.path(percentEncoded: false)) { _ in .success }
        #expect(neverStarted.isRunning == false)
        neverStarted.stop()
        #expect(FileManager.default.fileExists(atPath: untouchedFile.path(percentEncoded: false)))

        // 2. Start -> sequential requests exceeding concurrency cap -> stop -> idempotent stop -> restart.
        let socketPath = controlDir.appending(path: "lifecycle.sock").path(percentEncoded: false)
        let server = ControlSocketServer(
            socketPath: socketPath,
            maximumConcurrentConnections: 1,
            readTimeoutSeconds: 2,
            writeTimeoutSeconds: 2
        ) { request in
            .transformed("seq:\(request.action.rawValue)")
        }
        try server.start()
        #expect(server.isRunning)

        let client = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
        for _ in 0..<3 {
            let reply = try await onOwnThread {
                try client.send(ControlRequest(action: .status))
            }
            #expect(reply == .transformed("seq:status"))
        }
        #expect(await eventually { server.activeHandlerCount == 0 })

        server.stop()
        #expect(server.isRunning == false)
        server.stop() // Idempotent second stop.
        #expect(server.isRunning == false)

        // Restarting the same instance succeeds and serves again.
        try server.start()
        #expect(server.isRunning)
        #expect(try await onOwnThread { try client.send(ControlRequest(action: .status)) } == .transformed("seq:status"))
        server.stop()

        // 3. Deallocation stops a running server and unlinks its socket file.
        let deinitPath = controlDir.appending(path: "deinit.sock").path(percentEncoded: false)
        do {
            let ephemeral = ControlSocketServer(socketPath: deinitPath) { _ in .success }
            try ephemeral.start()
            #expect(FileManager.default.fileExists(atPath: deinitPath))
        }
        #expect(FileManager.default.fileExists(atPath: deinitPath) == false)

        // 4. stop() cancels an active in-flight handler (with client socket still open) and immediately
        //    clears activeHandlers even before the handler finishes unwinding.
        let stopCancelPath = controlDir.appending(path: "stop-cancel.sock").path(percentEncoded: false)
        let handlerStarted = Mutex(false)
        let handlerCancelled = Mutex(false)
        let allowUnwind = TestAsyncGate()
        let stopCancelServer = ControlSocketServer(socketPath: stopCancelPath, readTimeoutSeconds: 2, writeTimeoutSeconds: 2) { _ in
            handlerStarted.withLock { $0 = true }
            do {
                try await Task.sleep(for: .seconds(10))
                return .success
            } catch {
                handlerCancelled.withLock { $0 = true }
                await allowUnwind.wait()
                return .failure(code: "cancelled", message: "Cancelled.")
            }
        }
        try stopCancelServer.start()

        var addr = try ControlSocketAddress.makeSockAddr(path: stopCancelPath)
        let openClientFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(openClientFD != -1)
        defer {
            Task { await allowUnwind.open() }
            Darwin.close(openClientFD)
        }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(openClientFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        try ControlSocketIO.writeFrame(try ControlWire.encode(ControlRequest(action: .status)), to: openClientFD)
        try #require(await eventually { handlerStarted.withLock { $0 } })
        #expect(stopCancelServer.activeHandlerCount == 1)

        stopCancelServer.stop()
        #expect(stopCancelServer.activeHandlerCount == 0)
        #expect(await eventually { handlerCancelled.withLock { $0 } })
    }

    @Test func socketServerSyscallCleanupPollRetriesRegistrationRaceAndZeroFDLeaks() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let controlDir = root.appending(path: "Control", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: controlDir, withIntermediateDirectories: true)

        // A. Failure BEFORE bind closes listenFD and does NOT unlink socketPath.
        do {
            let tracker = SocketFDTracker()
            var syscalls = tracker.makeSyscalls()
            syscalls.bind = { _, _, _ in
                errno = EADDRINUSE
                return -1
            }
            let path = controlDir.appending(path: "bind-fail.sock").path(percentEncoded: false)
            let server = ControlSocketServer(socketPath: path, syscalls: syscalls) { _ in .success }
            #expect(throws: ControlSocketError.ioError) {
                try server.start()
            }
            #expect(tracker.openFDs.isEmpty)
            #expect(tracker.unlinkedPaths.isEmpty)
        }

        // B. Failure AFTER bind (listen fails) closes listenFD AND unlinks socketPath.
        do {
            let tracker = SocketFDTracker()
            var syscalls = tracker.makeSyscalls()
            syscalls.listen = { _, _ in
                errno = EOPNOTSUPP
                return -1
            }
            let path = controlDir.appending(path: "listen-fail.sock").path(percentEncoded: false)
            let server = ControlSocketServer(socketPath: path, syscalls: syscalls) { _ in .success }
            #expect(throws: ControlSocketError.ioError) {
                try server.start()
            }
            #expect(tracker.openFDs.isEmpty)
            #expect(tracker.unlinkedPaths == [path])
            #expect(FileManager.default.fileExists(atPath: path) == false)
        }

        // C. isLiveSocket probe socket() failure returns false so a stale socket can be replaced.
        do {
            let path = controlDir.appending(path: "stale-probe-fail.sock").path(percentEncoded: false)
            var addr = try ControlSocketAddress.makeSockAddr(path: path)
            let staleFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(staleFD != -1)
            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(staleFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(bound == 0)
            Darwin.close(staleFD)

            let socketCalls = Mutex(0)
            let tracker = SocketFDTracker()
            var syscalls = tracker.makeSyscalls()
            let baseSocket = syscalls.socket
            syscalls.socket = { domain, type, proto in
                let call = socketCalls.withLock { c -> Int in
                    c += 1
                    return c
                }
                if call == 1 {
                    errno = EMFILE
                    return -1
                }
                return baseSocket(domain, type, proto)
            }
            let server = ControlSocketServer(socketPath: path, syscalls: syscalls) { _ in .success }
            try server.start()
            server.stop()
            #expect(socketCalls.withLock { $0 } == 2)
            #expect(tracker.openFDs.isEmpty)
        }

        // D. Full FD accounting + accept thread QoS + accept & connection EINTR retry + busy close +
        //    acceptStopped.wait() ordering + no write to closed doneWriteFD after disconnect.
        do {
            let path = controlDir.appending(path: "full-accounting.sock").path(percentEncoded: false)
            let tracker = SocketFDTracker()
            var syscalls = tracker.makeSyscalls()

            let acceptQoS = Mutex<QualityOfService?>(nil)
            let injectedAcceptEINTR = Mutex(false)
            let injectedConnEINTR = Mutex(false)
            let acceptObservedListenOpenOnWake = Mutex<Bool?>(nil)
            let pipeCount = Mutex(0)
            let latestDoneReadFD = Mutex<Int32>(-1)
            let latestDoneWriteFD = Mutex<Int32>(-1)

            let basePipe = syscalls.pipe
            syscalls.pipe = { fds in
                let rc = basePipe(fds)
                if rc == 0 {
                    let count = pipeCount.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if count >= 2 {
                        latestDoneReadFD.withLock { $0 = fds[0] }
                        latestDoneWriteFD.withLock { $0 = fds[1] }
                    }
                }
                return rc
            }

            let basePoll = syscalls.poll
            syscalls.poll = { pollFDs, count, timeout in
                let isConnectionPoll = count == 2 && pollFDs[0].fd == latestDoneReadFD.withLock({ $0 })
                if isConnectionPoll {
                    let shouldInject = injectedConnEINTR.withLock { done -> Bool in
                        guard done == false else { return false }
                        done = true
                        return true
                    }
                    if shouldInject {
                        errno = EINTR
                        return -1
                    }
                    return basePoll(pollFDs, count, timeout)
                }

                acceptQoS.withLock { if $0 == nil { $0 = Thread.current.qualityOfService } }
                let shouldInject = injectedAcceptEINTR.withLock { done -> Bool in
                    guard done == false else { return false }
                    done = true
                    return true
                }
                if shouldInject {
                    errno = EINTR
                    return -1
                }
                let rc = basePoll(pollFDs, count, timeout)
                if rc > 0 && count == 2 && pollFDs[1].revents != 0 {
                    usleep(40_000)
                    acceptObservedListenOpenOnWake.withLock { $0 = tracker.isOpen(pollFDs[0].fd) }
                }
                return rc
            }

            let slowStarted = Mutex(false)
            let slowFinished = Mutex(false)
            let allowSlowReturn = TestAsyncGate()
            let server = ControlSocketServer(
                socketPath: path,
                maximumConcurrentConnections: 1,
                readTimeoutSeconds: 2,
                writeTimeoutSeconds: 2,
                syscalls: syscalls
            ) { request in
                if request.action == .transform {
                    slowStarted.withLock { $0 = true }
                    do {
                        try await Task.sleep(for: .seconds(10))
                    } catch {
                        await allowSlowReturn.wait()
                    }
                    slowFinished.withLock { $0 = true }
                    return .failure(code: "cancelled", message: "Cancelled.")
                }
                return .transformed("ok-after-eintr")
            }
            try server.start()

            // 1. Normal request exercises both accept-loop EINTR and connection-loop EINTR retries.
            let client = ControlSocketClient(socketPath: path, readTimeoutSeconds: 2, writeTimeoutSeconds: 2)
            let normal = try await onOwnThread { try client.send(ControlRequest(action: .status)) }
            #expect(normal == .transformed("ok-after-eintr"))

            // 2. Slow request + busy rejection + client disconnect + post-close handler return.
            var addr = try ControlSocketAddress.makeSockAddr(path: path)
            let client1FD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(client1FD != -1)
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(client1FD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(connected == 0)
            try ControlSocketIO.writeFrame(
                try ControlWire.encode(ControlRequest(action: .transform, text: "slow")),
                to: client1FD
            )
            try #require(await eventually { slowStarted.withLock { $0 } })
            let capturedDoneWriteFD = latestDoneWriteFD.withLock { $0 }
            try #require(capturedDoneWriteFD != -1)

            // Second client gets rejected with busy; its accepted server FD must be closed.
            let busy = try await onOwnThread { try client.send(ControlRequest(action: .status)) }
            #expect(busy.error?.code == "busy")

            // Disconnect client #1 and wait until handleConnection's defer closes doneWriteFD.
            Darwin.close(client1FD)
            try #require(await eventually { tracker.isOpen(capturedDoneWriteFD) == false })

            // Now let the cancelled handler finish and reach doneWriteBox.withLock — must NOT write closed FD.
            await allowSlowReturn.open()
            try #require(await eventually { slowFinished.withLock { $0 } })

            server.stop()
            #expect(acceptQoS.withLock { $0 } == .userInteractive)
            #expect(acceptObservedListenOpenOnWake.withLock { $0 } == true)
            #expect(tracker.openFDs.isEmpty)
            #expect(tracker.doubleClosedFDs.isEmpty)
            #expect(tracker.writesToClosedFDs.isEmpty)
        }

        // E. Non-EINTR fatal poll error in runAcceptLoop breaks immediately without retrying.
        do {
            let path = controlDir.appending(path: "accept-fatal-poll.sock").path(percentEncoded: false)
            let pollCalls = Mutex(0)
            var syscalls = ControlSocketServer.Syscalls.live
            syscalls.poll = { _, _, _ in
                pollCalls.withLock { $0 += 1 }
                errno = EBADF
                return -1
            }
            let server = ControlSocketServer(socketPath: path, syscalls: syscalls) { _ in .success }
            try server.start()
            try #require(await eventually { pollCalls.withLock { $0 } >= 1 })
            server.stop()
            #expect(pollCalls.withLock { $0 } == 1)
        }

        // F. Non-EINTR fatal poll error in handleConnection cancels the handler without retrying.
        do {
            let path = controlDir.appending(path: "conn-fatal-poll.sock").path(percentEncoded: false)
            let connPollCalls = Mutex(0)
            let doneReadFD = Mutex<Int32>(-1)
            let pipeCount = Mutex(0)
            var syscalls = ControlSocketServer.Syscalls.live
            syscalls.pipe = { fds in
                let rc = Darwin.pipe(fds)
                if rc == 0 {
                    let count = pipeCount.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if count == 2 {
                        doneReadFD.withLock { $0 = fds[0] }
                    }
                }
                return rc
            }
            syscalls.poll = { pollFDs, count, timeout in
                if count == 2 && pollFDs[0].fd == doneReadFD.withLock({ $0 }) {
                    connPollCalls.withLock { $0 += 1 }
                    errno = EBADF
                    return -1
                }
                return Darwin.poll(pollFDs, count, timeout)
            }

            let cancelled = Mutex(false)
            let server = ControlSocketServer(socketPath: path, readTimeoutSeconds: 1, writeTimeoutSeconds: 1, syscalls: syscalls) { _ in
                do {
                    try await Task.sleep(for: .seconds(10))
                    return .success
                } catch {
                    cancelled.withLock { $0 = true }
                    return .failure(code: "cancelled", message: "Cancelled.")
                }
            }
            try server.start()
            defer { server.stop() }

            let client = ControlSocketClient(socketPath: path, readTimeoutSeconds: 1, writeTimeoutSeconds: 1)
            _ = try? await onOwnThread { try client.send(ControlRequest(action: .status)) }
            #expect(await eventually { cancelled.withLock { $0 } })
            #expect(connPollCalls.withLock { $0 } == 1)
        }

        // G. stop() racing handleConnection before registration cancels the un-registered handler task.
        do {
            let path = controlDir.appending(path: "register-race.sock").path(percentEncoded: false)
            let serverBox = Mutex<ControlSocketServer?>(nil)
            let pipeCount = Mutex(0)
            var syscalls = ControlSocketServer.Syscalls.live
            syscalls.pipe = { fds in
                let count = pipeCount.withLock { c -> Int in
                    c += 1
                    return c
                }
                if count == 2 {
                    serverBox.withLock { $0 }?.stop()
                }
                return Darwin.pipe(fds)
            }

            let cancelled = Mutex(false)
            let server = ControlSocketServer(socketPath: path, readTimeoutSeconds: 1, writeTimeoutSeconds: 1, syscalls: syscalls) { _ in
                do {
                    try await Task.sleep(for: .seconds(10))
                    return .success
                } catch {
                    cancelled.withLock { $0 = true }
                    return .failure(code: "cancelled", message: "Cancelled.")
                }
            }
            serverBox.withLock { $0 = server }
            try server.start()
            defer { server.stop() }

            // Keep raw client socket open so only registration rejection (not client disconnect)
            // can cancel the handler task.
            var addr = try ControlSocketAddress.makeSockAddr(path: path)
            let rawFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(rawFD != -1)
            defer { Darwin.close(rawFD) }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(rawFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(connected == 0)
            try ControlSocketIO.writeFrame(try ControlWire.encode(ControlRequest(action: .status)), to: rawFD)
            #expect(await eventually(timeout: .seconds(1)) { cancelled.withLock { $0 } })
        }
    }

    // MARK: - Bytes after a request, failing accepts, and client timeouts

    /// A raw client, so a test can send what `ControlSocketClient` never does.
    private func connectRawClient(to socketPath: String) throws -> Int32 {
        var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd != -1)
        try ControlSocketAddress.configureSocket(fd, readTimeoutSeconds: 5, writeTimeoutSeconds: 5)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        return fd
    }

    /// One request frame with `extra` right behind it, for a single write.
    private func frame(_ request: ControlRequest, followedBy extra: Data) throws -> Data {
        let payload = try ControlWire.encode(request)
        return withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + payload + extra
    }

    @Test func trailingByteWakesTheConnectionOnceAndTheRequestStillCompletes() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)

        let finishRequest = TestAsyncGate()
        let pipeReadFDs = Mutex<[Int32]>([])
        let connectionPollsThatFoundWork = Mutex<[Bool]>([])
        var syscalls = ControlSocketServer.Syscalls.live
        syscalls.pipe = { fds in
            let rc = Darwin.pipe(fds)
            if rc == 0 { pipeReadFDs.withLock { $0.append(fds[0]) } }
            return rc
        }
        syscalls.poll = { pollFDs, count, timeout in
            // The first pipe wakes the accept loop. The second reports this connection's answer.
            let completionFD = pipeReadFDs.withLock { $0.dropFirst().first }
            guard count == 2, pollFDs[0].fd == completionFD else {
                return Darwin.poll(pollFDs, count, timeout)
            }
            let readyNow = Darwin.poll(pollFDs, count, 0)
            let polls = connectionPollsThatFoundWork.withLock { found -> Int in
                found.append(readyNow > 0)
                return found.count
            }
            // The answer waits for the second poll, which a byte left unread would make return at once.
            if polls == 2 { Task { await finishRequest.open() } }
            return readyNow == 0 ? Darwin.poll(pollFDs, count, timeout) : readyNow
        }
        let server = ControlSocketServer(socketPath: socketPath, syscalls: syscalls) { _ in
            await finishRequest.wait()
            return .transformed("done")
        }
        try server.start()
        defer { server.stop() }

        let clientFD = try connectRawClient(to: socketPath)
        defer { Darwin.close(clientFD) }
        let bytes = try frame(ControlRequest(action: .transform, text: "hi"), followedBy: Data([0]))
        try ControlSocketIO.writeAll(bytes, to: clientFD)
        let reply = try await onOwnThread { try ControlSocketIO.readFrame(from: clientFD) }
        #expect(try ControlWire.decode(ControlResponse.self, from: reply) == .transformed("done"))
        #expect(connectionPollsThatFoundWork.withLock { $0 } == [true, false])
    }

    @Test func clientThatLeavesOrFloodsAfterItsRequestCancelsIt() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)
        let started = Mutex(0)
        let cancelled = Mutex(0)
        let server = ControlSocketServer(socketPath: socketPath) { _ in
            started.withLock { $0 += 1 }
            do {
                try await Task.sleep(for: .seconds(30))
                return .success
            } catch {
                cancelled.withLock { $0 += 1 }
                return .failure(code: "cancelled", message: "Cancelled.")
            }
        }
        try server.start()
        defer { server.stop() }
        let request = try frame(ControlRequest(action: .transform, text: "slow"), followedBy: Data([0]))

        // A disconnect is still noticed behind the extra byte.
        let leavingFD = try connectRawClient(to: socketPath)
        try ControlSocketIO.writeAll(request, to: leavingFD)
        #expect(await eventually { started.withLock { $0 } == 1 })
        Darwin.close(leavingFD)
        #expect(await eventually { cancelled.withLock { $0 } == 1 })

        // Extra bytes are dropped only up to a limit, then the connection closes.
        let floodingFD = try connectRawClient(to: socketPath)
        defer { Darwin.close(floodingFD) }
        try ControlSocketIO.writeAll(request, to: floodingFD)
        await #expect(throws: ControlSocketError.ioError) {
            try await onOwnThread {
                try ControlSocketIO.writeAll(Data(count: 2 * ControlWire.maximumFrameBytes), to: floodingFD)
            }
        }
        #expect(await eventually { cancelled.withLock { $0 } == 2 })
    }

    @Test func failingAcceptsBackOffThenServeTheQueuedConnection() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)
        let failuresLeft = Mutex(8)
        let pauses = Mutex<[Int32]>([])
        let listenerErrorsLeft = Mutex(1)
        var syscalls = ControlSocketServer.Syscalls.live
        syscalls.accept = { listenFD in
            let fails = failuresLeft.withLock { left -> Bool in
                guard left > 0 else { return false }
                left -= 1
                return true
            }
            if fails {
                errno = ECONNABORTED
                return -1
            }
            return Darwin.accept(listenFD, nil, nil)
        }
        syscalls.poll = { pollFDs, count, timeout in
            // Only the pause after a failure polls a single descriptor. Record it without waiting.
            if count == 1 {
                pauses.withLock { $0.append(timeout) }
                return 0
            }
            // The first poll is the accept loop's. A listener in error is ready too, without a connection.
            let reportsError = listenerErrorsLeft.withLock { left -> Bool in
                defer { left = 0 }
                return left > 0
            }
            if reportsError {
                pollFDs[0].revents = Int16(POLLNVAL)
                return 1
            }
            return Darwin.poll(pollFDs, count, timeout)
        }
        let server = ControlSocketServer(socketPath: socketPath, syscalls: syscalls) { _ in .success }
        try server.start()
        defer { server.stop() }

        let client = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 5)
        let first = try await onOwnThread { try client.send(ControlRequest(action: .status)) }
        #expect(first == .success)
        #expect(pauses.withLock { $0 } == [10, 20, 40, 80, 160, 320, 640, 1_000, 1_000])

        // A connection that got through resets the pause.
        failuresLeft.withLock { $0 = 1 }
        let second = try await onOwnThread { try client.send(ControlRequest(action: .status)) }
        #expect(second == .success)
        #expect(pauses.withLock { $0.last } == 10)
    }

    @Test func stopEndsThePauseAfterAFailedAccept() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)
        let pausing = Mutex(false)
        let pauseResult = Mutex<Int32?>(nil)
        var syscalls = ControlSocketServer.Syscalls.live
        syscalls.accept = { _ in
            errno = ECONNABORTED
            return -1
        }
        syscalls.poll = { pollFDs, count, timeout in
            guard count == 1 else { return Darwin.poll(pollFDs, count, timeout) }
            pausing.withLock { $0 = true }
            // Much longer than the real pause, so only the wake pipe can end it with a result.
            let result = Darwin.poll(pollFDs, count, 10_000)
            pauseResult.withLock { $0 = result }
            return result
        }
        let server = ControlSocketServer(socketPath: socketPath, syscalls: syscalls) { _ in .success }
        try server.start()
        let clientFD = try connectRawClient(to: socketPath)
        defer { Darwin.close(clientFD) }
        #expect(await eventually { pausing.withLock { $0 } })

        server.stop()
        #expect(pauseResult.withLock { $0 } == 1)
    }

    @Test func clientReportsATimeoutWhenSyrupStopsReadingOrNeverAnswers() async throws {
        let root = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appending(path: "control.sock").path(percentEncoded: false)
        var addr = try ControlSocketAddress.makeSockAddr(path: socketPath)
        let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listenFD != -1)
        defer { Darwin.close(listenFD) }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // Connections queue here and nothing ever reads them, as when the app hangs.
        try #require(bound == 0 && Darwin.listen(listenFD, 4) == 0)

        let impatient = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 1)
        await #expect(throws: ControlSocketError.timedOut) {
            _ = try await onOwnThread { try impatient.send(ControlRequest(action: .status)) }
        }

        // More text than the socket buffers stalls the write. Its own limit ends the command, without
        // then waiting out the much longer read limit for an early answer.
        let stalled = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 60, writeTimeoutSeconds: 1)
        let clock = ContinuousClock()
        let began = clock.now
        await #expect(throws: ControlSocketError.timedOut) {
            _ = try await onOwnThread {
                try stalled.send(ControlRequest(action: .transform, text: String(repeating: "a", count: 100_000)))
            }
        }
        #expect(clock.now - began < .seconds(30))
    }

    // MARK: - APFS-safe bundle layout & real embedded `syrup` binary execution

    @Test func bundleLayoutEmbedsSyrupCLIUnderContentsHelpersAndRealBinaryWorksEndToEnd() async throws {
        let bundleURL = Bundle.main.bundleURL
        let appExecutable = bundleURL.appending(path: "Contents/MacOS/Syrup")
        let cliHelper = bundleURL.appending(path: "Contents/Helpers/syrup")
        #expect(FileManager.default.isExecutableFile(atPath: appExecutable.path(percentEncoded: false)))
        #expect(FileManager.default.isExecutableFile(atPath: cliHelper.path(percentEncoded: false)))

        // 1. Real binary --version reads enclosing Contents/Info.plist.
        let versionRun = try runBinary(cliHelper, arguments: ["--version"])
        #expect(versionRun.status == 0)
        let expectedVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let expectedBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        #expect(versionRun.stdout == "syrup \(expectedVersion) (\(expectedBuild))\n")

        // 2. Real binary talks to live AppState over Unix domain socket (status --json + piped transform -n).
        let suite = testDomainName("ControlRealBinaryE2E")
        let defaults = try #require(TestDefaults(suiteName: suite))
        let root = try makeShortTempDir()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let socketPath = root.appending(path: "Control/control.sock").path(percentEncoded: false)
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.allowCommandLine = true
        let runtime = AutomationRuntime(
            registry: AutomationRegistry(),
            socketPathProvider: { socketPath }
        )
        let state = AppState.fixture(
            settings: settings,
            transformer: FakeTextTransformer(.success("Transformed via CLI")),
            automation: runtime
        )
        defer { runtime.shutdown() }

        let statusRun = try await onOwnThread {
            try self.runBinary(cliHelper, arguments: ["--json", "--socket", socketPath, "status"])
        }
        #expect(statusRun.status == 0, "\(statusRun.stderr)")
        let decodedStatus = try ControlWire.decode(ControlResponse.self, from: Data(statusRun.stdout.utf8))
        #expect(decodedStatus.ok)
        #expect(decodedStatus.status?.phase == "idle")

        let transformRun = try await onOwnThread {
            try self.runBinary(
                cliHelper,
                arguments: ["--socket", socketPath, "transform", "-n"],
                stdin: Data("hello from stdin".utf8)
            )
        }
        #expect(transformRun.status == 0, "\(transformRun.stderr)")
        #expect(transformRun.stdout == "Transformed via CLI")

        await state.prepareForTermination()

        // 3. After termination, real binary reports unreachable (exit 3) on stderr.
        let unreachableRun = try runBinary(cliHelper, arguments: ["--socket", socketPath, "status"])
        #expect(unreachableRun.status == ControlExitCode.unreachable.rawValue)
        #expect(unreachableRun.stderr.contains("error:"))
        #expect(unreachableRun.stdout.isEmpty)
    }

    private nonisolated func runBinary(
        _ executable: URL,
        arguments: [String],
        stdin: Data? = nil
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        if let stdin {
            let stdinPipe = Pipe()
            process.standardInput = stdinPipe
            try process.run()
            stdinPipe.fileHandleForWriting.write(stdin)
            stdinPipe.fileHandleForWriting.closeFile()
        } else {
            try process.run()
        }
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: stdoutData, as: UTF8.self),
            String(decoding: stderrData, as: UTF8.self)
        )
    }
}

private final class SocketFDTracker: Sendable {
    private struct Records {
        var openFDs: Set<Int32> = []
        var doubleClosedFDs: [Int32] = []
        var writesToClosedFDs: [Int32] = []
        var unlinkedPaths: [String] = []
    }

    private let records = Mutex(Records())

    var openFDs: Set<Int32> { records.withLock { $0.openFDs } }
    var doubleClosedFDs: [Int32] { records.withLock { $0.doubleClosedFDs } }
    var writesToClosedFDs: [Int32] { records.withLock { $0.writesToClosedFDs } }
    var unlinkedPaths: [String] { records.withLock { $0.unlinkedPaths } }

    func isOpen(_ fd: Int32) -> Bool {
        records.withLock { $0.openFDs.contains(fd) }
    }

    func makeSyscalls() -> ControlSocketServer.Syscalls {
        var syscalls = ControlSocketServer.Syscalls.live
        syscalls.socket = { [self] domain, type, proto in
            let fd = Darwin.socket(domain, type, proto)
            if fd != -1 {
                records.withLock { _ = $0.openFDs.insert(fd) }
            }
            return fd
        }
        syscalls.pipe = { [self] fds in
            let rc = Darwin.pipe(fds)
            if rc == 0 {
                records.withLock {
                    _ = $0.openFDs.insert(fds[0])
                    _ = $0.openFDs.insert(fds[1])
                }
            }
            return rc
        }
        syscalls.accept = { [self] listenFD in
            let fd = Darwin.accept(listenFD, nil, nil)
            if fd != -1 {
                records.withLock { _ = $0.openFDs.insert(fd) }
            }
            return fd
        }
        syscalls.write = { [self] fd, buffer, count in
            let isCurrentlyOpen = records.withLock { r -> Bool in
                if r.openFDs.contains(fd) { return true }
                r.writesToClosedFDs.append(fd)
                return false
            }
            guard isCurrentlyOpen else {
                errno = EBADF
                return -1
            }
            return Darwin.write(fd, buffer, count)
        }
        syscalls.close = { [self] fd in
            let wasOpen = records.withLock { r -> Bool in
                if r.openFDs.remove(fd) != nil { return true }
                r.doubleClosedFDs.append(fd)
                return false
            }
            guard wasOpen else {
                errno = EBADF
                return -1
            }
            return Darwin.close(fd)
        }
        syscalls.unlink = { [self] path in
            records.withLock { $0.unlinkedPaths.append(path) }
            return Darwin.unlink(path)
        }
        return syscalls
    }
}

private actor TestAsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
