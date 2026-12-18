import Foundation

enum GlossaryImportError: Error, Equatable, Sendable {
    case unreadableFile
    case tooLarge
    case notUTF8
    case malformedCSV
    case unusableHeader
    case tooManyRows
    case unreadableJSON
    case newerVersion
    case nothingToImport
    case protectedByNewerVersion
}

struct ImportedTerm: Equatable, Sendable, Codable {
    var term: String
    var mishearings: [String]

    init(term: String, mishearings: [String] = []) {
        self.term = term
        self.mishearings = mishearings
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        term = try container.decode(String.self, forKey: .term)
        mishearings = try container.decodeIfPresent([String].self, forKey: .mishearings) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case term
        case mishearings
    }
}

struct GlossaryImportResult: Equatable, Sendable {
    var addedTerms: Int = 0
    var updatedTerms: Int = 0
    var existingTerms: Int = 0
    var addedReplacements: Int = 0
    var existingReplacements: Int = 0
    var skippedRows: Int = 0
}

enum GlossaryImport {
    static let maximumBytes = 1_048_576
    static let maximumRecords = 5_000
    static let maximumPhraseLength = 100

    struct Payload: Equatable, Sendable {
        var terms: [ImportedTerm]
        var replacements: [Correction]
        var skippedRows: Int
    }

    static func parse(
        fileAt url: URL,
        maximumBytes: Int = maximumBytes,
        maximumRecords: Int = maximumRecords,
        maximumPhraseLength: Int = maximumPhraseLength
    ) throws -> Payload {
        let fileSize: Int?
        do {
            fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        } catch {
            throw GlossaryImportError.unreadableFile
        }
        if let fileSize, fileSize > maximumBytes {
            throw GlossaryImportError.tooLarge
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw GlossaryImportError.unreadableFile
        }
        return try parse(
            data: data,
            fileExtension: url.pathExtension,
            maximumBytes: maximumBytes,
            maximumRecords: maximumRecords,
            maximumPhraseLength: maximumPhraseLength
        )
    }

    static func parse(
        data: Data,
        fileExtension: String? = nil,
        maximumBytes: Int = maximumBytes,
        maximumRecords: Int = maximumRecords,
        maximumPhraseLength: Int = maximumPhraseLength
    ) throws -> Payload {
        guard data.count <= maximumBytes else {
            throw GlossaryImportError.tooLarge
        }
        guard var text = String(data: data, encoding: .utf8) else {
            throw GlossaryImportError.notUTF8
        }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = fileExtension?.lowercased() == "json"
            || trimmed.hasPrefix("{")
            || trimmed.hasPrefix("[")
        if isJSON {
            return try parseJSON(
                Data(text.utf8),
                maximumRecords: maximumRecords,
                maximumPhraseLength: maximumPhraseLength
            )
        }
        return try parseCSV(
            text,
            maximumRecords: maximumRecords,
            maximumPhraseLength: maximumPhraseLength
        )
    }

    // MARK: - JSON

    private struct ImportVersionHeader: Decodable {
        let version: Int?
    }

    private struct JSONDocument: Decodable {
        let terms: [ImportedTerm]?
        let replacements: [Correction]?
    }

    private static func parseJSON(
        _ data: Data,
        maximumRecords: Int,
        maximumPhraseLength: Int
    ) throws -> Payload {
        let decoder = JSONDecoder()
        let header: ImportVersionHeader
        do {
            header = try decoder.decode(ImportVersionHeader.self, from: data)
        } catch {
            throw GlossaryImportError.unreadableJSON
        }
        if let version = header.version {
            if version > GlossaryList.currentVersion {
                throw GlossaryImportError.newerVersion
            }
            if version < 1 {
                throw GlossaryImportError.unreadableJSON
            }
        }
        let document: JSONDocument
        do {
            document = try decoder.decode(JSONDocument.self, from: data)
        } catch {
            throw GlossaryImportError.unreadableJSON
        }
        guard document.terms != nil || document.replacements != nil else {
            throw GlossaryImportError.unreadableJSON
        }
        let rawTerms = document.terms ?? []
        let rawReplacements = document.replacements ?? []
        guard rawTerms.count + rawReplacements.count <= maximumRecords else {
            throw GlossaryImportError.tooManyRows
        }

        var terms: [ImportedTerm] = []
        var replacements: [Correction] = []
        var skippedRows = 0

        for raw in rawTerms {
            let term = GlossaryTerm.normalizedText(raw.term)
            guard term.isEmpty == false, term.count <= maximumPhraseLength else {
                skippedRows += 1
                continue
            }
            let mishearings = raw.mishearings
                .map(GlossaryTerm.normalizedText)
                .filter { $0.isEmpty == false && $0.count <= maximumPhraseLength }
            terms.append(ImportedTerm(term: term, mishearings: mishearings))
        }

        for raw in rawReplacements {
            let heard = GlossaryTerm.normalizedText(raw.heard)
            let replacement = ReplacementList.normalizedReplacement(raw.replacement)
            guard heard.isEmpty == false, replacement.isEmpty == false,
                  heard.count <= maximumPhraseLength, replacement.count <= maximumPhraseLength else {
                skippedRows += 1
                continue
            }
            replacements.append(Correction(heard: heard, replacement: replacement))
        }

        guard terms.isEmpty == false || replacements.isEmpty == false else {
            throw GlossaryImportError.nothingToImport
        }
        return Payload(terms: terms, replacements: replacements, skippedRows: skippedRows)
    }

