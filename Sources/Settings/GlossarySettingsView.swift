import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct GlossaryExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    static let writableContentTypes: [UTType] = [.json]

    let glossary: GlossaryList
    let replacements: [Correction]

    init(glossary: GlossaryList, replacements: [Correction] = []) {
        self.glossary = glossary
        self.replacements = replacements
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        glossary = GlossaryList(version: decoded.version, terms: decoded.terms)
        replacements = decoded.replacements ?? []
    }

    func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Payload(
            version: glossary.version,
            terms: glossary.terms,
            replacements: replacements
        ))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try encodedData())
    }

    private struct Payload: Codable {
        let version: Int
        let terms: [GlossaryTerm]
        let replacements: [Correction]?
    }
}

struct GlossarySettingsView: View {
    @Bindable var settings: AppSettings
    @Bindable var navigation: SettingsNavigation
    @Environment(MishearingSuggestionModel.self) private var suggestions
    @State private var selectedTermID: UUID?
    @State private var termDrafts: [UUID: String] = [:]
    @State private var mishearingDrafts: [UUID: String] = [:]
    @State private var newMishearingsDraft = ""
    @State private var isExportingGlossary = false
    @State private var isImportingGlossary = false
    @State private var detectedCompetitorApps: [DetectedCompetitorApp] = []
    @State private var competitorPickerApp: CompetitorApp?
    @State private var isImportingFromApp = false
    @State private var importAlert: GlossaryImportCopy.Alert?
    @State private var searchText = ""
    @FocusState private var isNewTermFocused: Bool

