import SwiftUI

/// One history row shared by Home's Recent preview and the History tab.
struct HistoryRowView: View {
    let record: DictationRecord
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let state: AppState
    let now: Date
    var isFresh = false

    @State private var confirmingDelete = false
    @State private var showingPrompt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            if isExpanded {
                expandedDetail
            }
        }
        .padding(.vertical, 2)
        .listRowBackground(isFresh ? Color.accentColor.opacity(0.1) : nil)
        .contextMenu { rowContextMenu }
        .onChange(of: isExpanded) { _, expanded in
            if expanded == false {
                confirmingDelete = false
                showingPrompt = false
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggleExpand) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Hide details" : "Show details")

            if case .failed = record.outcome {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            } else {
                WorkflowTile(style: WorkflowStyle(record), size: 20)
            }

            VStack(alignment: .leading, spacing: 2) {
                collapsedTitle
                    .fontWeight(isFresh ? .medium : .regular)
                Text(HomeSettingsPane.recentDetail(record, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            quickActions
        }
    }

    @ViewBuilder
    private var collapsedTitle: some View {
        if case .failed(let message) = record.outcome {
            Text(message)
                .lineLimit(2)
        } else {
            Text(record.output ?? record.transcript)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var quickActions: some View {
        if case .failed = record.outcome {
            HStack(spacing: 8) {
                if record.canUseTranscriptFallback {
                    Button("Copy Transcript") {
                        state.copyTranscriptFallback(recordID: record.id)
                    }
                }
                if record.canRetry {
                    Menu("Retry") {
                        retryMenuItems
                    }
                    .fixedSize()
                }
            }
            .controlSize(.small)
            .disabled(state.pipelineState.isActive)
        } else if record.canCopyFromHistory {
            Button {
                state.copyHistoryRecord(recordID: record.id)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy result")
            .accessibilityLabel("Copy result")
            .disabled(state.pipelineState.isActive)
        }
    }

    private var expandedDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let copyableOutput = record.copyableOutput {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(isFailedRevision ? "Previous result" : "Output")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(isFailedRevision ? "Copy Previous Result" : "Copy Output") {
                            state.copyHistoryOutput(recordID: record.id)
                        }
                        .controlSize(.small)
                        .disabled(state.pipelineState.isActive)
                    }
                    Text(copyableOutput)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let copyableTranscript = record.copyableTranscript {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(isRevision ? "Spoken adjustment" : "Raw transcript")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if record.canUseTranscriptFallback {
                            Button("Copy Transcript Instead") {
                                state.copyTranscriptFallback(recordID: record.id)
                            }
                            .controlSize(.small)
                            .disabled(state.pipelineState.isActive)
                        }
                        Button("Copy Transcript") {
                            state.copyHistoryTranscript(recordID: record.id)
                        }
                        .controlSize(.small)
                        .disabled(state.pipelineState.isActive)
                    }
                    Text(copyableTranscript)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let inspectablePrompt = record.inspectablePrompt {
                DisclosureGroup(isExpanded: $showingPrompt) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if record.promptOmittedSelectionContext {
                                Text("Captured selection context was omitted and is never saved.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Copy prompt") {
                                state.copyHistoryPrompt(recordID: record.id)
                            }
                            .controlSize(.small)
                            .disabled(state.pipelineState.isActive)
                        }
                        Text(inspectablePrompt)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Prompt sent")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            Text(expandedMetadata)
                .font(.caption)
                .foregroundStyle(.secondary)

            actionsBar
        }
        .padding(.leading, 24)
        .padding(.top, 2)
    }

    private var actionsBar: some View {
        HStack(spacing: 10) {
            if canRunAgain {
                Menu("Run again with workflow…") {
                    runAgainMenuItems
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(state.pipelineState.isActive || state.history.isChangingPersistence)
            }
            Spacer()
            if confirmingDelete {
                HStack(spacing: 8) {
                    Text("Delete this result?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Delete", role: .destructive) {
                        confirmingDelete = false
                        state.removeHistoryRecord(id: record.id)
                    }
                    Button("Cancel") {
                        confirmingDelete = false
                    }
                }
                .controlSize(.small)
                .disabled(state.pipelineState.isActive || state.history.isChangingPersistence)
            } else {
                Button("Delete", role: .destructive) {
                    confirmingDelete = true
                }
                .controlSize(.small)
                .disabled(state.pipelineState.isActive || state.history.isChangingPersistence)
            }
        }
    }

    @ViewBuilder
    private var retryMenuItems: some View {
        if state.settings.canRetryWithOriginalProvider(for: record) {
            Button("Retry \(record.transformation.displayName)") {
                state.retryFromSettings(recordID: record.id)
            }
        }
        ForEach(state.settings.retryTargets(for: record)) { target in
            Button("Use \(target.label)") {
                state.retryFromSettings(
                    recordID: record.id,
                    using: target.provider,
                    openAIProfileID: target.openAIProfileID
                )
            }
        }
    }

    @ViewBuilder
    private var rowContextMenu: some View {
        if record.copyableOutput != nil {
            Button(isFailedRevision ? "Copy Previous Result" : "Copy Output") {
                state.copyHistoryOutput(recordID: record.id)
            }
            .disabled(state.pipelineState.isActive)
        }
        if record.copyableTranscript != nil {
            Button("Copy Transcript") {
                state.copyHistoryTranscript(recordID: record.id)
            }
            .disabled(state.pipelineState.isActive)
        }
        if record.inspectablePrompt != nil {
            Button("Copy Prompt") {
                state.copyHistoryPrompt(recordID: record.id)
            }
            .disabled(state.pipelineState.isActive)
        }
        if record.canUseTranscriptFallback {
            Button("Copy Transcript Instead") {
                state.copyTranscriptFallback(recordID: record.id)
            }
            .disabled(state.pipelineState.isActive)
        }
        if record.canRetry {
            Menu("Retry") {
                retryMenuItems
            }
            .disabled(state.pipelineState.isActive)
        }
        if canRunAgain {
            Menu("Run again with workflow…") {
                runAgainMenuItems
            }
            .disabled(state.pipelineState.isActive || state.history.isChangingPersistence)
        }
        Divider()
        Button("Delete", role: .destructive) {
            state.removeHistoryRecord(id: record.id)
        }
        .disabled(state.pipelineState.isActive || state.history.isChangingPersistence)
    }

    @ViewBuilder
    private var runAgainMenuItems: some View {
        ForEach(eligibleReprocessWorkflows) { workflow in
            Button(workflow.name) {
                state.runAgain(recordID: record.id, workflowID: workflow.id)
            }
        }
    }

    private var eligibleReprocessWorkflows: [Workflow] {
        state.settings.workflowList.workflows.filter(\.acceptsStoredTranscript)
    }

    private var canRunAgain: Bool {
        record.reprocessableTranscript != nil && eligibleReprocessWorkflows.isEmpty == false
    }

    private var isRevision: Bool {
        if case .revision = record.transformation { true } else { false }
    }

    private var isFailedRevision: Bool {
        if case .failed = record.outcome, isRevision { true } else { false }
    }

    private var expandedMetadata: String {
        var parts = [
            record.transformation.displayName,
            record.finishedAt.formatted(date: .abbreviated, time: .shortened),
        ]
        if let provider = record.provider {
            if provider == .openAICompatible,
               let profileID = record.openAIProfileID,
               let profile = state.settings.providerProfileList.profile(id: profileID) {
                parts.append(profile.displayName)
            } else {
                parts.append(provider.displayName)
            }
        } else if record.isTranscribeOnly {
            parts.append("on this Mac")
        }
        if let duration = record.duration {
            parts.append(HomeStatus.durationLabel(duration))
        }
        return parts.joined(separator: " · ")
    }
}
