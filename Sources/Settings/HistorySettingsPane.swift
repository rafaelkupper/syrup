import Foundation
import SwiftUI

struct HistorySettingsPane: View {
    /// An import that only fits if results already in History go.
    private struct ImportNeedingRoom {
        let payload: CompetitorHistoryImportPayload
        let preview: HistoryImportPreview

        var alert: CompetitorMigrationCopy.Alert {
            CompetitorMigrationCopy.displacementAlert(for: payload.app, preview: preview)
        }
    }

    @Bindable var state: AppState
    @Bindable var navigation: SettingsNavigation
    @State private var query = ""
    @State private var searchIndex = HistorySearchIndex()
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var calendarDayReference = Date.now
    @State private var competitorImport: CompetitorImportStarter
    @State private var isImportingHistory = false
    @State private var importNeedingRoom: ImportNeedingRoom?
    @State private var importAlert: CompetitorMigrationCopy.Alert?

    init(
        state: AppState,
        navigation: SettingsNavigation,
        competitorImport: CompetitorImportStarter = CompetitorImportStarter()
    ) {
        self.state = state
        self.navigation = navigation
        _competitorImport = State(initialValue: competitorImport)
    }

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
        .background {
            Color.clear
                .competitorImportDialogs(
                    competitorImport,
                    allowedContentTypes: [.folder, .json, .database, .data],
                    onPick: importHistory
                )
        }
        .background {
            Color.clear
                .alert(
                    importNeedingRoom?.alert.title ?? "",
                    isPresented: Binding(
                        get: { importNeedingRoom != nil },
                        set: { if $0 == false { importNeedingRoom = nil } }
                    ),
                    presenting: importNeedingRoom
                ) { pending in
                    Button("Remove and Import", role: .destructive) {
                        addToHistory(pending.payload, displacingAtMost: pending.preview.wouldDisplaceExisting)
                    }
                    if pending.preview.wouldFitWithoutDisplacing > 0 {
                        Button("Import \(pending.preview.wouldFitWithoutDisplacing) Without Removing") {
                            addToHistory(pending.payload, displacingAtMost: 0)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { pending in
                    Text(pending.alert.message)
                }
        }
        .alert(
            importAlert?.title ?? "",
            isPresented: Binding(
                get: { importAlert != nil },
                set: { if $0 == false { importAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                importAlert = nil
            }
        } message: {
            Text(importAlert?.message ?? "")
        }
        .onAppear {
            calendarDayReference = .now
            state.history.prune()
        }
        .onDisappear {
            searchIndex.removeAll()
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

            Menu("Import…") {
                competitorImportMenuItems
            }
            .fixedSize()
            .disabled(isImportDisabled)

            if state.history.records.isEmpty == false || state.history.holdsUnreadableHistory {
                Button("Clear History…", action: clearHistory)
                    .disabled(state.history.isChangingPersistence)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var competitorImportMenuItems: some View {
        CompetitorImportMenuItems(starter: competitorImport, chooseTitle: "Choose Folder or Database…")
    }

    private var isImportDisabled: Bool {
        isImportingHistory || competitorImport.isScanning || state.history.isChangingPersistence
    }

    @ViewBuilder
    private var content: some View {
        let filtered = HistoryBrowser.filter(state.history.records, query: query, index: searchIndex)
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
                HStack(spacing: 8) {
                    Button(state.settings.persistHistory ? "History Settings…" : "Keep History Across Restarts…") {
                        navigation.selectedTab = .privacy
                    }
                    Menu("Import from App") {
                        competitorImportMenuItems
                    }
                    .fixedSize()
                    .disabled(isImportDisabled)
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
        let message = switch state.history.records.count {
        case 0: "Clear History?"
        case 1: "Clear 1 result from History?"
        case let count: "Clear \(count) results from History?"
        }
        guard confirmDestructiveAction(
            message: message,
            detail: state.history.holdsUnreadableHistory
                ? "This also deletes saved history that this version of Syrup can't read. This can't be undone."
                : "This can't be undone.",
            confirmTitle: "Clear History"
        ) else { return }
        Task { await state.history.clear() }
    }

    private func importHistory(from app: CompetitorApp, url: URL?) {
        guard let url else {
            importAlert = CompetitorMigrationCopy.historyErrorAlert(for: app, error: .unreadableSource)
            return
        }
        isImportingHistory = true
        Task { @MainActor in
            defer { isImportingHistory = false }
            let result = await Task.detached(priority: .userInitiated) { () -> Result<CompetitorHistoryImportPayload, CompetitorMigrationError> in
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    return .success(try CompetitorMigrationImporter.importHistory(from: app, at: url))
                } catch let error as CompetitorMigrationError {
                    return .failure(error)
                } catch {
                    return .failure(.unreadableSource)
                }
            }.value

            switch result {
            case .success(let payload):
                let preview = state.history.previewImport(payload.records)
                if preview.wouldDisplaceExisting > 0 {
                    importNeedingRoom = ImportNeedingRoom(payload: payload, preview: preview)
                } else {
                    addToHistory(payload, displacingAtMost: 0)
                }
            case .failure(let error):
                importAlert = CompetitorMigrationCopy.historyErrorAlert(for: app, error: error)
            }
        }
    }

    private func addToHistory(_ payload: CompetitorHistoryImportPayload, displacingAtMost allowance: Int) {
        importAlert = CompetitorMigrationCopy.historyAlert(
            for: payload.app,
            result: state.history.importRecords(payload.records, displacingAtMost: allowance),
            persistsHistory: state.settings.persistHistory,
            skippedEntries: payload.skippedEntries,
            unreadableFiles: payload.unreadableFiles
        )
    }
}
