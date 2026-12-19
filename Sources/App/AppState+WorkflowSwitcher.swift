import Foundation

extension AppState {
    struct WorkflowSwitcherSession: Equatable {
        let id: UUID
        let configurationImportGeneration: Int
    }

    var isWorkflowSwitcherVisible: Bool {
        workflowSwitcherSession != nil
    }

    var canToggleWorkflowSwitcher: Bool {
        pipelineState.acceptsNewRun
            && activeRun == nil
            && isHotkeyPaused == false
            && results.isPastingLast == false
    }

    func toggleWorkflowSwitcher() {
        if workflowSwitcherSession != nil {
            dismissWorkflowSwitcher()
            return
        }
        openWorkflowSwitcher()
    }

    func dismissWorkflowSwitcher() {
        guard workflowSwitcherSession != nil else { return }
        workflowSwitcherSession = nil
        workflowSwitcher?.dismiss()
    }

    private func openWorkflowSwitcher() {
        guard canToggleWorkflowSwitcher, let workflowSwitcher else { return }
        let foreground = frontmostApplication(settings.workflowList.appRouting.isEmpty == false)
        let routedWorkflowID = settings.workflowList.routedWorkflowID(for: foreground.bundleID)
        guard let switcherState = WorkflowSwitcherState(
            workflows: settings.workflowList.workflows,
            activeID: settings.activeWorkflow.id,
            routedWorkflowID: routedWorkflowID
        ) else {
            return
        }

        let session = WorkflowSwitcherSession(
            id: UUID(),
            configurationImportGeneration: settings.configurationImportGeneration
        )
        workflowSwitcherSession = session
        let presented = workflowSwitcher.present(switcherState) { [weak self] result in
            self?.handleWorkflowSwitcherResult(result, session: session)
        }
        if presented == false, workflowSwitcherSession == session {
            workflowSwitcherSession = nil
        }
    }

    private func handleWorkflowSwitcherResult(
        _ result: WorkflowSwitcherResult,
        session: WorkflowSwitcherSession
    ) {
        guard workflowSwitcherSession == session else { return }
        workflowSwitcherSession = nil

        switch result {
        case .dismissed:
            break
        case .chosen(let workflowID):
            guard settings.configurationImportGeneration == session.configurationImportGeneration else {
                return
            }
            selectDefaultWorkflow(id: workflowID)
        }
    }
}
