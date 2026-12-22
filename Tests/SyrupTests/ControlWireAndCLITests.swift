import Darwin
import Foundation
import Testing
@testable import Syrup

struct ControlWireAndCLITests {
    // MARK: - Wire encoding & exit code mapping

    @Test func wireEncodesSortedKeysJSONAndMapsAllErrorCodesToExitCodes() throws {
        let status = ControlResponse.status(ControlStatusPayload(
            phase: "idle",
            paused: false,
            pauseReasons: [],
            activeWorkflowID: "id-1",
            activeWorkflowName: "Translate"
        ))
        let statusJSON = String(decoding: try ControlWire.encode(status), as: UTF8.self)
        #expect(statusJSON == #"{"ok":true,"status":{"activeWorkflowID":"id-1","activeWorkflowName":"Translate","pauseReasons":[],"paused":false,"phase":"idle"}}"#)
        #expect(try ControlWire.decode(ControlResponse.self, from: Data(statusJSON.utf8)) == status)

        let failure = ControlResponse.failure(code: "paused", message: "Paused.")
        let failureJSON = String(decoding: try ControlWire.encode(failure), as: UTF8.self)
        #expect(failureJSON == #"{"error":{"code":"paused","message":"Paused."},"ok":false}"#)

        let expected: [(String, ControlExitCode)] = [
            ("paused", .refused),
            ("busy", .refused),
            ("reads_selection", .refused),
            ("already_delivered", .refused),
            ("protected_run", .refused),
            ("workflow_list_protected", .refused),
            ("no_text_transformation", .refused),
            ("empty_text", .usage),
            ("text_too_long", .usage),
            ("usage", .usage),
            ("disabled", .unreachable),
            ("unavailable", .unreachable),
            ("unreachable", .unreachable),
            ("workflow_not_found", .workflowLookup),
            ("ambiguous_workflow", .workflowLookup),
            ("provider_not_configured", .transformFailed),
            ("missing_provider_profile", .transformFailed),
            ("cannot_connect", .transformFailed),
            ("timed_out", .transformFailed),
            ("api_key_rejected", .transformFailed),
            ("rate_limited", .transformFailed),
            ("provider_error", .transformFailed),
            ("empty_response", .transformFailed),
            ("response_filtered", .transformFailed),
            ("response_too_large", .transformFailed),
            ("cli_unavailable", .transformFailed),
            ("on_device_unavailable", .transformFailed),
            ("context_exceeded", .transformFailed),
            ("cancelled", .transformFailed),
            ("transform_failed", .transformFailed),
            ("protocol_error", .protocolError),
            ("peer_rejected", .protocolError),
            ("unknown_future_code", .protocolError),
        ]
        for (code, exitCode) in expected {
            #expect(ControlWire.exitCode(forErrorCode: code) == exitCode, "Mismatch for \(code)")
        }
    }

    // MARK: - Socket address & framing I/O

