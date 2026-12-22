import Foundation

enum CompetitorMigrationCopy {
    struct Alert: Equatable, Sendable {
        let title: String
        let message: String
    }

    static func scanAlert(foundApps: Int) -> Alert {
        if foundApps == 0 {
            return Alert(
                title: "No supported apps found",
                message: "Syrup found no data from supported apps in their usual folders. Choose a folder or file instead."
            )
        }
        return Alert(
            title: "Found \(count(foundApps, singular: "app", plural: "apps")) to import from",
            message: "Syrup reads the app's data and never changes it."
        )
    }

    static func vocabularyAlert(
        for app: CompetitorApp,
        result: GlossaryImportResult
    ) -> Alert {
        var parts: [String] = []
        if result.addedTerms > 0 {
            parts.append(count(result.addedTerms, singular: "term", plural: "terms") + " added")
        }
        if result.updatedTerms > 0 {
            parts.append(count(result.updatedTerms, singular: "term", plural: "terms") + " updated")
        }
        if result.addedReplacements > 0 {
            parts.append(count(result.addedReplacements, singular: "replacement", plural: "replacements") + " added")
        }
        if parts.isEmpty {
            return Alert(
                title: "Already up to date",
                message: "All vocabulary and replacements found in \(app.displayName) were already in Syrup."
            )
        }
        return Alert(
            title: "Imported from \(app.displayName)",
            message: parts.joined(separator: ", ") + "."
        )
    }

    static func vocabularyErrorAlert(for app: CompetitorApp, error: CompetitorMigrationError) -> Alert {
        switch error {
        case .unreadableSource:
            Alert(
                title: "Could not read \(app.displayName) data",
                message: "Syrup could not read the \(app.displayName) folder or file. If \(app.displayName) is open, quit it and try again."
            )
        case .nothingToImport:
            Alert(
                title: "Nothing to import",
                message: "No vocabulary terms or replacements were found in \(app.displayName)."
            )
        }
    }

    /// Asks before an import removes results that are already in History.
    static func displacementAlert(for app: CompetitorApp, preview: HistoryImportPreview) -> Alert {
        let removed = preview.wouldDisplaceExisting
        let dictations = count(preview.wouldAdd, singular: "dictation", plural: "dictations")
        return Alert(
            title: "Remove \(count(removed, singular: "result", plural: "results")) from History?",
            message: "Importing \(dictations) from \(app.displayName) removes the "
                + (removed == 1 ? "oldest result" : "\(removed) oldest results")
                + " already in History to stay within your limit. This can't be undone."
        )
    }

    static func historyAlert(
        for app: CompetitorApp,
        result: HistoryImportResult,
        persistsHistory: Bool,
        skippedEntries: Int = 0,
        unreadableFiles: Int = 0
    ) -> Alert {
        guard result != HistoryImportResult() else {
            return Alert(
                title: "No history imported",
                message: "History was being changed, so nothing was imported. Try again."
            )
        }

        let title: String
        var sentences: [String]
        if result.added > 0 {
            title = "Imported from \(app.displayName)"
            sentences = [
                "Imported \(count(result.added, singular: "dictation", plural: "dictations")) from \(app.displayName) (text only; audio is never copied)."
            ]
            if result.displacedExisting > 0 {
                sentences.append("Removed \(count(result.displacedExisting, singular: "older result", plural: "older results")) from History to make room.")
            }
            if result.skippedDuplicates > 0 {
                sentences.append("Skipped \(count(result.skippedDuplicates, singular: "duplicate", plural: "duplicates")).")
            }
            if result.trimmedByLimits > 0 {
                sentences.append("Left out \(count(result.trimmedByLimits, singular: "entry", plural: "entries")) that did not fit your history limits.")
            }
        } else if result.trimmedByLimits > 0 {
            title = "No history imported"
            sentences = ["Entries from \(app.displayName) fell outside your current history capacity or retention window."]
        } else {
            title = "Already up to date"
            sentences = ["All text dictations found in \(app.displayName) were already in Syrup History."]
        }
        if skippedEntries > 0 {
            sentences.append("Skipped \(count(skippedEntries, singular: "entry", plural: "entries")) without text or a readable date.")
        }
        if unreadableFiles > 0 {
            sentences.append("\(count(unreadableFiles, singular: "file", plural: "files")) could not be read, so some dictations may be missing.")
        }
        if result.added > 0, persistsHistory == false {
            sentences.append("Keep history across restarts is off, so imported entries stay in memory until Syrup quits.")
        }
        return Alert(title: title, message: sentences.joined(separator: " "))
    }

    static func historyErrorAlert(for app: CompetitorApp, error: CompetitorMigrationError) -> Alert {
        switch error {
        case .unreadableSource:
            Alert(
                title: "Could not read \(app.displayName) data",
                message: "Syrup could not read the \(app.displayName) folder or file. If \(app.displayName) is open, quit it and try again."
            )
        case .nothingToImport:
            Alert(
                title: "No history found",
                message: "No dictations with text and a readable date were found in \(app.displayName)."
            )
        }
    }

    private static func count(_ value: Int, singular: String, plural: String) -> String {
        value == 1 ? "1 \(singular)" : "\(value) \(plural)"
    }
}
