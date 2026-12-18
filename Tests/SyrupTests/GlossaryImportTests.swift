import Foundation
import Testing
@testable import Syrup

struct GlossaryImportTests {
    // MARK: - Limits & File Reading

    @Test func fileReadChecksSizeBeforeReadingAndMapsMissingOrDirectoryToUnreadable() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "GlossaryImportTests-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let missing = directory.appending(path: "missing.csv")
        #expect(throws: GlossaryImportError.unreadableFile) {
            _ = try GlossaryImport.parse(fileAt: missing)
        }
        #expect(throws: GlossaryImportError.unreadableFile) {
            _ = try GlossaryImport.parse(fileAt: directory)
        }

        let exactFile = directory.appending(path: "terms.csv")
        let content = Data("Syrup,sirup".utf8)
        try content.write(to: exactFile)

        let payload = try GlossaryImport.parse(fileAt: exactFile, maximumBytes: content.count)
        #expect(payload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup"])])

        #expect(throws: GlossaryImportError.tooLarge) {
            _ = try GlossaryImport.parse(fileAt: exactFile, maximumBytes: content.count - 1)
        }
    }

    @Test func dataLimitsAndUTF8ValidationEnforceExactBoundaries() throws {
        let data = Data("Syrup,sirup".utf8)
        #expect(try GlossaryImport.parse(data: data, maximumBytes: data.count).terms.count == 1)
        #expect(throws: GlossaryImportError.tooLarge) {
            _ = try GlossaryImport.parse(data: data, maximumBytes: data.count - 1)
        }
        #expect(throws: GlossaryImportError.notUTF8) {
            _ = try GlossaryImport.parse(data: Data([0xFF, 0xFE, 0x00]))
        }
    }

    // MARK: - Format Detection & JSON

    @Test func formatDetectionRoutesJSONExtensionAndBracesOrBracketsToJSON() throws {
        let jsonObject = Data(#"{"version":1,"terms":[{"term":"Syrup","mishearings":["sirup"]}]}"#.utf8)
        let renamedCSV = try GlossaryImport.parse(data: jsonObject, fileExtension: "csv")
        #expect(renamedCSV.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup"])])

        let bomJSON = Data("\u{FEFF}{\"version\":1,\"terms\":[{\"term\":\"Syrup\"}]}".utf8)
        #expect(try GlossaryImport.parse(data: bomJSON, fileExtension: "JSON").terms == [ImportedTerm(term: "Syrup")])

        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: Data("Syrup,sirup".utf8), fileExtension: "json")
        }
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: Data("{not json".utf8), fileExtension: "csv")
        }
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: Data(#"[{"term":"Syrup"}]"#.utf8), fileExtension: "csv")
        }
    }

    @Test func jsonVersionHeaderCheckedBeforePayloadDecode() {
        let newer = Data(#"{"version":2,"terms":"a newer shape"}"#.utf8)
        #expect(throws: GlossaryImportError.newerVersion) {
            _ = try GlossaryImport.parse(data: newer, fileExtension: "json")
        }
        let zero = Data(#"{"version":0,"terms":[{"term":"Syrup"}]}"#.utf8)
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: zero, fileExtension: "json")
        }
        let badVersion = Data(#"{"version":"1","terms":[{"term":"Syrup"}]}"#.utf8)
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: badVersion, fileExtension: "json")
        }
        let unrelated = Data(#"{"name":"package"}"#.utf8)
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: unrelated, fileExtension: "json")
        }
        let wrongTermsType = Data(#"{"version":1,"terms":"bad"}"#.utf8)
        #expect(throws: GlossaryImportError.unreadableJSON) {
            _ = try GlossaryImport.parse(data: wrongTermsType, fileExtension: "json")
        }
    }

    @Test func jsonSupportsOptionalVersionMishearingsAndReplacementsAndPreservesDuplicateRowsForMerge() throws {
        let json = Data("""
        {
          "terms": [
            {"id": "not-a-uuid", "term": "  Syrup  ", "mishearings": [" sirup ", "  ", "this_mishearing_is_too_long"]},
            {"term": "sYrUp", "mishearings": ["cyrup"]},
            {"term": "Grafana"},
            {"term": "   "},
            {"term": "this_term_is_way_too_long"}
          ],
          "replacements": [
            {"heard": " open  code ", "replacement": "  Open  Code\\r\\nline2  "},
            {"heard": "empty", "replacement": "   "},
            {"heard": "this_heard_is_way_too_long", "replacement": "ok"},
            {"heard": "ok", "replacement": "this_replacement_is_too_long"}
          ]
        }
        """.utf8)

        let payload = try GlossaryImport.parse(
            data: json,
            fileExtension: "json",
            maximumPhraseLength: 20
        )

        #expect(payload.terms == [
            ImportedTerm(term: "Syrup", mishearings: ["sirup"]),
            ImportedTerm(term: "sYrUp", mishearings: ["cyrup"]),
            ImportedTerm(term: "Grafana", mishearings: []),
        ])
        #expect(payload.replacements == [
            Correction(heard: "open code", replacement: "Open  Code\nline2"),
        ])
        #expect(payload.skippedRows == 5)
    }

    @Test func jsonHandlesReplacementsOnlyExactLimitsAndNothingToImport() throws {
        let exact = Data(#"{"version":1,"terms":[{"term":"12345","mishearings":["12345"]}],"replacements":[{"heard":"12345","replacement":"12345"}]}"#.utf8)
        let exactPayload = try GlossaryImport.parse(data: exact, fileExtension: "json", maximumRecords: 2, maximumPhraseLength: 5)
        #expect(exactPayload.terms == [ImportedTerm(term: "12345", mishearings: ["12345"])])
        #expect(exactPayload.replacements == [Correction(heard: "12345", replacement: "12345")])

        #expect(throws: GlossaryImportError.tooManyRows) {
            _ = try GlossaryImport.parse(data: exact, fileExtension: "json", maximumRecords: 1, maximumPhraseLength: 5)
        }

        let replacementsOnly = Data(#"{"version":1,"replacements":[{"heard":"a","replacement":"b"}]}"#.utf8)
        #expect(try GlossaryImport.parse(data: replacementsOnly, fileExtension: "json").replacements == [Correction(heard: "a", replacement: "b")])

        let empty = Data(#"{"version":1,"terms":[],"replacements":[]}"#.utf8)
        #expect(throws: GlossaryImportError.nothingToImport) {
            _ = try GlossaryImport.parse(data: empty, fileExtension: "json")
        }
    }

    // MARK: - CSV Delimiter Detection & Strict RFC 4180 Parser

    @Test func csvDelimiterDetectionIgnoresQuotedCommasLeadingBlankLinesAndBreaksTiesForComma() throws {
        let semicolonCSV = "\n   \n\t\n\"a, b, c\";d\nSyrup;\"sirup, cyrup\""
        let semicolonPayload = try GlossaryImport.parse(data: Data(semicolonCSV.utf8))
        #expect(semicolonPayload.terms == [
            ImportedTerm(term: "a, b, c", mishearings: ["d"]),
            ImportedTerm(term: "Syrup", mishearings: ["sirup", "cyrup"]),
        ])

        let tabCSV = "Term\tSounds like\nSyrup\tsirup, cyrup"
        let tabPayload = try GlossaryImport.parse(data: Data(tabCSV.utf8))
        #expect(tabPayload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup", "cyrup"])])

        let commaSemicolonTie = "Syrup,sirup;cyrup"
        let commaTiePayload = try GlossaryImport.parse(data: Data(commaSemicolonTie.utf8))
        #expect(commaTiePayload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup;cyrup"])])

        let commaTabTie = "Syrup,sirup\tcyrup"
        let commaTabPayload = try GlossaryImport.parse(data: Data(commaTabTie.utf8))
        #expect(commaTabPayload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup cyrup"])])

        let semicolonTabTie = "Syrup;sirup\tcyrup"
        let semicolonTabPayload = try GlossaryImport.parse(data: Data(semicolonTabTie.utf8))
        #expect(semicolonTabPayload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup cyrup"])])

        let tabBeatsSemicolon = "Term\tSounds like\tNotes;extra\nSyrup\tsirup\tok"
        let tabBeatsPayload = try GlossaryImport.parse(data: Data(tabBeatsSemicolon.utf8))
        #expect(tabBeatsPayload.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup"])])

        // Delimiter detection must stop at the first non-blank line's LF or CR even if later lines contain commas.
        let stopAtLF = "Term;Sounds like\nSyrup;a,b,c,d"
        #expect(try GlossaryImport.parse(data: Data(stopAtLF.utf8)).terms == [
            ImportedTerm(term: "Syrup", mishearings: ["a", "b", "c", "d"]),
        ])
        let stopAtCR = "\rTerm;Sounds like\rSyrup;a,b,c,d"
        #expect(try GlossaryImport.parse(data: Data(stopAtCR.utf8)).terms == [
            ImportedTerm(term: "Syrup", mishearings: ["a", "b", "c", "d"]),
        ])
    }

    @Test func csvStrictParserHandlesBOMQuotesCRLFAndRejectsMalformedQuotes() throws {
        let bomAndQuotes = "\u{FEFF}Heard,Replace with\r\n\"say \"\"hi\"\"\" \t,\"line 1\r\nline 2\" \r\"a\rb\",\"x   y\"\n\n,,\n"
        let payload = try GlossaryImport.parse(data: Data(bomAndQuotes.utf8))
        #expect(payload.replacements == [
            Correction(heard: "say \"hi\"", replacement: "line 1\nline 2"),
            Correction(heard: "a b", replacement: "x   y"),
        ])
        #expect(payload.skippedRows == 0)

        let quotedAtEOF = "\"Syrup\",\"sirup\""
        #expect(try GlossaryImport.parse(data: Data(quotedAtEOF.utf8)).terms == [
            ImportedTerm(term: "Syrup", mishearings: ["sirup"]),
        ])

        // Trailing delimiters before LF, CR, and EOF flush the row in fieldStart state; CR-separated unquoted rows split cleanly.
        let trailingDelimiters = "Syrup,\nGrafana,\rOAuth,"
        #expect(try GlossaryImport.parse(data: Data(trailingDelimiters.utf8)).terms == [
            ImportedTerm(term: "Syrup"),
            ImportedTerm(term: "Grafana"),
            ImportedTerm(term: "OAuth"),
        ])
        let crUnquoted = "Syrup\rGrafana\nOAuth"
        #expect(try GlossaryImport.parse(data: Data(crUnquoted.utf8)).terms == [
            ImportedTerm(term: "Syrup"),
            ImportedTerm(term: "Grafana"),
            ImportedTerm(term: "OAuth"),
        ])

        let unclosedQuote = "\"Syrup,sirup"
        #expect(throws: GlossaryImportError.malformedCSV) {
            _ = try GlossaryImport.parse(data: Data(unclosedQuote.utf8))
        }

        let trailingGarbage = "\"Syrup\"x,sirup"
        #expect(throws: GlossaryImportError.malformedCSV) {
            _ = try GlossaryImport.parse(data: Data(trailingGarbage.utf8))
        }

        let trailingQuoteAfterSpace = "\"Syrup\" \"extra\",sirup"
        #expect(throws: GlossaryImportError.malformedCSV) {
            _ = try GlossaryImport.parse(data: Data(trailingQuoteAfterSpace.utf8))
        }
    }

    // MARK: - CSV Header Detection & Extraction

    @Test func csvHeaderDetectionHandlesAliasesIncompleteAndDuplicateHeadersAndHeaderlessTrap() throws {
        // Headerless row whose second cell happens to be a header keyword must NOT fail as a header.
        let trap = "OAuth,heard"
        #expect(try GlossaryImport.parse(data: Data(trap.utf8)).terms == [
            ImportedTerm(term: "OAuth", mishearings: ["heard"]),
        ])

        // Single-column recognized header is treated as a header.
        let singleColumn = "Spelling,\nSyrup\nGrafana"
        #expect(try GlossaryImport.parse(data: Data(singleColumn.utf8)).terms == [
            ImportedTerm(term: "Syrup"),
            ImportedTerm(term: "Grafana"),
        ])

        // Header-only or blank CSV has nothing to import.
        #expect(throws: GlossaryImportError.nothingToImport) {
            _ = try GlossaryImport.parse(data: Data("Term,Sounds like\n".utf8))
        }
        #expect(throws: GlossaryImportError.nothingToImport) {
            _ = try GlossaryImport.parse(data: Data("   \n\t\r\n".utf8))
        }

        // Duplicate or incomplete headers throw .unusableHeader.
        for badHeader in [
            "Term,Spelling\nSyrup,Syrup",
            "Heard\nsirup",
            "Replace with\nSyrup",
            "Sounds like\nsirup",
            "Term,Heard\nSyrup,sirup",
            "Term,Replacement\nSyrup,Syrup",
            "Sounds like,Heard,Replace with\nsirup,sirup,Syrup",
        ] {
            #expect(throws: GlossaryImportError.unusableHeader) {
                _ = try GlossaryImport.parse(data: Data(badHeader.utf8))
            }
        }
    }

    @Test func csvCombinedHeaderIgnoresUnknownColumnsAndCountsSkippedRows() throws {
        let csv = """
        Spelling,Mishearings,Notes,Heard,Replacement
        Syrup,"sirup, cyrup",keep,,
        123456789012,123456789012,keep,123456789012,123456789012
        ShortRow
        ,,keep,open code,"Open  Code"
        Syrup,too_long_mishearing,keep,bad_empty,""
        ,orphan_m,keep,my email,a@b.test
        ,,only_note,,
        too_long_term_value,,keep,,
        ,,keep,too_long_heard_val,ok
        ,,keep,ok,too_long_replace_v
        """
        let payload = try GlossaryImport.parse(data: Data(csv.utf8), maximumPhraseLength: 12)

        #expect(payload.terms == [
            ImportedTerm(term: "Syrup", mishearings: ["sirup", "cyrup"]),
            ImportedTerm(term: "123456789012", mishearings: ["123456789012"]),
            ImportedTerm(term: "ShortRow", mishearings: []),
            ImportedTerm(term: "Syrup", mishearings: []),
        ])
        #expect(payload.replacements == [
            Correction(heard: "123456789012", replacement: "123456789012"),
            Correction(heard: "open code", replacement: "Open  Code"),
            Correction(heard: "my email", replacement: "a@b.test"),
        ])
        #expect(payload.skippedRows == 6)
    }

    @Test func csvEnforcesMaximumRecordsForHeaderAndHeaderlessFiles() throws {
        let headerCSV = "Term,Sounds like\nAlpha,a\nBeta,b"
        #expect(try GlossaryImport.parse(data: Data(headerCSV.utf8), maximumRecords: 2).terms.count == 2)
        #expect(throws: GlossaryImportError.tooManyRows) {
            _ = try GlossaryImport.parse(data: Data(headerCSV.utf8), maximumRecords: 1)
        }

        let headerlessCSV = "Alpha,a\nBeta,b"
        #expect(try GlossaryImport.parse(data: Data(headerlessCSV.utf8), maximumRecords: 2).terms.count == 2)
        #expect(throws: GlossaryImportError.tooManyRows) {
            _ = try GlossaryImport.parse(data: Data(headerlessCSV.utf8), maximumRecords: 1)
        }

        let headerlessWithLeadingEmpty = ",orphan\n123456,m\n12345,12345,123456"
        let headerlessPayload = try GlossaryImport.parse(data: Data(headerlessWithLeadingEmpty.utf8), maximumPhraseLength: 5)
        #expect(headerlessPayload.terms == [ImportedTerm(term: "12345", mishearings: ["12345"])])
        #expect(headerlessPayload.skippedRows == 2)

        #expect(throws: GlossaryImportError.nothingToImport) {
            _ = try GlossaryImport.parse(data: Data(",orphan".utf8))
        }
    }

    // MARK: - Merge & Deduplication

    @Test func glossaryMergeUnionsDuplicateSpellingsPreservesExistingIDsAndIsIdempotent() {
        let existingID = UUID()
        var glossary = GlossaryList(terms: [
            GlossaryTerm(id: existingID, term: "Syrup", mishearings: ["sirup"]),
            GlossaryTerm(term: "Grafana", mishearings: ["graffana"]),
        ])

        let batch = [
            ImportedTerm(term: "   ", mishearings: ["ignored"]),
            ImportedTerm(term: "sYrUp", mishearings: ["SIRUP", "  ", "cyrup"]),
            ImportedTerm(term: "SYRUP", mishearings: ["CYRUP", "sear up"]),
            ImportedTerm(term: "Grafana", mishearings: ["GRAFFANA"]),
            ImportedTerm(term: "OpenCode", mishearings: ["open code"]),
            ImportedTerm(term: "opencode", mishearings: ["OPEN CODE", "open-code"]),
        ]

        let first = glossary.merge(batch)
        #expect(first == GlossaryMergeCounts(addedTerms: 1, updatedTerms: 1, existingTerms: 1))
        #expect(glossary.terms.count == 3)
        #expect(glossary.terms[0].id == existingID)
        #expect(glossary.terms[0].term == "Syrup")
        #expect(glossary.terms[0].mishearings == ["sirup", "cyrup", "sear up"])
        #expect(glossary.terms[1].term == "Grafana")
        #expect(glossary.terms[1].mishearings == ["graffana"])
        #expect(glossary.terms[2].term == "OpenCode")
        #expect(glossary.terms[2].mishearings == ["open code", "open-code"])

        let snapshot = glossary
        let second = glossary.merge(batch)
        #expect(second == GlossaryMergeCounts(addedTerms: 0, updatedTerms: 0, existingTerms: 3))
        #expect(glossary == snapshot)
    }

    @Test func replacementMergePreservesExistingKeysNormalizesAndIsIdempotent() {
        var list = ReplacementList(replacements: [
            Correction(heard: "open code", replacement: "OpenCode"),
        ])

        let batch = [
            Correction(heard: "   ", replacement: "skip"),
            Correction(heard: "skip", replacement: "  \r\n "),
            Correction(heard: "OPEN  CODE", replacement: "Other"),
            Correction(heard: "my email", replacement: "  me@example.com  "),
            Correction(heard: "MY EMAIL", replacement: "duplicate@example.com"),
            Correction(heard: "sig", replacement: "Best,\r\n  Me"),
        ]

        let first = list.merge(batch)
        #expect(first == ReplacementMergeCounts(added: 2, existing: 1))
        #expect(list.replacements == [
            Correction(heard: "open code", replacement: "OpenCode"),
            Correction(heard: "my email", replacement: "me@example.com"),
            Correction(heard: "sig", replacement: "Best,\n  Me"),
        ])

        let snapshot = list
        let second = list.merge(batch)
        #expect(second == ReplacementMergeCounts(added: 0, existing: 3))
        #expect(list == snapshot)
    }
}
