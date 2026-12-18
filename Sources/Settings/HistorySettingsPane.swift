import Foundation
import SwiftUI

struct HistorySettingsPane: View {
    @Bindable var state: AppState
    @Bindable var navigation: SettingsNavigation
    @State private var query = ""
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var calendarDayReference = Date.now

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            if let message = state.history.persistenceError {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            Divider()
            content
            Divider()
            footer
        }
        .onAppear {
            calendarDayReference = .now
            state.history.prune()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            calendarDayReference = .now
            state.history.prune()
        }
        .onChange(of: state.history.records.map(\.id)) { _, ids in
            expandedRecordIDs.formIntersection(ids)
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search history…", text: $query)
                    .textFieldStyle(.plain)
                if query.isEmpty == false {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))

            if state.history.records.isEmpty == false {
                Button("Clear History…", action: clearHistory)
                    .disabled(state.history.isChangingPersistence)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        let filtered = HistoryBrowser.filter(state.history.records, query: query)
        if state.history.records.isEmpty {
            ContentUnavailableView {
                Label("No history yet", systemImage: "clock")
            } description: {
                Text(
                    state.settings.persistHistory
                        ? "Your results appear here and stay on this Mac."
                        : "Your results appear here and stay in memory until Syrup quits."
                )
            } actions: {
                Button(state.settings.persistHistory ? "History Settings…" : "Keep History Across Restarts…") {
                    navigation.selectedTab = .privacy
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filtered.isEmpty {
            ContentUnavailableView {
                Label("No matching results", systemImage: "magnifyingglass")
            } description: {
                Text("Try a different word or clear your search.")
            } actions: {
                Button("Clear Search") {
                    query = ""
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let groupedDays = HistoryBrowser.days(filtered, calendar: .current)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                List {
                    ForEach(groupedDays) { group in
                        Section(
                            HistoryBrowser.title(
                                for: group.day,
                                now: calendarDayReference,
                                calendar: .current,
                                locale: .current
                            )
                        ) {
                            ForEach(group.records) { record in
                                HistoryRowView(
                                    record: record,
                                    isExpanded: expandedRecordIDs.contains(record.id),
                                    onToggleExpand: { toggleExpanded(record.id) },
                                    state: state,
                                    now: context.date
                                )
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text(state.settings.persistHistory ? "History is kept on this Mac." : "History stays in memory until Syrup quits.")
                .foregroundStyle(.secondary)
            Button(state.settings.persistHistory ? "Change…" : "Keep it across restarts…") {
                navigation.selectedTab = .privacy
            }
            .buttonStyle(.link)
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func toggleExpanded(_ id: UUID) {
        if expandedRecordIDs.contains(id) {
            expandedRecordIDs.remove(id)
        } else {
            expandedRecordIDs.insert(id)
        }
    }

    private func clearHistory() {
        let count = state.history.records.count
        guard confirmDestructiveAction(
            message: count == 1 ? "Clear 1 result from History?" : "Clear \(count) results from History?",
            detail: "This can't be undone.",
            confirmTitle: "Clear History"
        ) else { return }
        Task { await state.history.clear() }
    }
}
