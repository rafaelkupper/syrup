import Foundation

/// Conforms `AppState` to `AutomationHost` inside `Sources/App/` so `Sources/Automation/` never
/// names any app-layer type.
extension AppState: AutomationHost {
    func automationSnapshot() -> AutomationSnapshot {
        let activeWorkflow = settings.activeWorkflow
        let workflows = settings.workflowList.workflows.map { workflow in
            AutomationWorkflow(
                id: workflow.id,
                name: workflow.name,
                input: workflow.input == .voice ? .voice : .selection,
                readsSelection: workflow.input == .selection || workflow.includeSelectionContext,
                isTranscribeOnly: workflow.kind.isTranscribeOnly,
                isActive: workflow.id == activeWorkflow.id
            )
        }
        let phase: AutomationPhase = switch pipelineState {
        case .idle: .idle
        case .recording: .recording
        case .transcribing: .transcribing
        case .translating: .translating
        case .error: .error
        }
        return AutomationSnapshot(
            phase: phase,
            isPaused: isHotkeyPaused,
            pauseReasons: pauseReasons,
            activeWorkflowID: activeWorkflow.id,
            activeWorkflowName: activeWorkflow.name,
            workflows: workflows,
            isPastingLast: results.isPastingLast,
            hasNewerWorkflowBlob: settings.hasNewerWorkflowBlob,
            activeRunStartedByDeepLink: activeRun?.startedByDeepLink == true,
            activeRunDeliveryCommitted: activeRun?.deliveryCommitted == true,
            access: settings.automationAccess
        )
    }

    @discardableResult
    func automationSelectWorkflow(id: UUID) -> Bool {
        selectDefaultWorkflow(id: id)
    }

    func automationStartDictation(workflowID: UUID?, holdsPaste: Bool, startedByDeepLink: Bool) {
        startAutomationRun(
            workflowID: workflowID,
            holdsPaste: holdsPaste,
            startedByDeepLink: startedByDeepLink
        )
    }

    func automationStopDictation() {
        finishRecordingExternally()
    }

    func automationCancelDictation() {
        cancelRunExternally()
    }

    func automationSetHotkeysPaused(_ paused: Bool, reason: PauseReason) {
        setHotkeysPaused(paused, reason: reason)
    }

    /// Runs a side-channel text transformation without touching clipboard, Accessibility, history,
    /// `lastResult`, usage stats, or the recording cue. Serialized single-flight; concurrent calls
    /// fail immediately with `AutomationError.busy`.
    func automationTransform(text: String, workflowID: UUID) async throws -> String {
        guard activeAutomationTransformTask == nil else {
            throw AutomationError.busy
        }
        guard let workflow = settings.workflowList.workflows.first(where: { $0.id == workflowID }) else {
            throw AutomationError.workflowNotFound
        }
        guard let configuration = RunConfigurationBuilder.textTransformation(
            workflow: workflow,
            provider: settings.provider(for: workflow),
            glossary: settings.glossaryList,
            replacements: settings.replacementList.replacements
        ) else {
            throw AutomationError.noTextTransformation
        }

        let snapshot = providerSnapshot(for: configuration)
        let input = Correction.apply(configuration.corrections, to: text)
        let instruction = configuration.instruction
        let task = Task<String, any Error> {
            let transformer = await snapshot.transformer(instruction: instruction)
            try Task.checkCancellation()
            let output = try await transformer.transform(input, instruction: instruction)
            try Task.checkCancellation()
            guard output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw TranslationError.emptyResponse
            }
            return output
        }
        activeAutomationTransformTask = task
        defer {
            activeAutomationTransformTask = nil
        }

        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            throw Self.automationTransformError(for: error)
        }
    }

    func automationOpenSettings() {
        requestShowSettingsWindow()
    }

    static func automationTransformError(for error: any Error) -> AutomationError {
        if let automationError = error as? AutomationError {
            return automationError
        }
        if error is CancellationError {
            return .transformFailed(.cancelled)
        }
        if error is KeychainStoreError {
            return .transformFailed(.notConfigured)
        }
        guard let translationError = error as? TranslationError else {
            return .transformFailed(.failed)
        }
        let failure: AutomationTransformFailure = switch translationError {
        case .missingConfiguration, .invalidBaseURL:
            .notConfigured
        case .missingProviderProfile:
            .missingProfile
        case .cannotConnect:
            .cannotConnect
        case .timedOut, .codexTimedOut, .claudeTimedOut:
            .timedOut
        case .apiKeyRejected, .codexNotSignedIn, .claudeNotSignedIn:
            .apiKeyRejected
        case .rateLimited, .codexUsageLimit, .claudeUsageLimit:
            .rateLimited
        case .emptyResponse, .codexEmptyOutput, .claudeEmptyOutput:
            .emptyResponse
        case .responseFiltered, .onDeviceGuardrail:
            .filtered
        case .responseTooLarge, .cliOutputTooLarge:
            .tooLarge
        case .codexCLINotFound, .claudeCLINotFound, .cliCouldNotStart:
            .cliUnavailable
        case .onDeviceUnavailable:
            .onDeviceUnavailable
        case .onDeviceContextExceeded:
            .contextExceeded
        case .invalidResponse, .outputLimitReached, .providerReportedError,
             .httpStatus, .codexFailed, .claudeFailed:
            .providerError
        }
        return .transformFailed(failure)
    }
}
