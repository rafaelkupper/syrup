import Foundation

enum CompetitorMigrationCopy {
    struct Alert: Equatable, Sendable {
        let title: String
        let message: String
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
                message: "Syrup could not open the selected \(app.displayName) folder or file."
            )
        case .nothingToImport:
            Alert(
                title: "Nothing to import",
                message: "No vocabulary terms or replacements were found in \(app.displayName)."
            )
        }
    }

    static func historyAlert(
        for app: CompetitorApp,
        result: HistoryImportResult,
        persistsHistory: Bool
    ) -> Alert {
        guard result.added > 0 else {
            if result.skippedDuplicates > 0 {
                return Alert(
                    title: "Already up to date",
                    message: "All text dictations found in \(app.displayName) were already in Syrup History."
                )
            }
            return Alert(
                title: "No history imported",
                message: "Entries from \(app.displayName) fell outside your current history capacity or retention window."
            )
        }

        var sentences: [String] = [
            "Imported \(count(result.added, singular: "dictation", plural: "dictations")) from \(app.displayName) (text only — audio is never copied)."
        ]
        if result.skippedDuplicates > 0 {
            sentences.append("Skipped \(count(result.skippedDuplicates, singular: "duplicate", plural: "duplicates")).")
        }
        if result.trimmedByLimits > 0 {
            sentences.append("Trimmed \(count(result.trimmedByLimits, singular: "older entry", plural: "older entries")) to fit your history limit.")
        }
        if persistsHistory == false {
            sentences.append("Keep history across restarts is off, so imported entries stay in memory until Syrup quits.")
        }
        return Alert(
            title: "Imported from \(app.displayName)",
            message: sentences.joined(separator: " ")
        )
    }

    static func historyErrorAlert(for app: CompetitorApp, error: CompetitorMigrationError) -> Alert {
        switch error {
        case .unreadableSource:
            Alert(
                title: "Could not read \(app.displayName) data",
                message: "Syrup could not open the selected \(app.displayName) folder or file."
            )
        case .nothingToImport:
            Alert(
                title: "No history found",
                message: "No text dictations were found in \(app.displayName)."
            )
        }
    }

    private static func count(_ value: Int, singular: String, plural: String) -> String {
        value == 1 ? "1 \(singular)" : "\(value) \(plural)"
    }
}
