import Observation
import SwiftUI

@MainActor
@Observable
final class WorkflowSwitcherModel {
    var state: WorkflowSwitcherState
    @ObservationIgnored var onChoose: (@MainActor (UUID) -> Void)?

    init(state: WorkflowSwitcherState) {
        self.state = state
    }
}

/// Floating non-activating keyboard workflow switcher card.
/// Contains no text field so `isTypingInSyrup()` always stays false.
struct WorkflowSwitcherView: View {
    let model: WorkflowSwitcherModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
                .overlay(Color.white.opacity(0.08))
            rowList
            if let routeNote = model.state.routeNote {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                routeBanner(routeNote)
            }
            Divider()
                .overlay(Color.white.opacity(0.08))
            footer
        }
        .frame(width: WorkflowSwitcherLayout.panelWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var header: some View {
        HStack {
            Text("Switch default workflow")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: WorkflowSwitcherLayout.headerHeight)
    }

    private var rowList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: model.state.rows.count > WorkflowSwitcherLayout.maxVisibleRows) {
                LazyVStack(spacing: WorkflowSwitcherLayout.rowSpacing) {
                    ForEach(model.state.rows) { row in
                        rowButton(row)
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, WorkflowSwitcherLayout.listVerticalPadding)
            }
            .frame(height: WorkflowSwitcherLayout.listHeight(rowCount: model.state.rows.count))
            .onAppear {
                proxy.scrollTo(model.state.highlightedWorkflowID)
            }
            .onChange(of: model.state.highlightedWorkflowID) { _, id in
                proxy.scrollTo(id)
            }
        }
    }

    private func rowButton(_ row: WorkflowSwitcherRow) -> some View {
        let isHighlighted = row.id == model.state.highlightedWorkflowID
        return Button {
            model.onChoose?(row.id)
        } label: {
            HStack(spacing: 10) {
                ordinalBadge(row.ordinal, isHighlighted: isHighlighted)
                WorkflowTile(style: WorkflowStyle(row.kind), size: 24)
                Text(row.name)
                    .font(.system(size: 13.5, weight: isHighlighted ? .semibold : .medium))
                    .foregroundStyle(isHighlighted ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                inputPill(row.input, isHighlighted: isHighlighted)
                if row.isRoutedAppWorkflow {
                    routedBadge(isHighlighted: isHighlighted)
                }
                Spacer(minLength: 8)
                if row.isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(isHighlighted ? Color.white : Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: WorkflowSwitcherLayout.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? Color.accentColor : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: row))
    }

    private func ordinalBadge(_ ordinal: Int?, isHighlighted: Bool) -> some View {
        Group {
            if let ordinal {
                Text("\(ordinal)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isHighlighted ? Color.white.opacity(0.9) : Color.secondary)
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isHighlighted ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                    )
            } else {
                Color.clear
                    .frame(width: 20, height: 20)
            }
        }
        .accessibilityHidden(true)
    }

    private func inputPill(_ input: WorkflowInput, isHighlighted: Bool) -> some View {
        Text(input == .voice ? "Voice" : "Selected text")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(isHighlighted ? Color.white.opacity(0.92) : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(isHighlighted ? Color.white.opacity(0.2) : Color.primary.opacity(0.07))
            )
    }

    private func routedBadge(isHighlighted: Bool) -> some View {
        Text("App route")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(isHighlighted ? Color.white : Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(isHighlighted ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.14))
            )
    }

    private func routeBanner(_ note: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(note)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: WorkflowSwitcherLayout.routeBannerHeight)
    }

    private var footer: some View {
        HStack {
            Text("↑ ↓ Move   1–9 Choose   Return Choose   Esc Close")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: WorkflowSwitcherLayout.footerHeight)
    }

    private func accessibilityLabel(for row: WorkflowSwitcherRow) -> String {
        var parts = [row.name, row.input == .voice ? "Voice" : "Selected text"]
        if let ordinal = row.ordinal {
            parts.append("shortcut \(ordinal)")
        }
        if row.isRoutedAppWorkflow {
            parts.append("App route")
        }
        if row.isActive {
            parts.append("Current default")
        }
        return parts.joined(separator: ", ")
    }
}
