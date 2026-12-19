import Foundation

enum SyrupToolParseResult: Equatable, Sendable {
    case help
    case version(json: Bool)
    case run(SyrupToolInvocation)
    case usageError(message: String, json: Bool)
}

struct SyrupToolInvocation: Equatable, Sendable {
    let json: Bool
    let socketPath: String?
    let command: SyrupToolCommand
}

enum SyrupToolTransformInput: Equatable, Sendable {
    case arguments([String])
    case standardInput
    case implicitStandardInput
}

enum SyrupToolCommand: Equatable, Sendable {
    case status
    case workflows
    case `switch`(workflow: String)
    case start(workflow: String?)
    case stop
    case toggle(workflow: String?)
    case cancel
    case pause
    case resume
    case transform(workflow: String?, input: SyrupToolTransformInput, noNewline: Bool)
    case settings
}

/// Pure argument parser for the `syrup` command-line tool.
enum SyrupToolArguments {
    #if DEBUG
    static let defaultAllowSocketOverride = true
    #else
    static let defaultAllowSocketOverride = false
    #endif

    static let helpText = """
    Usage: syrup [--json] <command> [options]

    Commands:
      status                                Show Syrup status and active workflow
      workflows                             List available workflows
      switch <name-or-uuid>                 Switch active workflow
      start [--workflow <name-or-uuid>]     Start voice dictation
      stop                                  Stop recording and process dictation
      toggle [--workflow <name-or-uuid>]    Start dictation, or stop if recording
      cancel                                Cancel the active dictation
      pause                                 Pause global keyboard shortcuts
      resume                                Resume global keyboard shortcuts
      transform [--workflow <name-or-uuid>] [-n|--no-newline] [<text>... | -]
                                            Transform text without touching clipboard or history
      settings                              Open Syrup Settings

    Options:
      --json                                Print machine-readable JSON output
      --help, -h                            Show this help message
      --version, -V                         Show Syrup version
    """

    static func parse(
        _ arguments: [String],
        allowSocketOverride: Bool = defaultAllowSocketOverride
    ) -> SyrupToolParseResult {
        var json = false
        var socketPath: String?
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--json":
                json = true
                index += 1
            case "--socket":
                guard allowSocketOverride else {
                    return .usageError(message: "Unknown option: --socket", json: json)
                }
                guard index + 1 < arguments.count, arguments[index + 1].isEmpty == false else {
                    return .usageError(message: "Missing value for --socket.", json: json)
                }
                socketPath = arguments[index + 1]
                index += 2
            case "--help", "-h", "help":
                return .help
            case "--version", "-V", "version":
                return .version(json: json)
            default:
                if arg.hasPrefix("-") {
                    return .usageError(message: "Unknown option: \(arg)", json: json)
                }
                return parseCommand(
                    arg,
                    remaining: Array(arguments[(index + 1)...]),
                    json: json,
                    socketPath: socketPath
                )
            }
        }

        return .usageError(message: "Missing command. Run `syrup --help` for usage.", json: json)
    }

    private static func parseCommand(
        _ name: String,
        remaining: [String],
        json: Bool,
        socketPath: String?
    ) -> SyrupToolParseResult {
        switch name {
        case "status":
            return noArgumentCommand(.status, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "workflows":
            return noArgumentCommand(.workflows, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "stop":
            return noArgumentCommand(.stop, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "cancel":
            return noArgumentCommand(.cancel, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "pause":
            return noArgumentCommand(.pause, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "resume":
            return noArgumentCommand(.resume, name: name, remaining: remaining, json: json, socketPath: socketPath)
        case "settings":
            return noArgumentCommand(.settings, name: name, remaining: remaining, json: json, socketPath: socketPath)

        case "switch":
            guard remaining.count == 1, remaining[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                return .usageError(message: "Usage: syrup switch <name-or-uuid>", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, command: .switch(workflow: remaining[0])))

        case "start":
            return parseOptionalWorkflowCommand(remaining, json: json, socketPath: socketPath, isToggle: false)

        case "toggle":
            return parseOptionalWorkflowCommand(remaining, json: json, socketPath: socketPath, isToggle: true)

        case "transform":
            return parseTransform(remaining, json: json, socketPath: socketPath)

        default:
            return .usageError(message: "Unknown command: \(name)", json: json)
        }
    }

    private static func noArgumentCommand(
        _ command: SyrupToolCommand,
        name: String,
        remaining: [String],
        json: Bool,
        socketPath: String?
    ) -> SyrupToolParseResult {
        guard remaining.isEmpty else {
            return .usageError(message: "`\(name)` does not accept arguments.", json: json)
        }
        return .run(SyrupToolInvocation(json: json, socketPath: socketPath, command: command))
    }

    private static func parseOptionalWorkflowCommand(
        _ remaining: [String],
        json: Bool,
        socketPath: String?,
        isToggle: Bool
    ) -> SyrupToolParseResult {
        if remaining.isEmpty {
            return .run(SyrupToolInvocation(
                json: json,
                socketPath: socketPath,
                command: isToggle ? .toggle(workflow: nil) : .start(workflow: nil)
            ))
        }
        guard remaining.count == 2,
              remaining[0] == "--workflow",
              remaining[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else {
            let verb = isToggle ? "toggle" : "start"
            return .usageError(message: "Usage: syrup \(verb) [--workflow <name-or-uuid>]", json: json)
        }
        return .run(SyrupToolInvocation(
            json: json,
            socketPath: socketPath,
            command: isToggle ? .toggle(workflow: remaining[1]) : .start(workflow: remaining[1])
        ))
    }

    private static func parseTransform(
        _ remaining: [String],
        json: Bool,
        socketPath: String?
    ) -> SyrupToolParseResult {
        var workflow: String?
        var noNewline = false
        var positional: [String] = []
        var parsingOptions = true
        var index = 0

        while index < remaining.count {
            let arg = remaining[index]
            if parsingOptions {
                switch arg {
                case "--":
                    parsingOptions = false
                    index += 1
                    continue
                case "-n", "--no-newline":
                    noNewline = true
                    index += 1
                    continue
                case "--workflow":
                    guard workflow == nil,
                          index + 1 < remaining.count,
                          remaining[index + 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    else {
                        return .usageError(message: "Missing value for --workflow.", json: json)
                    }
                    workflow = remaining[index + 1]
                    index += 2
                    continue
                case "-":
                    positional.append(arg)
                    index += 1
                    continue
                default:
                    if arg.hasPrefix("-") {
                        return .usageError(message: "Unknown option for `transform`: \(arg)", json: json)
                    }
                }
            }
            positional.append(arg)
            index += 1
        }

        let input: SyrupToolTransformInput
        if positional == ["-"] {
            input = .standardInput
        } else if positional.isEmpty {
            input = .implicitStandardInput
        } else {
            input = .arguments(positional)
        }
        return .run(SyrupToolInvocation(
            json: json,
            socketPath: socketPath,
            command: .transform(workflow: workflow, input: input, noNewline: noNewline)
        ))
    }
}
