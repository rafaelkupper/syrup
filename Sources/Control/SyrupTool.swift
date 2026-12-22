import Darwin
import Foundation

struct SyrupToolVersionInfo: Codable, Equatable, Sendable {
    let ok: Bool
    let version: String
    let build: String
}

struct SyrupToolOutput: Equatable, Sendable {
    let exitCode: ControlExitCode
    let stdout: String
    let stderr: String
}

/// Pure runner for the `syrup` CLI. Handles argument parsing, stdin reading, enclosing bundle
/// version lookup, transport error mapping, and deterministic plain/JSON formatting.
enum SyrupTool {
    static let maximumStandardInputBytes = 1_048_576

    static func main() -> Int32 {
        let output = run(
            arguments: Array(CommandLine.arguments.dropFirst()),
            executablePath: CommandLine.arguments.first ?? "",
            standardInputIsTTY: isatty(STDIN_FILENO) != 0,
            readStandardInput: { limit in
                try readFileDescriptor(STDIN_FILENO, limit: limit)
            },
            makeTransport: { path in
                ControlSocketClient(socketPath: path ?? ControlSocketAddress.defaultSocketPath())
            }
        )
        FileHandle.standardOutput.write(Data(output.stdout.utf8))
        FileHandle.standardError.write(Data(output.stderr.utf8))
        return output.exitCode.rawValue
    }

    static func run(
        arguments: [String],
        executablePath: String,
        allowSocketOverride: Bool = SyrupToolArguments.defaultAllowSocketOverride,
        standardInputIsTTY: Bool,
        readStandardInput: (_ limit: Int) throws -> Data,
        makeTransport: (_ socketPath: String?) -> any ControlTransport
    ) -> SyrupToolOutput {
        switch SyrupToolArguments.parse(arguments, allowSocketOverride: allowSocketOverride) {
        case .help:
            return SyrupToolOutput(exitCode: .ok, stdout: SyrupToolArguments.helpText + "\n", stderr: "")

        case .version(let json):
            let info = readBundleVersion(executablePath: executablePath)
            if json {
                let encoded = (try? ControlWire.encode(info)).map { String(decoding: $0, as: UTF8.self) } ?? "{\"ok\":true}"
                return SyrupToolOutput(exitCode: .ok, stdout: encoded + "\n", stderr: "")
            }
            return SyrupToolOutput(exitCode: .ok, stdout: "syrup \(info.version) (\(info.build))\n", stderr: "")

        case .usageError(let message, let json):
            return formatFailure(code: "usage", message: message, exitCode: .usage, json: json)

        case .run(let invocation):
            return execute(
                invocation,
                standardInputIsTTY: standardInputIsTTY,
                readStandardInput: readStandardInput,
                makeTransport: makeTransport
            )
        }
    }

    static func readBundleVersion(executablePath: String) -> SyrupToolVersionInfo {
        let resolved = URL(filePath: executablePath).resolvingSymlinksInPath()
        // Enclosing app bundle layout: Syrup.app/Contents/Helpers/syrup -> Syrup.app/Contents/Info.plist.
        let infoPlist = resolved
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Info.plist", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: infoPlist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return SyrupToolVersionInfo(ok: true, version: "unknown", build: "0")
        }
        let version = dict["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = dict["CFBundleVersion"] as? String ?? "0"
        return SyrupToolVersionInfo(ok: true, version: version, build: build)
    }

