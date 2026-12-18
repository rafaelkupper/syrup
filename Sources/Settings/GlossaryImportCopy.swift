import Foundation

/// Words for the Glossary tab's import alert. Pure, so it can be tested without a window.
/// Imported terms and replacements never appear in the alert or logs.
enum GlossaryImportCopy {
    struct Alert: Equatable, Sendable {
        let title: String
        let message: String
    }

    static func alert(for result: GlossaryImportResult) -> Alert {
        let changed = [
            count(result.addedTerms, singular: "term added", plural: "terms added"),
            count(result.updatedTerms, singular: "term updated", plural: "terms updated"),
            count(result.addedReplacements, singular: "replacement added", plural: "replacements added"),
        ].compactMap { $0 }

        let unchangedCount = result.existingTerms + result.existingReplacements
        var extras: [String] = []
        if unchangedCount > 0 {
            extras.append("\(unchangedCount) already present")
        }
        if result.skippedRows > 0 {
            extras.append(result.skippedRows == 1 ? "1 unusable row skipped" : "\(result.skippedRows) unusable rows skipped")
        }

        if changed.isEmpty {
            let detail = extras.isEmpty
                ? "Everything in this file is already in your glossary."
                : "Nothing new was added (\(extras.joined(separator: ", ")))."
            return Alert(title: "Nothing new to import", message: detail)
        }

        let summary = changed.joined(separator: ", ")
        let message = extras.isEmpty
            ? "\(summary)."
            : "\(summary) (\(extras.joined(separator: ", ")))."
        return Alert(title: "Glossary imported", message: message)
    }

    static func alert(for error: GlossaryImportError) -> Alert {
        Alert(title: "Couldn't import glossary", message: message(for: error))
    }

    static func message(for error: GlossaryImportError) -> String {
        switch error {
        case .unreadableFile:
            "The file couldn't be read."
        case .tooLarge:
            "The file is larger than 1 MB."
        case .notUTF8:
            "The file isn't UTF-8 text."
        case .malformedCSV:
            "The CSV file has malformed quotes."
        case .unusableHeader:
            "The CSV header has duplicate or incomplete columns. Use Term/Sounds like, Heard/Replace with, or no header."
        case .tooManyRows:
            "The file has more than 5,000 entries."
        case .unreadableJSON:
            "The JSON file isn't a valid glossary export."
        case .newerVersion:
            "This file was exported by a newer version of Syrup."
        case .nothingToImport:
            "The file has no usable terms or replacements to import."
        case .protectedByNewerVersion:
            "Your saved glossary data was written by a newer version of Syrup and can't be modified by this build."
        }
    }

    private static func count(_ value: Int, singular: String, plural: String) -> String? {
        guard value > 0 else { return nil }
        return value == 1 ? "1 \(singular)" : "\(value) \(plural)"
    }
}
