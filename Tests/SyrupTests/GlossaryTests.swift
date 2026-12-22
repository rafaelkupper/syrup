import Foundation
import Testing
@testable import Syrup

@MainActor
struct GlossaryTests {
    @Test
    func exportDocumentProducesDecodableGlossaryJSON() throws {
        let glossary = GlossaryList(terms: [
            GlossaryTerm(term: "Syrup", mishearings: ["sirup"]),
        ])
        let replacements = [Correction(heard: "open code", replacement: "OpenCode")]
        let document = GlossaryExportDocument(glossary: glossary, replacements: replacements)

        let data = try document.encodedData()
        let jsonText = String(decoding: data, as: UTF8.self)
        #expect(jsonText.contains("\n"))
        let replacementsRange = try #require(jsonText.range(of: #""replacements""#))
        let termsRange = try #require(jsonText.range(of: #""terms""#))
        let versionRange = try #require(jsonText.range(of: #""version""#))
        #expect(replacementsRange.lowerBound < termsRange.lowerBound)
        #expect(termsRange.lowerBound < versionRange.lowerBound)

        let decoded = try JSONDecoder().decode(GlossaryList.self, from: data)
        #expect(decoded == glossary)

        let reimported = try GlossaryImport.parse(data: data, fileExtension: "json")
        #expect(reimported.terms == [ImportedTerm(term: "Syrup", mishearings: ["sirup"])])
        #expect(reimported.replacements == replacements)
    }

    @Test
    func composedSpeechVocabularyPrioritizesUserTermsAtTheCap() {
        let userTerms = (0...100).map { GlossaryTerm(term: "User term \($0)") }
        let glossary = GlossaryList(terms: userTerms)

        let vocabulary = AppSettings.composedSpeechVocabulary(
            glossary: glossary,
            includeCommonTechTerms: true
        )

        #expect(vocabulary == userTerms.prefix(100).map(\.term))
        #expect(vocabulary.count == PromptBuilder.maximumGlossaryTerms)
        #expect(vocabulary.contains("deploy") == false)
    }

    @Test
    func composedSpeechVocabularyExcludesBuiltInsWhenDisabled() {
        let glossary = GlossaryList(terms: [
            GlossaryTerm(term: "Syrup"),
            GlossaryTerm(term: "Zorvex"),
        ])

        let vocabulary = AppSettings.composedSpeechVocabulary(
            glossary: glossary,
            includeCommonTechTerms: false
        )

        #expect(vocabulary == ["Syrup", "Zorvex"])
    }

    @Test
    func composedSpeechVocabularyDeduplicatesCaseInsensitively() {
        let glossary = GlossaryList(terms: [GlossaryTerm(term: "Deploy")])

        let vocabulary = AppSettings.composedSpeechVocabulary(
            glossary: glossary,
            includeCommonTechTerms: true
        )

        #expect(vocabulary.first == "Deploy")
        #expect(vocabulary.filter { $0.lowercased() == "deploy" }.count == 1)
    }

    @Test
    func composedSpeechVocabularyNeverExceedsTheDefaultLimit() {
        let glossary = GlossaryList(terms: [GlossaryTerm(term: "Syrup")])

        let vocabulary = AppSettings.composedSpeechVocabulary(
            glossary: glossary,
            includeCommonTechTerms: true
        )

        #expect(vocabulary.count <= PromptBuilder.maximumGlossaryTerms)
    }

    @Test
    func codableRoundTripPreservesGlossary() throws {
        let termID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let glossary = GlossaryList(terms: [
            GlossaryTerm(
                id: termID,
                term: "Syrup",
                mishearings: ["sirup", "cyrup"]
            ),
        ])

        let data = try JSONEncoder().encode(glossary)
        let decoded = try JSONDecoder().decode(GlossaryList.self, from: data)

        #expect(decoded == glossary)
    }

    @Test
    func unknownVersionRunsEmptyWithoutReplacingStoredBlob() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let futureBlob = Data(#"{"version":2,"terms":[{"id":"00000000-0000-0000-0000-000000000001","term":"Syrup","mishearings":[]}] }"#.utf8)
        userDefaults.set(futureBlob, forKey: "glossaryV1")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.glossaryList.terms.isEmpty)
        #expect(userDefaults.data(forKey: "glossaryV1") == futureBlob)