    var body: some View {
        Form {
            if settings.glossaryList.terms.isEmpty {
                emptyStateSection
            } else {
                termsSection
                MishearingCheckSection(
                    suggestions: suggestions,
                    settings: settings,
                    navigation: navigation,
                    onAccept: acceptSuggestion
                )
            }

            replacementsSection

            if settings.glossaryProposals.proposals.isEmpty == false {
                suggestionsSection
            }

            builtInVocabularySection
        }
        .formStyle(.grouped)
        .fileExporter(
            isPresented: $isExportingGlossary,
            document: GlossaryExportDocument(
                glossary: settings.glossaryList,
                replacements: settings.replacementList.replacements
            ),
            contentType: .json,
            defaultFilename: "syrup-glossary",
            onCompletion: { _ in }
        )
        .background {
            Color.clear
                .fileImporter(
                    isPresented: $isImportingGlossary,
                    allowedContentTypes: [.json, .commaSeparatedText, .tabSeparatedText, .plainText],
                    onCompletion: handleImportCompletion
                )
        }
        .background {
            Color.clear
                .fileImporter(
                    isPresented: Binding(
                        get: { competitorPickerApp != nil },
                        set: { if $0 == false { competitorPickerApp = nil } }
                    ),
                    allowedContentTypes: [.folder, .json, .database, .data, .commaSeparatedText],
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
            synchronizeDrafts()
            refreshDetectedCompetitors()
        }
        .onChange(of: settings.glossaryList) { _, _ in
            synchronizeDrafts()
        }
        .onChange(of: settings.configurationImportGeneration) { _, _ in
            selectedTermID = nil
            termDrafts.removeAll()
            mishearingDrafts.removeAll()
            newMishearingsDraft = ""
            searchText = ""
            synchronizeDrafts()
        }
        .task(id: navigation.glossaryFocusRequest) {
            await Task.yield()
            isNewTermFocused = true
        }
    }

    private var emptyStateSection: some View {
        Section {
            VStack(spacing: 6) {
                Image(systemName: "text.book.closed")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                Text("Teach Syrup your words")
                    .font(.headline)
                Text("Add names, brands, and technical terms that dictation gets wrong, like “Kubernetes” or a coworker’s name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                HStack(spacing: 8) {
                    Button("Add Your First Term") {
                        isNewTermFocused = true
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Import Glossary…") {
                        isImportingGlossary = true
                    }
                    .buttonStyle(.bordered)

                    Menu("Import from App") {
                        competitorImportMenuItems
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()
                    .disabled(isImportingFromApp)
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)

            addTermRow
        }
    }

    private var termsSection: some View {
        Section {
            Table(filteredTerms, selection: $selectedTermID) {
                TableColumn("Spelling") { term in
                    VStack(alignment: .leading) {
                        TextField("Term", text: termBinding(for: term), prompt: Text("Term"))
                            .labelsHidden()
                        if let message = validationMessage(for: term.id) {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                TableColumn("Sounds like") { term in
                    HStack(spacing: 6) {
                        TextField(
                            "Sounds like",
                            text: mishearingsBinding(for: term),
                            prompt: Text("e.g. cuber netties")
                        )
                        .labelsHidden()
                        MishearingTermStatus(suggestions: suggestions, termID: term.id)
                    }
                }

                TableColumn("") { term in
                    MishearingCheckButton(suggestions: suggestions, term: term)
                }
                .width(20)

                TableColumn("") { term in
                    Button {
                        deleteTerm(id: term.id)
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Delete “\(term.term)”")
                }
                .width(24)
            }
            .frame(height: min(CGFloat(filteredTerms.count) * 28 + 32, 300))

            addTermRow
        } header: {
            HStack(spacing: 8) {
                Text("Terms")
                Text(termCountCaption)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                Spacer()
                TextField("Search", text: $searchText, prompt: Text("Search"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .accessibilityLabel("Search terms")
                glossaryImportExportMenu
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Exact spellings go to speech recognition and your AI provider. Transcribe and downloaded speech models also replace non-everyday Sounds like forms directly.")

                if settings.glossaryList.terms.count > GlossaryList.maximumUsedTerms {
                    Label(
                        "Only the first \(GlossaryList.maximumUsedTerms) terms are sent — trim the list.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                }
            }
        }
    }

    private var glossaryImportExportMenu: some View {
        Menu {
            Button("Import Glossary…") {
                isImportingGlossary = true
            }
            Menu("Import from Another App") {
                competitorImportMenuItems
            }
            .disabled(isImportingFromApp)
            Divider()
            Button("Export Glossary…") {
                isExportingGlossary = true
            }
            .disabled(settings.glossaryList.terms.isEmpty && settings.replacementList.replacements.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    @ViewBuilder
    private var competitorImportMenuItems: some View {
        if detectedCompetitorApps.isEmpty == false {
            Section("Detected on This Mac") {
                ForEach(detectedCompetitorApps) { detected in
                    Button("Import from \(detected.app.displayName)") {
                        importVocabulary(from: detected.app, url: detected.rootURL)
                    }
                }
            }
            Divider()
        }
        Section("Choose Folder or File…") {
            ForEach(CompetitorApp.allCases) { app in
                Button("\(app.displayName)…") {
                    competitorPickerApp = app
                }
            }
        }
    }

    private var replacementsSection: some View {
        Section {
            if settings.replacementList.replacements.isEmpty == false {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Heard")
                        Color.clear.frame(width: 12, height: 1)
                        Text("Replace with")
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    ForEach(settings.replacementList.replacements.indices, id: \.self) { index in
                        GridRow {
                            TextField("Heard", text: replacementBinding(index, \.heard))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            TextField("Replace with", text: replacementBinding(index, \.replacement))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Button {
                                if settings.replacementList.replacements.indices.contains(index) {
                                    settings.replacementList.replacements.remove(at: index)
                                }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove replacement")
                            .accessibilityLabel("Remove replacement")
                        }
                    }
                }
            }

            Button("Add Replacement") {
                settings.replacementList.replacements.append(Correction(heard: "", replacement: ""))
            }
            .buttonStyle(.link)
        } header: {
            HStack(spacing: 8) {
                Text("Replacements")
                if settings.replacementList.replacements.isEmpty == false {
                    Text(replacementCountCaption)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                Spacer()
                if settings.glossaryList.terms.isEmpty {
                    glossaryImportExportMenu
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Always replaces these words across every voice workflow, after each workflow's own Corrections.")

                if settings.replacementList.replacements.count > ReplacementList.maximumUsed {
                    Label(
                        "Only the first \(ReplacementList.maximumUsed) replacements are applied — trim the list.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                }
            }
        }
    }

    private var addTermRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("New term", text: $navigation.glossaryDraftTerm, prompt: Text("New term"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .focused($isNewTermFocused)
                    .onSubmit(addTerm)

                TextField(
                    "Sounds like",
                    text: $newMishearingsDraft,
                    prompt: Text("Sounds like, separated by commas (optional)")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit(addTerm)

                Button("Add", systemImage: "plus", action: addTerm)
                    .disabled(canAddTerm == false)
            }

            if let message = newTermValidationMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var builtInVocabularySection: some View {
        Section("Built-in vocabulary") {
            LabeledContent {
                Toggle("Common tech terms", isOn: $settings.includeCommonTechTerms)
                    .labelsHidden()
            } label: {
                Text("Common tech terms")
                Text("Words like “deploy” and “pull request”. Your terms come first.")
            }
        }
    }

    private var suggestionsSection: some View {
        Section("Suggested from your recordings") {
            ForEach(settings.glossaryProposals.proposals) { proposal in
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Add") {
                            addProposalToGlossary(proposal)
                        }
                        .accessibilityLabel("Add \(proposal.term) to glossary")

                        Button("Dismiss") {
                            settings.dismissGlossaryProposal(id: proposal.id)
                        }
                        .accessibilityLabel("Dismiss \(proposal.term) suggestion")
                    }
                } label: {
                    Text(proposal.term)
                    Text("Heard as “\(proposal.mishearings.joined(separator: ", "))”")
                }
            }
        }
    }

    // MARK: - System voice check

    /// Everyday words can make the AI rewrite ordinary sentences, so they ask first.
    private func acceptSuggestion(_ form: String, for term: GlossaryTerm) {
        if case .results(let result) = suggestions.state(for: term.id), result.isEveryday(form),
           confirmEverydayHint(form: form, term: term.term) == false {
            return
        }
        guard suggestions.accept(form, for: term.id),
              let updated = settings.glossaryList.terms.first(where: { $0.id == term.id }) else { return }
        // The field shows its draft, so show the added hint there too.
        mishearingDrafts[term.id] = updated.mishearings.joined(separator: ", ")
    }

    private func addProposalToGlossary(_ proposal: GlossaryProposal) {
        settings.addGlossaryTerm(GlossaryTerm(
            term: proposal.term,
            mishearings: proposal.mishearings
        ))
        settings.removeGlossaryProposal(id: proposal.id)
    }

    private var filteredTerms: [GlossaryTerm] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard query.isEmpty == false else { return settings.glossaryList.terms }
        return settings.glossaryList.terms.filter { term in
            term.term.localizedCaseInsensitiveContains(query)
                || term.mishearings.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var canAddTerm: Bool {
        settings.glossaryList.validation(for: navigation.glossaryDraftTerm) == .valid
    }

    private var newTermValidationMessage: String? {
        guard navigation.glossaryDraftTerm.isEmpty == false else {
            return nil
        }
        return Self.message(for: settings.glossaryList.validation(for: navigation.glossaryDraftTerm))
    }

    private var termCountCaption: String {
        let count = settings.glossaryList.terms.count
        return count == 1 ? "1 term" : "\(count) terms"
    }

    private var replacementCountCaption: String {
        let count = settings.replacementList.replacements.count
        return count == 1 ? "1 replacement" : "\(count) replacements"
    }

    private func replacementBinding(
        _ index: Int,
        _ keyPath: WritableKeyPath<Correction, String>
    ) -> Binding<String> {
        Binding {
            settings.replacementList.replacements.indices.contains(index)
                ? settings.replacementList.replacements[index][keyPath: keyPath]
                : ""
        } set: { value in
            guard settings.replacementList.replacements.indices.contains(index) else { return }
            settings.replacementList.replacements[index][keyPath: keyPath] = value
        }
    }

    private func handleImportCompletion(_ result: Result<URL, any Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled {
                return
            }
            importAlert = GlossaryImportCopy.alert(for: .unreadableFile)
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let summary = try settings.importGlossary(from: url)
                termDrafts.removeAll()
                mishearingDrafts.removeAll()
                synchronizeDrafts()
                importAlert = GlossaryImportCopy.alert(for: summary)
            } catch let error as GlossaryImportError {
                importAlert = GlossaryImportCopy.alert(for: error)
            } catch {
                importAlert = GlossaryImportCopy.alert(for: .unreadableFile)
            }
        }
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
            let alert = CompetitorMigrationCopy.vocabularyErrorAlert(for: app, error: .unreadableSource)
            importAlert = GlossaryImportCopy.Alert(title: alert.title, message: alert.message)
        case .success(let url):
            importVocabulary(from: app, url: url)
        }
    }

    private func importVocabulary(from app: CompetitorApp, url: URL) {
        isImportingFromApp = true
        Task { @MainActor in
            defer { isImportingFromApp = false }
            let result = await Task.detached(priority: .userInitiated) { () -> Result<GlossaryImport.Payload, Error> in
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    return .success(try CompetitorMigrationImporter.importVocabulary(from: app, at: url))
                } catch {
                    return .failure(error)
                }
            }.value

            switch result {
            case .success(let payload):
                do {
                    let summary = try settings.applyGlossaryImport(payload)
                    termDrafts.removeAll()
                    mishearingDrafts.removeAll()
                    synchronizeDrafts()
                    let alert = CompetitorMigrationCopy.vocabularyAlert(for: app, result: summary)
                    importAlert = GlossaryImportCopy.Alert(title: alert.title, message: alert.message)
                } catch let error as GlossaryImportError {
                    importAlert = GlossaryImportCopy.alert(for: error)
                } catch {
                    let alert = CompetitorMigrationCopy.vocabularyErrorAlert(for: app, error: .unreadableSource)
                    importAlert = GlossaryImportCopy.Alert(title: alert.title, message: alert.message)
                }
            case .failure(let error):
                if let migrationError = error as? CompetitorMigrationError {
                    let alert = CompetitorMigrationCopy.vocabularyErrorAlert(for: app, error: migrationError)
                    importAlert = GlossaryImportCopy.Alert(title: alert.title, message: alert.message)
                } else if let glossaryError = error as? GlossaryImportError {
                    importAlert = GlossaryImportCopy.alert(for: glossaryError)
                } else {
                    let alert = CompetitorMigrationCopy.vocabularyErrorAlert(for: app, error: .unreadableSource)
                    importAlert = GlossaryImportCopy.Alert(title: alert.title, message: alert.message)
                }
            }
        }
    }

    private func termBinding(for term: GlossaryTerm) -> Binding<String> {
        Binding {
            termDrafts[term.id] ?? term.term
        } set: { value in
            termDrafts[term.id] = value
            persistDraft(for: term.id)
        }
    }

    private func mishearingsBinding(for term: GlossaryTerm) -> Binding<String> {
        Binding {
            mishearingDrafts[term.id] ?? term.mishearings.joined(separator: ", ")
        } set: { value in
            mishearingDrafts[term.id] = value
            persistDraft(for: term.id)
        }
    }

    private func validationMessage(for id: UUID) -> String? {
        guard let draft = termDrafts[id] else { return nil }
        return Self.message(for: settings.glossaryList.validation(for: draft, excluding: id))
    }

    private func persistDraft(for id: UUID) {
        guard validationMessage(for: id) == nil,
              let term = termDrafts[id] else {
            return
        }

        settings.updateGlossaryTerm(
            id: id,
            term: term,
            mishearings: Self.parseMishearings(mishearingDrafts[id] ?? "")
        )
    }

    private func addTerm() {
        guard canAddTerm else { return }

        let glossaryTerm = GlossaryTerm(
            term: navigation.glossaryDraftTerm,
            mishearings: Self.parseMishearings(newMishearingsDraft)
        )
        guard settings.addGlossaryTerm(glossaryTerm) else { return }

        selectedTermID = glossaryTerm.id
        navigation.glossaryDraftTerm = ""
        newMishearingsDraft = ""
        isNewTermFocused = true
    }

    private func deleteTerm(id: UUID) {
        settings.deleteGlossaryTerm(id: id)
        termDrafts[id] = nil
        mishearingDrafts[id] = nil
        if selectedTermID == id {
            selectedTermID = nil
        }
    }

    private func synchronizeDrafts() {
        let termIDs = Set(settings.glossaryList.terms.map(\.id))
        termDrafts = termDrafts.filter { termIDs.contains($0.key) }
        mishearingDrafts = mishearingDrafts.filter { termIDs.contains($0.key) }

        for term in settings.glossaryList.terms {
            termDrafts[term.id] = termDrafts[term.id] ?? term.term
            mishearingDrafts[term.id] = mishearingDrafts[term.id]
                ?? term.mishearings.joined(separator: ", ")
        }
    }

    private static func parseMishearings(_ value: String) -> [String] {
        value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    }

    private static func message(for validation: GlossaryList.Validation) -> String? {
        switch validation {
        case .valid:
            nil
        case .empty:
            "Term is required."
        case .duplicate:
            "A term with this spelling already exists."
        }
    }
}
