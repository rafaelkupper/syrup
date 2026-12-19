import Foundation
import OSLog

/// Content-free diagnostic events for automation. Accepts enum reason codes only — never strings,
/// URLs, queries, workflow names, transcripts, or secrets.
enum AutomationLogEvent: String, Equatable, Sendable {
    case deepLinkDisabled = "deep_link_disabled"
    case deepLinkDictationDisabled = "deep_link_dictation_disabled"
    case deepLinkRejected = "deep_link_rejected"
    case deepLinkQueued = "deep_link_queued"
    case deepLinkCommandFailed = "deep_link_command_failed"
    case controlServerStarted = "control_server_started"
    case controlServerStopped = "control_server_stopped"
    case controlServerStartFailed = "control_server_start_failed"
    case controlPeerRejected = "control_peer_rejected"
    case controlRequestFailed = "control_request_failed"
}

enum AutomationLog {
    @TaskLocal static var sink: (@Sendable (AutomationLogEvent) -> Void)?
    private static let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "Automation")

    static func record(_ event: AutomationLogEvent) {
        let emit = sink ?? Self.writeToSystemLog
        emit(event)
    }

    private static func writeToSystemLog(_ event: AutomationLogEvent) {
        logger.notice("automation_event=\(event.rawValue, privacy: .public)")
    }
}