        settings.addGlossaryTerm(GlossaryTerm(term: "Added in an older build"))
        #expect(userDefaults.data(forKey: "glossaryV1") == futureBlob)
    }

    @Test
    func unknownProposalVersionSurvivesNewProposals() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let futureBlob = Data(#"{"version":99,"proposals":[],"dismissedKeys":[]}"#.utf8)
        userDefaults.set(futureBlob, forKey: "glossaryProposalsV1")
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        settings.addGlossaryProposal(GlossaryProposal(
            id: UUID(), term: "Syrup", mishearings: ["sirup"], confidence: 0.9, createdAt: .now
        ))

        #expect(userDefaults.data(forKey: "glossaryProposalsV1") == futureBlob)
    }

    @Test
    func modelTrimsRejectsEmptyTermsAndKeepsFirstCaseInsensitiveDuplicate() {
        let firstID = UUID()
        let glossary = GlossaryList(terms: [
            GlossaryTerm(
                id: firstID,
                term: "  Syrup  ",
                mishearings: [" sirup ", "  ", "cyrup"]
            ),
            GlossaryTerm(term: "\n\t", mishearings: []),
            GlossaryTerm(term: "sYrUp", mishearings: ["duplicate"]),
            GlossaryTerm(term: " Zorvex ", mishearings: []),
        ])

        #expect(glossary.terms.map(\.id).first == firstID)
        #expect(glossary.terms.map(\.term) == ["Syrup", "Zorvex"])
        #expect(glossary.terms.first?.mishearings == ["sirup", "cyrup"])
    }

    @Test
    func corruptBlobRecoversWithEmptyGlossary() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let corruptBlob = Data([0xFF])
        userDefaults.set(corruptBlob, forKey: "glossaryV1")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.glossaryList.terms.isEmpty)
    }

    /// A blob this build cannot use is copied to a backup key before the first edit replaces it:
    /// data that does not decode, an older version, for the glossary, replacements, proposals, and
    /// workflows alike.
    @Test(arguments: [
        ("glossaryV1", Data([0xFF])),
        ("glossaryV1", Data(#"{"version":0,"terms":[{"id":"00000000-0000-0000-0000-000000000001","term":"Old","mishearings":[]}]}"#.utf8)),
        ("replacementsV1", Data([0xFF])),
        ("replacementsV1", Data(#"{"version":0,"replacements":[{"heard":"sirup","replacement":"Syrup"}]}"#.utf8)),
        ("replacementsV1", Data(#"{"version":1,"replacements":"not a list"}"#.utf8)),
        ("glossaryProposalsV1", Data(#"{"version":1,"proposals":"not a list"}"#.utf8)),
        ("providerProfilesV1", Data([0xFF])),
        ("providerProfilesV1", Data(#"{"version":0,"profiles":[]}"#.utf8)),
        ("providerProfilesV1", Data(#"{"version":1,"profiles":"not a list"}"#.utf8)),
        ("workflowListV3", Data(#"{"version":3,"workflows":[{"kind":{"aNewerKind":{}}}],"activeWorkflowID":"x"}"#.utf8)),
    ])
    func unusableBlobsSurviveTheFirstEdit(key: String, blob: Data) throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(blob, forKey: key)
        let backupKey = AppSettings.unusableBlobBackupKey(for: blob, key: key)

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(userDefaults.data(forKey: backupKey) == blob)
        switch key {
        case "glossaryV1":
            #expect(settings.glossaryList.terms.isEmpty)
            settings.addGlossaryTerm(GlossaryTerm(term: "Syrup"))
        case "replacementsV1":
            #expect(settings.replacementList.replacements.isEmpty)
            settings.replacementList.replacements.append(Correction(heard: "sirup", replacement: "Syrup"))
        case "glossaryProposalsV1":
            #expect(settings.glossaryProposals.proposals.isEmpty)
            settings.addGlossaryProposal(GlossaryProposal(
                id: UUID(), term: "Syrup", mishearings: ["sirup"], confidence: 0.9, createdAt: .now
            ))
        case "providerProfilesV1":
            #expect(settings.providerProfileList.profiles.isEmpty)
            #expect(settings.addProviderProfile(ProviderProfile(
                name: "Groq",
                baseURL: "https://api.groq.com/openai/v1",
                modelName: "llama-3.3-70b-versatile"
            )))
        default:
            settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.name = "Edited" }
        }

        #expect(userDefaults.data(forKey: key) != blob)
        #expect(userDefaults.data(forKey: backupKey) == blob)
        let backups = userDefaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("\(key).unreadable.") }
        _ = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(userDefaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("\(key).unreadable.") } == backups)
        #expect(backups.count == 1)
    }

    /// A backup holds user content, so a second unreadable blob replaces the first backup instead of
    /// adding another.
    @Test
    func onlyTheNewestBackupPerKeyIsKept() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let first = Data([0xFF]), second = Data([0xFE])
        userDefaults.set(Data([0x01]), forKey: "workflowListV3.unreadable.unrelated-key-prefix-check")
        userDefaults.set(first, forKey: "glossaryV1")
        _ = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        userDefaults.set(second, forKey: "glossaryV1")
        _ = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        let backups = userDefaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("glossaryV1.unreadable.") }
        #expect(backups == [AppSettings.unusableBlobBackupKey(for: second, key: "glossaryV1")])
        #expect(userDefaults.data(forKey: "workflowListV3.unreadable.unrelated-key-prefix-check") != nil)
    }

    /// Backups left by an earlier build, beside the current blob's own: finding its backup already
    /// there still removes the others.
    @Test
    func olderBackupsGoEvenWhenTheCurrentOneAlreadyExists() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let current = Data([0xFF]), older = Data([0xFE])
        userDefaults.set(current, forKey: "glossaryV1")
        userDefaults.set(current, forKey: AppSettings.unusableBlobBackupKey(for: current, key: "glossaryV1"))
        userDefaults.set(older, forKey: AppSettings.unusableBlobBackupKey(for: older, key: "glossaryV1"))

        _ = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        let backups = userDefaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("glossaryV1.unreadable.") }
        #expect(backups == [AppSettings.unusableBlobBackupKey(for: current, key: "glossaryV1")])
    }

    /// A newer build's blob is not copied: it stays where it is and is never overwritten.
    @Test
    func aNewerBlobGetsNoBackup() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let futureBlob = Data(#"{"version":2,"terms":"a newer shape"}"#.utf8)
        userDefaults.set(futureBlob, forKey: "glossaryV1")

        _ = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        #expect(userDefaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("glossaryV1.unreadable.") } == false)
        #expect(userDefaults.data(forKey: "glossaryV1") == futureBlob)
    }

    @Test
    func appSettingsPersistsAndReloadsNormalizedGlossaryBlob() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        settings.addGlossaryTerm(GlossaryTerm(
            term: "  Syrup  ",
            mishearings: [" sirup ", "  "]
        ))
        settings.addGlossaryTerm(GlossaryTerm(term: "sYrUp"))

        let reloaded = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        let storedData = try #require(userDefaults.data(forKey: "glossaryV1"))
        let storedGlossary = try JSONDecoder().decode(GlossaryList.self, from: storedData)

        #expect(reloaded.glossaryList.terms.map(\.term) == ["Syrup"])
        #expect(reloaded.glossaryList.terms.first?.mishearings == ["sirup"])
        #expect(storedGlossary == reloaded.glossaryList)
    }

    @Test
    func persistedDuplicateRemainsRejectedWhileExistingEditorDraftIsCleared() {
        let existingTerm = GlossaryTerm(term: "Syrup")
        var glossary = GlossaryList(terms: [existingTerm])
        let clearedEditorDraft = ""

        #expect(glossary.validation(for: clearedEditorDraft, excluding: existingTerm.id) == .empty)
        #expect(glossary.validation(for: "sYrUp") == .duplicate)

        let originalGlossary = glossary
        let inserted = glossary.append(GlossaryTerm(term: "Syrup"))

        #expect(inserted == false)
        #expect(glossary == originalGlossary)
    }

    @Test
    func storedProposalsAndDismissalsAreCapped() {
        var list = GlossaryProposalList()
        for index in 0...GlossaryProposalList.maximumProposals {
            list.addIfNew(GlossaryProposal(id: UUID(), term: "Term\(index)", mishearings: ["t"], confidence: 0.9, createdAt: .now),
                          existingGlossary: GlossaryList())
        }
        #expect(list.proposals.count == GlossaryProposalList.maximumProposals)
        for _ in 0...GlossaryProposalList.maximumDismissedKeys {
            let proposal = GlossaryProposal(id: UUID(), term: UUID().uuidString, mishearings: ["t"], confidence: 0.9, createdAt: .now)
            list.proposals = [proposal]
            list.dismiss(id: proposal.id)
        }
        #expect(list.dismissedKeys.count == GlossaryProposalList.maximumDismissedKeys)
    }

    @Test
    func replacementListPersistsAndReloadsSeparatelyFromGlossary() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        let rules = [
            Correction(heard: "open code", replacement: "OpenCode"),
            Correction(heard: "my email", replacement: "name@example.com"),
        ]
        settings.replacementList.replacements = rules

        let storedData = try #require(userDefaults.data(forKey: "replacementsV1"))
        let decoded = try JSONDecoder().decode(ReplacementList.self, from: storedData)
        let reloaded = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        #expect(decoded == ReplacementList(version: 1, replacements: rules))
        #expect(reloaded.replacementList == decoded)
        #expect(userDefaults.data(forKey: "glossaryV1") == nil)
    }

    @Test
    func newerReplacementBlobGetsNoBackupAndSurvivesEdits() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let futureBlob = Data(#"{"version":2,"replacements":"a newer shape"}"#.utf8)
        userDefaults.set(futureBlob, forKey: "replacementsV1")

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.replacementList.replacements.isEmpty)
        #expect(userDefaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("replacementsV1.unreadable.") } == false)
        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: ReplacementList.currentVersion))

        settings.replacementList.replacements.append(Correction(heard: "sirup", replacement: "Syrup"))
        #expect(userDefaults.data(forKey: "replacementsV1") == futureBlob)
    }

    @Test
    func newerProviderProfilesBlobGetsNoBackupAndSurvivesEdits() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let futureBlob = Data(#"{"version":2,"profiles":"a newer shape"}"#.utf8)
        userDefaults.set(futureBlob, forKey: "providerProfilesV1")

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.providerProfileList.profiles.isEmpty)
        #expect(settings.providerProfilesAreEditable == false)
        #expect(userDefaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("providerProfilesV1.unreadable.") } == false)
        #expect(settings.hasNewerVersionBlob(forKey: "providerProfilesV1", currentVersion: ProviderProfileList.currentVersion))

        let profile = ProviderProfile(name: "Groq", baseURL: "https://api.groq.com/openai/v1", modelName: "m")
        #expect(settings.addProviderProfile(profile) == false)
        #expect(settings.updateProviderProfile(profile) == false)
        #expect(settings.providerProfileList.profiles.isEmpty)
        #expect(userDefaults.data(forKey: "providerProfilesV1") == futureBlob)
    }

    @Test
    func hasNewerVersionBlobDistinguishesCurrentOlderMissingAndCorrupt() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: 1) == false)

        userDefaults.set(Data([0xFF]), forKey: "replacementsV1")
        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: 1) == false)

        userDefaults.set(Data(#"{"version":1,"replacements":[]}"#.utf8), forKey: "replacementsV1")
        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: 1) == false)

        userDefaults.set(Data(#"{"version":0,"replacements":[]}"#.utf8), forKey: "replacementsV1")
        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: 1) == false)

        userDefaults.set(Data(#"{"version":2,"replacements":[]}"#.utf8), forKey: "replacementsV1")
        #expect(settings.hasNewerVersionBlob(forKey: "replacementsV1", currentVersion: 1))
    }

    @Test
    func mishearingCorrectionsDeduplicatesProtectsAndPreservesCompoundSplits() {
        var glossary = GlossaryList(terms: [
            GlossaryTerm(term: "Syrup", mishearings: ["sirup", "Syrup", "deploy", "shared"]),
            GlossaryTerm(term: "OAuth", mishearings: ["those", "oh off", "SHARED"]),
            GlossaryTerm(term: "TypeScript", mishearings: ["type script"]),
            GlossaryTerm(term: "OpenCode", mishearings: ["open-code"]),
            GlossaryTerm(term: "Baz", mishearings: ["foo-bar"]),
            GlossaryTerm(term: "Other", mishearings: ["syrup"]),
        ])
        glossary.terms[0].mishearings.append("   ")

        let corrections = glossary.mishearingCorrections(
            protecting: ["Deploy"],
            excluding: ["Those", "Type Script", "open-code", "foo-bar"]
        )

        #expect(corrections == [
            Correction(heard: "sirup", replacement: "Syrup"),
            Correction(heard: "shared", replacement: "Syrup"),
            Correction(heard: "oh off", replacement: "OAuth"),
            Correction(heard: "type script", replacement: "TypeScript"),
            Correction(heard: "open-code", replacement: "OpenCode"),
        ])
        #expect(glossary.mishearingCorrections(limit: 0).isEmpty)
        #expect(
            glossary.mishearingCorrections(
                protecting: ["Deploy"],
                excluding: ["Those", "Type Script", "open-code", "foo-bar"],
                limit: 2
            ) == Array(corrections.prefix(2))
        )
    }

    @Test
    func mishearingCorrectionsRespects100TermCapAnd500RuleCap() {
        let terms = (0..<105).map { index in
            GlossaryTerm(term: "Term\(index)", mishearings: (0..<6).map { "m\(index)_\($0)" })
        }
        let glossary = GlossaryList(terms: terms)

        let corrections = glossary.mishearingCorrections()
        #expect(corrections.count == ReplacementList.maximumUsed)
        #expect(corrections.allSatisfy { $0.replacement != "Term100" && $0.replacement != "Term104" })

        let onePerTerm = GlossaryList(terms: (0..<105).map {
            GlossaryTerm(term: "Word\($0)", mishearings: ["heard\($0)"])
        })
        let cappedTerms = onePerTerm.mishearingCorrections()
        #expect(cappedTerms.count == GlossaryList.maximumUsedTerms)
        #expect(cappedTerms.last == Correction(heard: "heard99", replacement: "Word99"))
    }

    @Test
    func runInputsEvaluatesEverydayCheckerOnlyWhenLocalHintsAreNeeded() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        var checked: [(String, String)] = []
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" },
            everydayWordChecker: { phrase, localeID in
                checked.append((phrase, localeID))
                return phrase.lowercased() == "those" || phrase.lowercased() == "type script"
            }
        )
        settings.glossaryList = GlossaryList(terms: [
            GlossaryTerm(term: "OAuth", mishearings: ["those", "oh off"]),
            GlossaryTerm(term: "TypeScript", mishearings: ["type script"]),
        ])
        settings.replacementList.replacements = (0..<505).map {
            Correction(heard: "r\($0)", replacement: "R\($0)")
        }

        let appleLLM = Workflow(
            id: UUID(), name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .apple,
            corrections: [Correction(heard: "wf", replacement: "WF")]
        )
        let appleConfig = RunConfigurationBuilder.configuration(for: settings.runInputs(for: appleLLM))
        #expect(checked.isEmpty)
        #expect(appleConfig.corrections.count == 1 + ReplacementList.maximumUsed)
        #expect(appleConfig.corrections.first == Correction(heard: "wf", replacement: "WF"))
        #expect(appleConfig.corrections.last == Correction(heard: "r499", replacement: "R499"))

        let selectionWorkflow = Workflow(
            id: UUID(), name: "Summarize Selection",
            kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, input: .selection,
            corrections: [Correction(heard: "hidden", replacement: "Leak")]
        )
        let selectionConfig = RunConfigurationBuilder.configuration(for: settings.runInputs(for: selectionWorkflow))
        #expect(checked.isEmpty)
        #expect(selectionConfig.corrections.isEmpty)

        let transcribeWorkflow = Workflow(
            id: UUID(), name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .apple
        )
        let transcribeConfig = RunConfigurationBuilder.configuration(for: settings.runInputs(for: transcribeWorkflow))
        #expect(checked.map(\.0) == ["those", "oh off", "type script"])
        #expect(checked.allSatisfy { $0.1 == "en-US" })
        #expect(transcribeConfig.corrections.suffix(2) == [
            Correction(heard: "oh off", replacement: "OAuth"),
            Correction(heard: "type script", replacement: "TypeScript"),
        ])

        checked.removeAll()
        let parakeetLLM = Workflow(
            id: UUID(), name: "Parakeet Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .parakeetUltra
        )
        let parakeetConfig = RunConfigurationBuilder.configuration(for: settings.runInputs(for: parakeetLLM))
        // The same forms and language as the Transcribe run, so its verdicts still hold.
        #expect(checked.isEmpty)
        #expect(parakeetConfig.corrections.suffix(2) == [
            Correction(heard: "oh off", replacement: "OAuth"),
            Correction(heard: "type script", replacement: "TypeScript"),
        ])
    }

    @Test
    func defaultEverydayWordCheckerProtectsOrdinaryEnglishWordsWhileKeepingCompoundSplits() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        settings.glossaryList = GlossaryList(terms: [
            GlossaryTerm(term: "OAuth", mishearings: ["those"]),
            GlossaryTerm(term: "Grafana", mishearings: ["graffana"]),
            GlossaryTerm(term: "TypeScript", mishearings: ["type script"]),
        ])
        let transcribe = Workflow(
            id: UUID(), name: "Transcribe",
            kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .apple
        )
        let config = RunConfigurationBuilder.configuration(for: settings.runInputs(for: transcribe))
        #expect(config.corrections == [
            Correction(heard: "graffana", replacement: "Grafana"),
            Correction(heard: "type script", replacement: "TypeScript"),
        ])
    }

    @Test
    func importGlossaryFromFilePersistsMergesAndSkipsUserDefaultsWritesOnNoOp() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "GlossaryImportSettings-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }

        let file = directory.appending(path: "export.json")
        let exported = try GlossaryExportDocument(
            glossary: GlossaryList(terms: [GlossaryTerm(term: "Syrup", mishearings: ["sirup"])]),
            replacements: [Correction(heard: "open code", replacement: "OpenCode")]
        ).encodedData()
        try exported.write(to: file)

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        let first = try settings.importGlossary(from: file)
        #expect(first == GlossaryImportResult(addedTerms: 1, addedReplacements: 1))
        #expect(settings.glossaryList.terms.map(\.term) == ["Syrup"])
        #expect(settings.replacementList.replacements == [Correction(heard: "open code", replacement: "OpenCode")])

        // Store custom-formatted valid blobs, reload, and verify a no-op import does not rewrite UserDefaults.
        let spacedGlossary = Data(
            #"{  "version" : 1 , "terms" : [ { "id" : "00000000-0000-0000-0000-000000000001" , "term" : "Syrup" , "mishearings" : [ "sirup" ] } ]  }"#.utf8
        )
        let spacedReplacements = Data(
            #"{  "version" : 1 , "replacements" : [ { "heard" : "open code" , "replacement" : "OpenCode" } ]  }"#.utf8
        )
        userDefaults.set(spacedGlossary, forKey: "glossaryV1")
        userDefaults.set(spacedReplacements, forKey: "replacementsV1")

        let reloaded = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        let second = try reloaded.importGlossary(from: file)
        #expect(second == GlossaryImportResult(existingTerms: 1, existingReplacements: 1))
        #expect(userDefaults.data(forKey: "glossaryV1") == spacedGlossary)
        #expect(userDefaults.data(forKey: "replacementsV1") == spacedReplacements)
    }

    @Test
    func importGlossaryRefusesProtectedNewerVersionBlobsAtomically() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let futureGlossary = Data(#"{"version":99,"terms":"newer"}"#.utf8)
        userDefaults.set(futureGlossary, forKey: "glossaryV1")
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        let combined = Data("Term,Sounds like,Heard,Replace with\nSyrup,sirup,open code,OpenCode".utf8)
        #expect(throws: GlossaryImportError.protectedByNewerVersion) {
            _ = try settings.importGlossary(data: combined, fileExtension: "csv")
        }
        #expect(userDefaults.data(forKey: "glossaryV1") == futureGlossary)
        #expect(settings.replacementList.replacements.isEmpty)

        // Importing only replacements still succeeds when only glossaryV1 is protected.
        let replacementsOnly = Data("Heard,Replace with\nopen code,OpenCode".utf8)
        let replacementResult = try settings.importGlossary(data: replacementsOnly, fileExtension: "csv")
        #expect(replacementResult == GlossaryImportResult(addedReplacements: 1))
        #expect(userDefaults.data(forKey: "glossaryV1") == futureGlossary)

        // Conversely, when replacementsV1 is protected, combined import refuses atomically without mutating glossaryV1.
        let suite2 = testDomainName("SyrupTests")
        let defaults2 = try #require(TestDefaults(suiteName: suite2))
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let futureReplacements = Data(#"{"version":99,"replacements":"newer"}"#.utf8)
        defaults2.set(futureReplacements, forKey: "replacementsV1")
        let settings2 = AppSettings(userDefaults: defaults2, defaultMicrophoneIDProvider: { "" })

        #expect(throws: GlossaryImportError.protectedByNewerVersion) {
            _ = try settings2.importGlossary(data: combined, fileExtension: "csv")
        }
        #expect(defaults2.data(forKey: "replacementsV1") == futureReplacements)
        #expect(settings2.glossaryList.terms.isEmpty)

        // Terms-only CSV succeeds when only replacementsV1 is protected.
        let termsOnly = Data("Term,Sounds like\nSyrup,sirup".utf8)
        let termResult = try settings2.importGlossary(data: termsOnly, fileExtension: "csv")
        #expect(termResult == GlossaryImportResult(addedTerms: 1))
        #expect(defaults2.data(forKey: "replacementsV1") == futureReplacements)
    }
}
