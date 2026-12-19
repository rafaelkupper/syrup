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
    let noNewline: Bool
    let command: SyrupToolCommand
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
    case transform(workflow: String?, textArguments: [String]?, readsStandardInput: Bool)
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
                guard index + 1 < arguments.count else {
                    return .usageError(message: "Missing value for --socket.", json: json)
                }
                let value = arguments[index + 1]
                guard value.isEmpty == false else {
                    return .usageError(message: "Missing value for --socket.", json: json)
                }
                socketPath = value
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
            guard remaining.isEmpty else {
                return .usageError(message: "`status` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .status))

        case "workflows":
            guard remaining.isEmpty else {
                return .usageError(message: "`workflows` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .workflows))

        case "switch":
            guard remaining.count == 1, remaining[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                return .usageError(message: "Usage: syrup switch <name-or-uuid>", json: json)
            }
            return .run(SyrupToolInvocation(
                json: json,
                socketPath: socketPath,
                noNewline: false,
                command: .switch(workflow: remaining[0])
            ))

        case "start":
            return parseOptionalWorkflowCommand(remaining, json: json, socketPath: socketPath, isToggle: false)

        case "toggle":
            return parseOptionalWorkflowCommand(remaining, json: json, socketPath: socketPath, isToggle: true)

        case "stop":
            guard remaining.isEmpty else {
                return .usageError(message: "`stop` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .stop))

        case "cancel":
            guard remaining.isEmpty else {
                return .usageError(message: "`cancel` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .cancel))

        case "pause":
            guard remaining.isEmpty else {
                return .usageError(message: "`pause` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .pause))

        case "resume":
            guard remaining.isEmpty else {
                return .usageError(message: "`resume` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .resume))

        case "settings":
            guard remaining.isEmpty else {
                return .usageError(message: "`settings` does not accept arguments.", json: json)
            }
            return .run(SyrupToolInvocation(json: json, socketPath: socketPath, noNewline: false, command: .settings))

        case "transform":
            return parseTransform(remaining, json: json, socketPath: socketPath)

        default:
            return .usageError(message: "Unknown command: \(name)", json: json)
        }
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
                noNewline: false,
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
            noNewline: false,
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
                    guard workflow == nil, index + 1 < remaining.count else {
                        return .usageError(message: "Missing value for --workflow.", json: json)
                    }
                    let value = remaining[index + 1]
                    guard value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                        return .usageError(message: "Missing value for --workflow.", json: json)
                    }
                    workflow = value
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

        if positional == ["-"] {
            return .run(SyrupToolInvocation(
                json: json,
                socketPath: socketPath,
                noNewline: noNewline,
                command: .transform(workflow: workflow, textArguments: nil, readsStandardInput: true)
            ))
        }
        if positional.isEmpty {
            return .run(SyrupToolInvocation(
                json: json,
                socketPath: socketPath,
                noNewline: noNewline,
                command: .transform(workflow: workflow, textArguments: nil, readsStandardInput: false)
            ))
        }
        return .run(SyrupToolInvocation(
            json: json,
            socketPath: socketPath,
            noNewline: noNewline,
            command: .transform(workflow: workflow, textArguments: positional, readsStandardInput: false)
        ))
    }
}