    static func readFileDescriptor(
        _ fd: Int32,
        limit: Int,
        readCall: ControlSocketIO.ReadFn = Darwin.read
    ) throws -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw in
                readCall(fd, raw.baseAddress, raw.count)
            }
            switch count {
            case 1...:
                guard data.count + count <= limit else {
                    throw ControlSocketError.frameTooLarge
                }
                data.append(contentsOf: chunk[0..<count])
            case 0:
                return data
            case -1 where errno == EINTR:
                continue
            default:
                throw ControlSocketError.ioError
            }
        }
    }

    private static func execute(
        _ invocation: SyrupToolInvocation,
        standardInputIsTTY: Bool,
        readStandardInput: (_ limit: Int) throws -> Data,
        makeTransport: (_ socketPath: String?) -> any ControlTransport
    ) -> SyrupToolOutput {
        let request: ControlRequest
        switch invocation.command {
        case .status:
            request = ControlRequest(action: .status)
        case .workflows:
            request = ControlRequest(action: .workflows)
        case .switch(let workflow):
            request = ControlRequest(action: .switch, workflow: workflow)
        case .start(let workflow):
            request = ControlRequest(action: .start, workflow: workflow)
        case .stop:
            request = ControlRequest(action: .stop)
        case .toggle(let workflow):
            request = ControlRequest(action: .toggle, workflow: workflow)
        case .cancel:
            request = ControlRequest(action: .cancel)
        case .pause:
            request = ControlRequest(action: .pause)
        case .resume:
            request = ControlRequest(action: .resume)
        case .settings:
            request = ControlRequest(action: .settings)
        case .transform(let workflow, let input, _):
            let inputText: String
            switch input {
            case .arguments(let words):
                inputText = words.joined(separator: " ")
            case .implicitStandardInput where standardInputIsTTY:
                return formatFailure(
                    code: "usage",
                    message: "Provide text as arguments or pipe it on standard input.",
                    exitCode: .usage,
                    json: invocation.json
                )
            case .standardInput, .implicitStandardInput:
                do {
                    let data = try readStandardInput(maximumStandardInputBytes)
                    guard let decoded = String(data: data, encoding: .utf8) else {
                        return formatFailure(
                            code: "usage",
                            message: "Standard input must be valid UTF-8 text.",
                            exitCode: .usage,
                            json: invocation.json
                        )
                    }
                    inputText = decoded
                } catch ControlSocketError.frameTooLarge {
                    return formatFailure(
                        code: "text_too_long",
                        message: "Input exceeds the maximum allowed size.",
                        exitCode: .usage,
                        json: invocation.json
                    )
                } catch {
                    return formatFailure(
                        code: "io_error",
                        message: "Could not read standard input.",
                        exitCode: .protocolError,
                        json: invocation.json
                    )
                }
            }
            request = ControlRequest(action: .transform, workflow: workflow, text: inputText)
        }

        let transport = makeTransport(invocation.socketPath)
        let response: ControlResponse
        do {
            response = try transport.send(request)
        } catch let error as ControlSocketError {
            return formatSocketError(error, json: invocation.json)
        } catch {
            return formatFailure(
                code: "io_error",
                message: "Could not communicate with Syrup.",
                exitCode: .protocolError,
                json: invocation.json
            )
        }

        if response.ok == false {
            let code = response.error?.code ?? "protocol_error"
            let message = response.error?.message ?? "Request failed."
            return formatFailure(
                code: code,
                message: message,
                exitCode: ControlWire.exitCode(forErrorCode: code),
                json: invocation.json
            )
        }

        if invocation.json {
            let encoded = (try? ControlWire.encode(response)).map { String(decoding: $0, as: UTF8.self) } ?? "{\"ok\":true}"
            return SyrupToolOutput(exitCode: .ok, stdout: encoded + "\n", stderr: "")
        }

        return formatPlainSuccess(response, command: invocation.command)
    }

    private static func formatPlainSuccess(
        _ response: ControlResponse,
        command: SyrupToolCommand
    ) -> SyrupToolOutput {
        switch command {
        case .status:
            guard let status = response.status else {
                return formatFailure(code: "protocol_error", message: "Missing status payload.", exitCode: .protocolError, json: false)
            }
            let text = """
            phase: \(status.phase)
            paused: \(status.paused)
            workflow: \(status.activeWorkflowName)
            """
            return SyrupToolOutput(exitCode: .ok, stdout: text + "\n", stderr: "")

        case .workflows:
            guard let workflows = response.workflows else {
                return formatFailure(code: "protocol_error", message: "Missing workflows payload.", exitCode: .protocolError, json: false)
            }
            let lines = workflows.map { workflow in
                let marker = workflow.active ? "*" : " "
                return "\(marker) \(workflow.name)\t\(workflow.input)\t\(workflow.id)"
            }
            let stdout = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
            return SyrupToolOutput(exitCode: .ok, stdout: stdout, stderr: "")

        case .switch:
            guard let workflow = response.workflow else {
                return formatFailure(code: "protocol_error", message: "Missing workflow payload.", exitCode: .protocolError, json: false)
            }
            return SyrupToolOutput(exitCode: .ok, stdout: workflow.name + "\n", stderr: "")

        case .transform(_, _, let noNewline):
            guard let text = response.text else {
                return formatFailure(code: "protocol_error", message: "Missing transformed text.", exitCode: .protocolError, json: false)
            }
            let suffix = noNewline ? "" : "\n"
            return SyrupToolOutput(exitCode: .ok, stdout: text + suffix, stderr: "")

        case .start, .stop, .toggle, .cancel, .pause, .resume, .settings:
            return SyrupToolOutput(exitCode: .ok, stdout: "", stderr: "")
        }
    }

    private static func formatSocketError(_ error: ControlSocketError, json: Bool) -> SyrupToolOutput {
        switch error {
        case .unreachable:
            return formatFailure(
                code: "unreachable",
                message: "Syrup is not running or command-line access is turned off in Settings.",
                exitCode: .unreachable,
                json: json
            )
        case .peerRejected:
            return formatFailure(
                code: "peer_rejected",
                message: "Refused connection to a socket owned by another user.",
                exitCode: .protocolError,
                json: json
            )
        case .pathTooLong:
            return formatFailure(
                code: "protocol_error",
                message: "Control socket path is too long.",
                exitCode: .protocolError,
                json: json
            )
        case .frameTooLarge:
            return formatFailure(
                code: "text_too_long",
                message: "Message exceeds the 1 MiB control socket limit.",
                exitCode: .usage,
                json: json
            )
        case .timedOut:
            return formatFailure(
                code: "timed_out",
                message: "Syrup did not respond in time.",
                exitCode: ControlWire.exitCode(forErrorCode: "timed_out"),
                json: json
            )
        case .invalidFrame, .ioError, .inUse, .unsafeDirectory, .nonSocketAtPath:
            return formatFailure(
                code: "protocol_error",
                message: "Could not communicate with Syrup.",
                exitCode: .protocolError,
                json: json
            )
        }
    }

    private static func formatFailure(
        code: String,
        message: String,
        exitCode: ControlExitCode,
        json: Bool
    ) -> SyrupToolOutput {
        if json {
            let payload = ControlResponse.failure(code: code, message: message)
            let encoded = (try? ControlWire.encode(payload)).map { String(decoding: $0, as: UTF8.self) }
                ?? "{\"ok\":false}"
            return SyrupToolOutput(exitCode: exitCode, stdout: encoded + "\n", stderr: "")
        }
        return SyrupToolOutput(exitCode: exitCode, stdout: "", stderr: "error: \(message)\n")
    }
}