    // MARK: - CSV

    private enum CSVParserState {
        case fieldStart
        case unquoted
        case quoted
        case afterQuote
    }

    private enum CSVColumnRole: Hashable {
        case term
        case mishearings
        case heard
        case replacement

        init?(headerCell: String) {
            switch GlossaryTerm.normalizedText(headerCell).lowercased() {
            case "term", "spelling":
                self = .term
            case "sounds like", "mishearings":
                self = .mishearings
            case "heard":
                self = .heard
            case "replace with", "replacement":
                self = .replacement
            default:
                return nil
            }
        }
    }

    private static func parseCSV(
        _ text: String,
        maximumRecords: Int,
        maximumPhraseLength: Int
    ) throws -> Payload {
        let delimiter = detectDelimiter(in: text)
        let rows = try parseCSVRows(text, delimiter: delimiter)
        guard let firstRow = rows.first else {
            throw GlossaryImportError.nothingToImport
        }

        var matchedRoles: [(index: Int, role: CSVColumnRole)] = []
        var nonEmptyCount = 0
        for (index, cell) in firstRow.enumerated() {
            if GlossaryTerm.normalizedText(cell).isEmpty == false {
                nonEmptyCount += 1
            }
            if let role = CSVColumnRole(headerCell: cell) {
                matchedRoles.append((index, role))
            }
        }
        let isHeader = matchedRoles.count >= 2 || (nonEmptyCount == 1 && matchedRoles.count == 1)

        if isHeader {
            var columns: [CSVColumnRole: Int] = [:]
            for (index, role) in matchedRoles {
                guard columns[role] == nil else {
                    throw GlossaryImportError.unusableHeader
                }
                columns[role] = index
            }
            let hasTerm = columns[.term] != nil
            let hasMishearings = columns[.mishearings] != nil
            let hasHeard = columns[.heard] != nil
            let hasReplacement = columns[.replacement] != nil
            if hasMishearings && hasTerm == false {
                throw GlossaryImportError.unusableHeader
            }
            if hasHeard != hasReplacement {
                throw GlossaryImportError.unusableHeader
            }
            let dataRows = rows.dropFirst()
            guard dataRows.count <= maximumRecords else {
                throw GlossaryImportError.tooManyRows
            }
            return try extractHeaderRows(
                dataRows,
                columns: columns,
                maximumPhraseLength: maximumPhraseLength
            )
        }

        guard rows.count <= maximumRecords else {
            throw GlossaryImportError.tooManyRows
        }
        return try extractHeaderlessRows(rows, maximumPhraseLength: maximumPhraseLength)
    }

    private static func extractHeaderRows(
        _ rows: ArraySlice<[String]>,
        columns: [CSVColumnRole: Int],
        maximumPhraseLength: Int
    ) throws -> Payload {
        var terms: [ImportedTerm] = []
        var replacements: [Correction] = []
        var skippedRows = 0

        for row in rows {
            var addedAnything = false
            var hadInvalidEntry = false

            if let termIndex = columns[.term] {
                let rawTerm = termIndex < row.count ? row[termIndex] : ""
                let rawMishearings = columns[.mishearings].map { $0 < row.count ? row[$0] : "" } ?? ""
                let term = GlossaryTerm.normalizedText(rawTerm)
                let hasTermInput = term.isEmpty == false
                    || GlossaryTerm.normalizedText(rawMishearings).isEmpty == false
                if hasTermInput {
                    if term.isEmpty == false, term.count <= maximumPhraseLength {
                        let mishearings = splitMishearings(rawMishearings, maximumPhraseLength: maximumPhraseLength)
                        terms.append(ImportedTerm(term: term, mishearings: mishearings))
                        addedAnything = true
                    } else {
                        hadInvalidEntry = true
                    }
                }
            }

            if let heardIndex = columns[.heard], let replacementIndex = columns[.replacement] {
                let rawHeard = heardIndex < row.count ? row[heardIndex] : ""
                let rawReplacement = replacementIndex < row.count ? row[replacementIndex] : ""
                let heard = GlossaryTerm.normalizedText(rawHeard)
                let replacement = ReplacementList.normalizedReplacement(rawReplacement)
                let hasReplacementInput = heard.isEmpty == false || replacement.isEmpty == false
                if hasReplacementInput {
                    if heard.isEmpty == false, replacement.isEmpty == false,
                       heard.count <= maximumPhraseLength, replacement.count <= maximumPhraseLength {
                        replacements.append(Correction(heard: heard, replacement: replacement))
                        addedAnything = true
                    } else {
                        hadInvalidEntry = true
                    }
                }
            }

            if addedAnything == false || hadInvalidEntry {
                skippedRows += 1
            }
        }

        guard terms.isEmpty == false || replacements.isEmpty == false else {
            throw GlossaryImportError.nothingToImport
        }
        return Payload(terms: terms, replacements: replacements, skippedRows: skippedRows)
    }

