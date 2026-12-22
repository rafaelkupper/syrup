import Foundation
import Testing
@testable import Syrup

struct ConfigurationCodecTests {
    // MARK: - Helpers

    private func sampleConfiguration(
        workflowVersion: Int? = nil,
        includePolish: Bool = false
    ) -> PortableConfiguration {
        let profileA = ProviderProfile(
            id: UUID(),
            name: "Groq Fast",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let profileB = ProviderProfile(
            id: UUID(),
            name: "Local Ollama",
            baseURL: "http://[::1]:11434/v1",
            modelName: "llama3.2"
        )
        let translate = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "Spanish", tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible,
            openAIProfileID: profileA.id,
            input: .voice,
            includeSelectionContext: false,
            speechEngine: .parakeetUltra,
            corrections: [Correction(heard: "sirup", replacement: "Syrup")],
            deliveryOverride: .paste
        )
        let transcribe = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true, spokenSymbols: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            deliveryOverride: .copyOnly
        )
        let custom = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: false),
            dictationLocaleID: "en-US",
            translationProvider: .appleOnDevice,
            input: .selection,
            deliveryOverride: .copyOnly
        )
        var workflows = [translate, transcribe, custom]
        if includePolish {
            workflows.append(Workflow(
                id: UUID(),
                name: "Polish",
                kind: .polish(intensity: .heavy, tonePreset: .friendly, customToneText: ""),
                dictationLocaleID: "en-US",
                translationProvider: .openAICompatible,
                openAIProfileID: profileB.id
            ))
        }
        var workflowList = WorkflowList(
            workflows: workflows,
            activeWorkflowID: translate.id,
            appRouting: ["com.apple.mail": translate.id]
        )
        if let workflowVersion {
            workflowList.version = workflowVersion
        }
        let glossaryList = GlossaryList(terms: [
            GlossaryTerm(term: "Syrup", mishearings: ["sirup", "cyrup"]),
            GlossaryTerm(term: "OpenCode", mishearings: ["open code"]),
        ])
        let replacementList = ReplacementList(replacements: [
            Correction(heard: "my email", replacement: "person@example.com"),
            Correction(heard: "", replacement: ""), // empty draft preserved verbatim
        ])
        let preferences = PortablePreferences(
            hotkeyMode: "toggle",
            translationProvider: "openai_compatible",
            tonePreset: "custom",
            successSound: "drop",
            targetLanguage: "German",
            customToneText: "Crisp and direct.",
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            codexModel: "gpt-5.4-mini",
            claudeModel: "sonnet",
            soundVolume: 0.75,
            maximumRecordingDurationSeconds: 180,
            avoidBluetoothMicrophone: false,
            dictateWithFnKey: true,
            lowerOtherAudioWhileRecording: true,
            preferFastTranscription: true,
            showRecordingCue: false,
            showLiveTranscript: false,
            includeCommonTechTerms: false,
            playSounds: false,
            playStartSound: true,
            playStopSound: true,
            handlesSelfCorrections: true,
            handlesSpokenFormatting: true,
            transformsOnPause: true,
            autoPasteEnabled: true,
            markClipboardTransient: true,
            streamingDeliveryEnabled: true,
            smartSpacingEnabled: true,
            matchesSentenceAtCaret: true,
            pinDeliveryTarget: false
        )
        return PortableConfiguration(
            workflowList: workflowList,
            glossaryList: glossaryList,
            replacementList: replacementList,
            providerProfiles: ProviderProfileList(profiles: [profileA, profileB]),
            preferences: preferences
        )
    }

    private func jsonObject(from config: PortableConfiguration) throws -> [String: Any] {
        let data = try ConfigurationCodec.encode(config)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func encodeJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Allowlist parity & round-trip

    @Test
    func allowlistsMatchSettingsEnumsExactly() {
        #expect(PortablePreferences.schema1HotkeyModes == ["hold", "toggle"])
        #expect(PortablePreferences.validHotkeyModes == Set(HotkeyMode.allCases.map(\.rawValue)))
        #expect(PortablePreferences.validModifierTriggers == Set(ModifierTrigger.allCases.map(\.rawValue)))
        #expect(PortablePreferences.validSuccessSounds == Set(SuccessSound.allCases.map(\.rawValue)))
    }

    @Test
    func encodeAndDecodeRoundTripPreservesAll31PreferencesBlobsAndEmptyReplacementDrafts() throws {
        let config = sampleConfiguration(includePolish: true)
        let data = try ConfigurationCodec.encode(config)
        let encodedText = String(decoding: data, as: UTF8.self)
        #expect(encodedText.contains("\n"))
        let formatRange = try #require(encodedText.range(of: "\"format\""))
        let glossaryRange = try #require(encodedText.range(of: "\"glossaryList\""))
        let preferencesRange = try #require(encodedText.range(of: "\"preferences\""))
        #expect(formatRange.lowerBound < glossaryRange.lowerBound)
        #expect(glossaryRange.lowerBound < preferencesRange.lowerBound)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Exact top-level keys and exact 31 preference keys.
        #expect(Set(object.keys) == [
            "format", "schemaVersion", "workflowList", "glossaryList",
            "replacementList", "providerProfiles", "preferences",
        ])
        let prefs = try #require(object["preferences"] as? [String: Any])
        #expect(prefs.count == 31)

        // Machine-local and privacy-sensitive keys are absent.
        for excluded in [
            "dictationLocaleID", "selectedMicrophoneID", "codexPath", "claudePath",
            "claudeConfigDirectory", "persistHistory", "historyCapacity",
            "historyRetentionDays", "keepsUsageStats", "apiKey",
        ] {
            #expect(prefs[excluded] == nil)
        }

        let decoded = try ConfigurationCodec.decode(data)
        #expect(decoded == config)
        #expect(decoded.schemaVersion == 1)
        try ConfigurationCodec.validate(decoded)
        #expect(decoded.workflowList.version == 4)
        #expect(decoded.replacementList.replacements.count == 2)
        #expect(decoded.replacementList.replacements[1] == Correction(heard: "", replacement: ""))

        // Explicit version 3 (baseVersion) and version 4 without Polish are both valid and preserved.
        let v3NoPolish = sampleConfiguration(workflowVersion: 3, includePolish: false)
        let decodedV3 = try ConfigurationCodec.decode(try ConfigurationCodec.encode(v3NoPolish))
        #expect(decodedV3.workflowList.version == 3)

        let v4NoPolish = sampleConfiguration(workflowVersion: 4, includePolish: false)
        let decodedV4 = try ConfigurationCodec.decode(try ConfigurationCodec.encode(v4NoPolish))
        #expect(decodedV4.workflowList.version == 4)

        // Polish workflow without explicit intensity defaults to .standard.
        var json = try jsonObject(from: config)
        var wl = try #require(json["workflowList"] as? [String: Any])
        var wfs = try #require(wl["workflows"] as? [[String: Any]])
        var polishKind = try #require((wfs[3]["kind"] as? [String: Any])?["polish"] as? [String: Any])
        polishKind["intensity"] = nil
        wfs[3]["kind"] = ["polish": polishKind]
        wfs[0]["input"] = nil
        wfs[0]["includeSelectionContext"] = nil
        wfs[0]["speechEngine"] = nil
        wfs[0]["deliveryOverride"] = nil
        wfs[0]["corrections"] = nil
        var transcribeKind = try #require((wfs[1]["kind"] as? [String: Any])?["transcribeOnly"] as? [String: Any])
        transcribeKind["spokenSymbols"] = nil
        wfs[1]["kind"] = ["transcribeOnly": transcribeKind]
        wl["workflows"] = wfs
        json["workflowList"] = wl
        let decodedDefaults = try ConfigurationCodec.decode(try encodeJSON(json))
        if case .polish(let intensity, _, _) = decodedDefaults.workflowList.workflows[3].kind {
            #expect(intensity == .standard)
        } else {
            Issue.record("Expected polish workflow")
        }
        #expect(decodedDefaults.workflowList.workflows[0].input == .voice)
        #expect(decodedDefaults.workflowList.workflows[0].includeSelectionContext == false)
        #expect(decodedDefaults.workflowList.workflows[0].speechEngine == .apple)
        #expect(decodedDefaults.workflowList.workflows[0].deliveryOverride == .inherit)
        #expect(decodedDefaults.workflowList.workflows[0].corrections.isEmpty)
        #expect(decodedDefaults.workflowList.workflows[1].kind == .transcribeOnly(cleanup: true, spokenSymbols: false))
    }

    // MARK: - Bounded file reading

    @Test
    func fileDecodeRejectsDirectoriesMissingFilesAndOversizedFilesWithExactBoundary() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("ConfigCodecFiles"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: ConfigurationCodecError.unreadableFile) {
            _ = try ConfigurationCodec.decode(fileAt: dir)
        }
        #expect(throws: ConfigurationCodecError.unreadableFile) {
            _ = try ConfigurationCodec.decode(fileAt: dir.appending(path: "does-not-exist.json"))
        }

        let config = sampleConfiguration()
        let encoded = try ConfigurationCodec.encode(config)
        let validFile = dir.appending(path: "valid.json")
        try encoded.write(to: validFile)

        // Exact boundary passes; 1 byte over fails with .tooLarge.
        let exact = try ConfigurationCodec.decode(fileAt: validFile, maximumBytes: encoded.count)
        #expect(exact == config)
        #expect(try ConfigurationCodec.encode(config, maximumBytes: encoded.count) == encoded)
        #expect(throws: ConfigurationCodecError.tooLarge) {
            _ = try ConfigurationCodec.decode(fileAt: validFile, maximumBytes: encoded.count - 1)
        }
        #expect(throws: ConfigurationCodecError.tooLarge) {
            _ = try ConfigurationCodec.encode(config, maximumBytes: encoded.count - 1)
        }
        // Unreadable file permissions fail as .unreadableFile.
        let lockedFile = dir.appending(path: "locked.json")
        try encoded.write(to: lockedFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedFile.path) }
        #expect(throws: ConfigurationCodecError.unreadableFile) {
            _ = try ConfigurationCodec.decode(fileAt: lockedFile)
        }
    }

    // MARK: - Header probing & version checks

    @Test
    func headerProbingDetectsGlossaryExportsFormatErrorsAndNewerVersionsEvenWithUnknownBodies() throws {
        // Glossary export redirects with .notAConfigurationFile.
        let glossaryData = try GlossaryExportDocument(
            glossary: GlossaryList(terms: [GlossaryTerm(term: "Syrup")]),
            replacements: []
        ).encodedData()
        #expect(throws: ConfigurationCodecError.notAConfigurationFile) {
            _ = try ConfigurationCodec.decode(glossaryData)
        }

        // Non-JSON or wrong format -> .invalidDocument.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(Data("not json".utf8))
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(Data(#"{"format":"other","schemaVersion":1}"#.utf8))
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(Data(#"{"format":"syrup-configuration","schemaVersion":0}"#.utf8))
        }

        // Future schemaVersion -> .newerVersion even with unknown body shape.
        #expect(throws: ConfigurationCodecError.newerVersion) {
            _ = try ConfigurationCodec.decode(Data(#"{"format":"syrup-configuration","schemaVersion":6,"future":"shape"}"#.utf8))
        }

        // Future child versions -> .newerVersion even when body shape is completely unknown.
        let futureChildren: [String] = [
            #"{"format":"syrup-configuration","schemaVersion":1,"workflowList":{"version":5,"workflows":"future"}}"#,
            #"{"format":"syrup-configuration","schemaVersion":1,"glossaryList":{"version":2,"terms":"future"}}"#,
            #"{"format":"syrup-configuration","schemaVersion":1,"replacementList":{"version":2,"replacements":"future"}}"#,
            #"{"format":"syrup-configuration","schemaVersion":1,"providerProfiles":{"version":2,"profiles":"future"}}"#,
        ]
        for payload in futureChildren {
            #expect(throws: ConfigurationCodecError.newerVersion) {
                _ = try ConfigurationCodec.decode(Data(payload.utf8))
            }
        }

        // Older/invalid child versions -> .invalidDocument.
        var badWorkflowVersion = try jsonObject(from: sampleConfiguration())
        var wl = try #require(badWorkflowVersion["workflowList"] as? [String: Any])
        wl["version"] = 2
        badWorkflowVersion["workflowList"] = wl
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(badWorkflowVersion))
        }

        // Polish workflow requires workflowList.version >= 4.
        var mislabeledPolish = try jsonObject(from: sampleConfiguration(includePolish: true))
        var polishWL = try #require(mislabeledPolish["workflowList"] as? [String: Any])
        polishWL["version"] = 3
        mislabeledPolish["workflowList"] = polishWL
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(mislabeledPolish))
        }

        // Symmetric encode rejects invalid format, schemaVersion, and child versions.
        let valid = sampleConfiguration()
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                format: "wrong",
                workflowList: valid.workflowList,
                glossaryList: valid.glossaryList,
                replacementList: valid.replacementList,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                schemaVersion: 0,
                workflowList: valid.workflowList,
                glossaryList: valid.glossaryList,
                replacementList: valid.replacementList,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                schemaVersion: 6,
                workflowList: valid.workflowList,
                glossaryList: valid.glossaryList,
                replacementList: valid.replacementList,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
        var tooNewWorkflowList = valid.workflowList
        tooNewWorkflowList.version = 5
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                workflowList: tooNewWorkflowList,
                glossaryList: valid.glossaryList,
                replacementList: valid.replacementList,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
        let oldGlossary = GlossaryList(version: 0, terms: [])
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                workflowList: valid.workflowList,
                glossaryList: oldGlossary,
                replacementList: valid.replacementList,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
        let oldReplacements = ReplacementList(version: 0, replacements: [])
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                workflowList: valid.workflowList,
                glossaryList: valid.glossaryList,
                replacementList: oldReplacements,
                providerProfiles: valid.providerProfiles,
                preferences: valid.preferences
            ))
        }
    }

    // MARK: - Raw-transport pre-normalization & semantic validation

    @Test
    func rawTransportValidationRejectsUnknownEnumsContradictionsDuplicatesDanglingRefsAndGlossaryLoss() throws {
        let base = try jsonObject(from: sampleConfiguration(includePolish: true))

        func mutateWorkflow(_ index: Int, _ edit: (inout [String: Any]) -> Void) throws -> Data {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            var wfs = try #require(wl["workflows"] as? [[String: Any]])
            edit(&wfs[index])
            wl["workflows"] = wfs
            doc["workflowList"] = wl
            return try encodeJSON(doc)
        }

        // Unknown enums on workflow.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["translationProvider"] = "future_provider" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["input"] = "clipboard" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["speechEngine"] = "whisper_future" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["deliveryOverride"] = "insert_magic" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) {
                $0["kind"] = ["translation": ["targetLanguage": "English", "tonePreset": "poetic", "customToneText": ""]]
            })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(3) {
                $0["kind"] = ["polish": ["intensity": "extreme", "tonePreset": "neutral", "customToneText": ""]]
            })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(3) {
                $0["kind"] = ["polish": ["intensity": "light", "tonePreset": "unknown", "customToneText": ""]]
            })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["kind"] = [:] })
        }

        // Unsupported speech engine for locale (Parakeet Unified EN does not support pt-BR).
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["speechEngine"] = "parakeet_unified_en" })
        }
        // Empty dictationLocaleID.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["dictationLocaleID"] = "   " })
        }

        // Contradictory Transcribe workflows.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(1) { $0["input"] = "selection" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(1) { $0["includeSelectionContext"] = true })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(1) { $0["translationProvider"] = "apple_on_device" })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(1) { $0["openAIProfileID"] = UUID().uuidString })
        }

        // openAIProfileID with non-OpenAI provider or dangling profile ID.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(2) { $0["openAIProfileID"] = UUID().uuidString })
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try mutateWorkflow(0) { $0["openAIProfileID"] = UUID().uuidString })
        }

        // Empty workflows, duplicate workflow IDs, dangling activeWorkflowID, empty/dangling appRouting.
        do {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            wl["workflows"] = []
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            var wfs = try #require(wl["workflows"] as? [[String: Any]])
            wfs[1]["id"] = wfs[0]["id"]
            wl["workflows"] = wfs
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            wl["activeWorkflowID"] = UUID().uuidString
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            let validID = try #require((wl["workflows"] as? [[String: Any]])?.first?["id"])
            wl["appRouting"] = ["   ": validID]
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var wl = try #require(doc["workflowList"] as? [String: Any])
            wl["appRouting"] = ["com.apple.Safari": UUID().uuidString]
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }

        // Provider profile validation: duplicate IDs, blank name, invalid URL, blank model.
        do {
            var doc = base
            var pl = try #require(doc["providerProfiles"] as? [String: Any])
            var profiles = try #require(pl["profiles"] as? [[String: Any]])
            profiles[1]["id"] = profiles[0]["id"]
            pl["profiles"] = profiles
            doc["providerProfiles"] = pl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var pl = try #require(doc["providerProfiles"] as? [String: Any])
            var profiles = try #require(pl["profiles"] as? [[String: Any]])
            profiles[0]["name"] = "   "
            pl["profiles"] = profiles
            doc["providerProfiles"] = pl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var pl = try #require(doc["providerProfiles"] as? [String: Any])
            var profiles = try #require(pl["profiles"] as? [[String: Any]])
            profiles[0]["baseURL"] = "https://user:pass@api.groq.com/v1"
            pl["profiles"] = profiles
            doc["providerProfiles"] = pl
            #expect(throws: ConfigurationCodecError.invalidEndpoint) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var pl = try #require(doc["providerProfiles"] as? [String: Any])
            var profiles = try #require(pl["profiles"] as? [[String: Any]])
            profiles[0]["modelName"] = "  "
            pl["profiles"] = profiles
            doc["providerProfiles"] = pl
            #expect(throws: ConfigurationCodecError.invalidEndpoint) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }

        // Glossary validation: duplicate term IDs, case-insensitive duplicate terms, unnormalized whitespace/blank term.
        do {
            var doc = base
            var gl = try #require(doc["glossaryList"] as? [String: Any])
            var terms = try #require(gl["terms"] as? [[String: Any]])
            terms[1]["id"] = terms[0]["id"]
            gl["terms"] = terms
            doc["glossaryList"] = gl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var gl = try #require(doc["glossaryList"] as? [String: Any])
            var terms = try #require(gl["terms"] as? [[String: Any]])
            terms[1]["term"] = "sYrUp"
            gl["terms"] = terms
            doc["glossaryList"] = gl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = base
            var gl = try #require(doc["glossaryList"] as? [String: Any])
            var terms = try #require(gl["terms"] as? [[String: Any]])
            terms[0]["term"] = "  Syrup  "
            gl["terms"] = terms
            doc["glossaryList"] = gl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
    }

    // MARK: - Blank profile names on export

    @Test(arguments: ["", " \n\t "])
    func exportGivesABlankProfileTheNameSettingsShows(blankName: String) throws {
        let base = sampleConfiguration()
        let original = base.providerProfiles.profiles

        func configuration(_ edit: (inout ProviderProfile) -> Void) -> PortableConfiguration {
            var profile = original[0]
            edit(&profile)
            var profiles = base.providerProfiles
            profiles.update(profile)
            return PortableConfiguration(
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: profiles,
                preferences: base.preferences
            )
        }

        // Only the name changes. A workflow still finds its profile by ID.
        let decoded = try ConfigurationCodec.decode(
            try ConfigurationCodec.encode(configuration { $0.name = blankName })
        )
        #expect(decoded == configuration { $0.name = "Untitled profile" })

        // A blank name does not excuse a bad endpoint or model.
        #expect(throws: ConfigurationCodecError.invalidEndpoint) {
            _ = try ConfigurationCodec.encode(configuration { $0.name = blankName; $0.baseURL = "not a url" })
        }
        #expect(throws: ConfigurationCodecError.invalidEndpoint) {
            _ = try ConfigurationCodec.encode(configuration { $0.name = blankName; $0.modelName = "  " })
        }

        // Import stays strict.
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            try ConfigurationCodec.validate(configuration { $0.name = blankName })
        }
    }

    @Test @MainActor
    func exportingFromSettingsWorksWithABlankProfileNameAndLeavesItBlank() throws {
        let suite = testDomainName("ConfigBlankProfileName")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        var profile = ProviderProfile(name: "Work", baseURL: "http://127.0.0.1:1234/v1", modelName: "local-model")
        #expect(settings.addProviderProfile(profile))
        profile.name = "  "
        #expect(settings.updateProviderProfile(profile))

        let exported = try ConfigurationCodec.decode(try settings.exportConfigurationData())
        #expect(exported.providerProfiles.profiles.map(\.name) == ["Untitled profile"])
        #expect(settings.providerProfileList.profiles == [profile])
    }

    // MARK: - Preference validation (symmetric on encode and decode)

    @Test
    func preferencesValidationRejectsInvalidValuesSymmetrically() throws {
        let base = sampleConfiguration()

        func checkInvalid(
            expected: ConfigurationCodecError,
            _ mutate: (inout PortablePreferences) -> Void
        ) throws {
            var invalid = base
            var prefs = invalid.preferences
            mutate(&prefs)
            invalid = PortableConfiguration(
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(throws: expected) {
                _ = try ConfigurationCodec.encode(invalid)
            }
            // Encode raw JSON bypassing ConfigurationCodec.encode to verify decode rejects identically.
            if prefs.soundVolume.isFinite {
                let raw = try JSONEncoder().encode(invalid)
                #expect(throws: expected) {
                    _ = try ConfigurationCodec.decode(raw)
                }
            }
        }

        try checkInvalid(expected: .invalidDocument) { $0.hotkeyMode = "double" }
        try checkInvalid(expected: .invalidDocument) { $0.translationProvider = "unknown" }
        try checkInvalid(expected: .invalidDocument) { $0.tonePreset = "dramatic" }
        try checkInvalid(expected: .invalidDocument) { $0.successSound = "bell" }
        try checkInvalid(expected: .invalidDocument) { $0.codexModel = "--danger" }
        try checkInvalid(expected: .invalidDocument) { $0.codexModel = "  -flag" }
        try checkInvalid(expected: .invalidDocument) { $0.codexModel = "bad\nmodel" }
        try checkInvalid(expected: .invalidDocument) { $0.claudeModel = "-p" }
        try checkInvalid(expected: .invalidDocument) { $0.claudeModel = "sonnet\u{0000}" }
        try checkInvalid(expected: .invalidDocument) { $0.soundVolume = -0.01 }
        try checkInvalid(expected: .invalidDocument) { $0.soundVolume = 1.01 }
        try checkInvalid(expected: .invalidDocument) { $0.soundVolume = .nan }
        try checkInvalid(expected: .invalidDocument) { $0.soundVolume = .infinity }
        try checkInvalid(expected: .invalidDocument) { $0.maximumRecordingDurationSeconds = 0 }
        try checkInvalid(expected: .invalidDocument) { $0.maximumRecordingDurationSeconds = 3601 }
        try checkInvalid(expected: .invalidEndpoint) { $0.baseURL = "https://api.openai.com/v1?x=1" }
        try checkInvalid(expected: .invalidEndpoint) { $0.baseURL = "https://api.openai.com/v1#frag" }
        try checkInvalid(expected: .invalidEndpoint) { $0.modelName = "   " }

        // Exact boundary values succeed: empty CLI models, volume 0.0 and 1.0, duration 1 and 3600.
        for (vol, dur) in [(0.0, 1), (1.0, 3600)] {
            var edgePrefs = base.preferences
            edgePrefs.codexModel = ""
            edgePrefs.claudeModel = ""
            edgePrefs.soundVolume = vol
            edgePrefs.maximumRecordingDurationSeconds = dur
            let edge = PortableConfiguration(
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: edgePrefs
            )
            let decoded = try ConfigurationCodec.decode(try ConfigurationCodec.encode(edge))
            #expect(decoded.preferences == edgePrefs)
        }
    }

    // MARK: - Collection caps (symmetric on encode and decode)

    @Test
    func collectionCapsThrowTooManyRecordsAtExactBoundariesOnEncodeAndDecode() throws {
        let base = sampleConfiguration()
        let singleWorkflow = base.workflowList.workflows[1]

        func assertOverCap(_ config: PortableConfiguration) throws {
            #expect(throws: ConfigurationCodecError.tooManyRecords) {
                _ = try ConfigurationCodec.encode(config)
            }
            let raw = try JSONEncoder().encode(config)
            #expect(throws: ConfigurationCodecError.tooManyRecords) {
                _ = try ConfigurationCodec.decode(raw)
            }
        }

        // 501 workflows
        let tooManyWorkflows = (0...ConfigurationCodec.maximumWorkflows).map { index in
            Workflow(
                id: UUID(), name: "W\(index)", kind: .transcribeOnly(cleanup: true),
                dictationLocaleID: "en-US", translationProvider: nil
            )
        }
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: tooManyWorkflows),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // 2,001 app routes
        let tooManyRoutes = Dictionary(
            uniqueKeysWithValues: (0...ConfigurationCodec.maximumAppRoutes).map { ("com.example.app\($0)", singleWorkflow.id) }
        )
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow], appRouting: tooManyRoutes),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // 101 provider profiles
        let tooManyProfiles = (0...ConfigurationCodec.maximumProfiles).map { index in
            ProviderProfile(name: "P\(index)", baseURL: "https://example.com/v1", modelName: "m")
        }
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(profiles: tooManyProfiles),
            preferences: base.preferences
        ))

        // 5,001 glossary terms
        let tooManyTerms = (0...ConfigurationCodec.maximumGlossaryTerms).map { index in
            GlossaryTerm(term: "Term\(index)")
        }
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(terms: tooManyTerms),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // 5,001 global replacements
        let tooManyReplacements = (0...ConfigurationCodec.maximumReplacements).map { index in
            Correction(heard: "h\(index)", replacement: "r\(index)")
        }
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(replacements: tooManyReplacements),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // 5,001 total workflow corrections
        let workflowWithTooManyCorrections = Workflow(
            id: UUID(), name: "Many Corrections", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil,
            corrections: (0...ConfigurationCodec.maximumWorkflowCorrections).map { Correction(heard: "a\($0)", replacement: "b\($0)") }
        )
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [workflowWithTooManyCorrections]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // 20,001 total mishearings across terms
        let termsWithTooManyMishearings = (0..<20).map { group in
            GlossaryTerm(
                term: "Group\(group)",
                mishearings: (0..<(group == 0 ? 1001 : 1000)).map { "m\(group)_\($0)" }
            )
        }
        try assertOverCap(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(terms: termsWithTooManyMishearings),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        // Exact cap boundaries succeed for all 7 collection limits.
        let exactProfiles = (0..<ConfigurationCodec.maximumProfiles).map { index in
            ProviderProfile(name: "P\(index)", baseURL: "https://example.com/v1", modelName: "m")
        }
        let atProfileCap = PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(profiles: exactProfiles),
            preferences: base.preferences
        )
        #expect(try ConfigurationCodec.decode(try ConfigurationCodec.encode(atProfileCap)).providerProfiles.profiles.count == 100)

        let exactWorkflows = (0..<ConfigurationCodec.maximumWorkflows).map { index in
            Workflow(
                id: UUID(), name: "W\(index)", kind: .transcribeOnly(cleanup: true),
                dictationLocaleID: "en-US", translationProvider: nil
            )
        }
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: exactWorkflows),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        let exactRoutes = Dictionary(
            uniqueKeysWithValues: (0..<ConfigurationCodec.maximumAppRoutes).map { ("com.example.app\($0)", singleWorkflow.id) }
        )
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow], appRouting: exactRoutes),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        let exactTerms = (0..<ConfigurationCodec.maximumGlossaryTerms).map { GlossaryTerm(term: "Term\($0)") }
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(terms: exactTerms),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        let exactReplacements = (0..<ConfigurationCodec.maximumReplacements).map { Correction(heard: "h\($0)", replacement: "r\($0)") }
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(replacements: exactReplacements),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        let workflowAtCorrectionCap = Workflow(
            id: UUID(), name: "Exact Corrections", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil,
            corrections: (0..<ConfigurationCodec.maximumWorkflowCorrections).map { Correction(heard: "a\($0)", replacement: "b\($0)") }
        )
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: [workflowAtCorrectionCap]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))

        let termsAtMishearingCap = (0..<20).map { group in
            GlossaryTerm(
                term: "Group\(group)",
                mishearings: (0..<1000).map { "m\(group)_\($0)" }
            )
        }
        try ConfigurationCodec.validate(PortableConfiguration(
            workflowList: WorkflowList(workflows: [singleWorkflow]),
            glossaryList: GlossaryList(terms: termsAtMishearingCap),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: base.preferences
        ))
    }

    @Test
    func schema1AndSchema2RulesEnforceHybridAndModifierTriggerCompatibilitySymmetrically() throws {
        let base = sampleConfiguration()

        // requiredSchemaVersion picks 1 for hold/toggle without modifierTrigger, 2 for hybrid or any modifierTrigger.
        var holdNoTrigger = base.preferences
        holdNoTrigger.hotkeyMode = "hold"
        holdNoTrigger.modifierTrigger = nil
        #expect(PortableConfiguration.requiredSchemaVersion(for: holdNoTrigger) == 1)

        var hybridNoTrigger = holdNoTrigger
        hybridNoTrigger.hotkeyMode = "hybrid"
        #expect(PortableConfiguration.requiredSchemaVersion(for: hybridNoTrigger) == 2)

        var holdWithTrigger = holdNoTrigger
        holdWithTrigger.dictateWithFnKey = false
        holdWithTrigger.modifierTrigger = "rightCommand"
        #expect(PortableConfiguration.requiredSchemaVersion(for: holdWithTrigger) == 2)

        // Valid schema 2 documents round-trip with 32 preference keys and schemaVersion 2.
        for (mode, trigger, fnFlag) in [
            ("hybrid", "off", false),
            ("hybrid", "fn", true),
            ("hybrid", "rightCommand", false),
            ("hybrid", "rightOption", false),
            ("hold", "rightCommand", false),
            ("toggle", "rightOption", false),
            ("hold", "fn", true),
            ("toggle", "off", false),
        ] {
            var prefs = base.preferences
            prefs.hotkeyMode = mode
            prefs.modifierTrigger = trigger
            prefs.dictateWithFnKey = fnFlag
            let config = PortableConfiguration(
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(config.schemaVersion == 2)
            let data = try ConfigurationCodec.encode(config)
            let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let prefObj = try #require(obj["preferences"] as? [String: Any])
            #expect(obj["schemaVersion"] as? Int == 2)
            #expect(prefObj.count == 32)
            #expect(prefObj["modifierTrigger"] as? String == trigger)
            let decoded = try ConfigurationCodec.decode(data)
            #expect(decoded == config)
            #expect(decoded.schemaVersion == 2)
            try ConfigurationCodec.validate(decoded)
        }

        // Schema 1 rejects hybrid hotkeyMode and any modifierTrigger key (including explicit null).
        var schema1HybridPrefs = base.preferences
        schema1HybridPrefs.hotkeyMode = "hybrid"
        schema1HybridPrefs.modifierTrigger = nil
        let schema1Hybrid = PortableConfiguration(
            schemaVersion: 1,
            workflowList: base.workflowList,
            glossaryList: base.glossaryList,
            replacementList: base.replacementList,
            providerProfiles: base.providerProfiles,
            preferences: schema1HybridPrefs
        )
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(schema1Hybrid)
        }
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try JSONEncoder().encode(schema1Hybrid))
        }

        var schema1WithTrigger = try jsonObject(from: base)
        var s1Prefs = try #require(schema1WithTrigger["preferences"] as? [String: Any])
        s1Prefs["modifierTrigger"] = NSNull()
        schema1WithTrigger["preferences"] = s1Prefs
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(schema1WithTrigger))
        }
        s1Prefs["modifierTrigger"] = "fn"
        schema1WithTrigger["preferences"] = s1Prefs
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(schema1WithTrigger))
        }
        var schema1ModelTriggerPrefs = base.preferences
        schema1ModelTriggerPrefs.modifierTrigger = "fn"
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.encode(PortableConfiguration(
                schemaVersion: 1,
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: schema1ModelTriggerPrefs
            ))
        }

        // Schema 2 rejects missing/null modifierTrigger, unknown values, unknown hotkeyMode, and dictateWithFnKey mismatches.
        let invalidSchema2Cases: [(String, String?, Bool)] = [
            ("hold", nil, false),
            ("hybrid", nil, false),
            ("hybrid", "leftCommand", false),
            ("double", "off", false),
            ("hybrid", "fn", false),
            ("hybrid", "off", true),
            ("hold", "rightCommand", true),
            ("toggle", "rightOption", true),
        ]
        for (mode, trigger, fnFlag) in invalidSchema2Cases {
            var prefs = base.preferences
            prefs.hotkeyMode = mode
            prefs.modifierTrigger = trigger
            prefs.dictateWithFnKey = fnFlag
            let config = PortableConfiguration(
                schemaVersion: 2,
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(config)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(config))
            }
        }
    }

    @Test
    func schema3RulesEnforceBackgroundAudioModeAndWorkflowOverridesSymmetrically() throws {
        #expect(PortablePreferences.validBackgroundAudioModes == Set(BackgroundAudioMode.allCases.map(\.rawValue)))

        let base = sampleConfiguration()

        // requiredSchemaVersion picks 1, 2, or 3 based on preferences and workflow overrides.
        var s1Prefs = base.preferences
        s1Prefs.hotkeyMode = "hold"
        s1Prefs.modifierTrigger = nil
        s1Prefs.backgroundAudioMode = nil
        #expect(PortableConfiguration.requiredSchemaVersion(for: s1Prefs, workflows: base.workflowList.workflows) == 1)

        var s3ByPref = s1Prefs
        s3ByPref.backgroundAudioMode = "mute"
        #expect(PortableConfiguration.requiredSchemaVersion(for: s3ByPref, workflows: base.workflowList.workflows) == 3)

        var workflowWithOverride = base.workflowList.workflows[0]
        workflowWithOverride.backgroundAudio = .mute
        #expect(PortableConfiguration.requiredSchemaVersion(for: s1Prefs, workflows: [workflowWithOverride]) == 3)

        // Valid schema 3 documents round-trip with 33 preference keys and schemaVersion 3.
        for (bgMode, legacyFlag, workflowOverride) in [
            ("keepPlaying", false, BackgroundAudioMode.mute as BackgroundAudioMode?),
            ("lower", true, .keepPlaying),
            ("mute", true, nil),
            ("mute", true, .lower),
        ] {
            var prefs = base.preferences
            prefs.hotkeyMode = "hold"
            prefs.modifierTrigger = "off"
            prefs.dictateWithFnKey = false
            prefs.backgroundAudioMode = bgMode
            prefs.lowerOtherAudioWhileRecording = legacyFlag
            var wf = base.workflowList.workflows[0]
            wf.backgroundAudio = workflowOverride
            let wl = WorkflowList(workflows: [wf])
            let config = PortableConfiguration(
                workflowList: wl,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(config.schemaVersion == 3)
            let data = try ConfigurationCodec.encode(config)
            let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let prefObj = try #require(obj["preferences"] as? [String: Any])
            #expect(obj["schemaVersion"] as? Int == 3)
            #expect(prefObj.count == 33)
            #expect(prefObj["backgroundAudioMode"] as? String == bgMode)
            let decoded = try ConfigurationCodec.decode(data)
            #expect(decoded == config)
            #expect(decoded.schemaVersion == 3)
            #expect(decoded.workflowList.workflows[0].backgroundAudio == workflowOverride)
            try ConfigurationCodec.validate(decoded)
        }

        // Schema 1 and Schema 2 reject backgroundAudioMode key (including explicit null) and workflow overrides.
        for version in [1, 2] {
            var basePrefs = base.preferences
            basePrefs.hotkeyMode = "hold"
            basePrefs.dictateWithFnKey = false
            basePrefs.modifierTrigger = version == 2 ? "off" : nil
            basePrefs.backgroundAudioMode = nil
            let cleanConfig = PortableConfiguration(
                schemaVersion: version,
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: basePrefs
            )
            var rawDoc = try jsonObject(from: cleanConfig)
            var rawPrefs = try #require(rawDoc["preferences"] as? [String: Any])
            rawPrefs["backgroundAudioMode"] = NSNull()
            rawDoc["preferences"] = rawPrefs
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(rawDoc))
            }
            rawPrefs["backgroundAudioMode"] = "lower"
            rawDoc["preferences"] = rawPrefs
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(rawDoc))
            }

            var modelWithBG = basePrefs
            modelWithBG.backgroundAudioMode = "lower"
            modelWithBG.lowerOtherAudioWhileRecording = true
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(PortableConfiguration(
                    schemaVersion: version,
                    workflowList: base.workflowList,
                    glossaryList: base.glossaryList,
                    replacementList: base.replacementList,
                    providerProfiles: base.providerProfiles,
                    preferences: modelWithBG
                ))
            }

            // Workflow override rejected under schema 1 and schema 2 in both encode and decode.
            let overrideWorkflowList = WorkflowList(workflows: [workflowWithOverride])
            let configWithOverride = PortableConfiguration(
                schemaVersion: version,
                workflowList: overrideWorkflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: basePrefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(configWithOverride)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(configWithOverride))
            }
        }

        // Schema 3 rejects missing/null backgroundAudioMode, unknown mode, mirror mismatches, and invalid schema-2 fields.
        let invalidSchema3Cases: [(String, String?, Bool, String?, Bool)] = [
            ("hold", "off", false, nil, false),
            ("hold", "off", false, "pause", true),
            ("hold", "off", false, "keepPlaying", true),
            ("hold", "off", false, "lower", false),
            ("hold", "off", false, "mute", false),
            ("hold", nil, false, "mute", true),
            ("hold", "fn", false, "mute", true),
            ("double", "off", false, "mute", true),
        ]
        for (hotkey, trigger, fnFlag, bgMode, legacyFlag) in invalidSchema3Cases {
            var prefs = base.preferences
            prefs.hotkeyMode = hotkey
            prefs.modifierTrigger = trigger
            prefs.dictateWithFnKey = fnFlag
            prefs.backgroundAudioMode = bgMode
            prefs.lowerOtherAudioWhileRecording = legacyFlag
            let config = PortableConfiguration(
                schemaVersion: 3,
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(config)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(config))
            }
        }

        // Unknown workflow backgroundAudio or override on a selection workflow is rejected on decode.
        var validS3Prefs = base.preferences
        validS3Prefs.modifierTrigger = "off"
        validS3Prefs.dictateWithFnKey = false
        validS3Prefs.backgroundAudioMode = "mute"
        validS3Prefs.lowerOtherAudioWhileRecording = true
        let validS3 = PortableConfiguration(
            schemaVersion: 3,
            workflowList: base.workflowList,
            glossaryList: base.glossaryList,
            replacementList: base.replacementList,
            providerProfiles: base.providerProfiles,
            preferences: validS3Prefs
        )

        var badWorkflowValue = try jsonObject(from: validS3)
        var badWL = try #require(badWorkflowValue["workflowList"] as? [String: Any])
        var badWFs = try #require(badWL["workflows"] as? [[String: Any]])
        badWFs[0]["backgroundAudio"] = "duck"
        badWL["workflows"] = badWFs
        badWorkflowValue["workflowList"] = badWL
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(badWorkflowValue))
        }

        var selectionOverride = try jsonObject(from: validS3)
        var selWL = try #require(selectionOverride["workflowList"] as? [String: Any])
        var selWFs = try #require(selWL["workflows"] as? [[String: Any]])
        selWFs[0]["input"] = "selection"
        selWFs[0]["backgroundAudio"] = "mute"
        selWL["workflows"] = selWFs
        selectionOverride["workflowList"] = selWL
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(try encodeJSON(selectionOverride))
        }
    }

    @Test
    func schema4RulesEnforceExamplesAndCategoryRoutingSymmetricallyWhileKeepingLowerSchemasUnchanged() throws {
        let base = sampleConfiguration()

        // requiredSchemaVersion picks 1 when examples & categoryRouting are empty, 4 when either is non-empty.
        var s1Prefs = base.preferences
        s1Prefs.hotkeyMode = "hold"
        s1Prefs.modifierTrigger = nil
        s1Prefs.backgroundAudioMode = nil
        #expect(PortableConfiguration.requiredSchemaVersion(for: s1Prefs, workflows: base.workflowList.workflows, categoryRouting: [:]) == 1)

        var customWithExamples = base.workflowList.workflows[2]
        let exampleA = FewShotExample(input: "deploy api", output: "Deploy the API.")
        let emptyDraft = FewShotExample(input: "", output: "")
        customWithExamples.examples = [exampleA, emptyDraft]
        #expect(PortableConfiguration.requiredSchemaVersion(for: s1Prefs, workflows: [customWithExamples], categoryRouting: [:]) == 4)
        #expect(PortableConfiguration.requiredSchemaVersion(
            for: s1Prefs,
            workflows: base.workflowList.workflows,
            categoryRouting: [.coding: customWithExamples.id]
        ) == 4)

        // Valid schema 4 round-trips examples (including empty drafts) and categoryRouting cleanly.
        var s4Prefs = s1Prefs
        s4Prefs.modifierTrigger = "off"
        s4Prefs.dictateWithFnKey = false
        s4Prefs.backgroundAudioMode = "keepPlaying"
        s4Prefs.lowerOtherAudioWhileRecording = false
        let s4WorkflowList = WorkflowList(
            workflows: [base.workflowList.workflows[0], customWithExamples],
            activeWorkflowID: base.workflowList.workflows[0].id,
            appRouting: ["com.apple.mail": base.workflowList.workflows[0].id],
            categoryRouting: [.mail: base.workflowList.workflows[0].id, .coding: customWithExamples.id]
        )
        let s4Config = PortableConfiguration(
            workflowList: s4WorkflowList,
            glossaryList: base.glossaryList,
            replacementList: base.replacementList,
            providerProfiles: base.providerProfiles,
            preferences: s4Prefs
        )
        #expect(s4Config.schemaVersion == 4)
        let s4Data = try ConfigurationCodec.encode(s4Config)
        let s4Obj = try #require(JSONSerialization.jsonObject(with: s4Data) as? [String: Any])
        #expect(s4Obj["schemaVersion"] as? Int == 4)
        let decodedS4 = try ConfigurationCodec.decode(s4Data)
        #expect(decodedS4 == s4Config)
        #expect(decodedS4.workflowList.workflows[1].examples == [exampleA, emptyDraft])
        #expect(decodedS4.workflowList.categoryRouting == [.mail: base.workflowList.workflows[0].id, .coding: customWithExamples.id])
        try ConfigurationCodec.validate(decodedS4)

        // Schema 1, 2, and 3 reject workflow examples and categoryRouting symmetrically on encode and decode (including explicit empty/null keys).
        for version in [1, 2, 3] {
            var prefs = s1Prefs
            prefs.dictateWithFnKey = false
            prefs.modifierTrigger = version >= 2 ? "off" : nil
            prefs.backgroundAudioMode = version >= 3 ? "keepPlaying" : nil
            prefs.lowerOtherAudioWhileRecording = false

            let withExamples = PortableConfiguration(
                schemaVersion: version,
                workflowList: WorkflowList(workflows: [customWithExamples]),
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(withExamples)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(withExamples))
            }

            let withCategories = PortableConfiguration(
                schemaVersion: version,
                workflowList: WorkflowList(workflows: base.workflowList.workflows, categoryRouting: [.mail: base.workflowList.workflows[0].id]),
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(withCategories)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(withCategories))
            }

            // Explicit empty/null keys in raw JSON under schemas 1-3 are also rejected.
            let clean = PortableConfiguration(
                schemaVersion: version,
                workflowList: base.workflowList,
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: prefs
            )
            var rawWithEmptyCat = try jsonObject(from: clean)
            var rawWL = try #require(rawWithEmptyCat["workflowList"] as? [String: Any])
            rawWL["categoryRouting"] = [:]
            rawWithEmptyCat["workflowList"] = rawWL
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(rawWithEmptyCat))
            }

            var rawWithEmptyExamples = try jsonObject(from: clean)
            var rawWLEx = try #require(rawWithEmptyExamples["workflowList"] as? [String: Any])
            var rawWFs = try #require(rawWLEx["workflows"] as? [[String: Any]])
            rawWFs[2]["examples"] = []
            rawWLEx["workflows"] = rawWFs
            rawWithEmptyExamples["workflowList"] = rawWLEx
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(rawWithEmptyExamples))
            }
        }

        // Schema 4 rejects unknown category raw value, dangling category workflow UUID, examples on non-custom workflow,
        // duplicate example IDs within a workflow, and >20 examples per workflow (.tooManyRecords).
        let s4JSON = try jsonObject(from: s4Config)

        do {
            var doc = s4JSON
            var wl = try #require(doc["workflowList"] as? [String: Any])
            wl["categoryRouting"] = ["unknownCategory": base.workflowList.workflows[0].id.uuidString]
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            var doc = s4JSON
            var wl = try #require(doc["workflowList"] as? [String: Any])
            wl["categoryRouting"] = ["mail": UUID().uuidString]
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            // Non-custom workflow with examples in raw JSON is rejected before normalization can strip them.
            var doc = s4JSON
            var wl = try #require(doc["workflowList"] as? [String: Any])
            var wfs = try #require(wl["workflows"] as? [[String: Any]])
            wfs[0]["examples"] = [["id": UUID().uuidString, "input": "hi", "output": "hello"]]
            wl["workflows"] = wfs
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
        do {
            // Duplicate example UUIDs within one workflow are rejected on both encode and decode.
            let dupID = UUID()
            var dupCustom = customWithExamples
            dupCustom.examples = [
                FewShotExample(id: dupID, input: "a", output: "b"),
                FewShotExample(id: dupID, input: "c", output: "d"),
            ]
            let dupConfig = PortableConfiguration(
                schemaVersion: 4,
                workflowList: WorkflowList(workflows: [dupCustom]),
                glossaryList: base.glossaryList,
                replacementList: base.replacementList,
                providerProfiles: base.providerProfiles,
                preferences: s4Prefs
            )
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.encode(dupConfig)
            }
            #expect(throws: ConfigurationCodecError.invalidDocument) {
                _ = try ConfigurationCodec.decode(try JSONEncoder().encode(dupConfig))
            }
        }
        do {
            // 21 examples in raw JSON throws .tooManyRecords before Workflow.normalizeInput can truncate them.
            var doc = s4JSON
            var wl = try #require(doc["workflowList"] as? [String: Any])
            var wfs = try #require(wl["workflows"] as? [[String: Any]])
            wfs[1]["examples"] = (0...FewShotExample.maximumPerWorkflow).map { i in
                ["id": UUID().uuidString, "input": "in \(i)", "output": "out \(i)"]
            }
            wl["workflows"] = wfs
            doc["workflowList"] = wl
            #expect(throws: ConfigurationCodecError.tooManyRecords) {
                _ = try ConfigurationCodec.decode(try encodeJSON(doc))
            }
        }
    }
}
