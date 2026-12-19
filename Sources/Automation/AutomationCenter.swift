import Foundation

/// Single policy funnel for every automation surface: access gates, deterministic workflow
/// resolution, dictation safety rules, deep-link protection of physical-hotkey runs, and
/// transform pre-checks.
enum AutomationCenter {
    static let maximumTransformCharacters = 20_000

    @MainActor
    static func perform(
        _ command: AutomationCommand,
        source: AutomationSource,
        on host: any AutomationHost
    ) async throws(AutomationError) -> AutomationOutcome {
        let snapshot = host.automationSnapshot()
        try verifyAccess(for: command, source: source, access: snapshot.access)

        if case .transform(let text, let reference) = command {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else {
                throw .emptyText
            }
            guard trimmed.count <= maximumTransformCharacters else {
                throw .textTooLong
            }
            let workflow = try resolveWorkflowOrActive(reference, in: snapshot)
            guard workflow.isTranscribeOnly == false else {
                throw .noTextTransformation
            }
            do {
                let output = try await host.automationTransform(text: trimmed, workflowID: workflow.id)
                return .transformed(output)
            } catch let error as AutomationError {
                throw error
            } catch is CancellationError {
                throw .transformFailed(.cancelled)
            } catch {
                throw .transformFailed(.failed)
            }
        }

        return try performSynchronous(command, source: source, snapshot: snapshot, on: host)
    }

    @MainActor
    @discardableResult
    static func performDeepLink(
        _ command: AutomationCommand,
        on host: any AutomationHost
    ) throws(AutomationError) -> AutomationOutcome {
        let snapshot = host.automationSnapshot()
        try verifyAccess(for: command, source: .deepLink, access: snapshot.access)
        return try performSynchronous(command, source: .deepLink, snapshot: snapshot, on: host)
    }

    @MainActor
    private static func performSynchronous(
        _ command: AutomationCommand,
        source: AutomationSource,
        snapshot: AutomationSnapshot,
        on host: any AutomationHost
    ) throws(AutomationError) -> AutomationOutcome {
        switch command {
        case .status:
            return .status(snapshot)

        case .listWorkflows:
            return .workflows(snapshot.workflows)

        case .selectWorkflow(let reference):
            guard snapshot.hasNewerWorkflowBlob == false else {
                throw .workflowListProtected
            }
            guard snapshot.phase.acceptsNewRun, snapshot.isPastingLast == false else {
                throw .busy
            }
            let workflow = try resolveWorkflow(reference, in: snapshot.workflows)
            guard host.automationSelectWorkflow(id: workflow.id) else {
                throw .workflowNotFound
            }
            return .selectedWorkflow(workflow)

        case .dictation(let action, let reference):
            try performDictation(action, reference: reference, source: source, snapshot: snapshot, on: host)
            return .ok

        case .setPaused(let paused, let reason):
            if reason == .link, paused, snapshot.phase.acceptsNewRun == false {
                throw .busy
            }
            host.automationSetHotkeysPaused(paused, reason: reason)
            return .ok

        case .openSettings:
            host.automationOpenSettings()
            return .ok

        case .transform:
            throw .disabled
        }
    }

    static func resolveWorkflow(
        _ reference: AutomationWorkflowReference,
        in workflows: [AutomationWorkflow]
    ) throws(AutomationError) -> AutomationWorkflow {
        switch reference {
        case .id(let id):
            guard let match = workflows.first(where: { $0.id == id }) else {
                throw .workflowNotFound
            }
            return match

        case .name(let rawName):
            let query = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query.isEmpty == false else {
                throw .workflowNotFound
            }
            let exactMatches = workflows.filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == query
            }
            switch exactMatches.count {
            case 1:
                return exactMatches[0]
            case 0:
                break
            default:
                throw .ambiguousWorkflow
            }
            let foldedMatches = workflows.filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .compare(query, options: [.caseInsensitive]) == .orderedSame
            }
            switch foldedMatches.count {
            case 1:
                return foldedMatches[0]
            case 0:
                throw .workflowNotFound
            default:
                throw .ambiguousWorkflow
            }
        }
    }

    private static func resolveWorkflowOrActive(
        _ reference: AutomationWorkflowReference?,
        in snapshot: AutomationSnapshot
    ) throws(AutomationError) -> AutomationWorkflow {
        if let reference {
            return try resolveWorkflow(reference, in: snapshot.workflows)
        }
        return try resolveWorkflow(.id(snapshot.activeWorkflowID), in: snapshot.workflows)
    }

    private static func verifyAccess(
        for command: AutomationCommand,
        source: AutomationSource,
        access: AutomationAccess
    ) throws(AutomationError) {
        switch source {
        case .intent:
            return
        case .commandLine:
            guard access.commandLine else {
                throw .disabled
            }
        case .deepLink:
            guard access.deepLinks else {
                AutomationLog.record(.deepLinkDisabled)
                throw .disabled
            }
            switch command {
            case .dictation(.start, _), .dictation(.toggle, _):
                guard access.deepLinksStartDictation else {
                    AutomationLog.record(.deepLinkDictationDisabled)
                    throw .disabled
                }
            case .selectWorkflow, .dictation(.stop, _), .dictation(.cancel, _),
                 .setPaused(_, .link), .openSettings:
                return
            case .status, .listWorkflows, .transform, .setPaused:
                throw .disabled
            }
        }
    }

    @MainActor
    private static func performDictation(
        _ action: AutomationDictationAction,
        reference: AutomationWorkflowReference?,
        source: AutomationSource,
        snapshot: AutomationSnapshot,
        on host: any AutomationHost
    ) throws(AutomationError) {
        switch action {
        case .start:
            try startDictation(reference: reference, source: source, snapshot: snapshot, on: host)

        case .stop:
            guard snapshot.phase == .recording else { return }
            if source == .deepLink, snapshot.activeRunStartedByDeepLink == false {
                throw .protectedRun
            }
            host.automationStopDictation()

        case .toggle:
            switch snapshot.phase {
            case .recording:
                if source == .deepLink, snapshot.activeRunStartedByDeepLink == false {
                    throw .protectedRun
                }
                host.automationStopDictation()
            case .transcribing, .translating:
                throw .busy
            case .idle, .error:
                try startDictation(reference: reference, source: source, snapshot: snapshot, on: host)
            }

        case .cancel:
            guard snapshot.phase.acceptsNewRun == false else { return }
            if source == .deepLink, snapshot.activeRunStartedByDeepLink == false {
                throw .protectedRun
            }
            guard snapshot.activeRunDeliveryCommitted == false else {
                throw .alreadyDelivered
            }
            host.automationCancelDictation()
        }
    }

    @MainActor
    private static func startDictation(
        reference: AutomationWorkflowReference?,
        source: AutomationSource,
        snapshot: AutomationSnapshot,
        on host: any AutomationHost
    ) throws(AutomationError) {
        guard snapshot.isPaused == false else {
            throw .paused
        }
        guard snapshot.phase.acceptsNewRun, snapshot.isPastingLast == false else {
            throw .busy
        }
        let workflow = try resolveWorkflowOrActive(reference, in: snapshot)
        guard workflow.readsSelection == false else {
            throw .readsSelection
        }
        let explicitWorkflowID: UUID? = reference == nil ? nil : workflow.id
        let isDeepLink = source == .deepLink
        host.automationStartDictation(
            workflowID: explicitWorkflowID,
            holdsPaste: isDeepLink,
            startedByDeepLink: isDeepLink
        )
    }
}
