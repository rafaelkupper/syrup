import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct HistorySettingsPane: View {
    @Bindable var state: AppState
    @Bindable var navigation: SettingsNavigation
    @State private var query = ""
    @State private var searchIndex = HistorySearchIndex()
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var calendarDayReference = Date.now
    @State private var detectedCompetitorApps: [DetectedCompetitorApp] = []
    @State private var competitorPickerApp: CompetitorApp?
    @State private var isImportingHistory = false
    @State private var importAlert: CompetitorMigrationCopy.Alert?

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
                .fileImporter(
                    isPresented: Binding(
                        get: { competitorPickerApp != nil },
                        set: { if $0 == false { competitorPickerApp = nil } }
                    ),
                    allowedContentTypes: [.folder, .json, .database, .data],
                    onCompletion: handleCompetitorPickerCompletion
                )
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
            refreshDetectedCompetitors()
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
            .disabled(isImportingHistory || state.history.isChangingPersistence)

            if state.history.records.isEmpty == false {
                Button("Clear History…", action: clearHistory)
                    .disabled(state.history.isChangingPersistence)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var competitorImportMenuItems: some View {
        if detectedCompetitorApps.isEmpty == false {
            Section("Detected on This Mac (Text Only)") {
                ForEach(detectedCompetitorApps) { detected in
                    Button("Import from \(detected.app.displayName)") {
                        importHistory(from: detected.app, url: detected.rootURL)
                    }
                }
            }
            Divider()
        }
        Section("Choose Folder or Database…") {
            ForEach(CompetitorApp.allCases) { app in
                Button("\(app.displayName)…") {
                    competitorPickerApp = app
                }
            }
        }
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
                    .disabled(isImportingHistory || state.history.isChangingPersistence)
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

    private func refreshDetectedCompetitors() {
        Task { @MainActor in
            let detected = await Task.detached(priority: .utility) {
                CompetitorApp.detectInstalled()
            }.value
            detectedCompetitorApps = detected
        }
    }

    private func handleCompetitorPickerCompletion(_ result: Result<URL, any Error>) {
        guard let app = competitorPickerApp else { return }
        competitorPickerApp = nil
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled {
                return
            }
            importAlert = CompetitorMigrationCopy.historyErrorAlert(for: app, error: .unreadableSource)
        case .success(let url):
            importHistory(from: app, url: url)
        }
    }

    private func importHistory(from app: CompetitorApp, url: URL) {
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
                let summary = state.history.importRecords(payload.records)
                importAlert = CompetitorMigrationCopy.historyAlert(
                    for: app,
                    result: summary,
                    persistsHistory: state.settings.persistHistory
                )
            case .failure(let error):
                importAlert = CompetitorMigrationCopy.historyErrorAlert(for: app, error: error)
            }
        }
    }
}