    @Test func socketAddressValidatesSunPathByteLimitAndDefaultPath() throws {
        let defaultPath = ControlSocketAddress.defaultSocketPath()
        #expect(defaultPath.contains("/Library/Application Support/Syrup/Control/control.sock"))

        let exact103 = "/" + String(repeating: "a", count: ControlSocketAddress.maximumSunPathUTF8Bytes - 1)
        let over104 = "/" + String(repeating: "a", count: ControlSocketAddress.maximumSunPathUTF8Bytes)
        #expect(exact103.utf8.count == 103)
        #expect(over104.utf8.count == 104)

        let addr = try ControlSocketAddress.makeSockAddr(path: exact103)
        #expect(addr.sun_len == UInt8(MemoryLayout<sockaddr_un>.size))
        #expect(addr.sun_family == sa_family_t(AF_UNIX))
        #expect(throws: ControlSocketError.pathTooLong) {
            _ = try ControlSocketAddress.makeSockAddr(path: "")
        }
        #expect(throws: ControlSocketError.pathTooLong) {
            _ = try ControlSocketAddress.makeSockAddr(path: over104)
        }
    }

    @Test func socketIORoundTripsFramesConfiguresSocketOptionsAndHandlesPartialEINTRAndEOF() throws {
        var pair: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer {
            Darwin.close(pair[0])
            Darwin.close(pair[1])
        }

        try ControlSocketAddress.configureSocket(pair[0], readTimeoutSeconds: 3, writeTimeoutSeconds: 7)
        try ControlSocketAddress.configureSocket(pair[1], readTimeoutSeconds: 3, writeTimeoutSeconds: 7)

        var noSigPipe: Int32 = 0
        var noSigPipeLen = socklen_t(MemoryLayout<Int32>.size)
        try #require(getsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, &noSigPipeLen) == 0)
        #expect(noSigPipe != 0)

        var rcvTimeout = timeval()
        var rcvLen = socklen_t(MemoryLayout<timeval>.size)
        try #require(getsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, &rcvLen) == 0)
        #expect(rcvTimeout.tv_sec == 3)

        var sndTimeout = timeval()
        var sndLen = socklen_t(MemoryLayout<timeval>.size)
        try #require(getsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, &sndLen) == 0)
        #expect(sndTimeout.tv_sec == 7)

        try ControlSocketAddress.verifyPeerUID(pair[0], expectedUID: geteuid())
        #expect(throws: ControlSocketError.peerRejected) {
            try ControlSocketAddress.verifyPeerUID(pair[0], expectedUID: geteuid() &+ 1)
        }

        // Exact boundary and round-trip.
        let payload = Data(repeating: 0x61, count: 16)
        try ControlSocketIO.writeFrame(payload, to: pair[0], maximumBytes: 16)
        #expect(try ControlSocketIO.readFrame(from: pair[1], maximumBytes: 16) == payload)

        // Write rejects empty and > max.
        #expect(throws: ControlSocketError.frameTooLarge) {
            try ControlSocketIO.writeFrame(Data(), to: pair[0], maximumBytes: 16)
        }
        #expect(throws: ControlSocketError.frameTooLarge) {
            try ControlSocketIO.writeFrame(Data(repeating: 0x62, count: 17), to: pair[0], maximumBytes: 16)
        }

        // Read rejects zero length header.
        var zeroHeader: UInt32 = 0
        _ = withUnsafeBytes(of: &zeroHeader) { Darwin.write(pair[0], $0.baseAddress, 4) }
        #expect(throws: ControlSocketError.invalidFrame) {
            _ = try ControlSocketIO.readFrame(from: pair[1], maximumBytes: 16)
        }

        // Read rejects length > maximumBytes.
        var bigHeader = UInt32(17).bigEndian
        _ = withUnsafeBytes(of: &bigHeader) { Darwin.write(pair[0], $0.baseAddress, 4) }
        #expect(throws: ControlSocketError.frameTooLarge) {
            _ = try ControlSocketIO.readFrame(from: pair[1], maximumBytes: 16)
        }

        // Partial write + EINTR retry + write error.
        var writtenBytes: [UInt8] = []
        var writeStep = 0
        try ControlSocketIO.writeAll(Data([1, 2, 3]), to: 0) { _, ptr, count in
            writeStep += 1
            if writeStep == 1 { errno = EINTR; return -1 }
            let take = min(count, 2)
            let bytes = UnsafeRawBufferPointer(start: ptr, count: take)
            writtenBytes.append(contentsOf: bytes)
            return take
        }
        #expect(writtenBytes == [1, 2, 3])
        #expect(throws: ControlSocketError.ioError) {
            try ControlSocketIO.writeAll(Data([1]), to: 0) { _, _, _ in errno = EPIPE; return -1 }
        }
        #expect(throws: ControlSocketError.ioError) {
            try ControlSocketIO.writeAll(Data([1]), to: 0) { _, _, _ in 0 }
        }
        #expect(throws: ControlSocketError.timedOut) {
            try ControlSocketIO.writeAll(Data([1]), to: 0) { _, _, _ in errno = EAGAIN; return -1 }
        }

        // Partial read + EINTR retry + EOF + read error.
        let sourceBytes: [UInt8] = [10, 20, 30]
        var readIndex = 0
        var readStep = 0
        let readResult = try ControlSocketIO.readExact(3, from: 0) { _, ptr, count in
            readStep += 1
            if readStep == 1 { errno = EINTR; return -1 }
            let take = min(count, 2)
            for i in 0..<take {
                ptr?.storeBytes(of: sourceBytes[readIndex + i], toByteOffset: i, as: UInt8.self)
            }
            readIndex += take
            return take
        }
        #expect(readResult == Data(sourceBytes))
        #expect(throws: ControlSocketError.invalidFrame) {
            _ = try ControlSocketIO.readExact(4, from: 0) { _, _, _ in 0 }
        }
        #expect(throws: ControlSocketError.ioError) {
            _ = try ControlSocketIO.readExact(4, from: 0) { _, _, _ in errno = EIO; return -1 }
        }
        #expect(throws: ControlSocketError.timedOut) {
            _ = try ControlSocketIO.readExact(4, from: 0) { _, _, _ in errno = EAGAIN; return -1 }
        }

        // SyrupTool.readFileDescriptor: partial chunks, EINTR, exact limit, > limit, and IO error.
        var fdStep = 0
        let fdData = try SyrupTool.readFileDescriptor(0, limit: 4) { _, ptr, _ in
            fdStep += 1
            if fdStep == 1 { errno = EINTR; return -1 }
            if fdStep == 2 {
                ptr?.storeBytes(of: UInt8(ascii: "a"), as: UInt8.self)
                ptr?.storeBytes(of: UInt8(ascii: "b"), toByteOffset: 1, as: UInt8.self)
                return 2
            }
            if fdStep == 3 {
                ptr?.storeBytes(of: UInt8(ascii: "c"), as: UInt8.self)
                ptr?.storeBytes(of: UInt8(ascii: "d"), toByteOffset: 1, as: UInt8.self)
                return 2
            }
            return 0
        }
        #expect(fdData == Data("abcd".utf8))
        #expect(throws: ControlSocketError.frameTooLarge) {
            _ = try SyrupTool.readFileDescriptor(0, limit: 3) { _, _, _ in 4 }
        }
        #expect(throws: ControlSocketError.ioError) {
            _ = try SyrupTool.readFileDescriptor(0, limit: 3) { _, _, _ in errno = EIO; return -1 }
        }
    }

    // MARK: - Argument parsing

    @Test func argumentParserHandlesAllCommandsOptionsSocketGateAndErrors() {
        #expect(SyrupToolArguments.parse(["--help"]) == .help)
        #expect(SyrupToolArguments.parse(["-h"]) == .help)
        #expect(SyrupToolArguments.parse(["help"]) == .help)
        #expect(SyrupToolArguments.parse(["--version"]) == .version(json: false))
        #expect(SyrupToolArguments.parse(["--json", "-V"]) == .version(json: true))
        #expect(SyrupToolArguments.parse(["version"]) == .version(json: false))

        // --socket accepted only when allowSocketOverride == true.
        #expect(SyrupToolArguments.parse(["--socket", "/tmp/a.sock", "status"], allowSocketOverride: true)
            == .run(SyrupToolInvocation(json: false, socketPath: "/tmp/a.sock", command: .status)))
        if case .usageError = SyrupToolArguments.parse(["--socket", "/tmp/a.sock", "status"], allowSocketOverride: false) {
        } else {
            Issue.record("Expected --socket to be rejected when override is disabled")
        }
        if case .usageError = SyrupToolArguments.parse(["--socket"], allowSocketOverride: true) {
        } else { Issue.record("Expected missing --socket value error") }
        if case .usageError = SyrupToolArguments.parse(["--socket", "", "status"], allowSocketOverride: true) {
        } else { Issue.record("Expected empty --socket value error") }

        // Every command.
        #expect(SyrupToolArguments.parse(["--json", "workflows"])
            == .run(SyrupToolInvocation(json: true, socketPath: nil, command: .workflows)))
        #expect(SyrupToolArguments.parse(["switch", "Polish"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .switch(workflow: "Polish"))))
        #expect(SyrupToolArguments.parse(["start"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .start(workflow: nil))))
        #expect(SyrupToolArguments.parse(["start", "--workflow", "Mail"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .start(workflow: "Mail"))))
        #expect(SyrupToolArguments.parse(["toggle"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .toggle(workflow: nil))))
        #expect(SyrupToolArguments.parse(["toggle", "--workflow", "Note"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .toggle(workflow: "Note"))))
        #expect(SyrupToolArguments.parse(["stop"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .stop)))
        #expect(SyrupToolArguments.parse(["cancel"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .cancel)))
        #expect(SyrupToolArguments.parse(["pause"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .pause)))
        #expect(SyrupToolArguments.parse(["resume"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .resume)))
        #expect(SyrupToolArguments.parse(["settings"])
            == .run(SyrupToolInvocation(json: false, socketPath: nil, command: .settings)))

        // Transform variations.
        #expect(SyrupToolArguments.parse(["transform", "--workflow", "Mail", "-n", "hello", "world"])
            == .run(SyrupToolInvocation(
                json: false,
                socketPath: nil,
                command: .transform(workflow: "Mail", input: .arguments(["hello", "world"]), noNewline: true)
            )))
        #expect(SyrupToolArguments.parse(["transform", "--no-newline", "-"])
            == .run(SyrupToolInvocation(
                json: false,
                socketPath: nil,
                command: .transform(workflow: nil, input: .standardInput, noNewline: true)
            )))
        #expect(SyrupToolArguments.parse(["transform"])
            == .run(SyrupToolInvocation(
                json: false,
                socketPath: nil,
                command: .transform(workflow: nil, input: .implicitStandardInput, noNewline: false)
            )))
        #expect(SyrupToolArguments.parse(["transform", "--", "-dash"])
            == .run(SyrupToolInvocation(
                json: false,
                socketPath: nil,
                command: .transform(workflow: nil, input: .arguments(["-dash"]), noNewline: false)
            )))

        // Invalid invocations.
        let invalid: [[String]] = [
            [],
            ["--unknown"],
            ["unknown-cmd"],
            ["status", "extra"],
            ["workflows", "extra"],
            ["stop", "extra"],
            ["cancel", "extra"],
            ["pause", "extra"],
            ["resume", "extra"],
            ["settings", "extra"],
            ["switch"],
            ["switch", "   "],
            ["switch", "a", "b"],
            ["start", "--workflow"],
            ["start", "--workflow", "  "],
            ["start", "--bad", "x"],
            ["toggle", "extra"],
            ["transform", "--workflow"],
            ["transform", "--workflow", "   "],
            ["transform", "--workflow", "A", "--workflow", "B", "hi"],
            ["transform", "--bad", "hi"],
        ]
        for args in invalid {
            if case .usageError = SyrupToolArguments.parse(args) {
            } else {
                Issue.record("Expected usage error for \(args)")
            }
        }
    }

    // MARK: - SyrupTool execution & formatting

    @Test func syrupToolFormatsPlainAndJSONOutputsReadsVersionAndMapsAllErrors() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "SyrupCLIVersion-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: scratch.appending(path: "Contents/Helpers", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: scratch) }
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "1.1", "CFBundleVersion": "15"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: scratch.appending(path: "Contents/Info.plist"))
        let execPath = scratch.appending(path: "Contents/Helpers/syrup").path(percentEncoded: false)

        // Help & Version.
        let help = SyrupTool.run(
            arguments: ["--help"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.success) }
        )
        #expect(help.exitCode == .ok)
        #expect(help.stdout.contains("Usage: syrup"))

        let versionPlain = SyrupTool.run(
            arguments: ["--version"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.success) }
        )
        #expect(versionPlain == SyrupToolOutput(exitCode: .ok, stdout: "syrup 1.1 (15)\n", stderr: ""))

        let versionJSON = SyrupTool.run(
            arguments: ["--json", "--version"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.success) }
        )
        #expect(versionJSON.stdout == #"{"build":"15","ok":true,"version":"1.1"}"# + "\n")

        let missingVersion = SyrupTool.readBundleVersion(executablePath: "/nonexistent/path/syrup")
        #expect(missingVersion == SyrupToolVersionInfo(ok: true, version: "unknown", build: "0"))

        // Plain & JSON status, workflows, switch, transform (-n and default), simple commands.
        let statusPayload = ControlStatusPayload(
            phase: "recording",
            paused: false,
            pauseReasons: [],
            activeWorkflowID: "wf-1",
            activeWorkflowName: "Translate"
        )
        let statusPlain = SyrupTool.run(
            arguments: ["status"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.status(statusPayload)) }
        )
        #expect(statusPlain == SyrupToolOutput(
            exitCode: .ok,
            stdout: "phase: recording\npaused: false\nworkflow: Translate\n",
            stderr: ""
        ))

        let wfList = [
            ControlWorkflowSummary(id: "id-1", name: "Translate", input: "voice", active: true, readsSelection: false, transcribeOnly: false),
            ControlWorkflowSummary(id: "id-2", name: "Summarize", input: "selection", active: false, readsSelection: true, transcribeOnly: false),
        ]
        let workflowsPlain = SyrupTool.run(
            arguments: ["workflows"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.workflows(wfList)) }
        )
        #expect(workflowsPlain.stdout == "* Translate\tvoice\tid-1\n  Summarize\tselection\tid-2\n")

        let switchPlain = SyrupTool.run(
            arguments: ["switch", "Summarize"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.workflow(wfList[1])) }
        )
        #expect(switchPlain.stdout == "Summarize\n")

        let transformNoNewline = SyrupTool.run(
            arguments: ["transform", "-n", "hi", "there"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.transformed("HELLO")) }
        )
        #expect(transformNoNewline == SyrupToolOutput(exitCode: .ok, stdout: "HELLO", stderr: ""))

        let transformStdin = SyrupTool.run(
            arguments: ["transform"],
            executablePath: execPath,
            standardInputIsTTY: false,
            readStandardInput: { _ in Data("piped".utf8) },
            makeTransport: { _ in FakeControlTransport(.transformed("PIPED")) }
        )
        #expect(transformStdin == SyrupToolOutput(exitCode: .ok, stdout: "PIPED\n", stderr: ""))

        let transformExplicitDash = SyrupTool.run(
            arguments: ["transform", "-"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data("stdin".utf8) },
            makeTransport: { _ in FakeControlTransport(.transformed("STDIN")) }
        )
        #expect(transformExplicitDash == SyrupToolOutput(exitCode: .ok, stdout: "STDIN\n", stderr: ""))

        // Transform stdin edge errors.
        #expect(SyrupTool.run(
            arguments: ["transform"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.success) }
        ).exitCode == .usage)

        #expect(SyrupTool.run(
            arguments: ["transform", "-"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data([0xFF, 0xFE]) },
            makeTransport: { _ in FakeControlTransport(.success) }
        ).exitCode == .usage)

        #expect(SyrupTool.run(
            arguments: ["transform", "-"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in throw ControlSocketError.frameTooLarge },
            makeTransport: { _ in FakeControlTransport(.success) }
        ).exitCode == .usage)

        #expect(SyrupTool.run(
            arguments: ["transform", "-"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in throw ControlSocketError.ioError },
            makeTransport: { _ in FakeControlTransport(.success) }
        ).exitCode == .protocolError)

        // Simple commands exit 0 silently; verify exact action sent.
        let simplePairs: [([String], ControlAction)] = [
            (["start"], .start),
            (["stop"], .stop),
            (["toggle"], .toggle),
            (["cancel"], .cancel),
            (["pause"], .pause),
            (["resume"], .resume),
            (["settings"], .settings),
        ]
        for (args, expectedAction) in simplePairs {
            let recorder = RecordingControlTransport(.success)
            let plain = SyrupTool.run(
                arguments: args,
                executablePath: execPath,
                standardInputIsTTY: true,
                readStandardInput: { _ in Data() },
                makeTransport: { _ in recorder }
            )
            #expect(plain == SyrupToolOutput(exitCode: .ok, stdout: "", stderr: ""))
            #expect(recorder.lastRequest?.action == expectedAction)
        }
        let jsonOK = SyrupTool.run(
            arguments: ["--json", "pause"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.success) }
        )
        #expect(jsonOK == SyrupToolOutput(exitCode: .ok, stdout: "{\"ok\":true}\n", stderr: ""))

        // Missing payloads on plain mode return plain stderr protocolError.
        for args in [["status"], ["workflows"], ["switch", "A"], ["transform", "hi"]] {
            let missing = SyrupTool.run(
                arguments: args,
                executablePath: execPath,
                standardInputIsTTY: true,
                readStandardInput: { _ in Data() },
                makeTransport: { _ in FakeControlTransport(.success) }
            )
            #expect(missing.exitCode == .protocolError)
            #expect(missing.stdout.isEmpty)
            #expect(missing.stderr.hasPrefix("error:"))
        }

        // Socket errors & server failures.
        let socketCases: [(any Error, ControlExitCode)] = [
            (ControlSocketError.unreachable, .unreachable),
            (ControlSocketError.peerRejected, .protocolError),
            (ControlSocketError.pathTooLong, .protocolError),
            (ControlSocketError.frameTooLarge, .usage),
            (ControlSocketError.invalidFrame, .protocolError),
            (ControlSocketError.ioError, .protocolError),
            (FakeFailure.transformer, .protocolError),
        ]
        for (error, expectedExit) in socketCases {
            let out = SyrupTool.run(
                arguments: ["--json", "status"],
                executablePath: execPath,
                standardInputIsTTY: true,
                readStandardInput: { _ in Data() },
                makeTransport: { _ in FailingControlTransport(error) }
            )
            #expect(out.exitCode == expectedExit)
            #expect(out.stdout.contains("\"ok\":false"))
            #expect(out.stderr.isEmpty)
        }

        let serverErrPlain = SyrupTool.run(
            arguments: ["start"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.failure(code: "paused", message: "Paused.")) }
        )
        #expect(serverErrPlain == SyrupToolOutput(exitCode: .refused, stdout: "", stderr: "error: Paused.\n"))

        let serverErrJSON = SyrupTool.run(
            arguments: ["--json", "switch", "Missing"],
            executablePath: execPath,
            standardInputIsTTY: true,
            readStandardInput: { _ in Data() },
            makeTransport: { _ in FakeControlTransport(.failure(code: "workflow_not_found", message: "Not found.")) }
        )
        #expect(serverErrJSON == SyrupToolOutput(
            exitCode: .workflowLookup,
            stdout: #"{"error":{"code":"workflow_not_found","message":"Not found."},"ok":false}"# + "\n",
            stderr: ""
        ))
    }

    @Test func readTimeoutOutlastsTheAppsOwnLimitForTransformAndStaysShortOtherwise() {
        let client = ControlSocketClient(socketPath: "/tmp/unused.sock")
        // Syrup itself waits 300 s for a provider to start answering.
        #expect(client.readTimeoutSeconds(for: .transform) >= 310)
        let controlActions: [ControlAction] = [
            .status, .workflows, .switch, .start, .stop, .toggle, .cancel, .pause, .resume, .settings,
        ]
        for action in controlActions {
            #expect(client.readTimeoutSeconds(for: action) == 10, "\(action)")
        }

        let overridden = ControlSocketClient(socketPath: "/tmp/unused.sock", readTimeoutSeconds: 3)
        #expect(overridden.readTimeoutSeconds(for: .transform) == 3)
        #expect(overridden.readTimeoutSeconds(for: .status) == 3)
    }

    @Test func clientTimeoutIsReportedAsTimedOut() {
        func run(_ arguments: [String]) -> SyrupToolOutput {
            SyrupTool.run(
                arguments: arguments,
                executablePath: "/nonexistent/syrup",
                standardInputIsTTY: true,
                readStandardInput: { _ in Data() },
                makeTransport: { _ in FailingControlTransport(ControlSocketError.timedOut) }
            )
        }
        #expect(run(["transform", "hi"]) == SyrupToolOutput(
            exitCode: .transformFailed,
            stdout: "",
            stderr: "error: Syrup did not respond in time.\n"
        ))
        #expect(run(["--json", "status"]) == SyrupToolOutput(
            exitCode: .transformFailed,
            stdout: #"{"error":{"code":"timed_out","message":"Syrup did not respond in time."},"ok":false}"# + "\n",
            stderr: ""
        ))
    }

    @Test nonisolated func releaseBuildDisablesSocketOverrideByDefault() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "SyrupCLIReleaseArgsProbe-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let probeSource = """
        import Foundation

        @main struct Probe {
            static func main() {
                let allowed = SyrupToolArguments.defaultAllowSocketOverride
                let parsed = SyrupToolArguments.parse(["--socket", "/tmp/other.sock", "status"])
                let rejected: Bool
                if case .usageError = parsed { rejected = true } else { rejected = false }
                print("\\(allowed),\\(rejected)")
            }
        }
        """
        let probeFile = scratch.appending(path: "Probe.swift")
        try probeSource.write(to: probeFile, atomically: true, encoding: .utf8)
        let executable = scratch.appending(path: "probe")

        func run(_ tool: String, _ args: [String]) throws -> (Int32, String) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: tool)
            process.arguments = args
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }

        // Compile WITHOUT -DDEBUG so the Release `#else` branch in SyrupToolArguments is exercised.
        let compile = try run("/usr/bin/xcrun", [
            "swiftc", "-swift-version", "6", "-parse-as-library",
            root.appending(path: "Sources/Control/SyrupToolArguments.swift").path,
            probeFile.path,
            "-o", executable.path,
        ])
        try #require(compile.0 == 0, "\(compile.1)")
        let exec = try run(executable.path, [])
        try #require(exec.0 == 0, "\(exec.1)")
        #expect(exec.1.trimmingCharacters(in: .whitespacesAndNewlines) == "false,true")
    }
}

private struct FakeControlTransport: ControlTransport {
    let response: ControlResponse
    init(_ response: ControlResponse) { self.response = response }
    func send(_ request: ControlRequest) throws -> ControlResponse { response }
}

private final class RecordingControlTransport: ControlTransport, @unchecked Sendable {
    let response: ControlResponse
    private(set) var lastRequest: ControlRequest?
    init(_ response: ControlResponse) { self.response = response }
    func send(_ request: ControlRequest) throws -> ControlResponse {
        lastRequest = request
        return response
    }
}

private struct FailingControlTransport: ControlTransport {
    let error: any Error
    init(_ error: any Error) { self.error = error }
    func send(_ request: ControlRequest) throws -> ControlResponse { throw error }
}