    private static func extractHeaderlessRows(
        _ rows: [[String]],
        maximumPhraseLength: Int
    ) throws -> Payload {
        var terms: [ImportedTerm] = []
        var skippedRows = 0

        for row in rows {
            let term = GlossaryTerm.normalizedText(row[0])
            guard term.isEmpty == false, term.count <= maximumPhraseLength else {
                skippedRows += 1
                continue
            }
            var mishearings: [String] = []
            for cell in row.dropFirst() {
                mishearings.append(contentsOf: splitMishearings(cell, maximumPhraseLength: maximumPhraseLength))
            }
            terms.append(ImportedTerm(term: term, mishearings: mishearings))
        }

        guard terms.isEmpty == false else {
            throw GlossaryImportError.nothingToImport
        }
        return Payload(terms: terms, replacements: [], skippedRows: skippedRows)
    }

    private static func splitMishearings(_ text: String, maximumPhraseLength: Int) -> [String] {
        text.split(separator: ",")
            .map { GlossaryTerm.normalizedText(String($0)) }
            .filter { $0.isEmpty == false && $0.count <= maximumPhraseLength }
    }

    private static func detectDelimiter(in text: String) -> UnicodeScalar {
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            var lineEnd = index
            var hasNonWhitespace = false
            while lineEnd < scalars.count, scalars[lineEnd] != "\n", scalars[lineEnd] != "\r" {
                if scalars[lineEnd] != " " && scalars[lineEnd] != "\t" {
                    hasNonWhitespace = true
                }
                lineEnd += 1
            }
            if hasNonWhitespace {
                break
            }
            index = lineEnd + 1
        }

        var commas = 0
        var semicolons = 0
        var tabs = 0
        var inQuotes = false
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"" {
                inQuotes.toggle()
            } else if inQuotes == false {
                if scalar == "\n" || scalar == "\r" {
                    break
                }
                switch scalar {
                case ",":
                    commas += 1
                case ";":
                    semicolons += 1
                case "\t":
                    tabs += 1
                default:
                    break
                }
            }
            index += 1
        }

        if semicolons > commas, semicolons >= tabs {
            return ";"
        }
        if tabs > commas {
            return "\t"
        }
        return ","
    }

    private static func parseCSVRows(_ text: String, delimiter: UnicodeScalar) throws -> [[String]] {
        let scalars = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var state: CSVParserState = .fieldStart
        var index = 0

        func finishRow() {
            if row.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }) {
                rows.append(row)
            }
            row.removeAll(keepingCapacity: true)
        }

        func commitField() {
            row.append(String(field))
            field.removeAll(keepingCapacity: true)
        }

        while index < scalars.count {
            let scalar = scalars[index]
            switch state {
            case .fieldStart:
                if scalar == "\"" {
                    state = .quoted
                } else if scalar == delimiter {
                    row.append("")
                } else if scalar == "\r" || scalar == "\n" {
                    finishRow()
                } else {
                    field.append(scalar)
                    state = .unquoted
                }
            case .unquoted:
                if scalar == delimiter {
                    commitField()
                    state = .fieldStart
                } else if scalar == "\r" || scalar == "\n" {
                    commitField()
                    finishRow()
                    state = .fieldStart
                } else {
                    field.append(scalar)
                }
            case .quoted:
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        state = .afterQuote
                    }
                } else {
                    field.append(scalar)
                }
            case .afterQuote:
                if scalar == delimiter {
                    commitField()
                    state = .fieldStart
                } else if scalar == "\r" || scalar == "\n" {
                    commitField()
                    finishRow()
                    state = .fieldStart
                } else if scalar == " " || scalar == "\t" {
                    // Trailing horizontal whitespace after a closing quote is allowed.
                } else {
                    throw GlossaryImportError.malformedCSV
                }
            }
            index += 1
        }

        switch state {
        case .fieldStart:
            finishRow()
        case .unquoted, .afterQuote:
            commitField()
            finishRow()
        case .quoted:
            throw GlossaryImportError.malformedCSV
        }
        return rows
    }
}
