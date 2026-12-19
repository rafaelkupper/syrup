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

        // Server rejects mismatched peer UID on accepted connection without invoking handler.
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
        let busyReply = try await Task.detached {
            try secondClient.send(ControlRequest(action: .status))
        }.value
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

        // Turning allowCommandLine on starts the server immediately.
        settings.allowCommandLine = true
        #expect(runtime.isControlServerRunning)
        #expect(FileManager.default.fileExists(atPath: socketPath))

        let client = ControlSocketClient(socketPath: socketPath, readTimeoutSeconds: 5, writeTimeoutSeconds: 5)
        let status = try await Task.detached {
            try client.send(ControlRequest(action: .status))
        }.value
        #expect(status.ok)
        #expect(status.status?.phase == "idle")

        // Turning allowCommandLine off stops and unlinks socket immediately.
        settings.allowCommandLine = false
        #expect(runtime.isControlServerRunning == false)
        #expect(FileManager.default.fileExists(atPath: socketPath) == false)

        // Re-enable, then prepareForTermination stops and unlinks socket.
        settings.allowCommandLine = true
        #expect(runtime.isControlServerRunning)
        await state.prepareForTermination()
        #expect(runtime.isControlServerRunning == false)
        #expect(FileManager.default.fileExists(atPath: socketPath) == false)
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

        let statusRun = try await Task.detached {
            try self.runBinary(cliHelper, arguments: ["--json", "--socket", socketPath, "status"])
        }.value
        #expect(statusRun.status == 0, "\(statusRun.stderr)")
        let decodedStatus = try ControlWire.decode(ControlResponse.self, from: Data(statusRun.stdout.utf8))
        #expect(decodedStatus.ok)
        #expect(decodedStatus.status?.phase == "idle")

        let transformRun = try await Task.detached {
            try self.runBinary(
                cliHelper,
                arguments: ["--socket", socketPath, "transform", "-n"],
                stdin: Data("hello from stdin".utf8)
            )
        }.value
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
