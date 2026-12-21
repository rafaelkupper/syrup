import Foundation
import Testing
@testable import Syrup

@MainActor
struct AppSettingsTests {
    @Test
    func defaultSettingsUseMilestone7Values() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.hotkeyMode == .hold)
        #expect(settings.dictationLocaleID == AppSettings.defaultDictationLocaleID)
        #expect(settings.targetLanguage == "English")
        #expect(settings.tonePreset == .neutral)
        #expect(settings.customToneText == "")
        #expect(settings.baseURL == AppSettings.defaultBaseURL)
        #expect(settings.modelName == AppSettings.defaultModelName)
        #expect(settings.translationProvider == .openAICompatible)
        #expect(settings.codexPath == "")
        #expect(settings.codexModel == AppSettings.defaultCodexModel)
        #expect(settings.playSounds)
        #expect(settings.playStartSound == false)
        #expect(settings.playStopSound == false)
        #expect(settings.soundVolume == 1.0)
        #expect(settings.successSound == .chime)
        #expect(settings.lowerOtherAudioWhileRecording == false)
        #expect(settings.autoPasteEnabled == false)
        #expect(settings.markClipboardTransient == false)
        #expect(settings.streamingDeliveryEnabled == false)
        #expect(settings.persistHistory == false)
        #expect(settings.showRecordingCue)
        #expect(settings.includeCommonTechTerms)
        #expect(settings.glossaryProposals == GlossaryProposalList())
        #expect(settings.showLiveTranscript)
        #expect(settings.workflowList.workflows.count == 1)
        #expect(settings.activeWorkflow.name == "Translate")
        #expect(settings.maximumRecordingDurationSeconds == AppSettings.defaultMaximumRecordingDurationSeconds)
        #expect(settings.maximumRecordingDurationNanoseconds == 120_000_000_000)
        #expect(userDefaults.string(forKey: "dictationLocaleID") == AppSettings.defaultDictationLocaleID)
        #expect(userDefaults.bool(forKey: AppSettings.dictationDefaultMigrationMarkerKey))
    }

    @Test
    func glossaryProposalsPersistAndReloadAsVersionedBlob() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        let open = GlossaryProposal(
            id: UUID(),
            term: "Syrup",
            mishearings: ["sirup"],
            confidence: 0.8,
            createdAt: Date(timeIntervalSince1970: 123)
        )
        let dismissed = GlossaryProposal(
            id: UUID(),
            term: "Codex",
            mishearings: ["code ex"],
            confidence: 0.9,
            createdAt: Date(timeIntervalSince1970: 456)
        )

        #expect(settings.addGlossaryProposal(open))
        #expect(settings.addGlossaryProposal(dismissed))
        settings.dismissGlossaryProposal(id: dismissed.id)

        let reloaded = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        let data = try #require(userDefaults.data(forKey: "glossaryProposalsV1"))
        let decoded = try JSONDecoder().decode(GlossaryProposalList.self, from: data)

        #expect(reloaded.glossaryProposals == settings.glossaryProposals)
        #expect(decoded == settings.glossaryProposals)
        #expect(reloaded.glossaryProposals.proposals == [open])
        #expect(reloaded.glossaryProposals.dismissedKeys == ["codex"])
    }

    @Test
    func milestone7SettingsPersistRawValuesInUserDefaults() async throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        settings.hotkeyMode = .toggle
        settings.dictationLocaleID = "pt-BR"
        settings.targetLanguage = "German"
        settings.tonePreset = .custom
        settings.customToneText = "Use a formal register."
        settings.baseURL = "http://localhost:11434/v1"
        settings.modelName = "llama3.2"
        settings.translationProvider = .codexCLI
        settings.codexPath = "/example/bin/codex"
        settings.codexModel = "gpt-5.4-mini"
        settings.playSounds = false
        settings.backgroundAudioMode = .lower
        settings.autoPasteEnabled = true
        settings.markClipboardTransient = true
        settings.streamingDeliveryEnabled = true
        await settings.attachedOptIns(history: enabledHistoryStore()).setPersistHistory(true)
        settings.showRecordingCue = false
        settings.includeCommonTechTerms = false
        settings.showLiveTranscript = false
        settings.maximumRecordingDurationSeconds = 180
        settings.selectedMicrophoneID = "input-device-uid"

        let reloadedSettings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(reloadedSettings.hotkeyMode == .toggle)
        #expect(reloadedSettings.dictationLocaleID == "pt-BR")
        #expect(reloadedSettings.targetLanguage == "German")
        #expect(reloadedSettings.tonePreset == .custom)
        #expect(reloadedSettings.customToneText == "Use a formal register.")
        #expect(reloadedSettings.baseURL == "http://localhost:11434/v1")
        #expect(reloadedSettings.modelName == "llama3.2")
        #expect(reloadedSettings.translationProvider == .codexCLI)
        #expect(reloadedSettings.codexPath == "/example/bin/codex")
        #expect(reloadedSettings.codexModel == "gpt-5.4-mini")
        #expect(reloadedSettings.playSounds == false)
        #expect(reloadedSettings.lowerOtherAudioWhileRecording)
        #expect(reloadedSettings.autoPasteEnabled)
        #expect(reloadedSettings.markClipboardTransient)
        #expect(reloadedSettings.streamingDeliveryEnabled)
        #expect(reloadedSettings.persistHistory)
        #expect(reloadedSettings.showRecordingCue == false)
        #expect(reloadedSettings.includeCommonTechTerms == false)
        #expect(reloadedSettings.showLiveTranscript == false)
        #expect(reloadedSettings.maximumRecordingDurationSeconds == 180)
        #expect(reloadedSettings.selectedMicrophoneID == "input-device-uid")
        #expect(userDefaults.string(forKey: "hotkeyMode") == "toggle")
        #expect(userDefaults.string(forKey: "tonePreset") == "custom")
        #expect(userDefaults.string(forKey: "baseURL") == "http://localhost:11434/v1")
        #expect(userDefaults.string(forKey: "translationProvider") == "codex_cli")
        #expect(userDefaults.object(forKey: "lowerOtherAudioWhileRecording") as? Bool == true)
        #expect(userDefaults.bool(forKey: "autoPasteEnabled"))
        #expect(userDefaults.object(forKey: "markClipboardTransient") as? Bool == true)
        #expect(userDefaults.bool(forKey: "streamingDeliveryEnabled"))
        #expect(userDefaults.bool(forKey: "persistHistory"))
        #expect(userDefaults.bool(forKey: "includeCommonTechTerms") == false)
        #expect(userDefaults.string(forKey: "codexPath") == "/example/bin/codex")
        #expect(userDefaults.string(forKey: "codexModel") == "gpt-5.4-mini")
        #expect(userDefaults.integer(forKey: "maximumRecordingDurationSeconds") == 180)
        #expect(userDefaults.object(forKey: "apiKey") == nil)
    }

    /// One owner per settings. Before the app attaches its store, an opt-out is refused: a file from
    /// an earlier launch may be on disk with nothing attached to delete it. Once attached, turning
    /// history off works.
    @Test
    func anOptOutBeforeTheStoresAreAttachedIsRefused() async throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.privacyOptIns === settings.privacyOptIns)

        await settings.privacyOptIns.setPersistHistory(true)
        await settings.privacyOptIns.setPersistHistory(false)
        #expect(settings.persistHistory, "Refused, so it stays on")

        settings.privacyOptIns.attach(history: enabledHistoryStore())
        await settings.privacyOptIns.setPersistHistory(false)
        #expect(settings.persistHistory == false)
    }

    /// The language check awaits Speech. A workflow switch meanwhile must not move the replacement
    /// onto the newly active workflow.
    @Test
    func aDictationLocaleReplacementStaysOnTheWorkflowItWasFoundFor() async throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        let first = settings.activeWorkflow.id
        settings.updateWorkflow(id: first) { $0.dictationLocaleID = "xx-XX" }
        let second = settings.addWorkflow(from: WorkflowTemplate(id: "other", name: "Other", kind: .transcribeOnly(cleanup: false)))
        settings.updateWorkflow(id: second) { $0.dictationLocaleID = "pt-BR" }
        settings.setActiveWorkflowID(first)

        await settings.refreshActiveDictationLocale { localeID in
            #expect(localeID == "xx-XX")
            settings.setActiveWorkflowID(second)
            return "en-US"
        }

        #expect(settings.workflow(id: first).dictationLocaleID == "en-US")
        #expect(settings.workflow(id: second).dictationLocaleID == "pt-BR")
    }

    @Test
    func aDictationLocaleEditedDuringTheCheckIsKept() async throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        let workflow = settings.activeWorkflow.id
        settings.updateWorkflow(id: workflow) { $0.dictationLocaleID = "xx-XX" }

        await settings.refreshActiveDictationLocale { _ in
            settings.updateWorkflow(id: workflow) { $0.dictationLocaleID = "fr-FR" }
            return "en-US"
        }

        #expect(settings.workflow(id: workflow).dictationLocaleID == "fr-FR")
    }

    @Test
    func invalidPersistedEnumValuesFallBackToSafeDefaults() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        userDefaults.set("sideways", forKey: "hotkeyMode")
        userDefaults.set("verbose-but-not-a-preset", forKey: "tonePreset")
        userDefaults.set("backend-api", forKey: "translationProvider")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.hotkeyMode == .hold)
        #expect(settings.tonePreset == .neutral)
        #expect(settings.translationProvider == .openAICompatible)
    }

    @Test
    func translationProviderLatencyHintsExplainFastAndSlowPaths() {
        #expect(TranslationProvider.openAICompatible.latencyHint == "Low latency: direct API request.")
        #expect(TranslationProvider.codexCLI.latencyHint == "Slower: launches the Codex CLI for each translation.")
        #expect(TranslationProvider.appleOnDevice.latencyHint == "Fast and private: runs entirely on this Mac.")
    }

    @Test
    func workflowListMigratesFromFlatSettingsAndPersistsAsBlob() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        userDefaults.set("German", forKey: "targetLanguage")
        userDefaults.set("custom", forKey: "tonePreset")
        userDefaults.set("Use a formal register.", forKey: "customToneText")
        userDefaults.set("fr-FR", forKey: "dictationLocaleID")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.activeWorkflow.name == "Translate")
        #expect(settings.activeWorkflow.dictationLocaleID == "fr-FR")
        #expect(settings.activeWorkflow.kind == .translation(
            targetLanguage: "German",
            tonePreset: .custom,
            customToneText: "Use a formal register."
        ))
        #expect(userDefaults.data(forKey: "workflowListV3") != nil)
    }

    /// A corrupt current list beside a valid older one loads the older one, not the default workflow;
    /// the corrupt one keeps its backup.
    @Test
    func aCorruptCurrentWorkflowListFallsBackToTheOlderOne() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let corrupt = Data([0xFF])
        userDefaults.set(corrupt, forKey: "workflowListV3")
        userDefaults.set(Data(
            #"{"version":1,"workflows":[{"id":"00000000-0000-0000-0000-000000000001","name":"Legacy Polish","kind":{"custom":{"instruction":"Polish this.","enforceOutputContract":true}},"dictationLocaleID":"pt-BR","translationProvider":null}],"activeWorkflowID":"00000000-0000-0000-0000-000000000001"}"#.utf8
        ), forKey: "workflowListV1")

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })

        #expect(settings.activeWorkflow.name == "Legacy Polish")
        #expect(settings.workflowList.version == 3)
        #expect(userDefaults.data(forKey: AppSettings.unusableBlobBackupKey(for: corrupt, key: "workflowListV3")) == corrupt)
    }

    @Test
    func adaptiveWorkflowListVersioningRepairsMislabeledPolishAndMatchesOldThreeCaseReader() throws {
        let suiteName = testDomainName("AdaptivePolishVersion")
        let defaults = try #require(TestDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Valid formatted V3 blob without Polish loads untouched (no byte rewrite) and stays V3.
        let translateID = UUID()
        let formattedV3 = Data("""
        {
          "version" : 3,
          "workflows" : [
            {
              "id" : "\(translateID.uuidString)",
              "name" : "Polish",
              "kind" : { "custom" : { "instruction" : "Keep my custom prompt.", "enforceOutputContract" : true } },
              "dictationLocaleID" : "pt-BR",
              "translationProvider" : null
            }
          ],
          "appRouting" : {},
          "activeWorkflowID" : "\(translateID.uuidString)"
        }
        """.utf8)
        defaults.set(formattedV3, forKey: "workflowListV3")

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.workflowList.version == 3)
        #expect(defaults.data(forKey: "workflowListV3") == formattedV3)
        // Existing saved custom workflow named "Polish" is never silently migrated.
        #expect(settings.activeWorkflow.kind == .custom(instruction: "Keep my custom prompt.", enforceOutputContract: true))
        #expect(try JSONDecoder().decode(FrozenThreeCaseWorkflowListMirror.self, from: formattedV3).version == 3)

        // 2. Adding a native Polish workflow bumps stored blob to V4 (protected from old V3 reader).
        let polishTemplate = try #require(WorkflowTemplate.templates().first { $0.id == "polish" })
        let polishID = settings.addWorkflow(from: polishTemplate)
        #expect(settings.workflowList.version == 4)
        let storedV4 = try #require(defaults.data(forKey: "workflowListV3"))
        let v4Header = try JSONDecoder().decode(FrozenVersionHeaderMirror.self, from: storedV4)
        #expect(v4Header.version == 4)
        #expect(v4Header.version > FrozenThreeCaseWorkflowListMirror.maxSupportedVersion)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(FrozenThreeCaseWorkflowListMirror.self, from: storedV4)
        }

        // Reloading a valid V4 blob keeps exact bytes and version 4.
        let reloadedV4 = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloadedV4.workflowList.version == 4)
        #expect(defaults.data(forKey: "workflowListV3") == storedV4)

        // 3. Adding a second Polish workflow and deleting one keeps V4; deleting the last returns to V3.
        let secondPolishID = reloadedV4.addWorkflow(from: polishTemplate)
        #expect(reloadedV4.workflowList.version == 4)
        reloadedV4.deleteWorkflow(id: secondPolishID)
        #expect(reloadedV4.workflowList.version == 4)
        reloadedV4.deleteWorkflow(id: polishID)
        #expect(reloadedV4.workflowList.version == 3)
        let downgradedV3 = try #require(defaults.data(forKey: "workflowListV3"))
        let decodedByOldReader = try JSONDecoder().decode(FrozenThreeCaseWorkflowListMirror.self, from: downgradedV3)
        #expect(decodedByOldReader.version == 3)
        #expect(decodedByOldReader.workflows.count == 1)

        // 4. Updating a workflow to Polish bumps V3 -> V4, and updating back drops V4 -> V3.
        reloadedV4.updateWorkflow(id: translateID) {
            $0.kind = .polish(intensity: .heavy, tonePreset: .concise, customToneText: "")
        }
        #expect(reloadedV4.workflowList.version == 4)
        reloadedV4.updateWorkflow(id: translateID) {
            $0.kind = .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: "")
        }
        #expect(reloadedV4.workflowList.version == 3)

        // 5. Mislabeled pre-4 Polish blob is repaired to V4 on load without losing data or creating a backup.
        let mislabeledID = UUID()
        let mislabeledBlob = Data("""
        {
          "version": 3,
          "workflows": [
            {
              "id": "\(mislabeledID.uuidString)",
              "name": "Mislabeled Polish",
              "kind": { "polish": { "tonePreset": "friendly", "customToneText": "" } },
              "dictationLocaleID": "en-US",
              "translationProvider": null
            }
          ],
          "appRouting": {},
          "activeWorkflowID": "\(mislabeledID.uuidString)"
        }
        """.utf8)
        defaults.set(mislabeledBlob, forKey: "workflowListV3")
        let repaired = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(repaired.workflowList.version == 4)
        #expect(repaired.activeWorkflow.kind == .polish(intensity: .standard, tonePreset: .friendly, customToneText: ""))
        let repairedStored = try #require(defaults.data(forKey: "workflowListV3"))
        #expect(try JSONDecoder().decode(WorkflowList.self, from: repairedStored).version == 4)
        let backups = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("workflowListV3.unreadable.") }
        #expect(backups.isEmpty)

        // 6. Future version-5 blob loads default workflow and is never overwritten.
        let futureV5 = Data(#"{"version":5,"workflows":[{"kind":{"futureKind":{}}}]}"#.utf8)
        defaults.set(futureV5, forKey: "workflowListV3")
        let futureSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(futureSettings.workflowList.workflows.map(\.name) == ["Translate"])
        futureSettings.addWorkflow(from: polishTemplate)
        #expect(defaults.data(forKey: "workflowListV3") == futureV5)
        let backupsAfterFuture = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("workflowListV3.unreadable.") }
        #expect(backupsAfterFuture.isEmpty)

        // 7. Corrupt V3 falling back to a mislabeled legacy V1 Polish blob repairs version to 4.
        defaults.set(Data([0xFF]), forKey: "workflowListV3")
        let mislabeledLegacy = Data("""
        {
          "version": 1,
          "workflows": [
            {
              "id": "\(mislabeledID.uuidString)",
              "name": "Legacy Polish",
              "kind": { "polish": { "intensity": "light", "tonePreset": "neutral", "customToneText": "" } },
              "dictationLocaleID": "en-US",
              "translationProvider": null
            }
          ],
          "activeWorkflowID": "\(mislabeledID.uuidString)"
        }
        """.utf8)
        defaults.set(mislabeledLegacy, forKey: "workflowListV1")
        let recoveredFromLegacy = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(recoveredFromLegacy.workflowList.version == 4)
        #expect(recoveredFromLegacy.activeWorkflow.kind == .polish(intensity: .light, tonePreset: .neutral, customToneText: ""))
    }

    @Test
    func versionOneWorkflowBlobUpgradesWithoutLosingWorkflows() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let workflowID = "00000000-0000-0000-0000-000000000001"
        let blob = Data(
            #"{"version":1,"workflows":[{"id":"00000000-0000-0000-0000-000000000001","name":"Legacy Polish","kind":{"custom":{"instruction":"Polish this.","enforceOutputContract":true}},"dictationLocaleID":"pt-BR","translationProvider":null}],"activeWorkflowID":"00000000-0000-0000-0000-000000000001"}"#.utf8
        )
        userDefaults.set(blob, forKey: "workflowListV1")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.workflowList.version == 3)
        #expect(settings.activeWorkflow.id == UUID(uuidString: workflowID))
        #expect(settings.activeWorkflow.name == "Legacy Polish")

        let upgradedData = try #require(userDefaults.data(forKey: "workflowListV3"))
        let upgraded = try JSONDecoder().decode(WorkflowList.self, from: upgradedData)
        #expect(upgraded.version == 3)
        #expect(upgraded.workflows.map(\.name) == ["Legacy Polish"])
    }

    @Test
    func versionTwoWorkflowBlobDecodesThroughMigrationScaffold() throws {
        let blob = Data(
            #"{"version":2,"workflows":[{"id":"00000000-0000-0000-0000-000000000001","name":"Pre-Context Workflow","kind":{"custom":{"instruction":"Polish this.","enforceOutputContract":true}},"dictationLocaleID":"pt-BR","translationProvider":null}],"activeWorkflowID":"00000000-0000-0000-0000-000000000001"}"#.utf8
        )

        let decoded = try JSONDecoder().decode(WorkflowList.self, from: blob)
        let workflow = try #require(decoded.workflows.first)

        #expect(decoded.version == 2)
        #expect(workflow.name == "Pre-Context Workflow")
        #expect(workflow.dictationLocaleID == "pt-BR")
        #expect(workflow.translationProvider == nil)
        #expect(workflow.input == .voice)
        #expect(workflow.includeSelectionContext == false)
    }

    @Test
    func contextualRunSnapshotExcludesCapturedSelection() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        settings.addGlossaryTerm(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))
        let workflowKind = WorkflowKind.custom(
            instruction: "Draft a concise reply.",
            enforceOutputContract: true
        )
        settings.updateWorkflow(id: settings.activeWorkflow.id) { workflow in
            workflow.name = "Reply Draft"
            workflow.kind = workflowKind
            workflow.includeSelectionContext = true
        }

        let configuration = settings.runConfiguration(
            workflowID: nil,
            contextText: "private selected text"
        )
        let snapshotInstruction: String
        switch configuration.transformation {
        case .contextual(let workflowName, let instruction):
            #expect(workflowName == "Reply Draft")
            snapshotInstruction = instruction
        case .translation, .polish, .custom, .revision:
            Issue.record("Expected a contextual snapshot")
            return
        }

        #expect(configuration.instruction.contains("private selected text"))
        #expect(configuration.instruction.contains("- Syrup"))
        #expect(configuration.speechVocabulary.first == "Syrup")
        #expect(configuration.speechVocabulary.dropFirst().first == "deploy")
        #expect(configuration.speechVocabulary.count == PromptBuilder.maximumGlossaryTerms)
        #expect(snapshotInstruction == PromptBuilder.instruction(
            for: workflowKind,
            glossary: settings.glossaryList
        ))
        #expect(snapshotInstruction.contains("private selected text") == false)
        let snapshotData = try JSONEncoder().encode(configuration.transformation)
        #expect(String(decoding: snapshotData, as: UTF8.self).contains("private selected text") == false)
    }

    @Test
    func runConfigurationDefaultsToDictationWithoutCapturedContext() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        let configuration = settings.runConfiguration(workflowID: nil)

        #expect(configuration.purpose == .dictation)
        #expect(configuration.contextText == nil)
        #expect(configuration.speechVocabulary == Array(
            CommonTechTerms.terms.prefix(PromptBuilder.maximumGlossaryTerms)
        ))
    }

    @Test
    func workflowMutationsPreserveLastWorkflowInvariant() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        let originalID = settings.activeWorkflow.id

        settings.deleteWorkflow(id: originalID)
        #expect(settings.workflowList.workflows.count == 1)

        settings.addWorkflow(from: WorkflowTemplate.templates()[1])
        #expect(settings.workflowList.workflows.count == 2)
        #expect(settings.activeWorkflow.name == "Polish")

        settings.updateWorkflow(id: settings.activeWorkflow.id) { workflow in
            workflow.input = .selection
            workflow.includeSelectionContext = true
        }

        settings.duplicateWorkflow(id: settings.activeWorkflow.id)
        #expect(settings.workflowList.workflows.count == 3)
        #expect(settings.activeWorkflow.name == "Polish Copy")
        #expect(settings.activeWorkflow.input == .selection)
        #expect(settings.activeWorkflow.includeSelectionContext)
    }

    @Test(arguments: [
        "en",
        "en-US",
        "en_US",
    ])
    func accidentalEnglishDictationDefaultMigratesOnceToPortugueseBrazil(englishLocaleID: String) throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        userDefaults.set(englishLocaleID, forKey: "dictationLocaleID")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.dictationLocaleID == AppSettings.defaultDictationLocaleID)
        #expect(userDefaults.string(forKey: "dictationLocaleID") == AppSettings.defaultDictationLocaleID)
        #expect(userDefaults.bool(forKey: AppSettings.dictationDefaultMigrationMarkerKey))

        settings.dictationLocaleID = "en-US"
        let reloadedSettings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(reloadedSettings.dictationLocaleID == "en-US")
    }

    @Test
    func nonEnglishDictationLocaleSurvivesPortugueseDefaultMigration() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        userDefaults.set("fr-FR", forKey: "dictationLocaleID")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        #expect(settings.dictationLocaleID == "fr-FR")
        #expect(userDefaults.string(forKey: "dictationLocaleID") == "fr-FR")
        #expect(userDefaults.bool(forKey: AppSettings.dictationDefaultMigrationMarkerKey))
    }

    @Test
    func toneInstructionBridgesPresetAndCustomStorage() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )

        settings.toneInstruction = TonePreset.concise.instruction()
        #expect(settings.tonePreset == .concise)
        #expect(settings.toneInstruction == TonePreset.concise.instruction())

        settings.toneInstruction = "Sound like a concise support reply."
        #expect(settings.tonePreset == .custom)
        #expect(settings.customToneText == "Sound like a concise support reply.")
        #expect(settings.toneInstruction == "Sound like a concise support reply.")
    }

    @Test
    func selectedMicrophoneIDPersistsInUserDefaults() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(settings.selectedMicrophoneID == "")

        settings.selectedMicrophoneID = "input-device-uid"

        let reloadedSettings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(reloadedSettings.selectedMicrophoneID == "input-device-uid")
    }

    @Test
    func selectedMicrophoneIDDefaultsToBuiltInMicrophoneWhenAvailable() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "BuiltInMicrophoneDevice" }
        )

        #expect(settings.selectedMicrophoneID == "BuiltInMicrophoneDevice")
        #expect(userDefaults.string(forKey: "selectedMicrophoneID") == "BuiltInMicrophoneDevice")
    }

    @Test
    func playSoundsPersistsInUserDefaults() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(settings.playSounds)

        settings.playSounds = false

        let reloadedSettings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(reloadedSettings.playSounds == false)
    }

    @Test
    func successSoundPersistsAndFallsBackToDefault() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        settings.successSound = .drop
        #expect(userDefaults.string(forKey: "successSound") == "drop")

        let reloaded = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(reloaded.successSound == .drop)

        userDefaults.set("not-a-real-sound", forKey: "successSound")
        let recovered = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(recovered.successSound == .default)
    }

    @Test
    func maximumRecordingDurationIsClampedAndPersisted() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        userDefaults.set(0, forKey: "maximumRecordingDurationSeconds")

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(settings.maximumRecordingDurationSeconds == AppSettings.minimumRecordingDurationSeconds)
        #expect(userDefaults.integer(forKey: "maximumRecordingDurationSeconds") == AppSettings.minimumRecordingDurationSeconds)

        settings.maximumRecordingDurationSeconds = 9_999
        #expect(settings.maximumRecordingDurationSeconds == AppSettings.maximumRecordingDurationSecondsLimit)
        #expect(userDefaults.integer(forKey: "maximumRecordingDurationSeconds") == AppSettings.maximumRecordingDurationSecondsLimit)
    }

    @Test
    func recordingSoundSettingsPersistAndNormalizeSoundVolume() throws {
        let suiteName = testDomainName("SyrupTests")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(settings.playStartSound == false)
        #expect(settings.playStopSound == false)
        #expect(settings.soundVolume == 1.0)

        settings.playStartSound = true
        settings.playStopSound = true
        settings.soundVolume = 0.45

        let reloaded = AppSettings(
            userDefaults: userDefaults,
            defaultMicrophoneIDProvider: { "" }
        )
        #expect(reloaded.playStartSound == true)
        #expect(reloaded.playStopSound == true)
        #expect(reloaded.soundVolume == 0.45)
        #expect(userDefaults.object(forKey: "playStartSound") as? Bool == true)
        #expect(userDefaults.object(forKey: "playStopSound") as? Bool == true)
        #expect(userDefaults.object(forKey: "soundVolume") as? Double == 0.45)

        // Explicit 0.0 is preserved and not confused with a missing key.
        settings.soundVolume = 0.0
        #expect(settings.soundVolume == 0.0)
        #expect(AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" }).soundVolume == 0.0)

        // Out-of-range and non-finite writes normalize cleanly.
        settings.soundVolume = -0.5
        #expect(settings.soundVolume == 0.0)
        #expect(userDefaults.object(forKey: "soundVolume") as? Double == 0.0)

        settings.soundVolume = 1.8
        #expect(settings.soundVolume == 1.0)
        #expect(userDefaults.object(forKey: "soundVolume") as? Double == 1.0)

        for nonFinite in [Double.nan, .infinity, -.infinity] {
            settings.soundVolume = 0.25
            settings.soundVolume = nonFinite
            #expect(settings.soundVolume == 1.0)
            #expect(userDefaults.object(forKey: "soundVolume") as? Double == 1.0)
        }

        // Corrupted or out-of-range persisted values normalize on load.
        userDefaults.set(-2.0, forKey: "soundVolume")
        #expect(AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" }).soundVolume == 0.0)
        userDefaults.set(3.0, forKey: "soundVolume")
        #expect(AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" }).soundVolume == 1.0)
        userDefaults.set(Double.nan, forKey: "soundVolume")
        #expect(AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" }).soundVolume == 1.0)
        userDefaults.set("bad-type", forKey: "soundVolume")
        #expect(AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" }).soundVolume == 1.0)
    }

    @Test
    func providerProfilesPersistDuplicateWorkflowPreservesProfileAndSecretFirstDeletionIsSafe() throws {
        let suiteName = testDomainName("ProviderProfilesSettings")
        let userDefaults = try #require(TestDefaults(suiteName: suiteName))
        let storageDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(testDomainName("ProviderProfilesSecrets"), isDirectory: true)
        let keychain = KeychainStore(service: "org.syrup.SyrupTests", storageDirectory: storageDirectory)
        defer {
            let serviceDir = storageDirectory.appendingPathComponent("org.syrup.SyrupTests", isDirectory: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)
            try? FileManager.default.removeItem(at: storageDirectory)
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let settings = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.providerProfilesAreEditable)
        #expect(settings.providerProfileList.profiles.isEmpty)

        let profile = ProviderProfile(
            name: "Groq Fast",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let otherProfile = ProviderProfile(
            name: "Local Ollama",
            baseURL: "http://localhost:11434/v1",
            modelName: "llama3.2"
        )
        #expect(settings.addProviderProfile(profile))
        #expect(settings.addProviderProfile(profile) == false)
        #expect(settings.addProviderProfile(otherProfile))

        var updatedProfile = profile
        updatedProfile.modelName = "llama-3.3-70b"
        #expect(settings.updateProviderProfile(updatedProfile))
        #expect(settings.updateProviderProfile(ProviderProfile(name: "Absent", baseURL: "https://x.invalid/v1", modelName: "m")) == false)

        let reloaded = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloaded.providerProfileList.profiles == [updatedProfile, otherProfile])

        // Duplicate workflow preserves openAIProfileID.
        let primaryID = reloaded.activeWorkflow.id
        reloaded.updateWorkflow(id: primaryID) {
            $0.translationProvider = .openAICompatible
            $0.openAIProfileID = profile.id
        }
        let duplicateID = try #require(reloaded.duplicateWorkflow(id: primaryID))
        #expect(reloaded.workflow(id: duplicateID).translationProvider == .openAICompatible)
        #expect(reloaded.workflow(id: duplicateID).openAIProfileID == profile.id)

        // Attach a second workflow to otherProfile.
        let thirdID = reloaded.addWorkflow(from: WorkflowTemplate.templates()[0])
        reloaded.updateWorkflow(id: thirdID) {
            $0.translationProvider = .openAICompatible
            $0.openAIProfileID = otherProfile.id
        }

        let token = "canary-\(UUID().uuidString)"
        let otherToken = "canary-\(UUID().uuidString)"
        try keychain.save(token, for: .profile(profile.id))
        try keychain.save(otherToken, for: .profile(otherProfile.id))

        // Deleting an unknown profile returns false without touching unrelated secrets.
        let unknownID = UUID()
        let orphanToken = "canary-\(UUID().uuidString)"
        try keychain.save(orphanToken, for: .profile(unknownID))
        #expect(try reloaded.deleteProviderProfile(id: unknownID, keychainStore: keychain) == false)
        #expect(try keychain.hasSecret(for: .profile(unknownID)))

        // If secret deletion fails, profile and workflows stay untouched.
        let serviceDir = storageDirectory.appendingPathComponent("org.syrup.SyrupTests", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: serviceDir.path)
        #expect(throws: KeychainStoreError.deleteFailed) {
            _ = try reloaded.deleteProviderProfile(id: profile.id, keychainStore: keychain)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)
        #expect(reloaded.providerProfileList.profile(id: profile.id) != nil)
        #expect(reloaded.workflow(id: primaryID).openAIProfileID == profile.id)
        #expect(try keychain.hasSecret(for: .profile(profile.id)))

        // Successful deletion unlinks secret first, clears matching workflows while keeping .openAICompatible,
        // and leaves unrelated profiles/workflows untouched.
        #expect(try reloaded.deleteProviderProfile(id: profile.id, keychainStore: keychain))
        #expect(try keychain.hasSecret(for: .profile(profile.id)) == false)
        #expect(reloaded.providerProfileList.profile(id: profile.id) == nil)
        #expect(reloaded.workflow(id: primaryID).translationProvider == .openAICompatible)
        #expect(reloaded.workflow(id: primaryID).openAIProfileID == nil)
        #expect(reloaded.workflow(id: duplicateID).translationProvider == .openAICompatible)
        #expect(reloaded.workflow(id: duplicateID).openAIProfileID == nil)
        #expect(reloaded.workflow(id: thirdID).openAIProfileID == otherProfile.id)
        let otherTokenMatches = try keychain.load(for: .profile(otherProfile.id)) == otherToken
        #expect(otherTokenMatches)

        // Deleting a profile when no workflow references it does not rewrite workflowListV3.
        let unusedProfile = ProviderProfile(name: "Unused", baseURL: "https://example.com/v1", modelName: "m")
        #expect(reloaded.addProviderProfile(unusedProfile))
        let spacedWorkflows = Data("""
        {  "version" : 3 , "workflows" : [ { "id" : "\(primaryID.uuidString)" , "name" : "Translate" , "kind" : { "translation" : { "targetLanguage" : "English" , "tonePreset" : "neutral" , "customToneText" : "" } } , "dictationLocaleID" : "pt-BR" , "translationProvider" : "openai_compatible" } ] , "appRouting" : {} , "activeWorkflowID" : "\(primaryID.uuidString)"  }
        """.utf8)
        userDefaults.set(spacedWorkflows, forKey: "workflowListV3")
        let cleanReloaded = AppSettings(userDefaults: userDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(try cleanReloaded.deleteProviderProfile(id: unusedProfile.id, keychainStore: keychain))
        #expect(userDefaults.data(forKey: "workflowListV3") == spacedWorkflows)

        // Refuses deletion when workflowListV3 has a newer-version blob without deleting the profile's secret.
        let futureWorkflows = Data(#"{"version":99,"workflows":"newer"}"#.utf8)
        userDefaults.set(futureWorkflows, forKey: "workflowListV3")
        #expect(try cleanReloaded.deleteProviderProfile(id: otherProfile.id, keychainStore: keychain) == false)
        #expect(try keychain.hasSecret(for: .profile(otherProfile.id)))
        #expect(cleanReloaded.providerProfileList.profile(id: otherProfile.id) != nil)

        // Refuses add, update, and deletion when providerProfilesV1 has a newer-version blob without deleting the profile's secret.
        userDefaults.set(spacedWorkflows, forKey: "workflowListV3")
        let futureProfiles = Data(#"{"version":99,"profiles":"newer"}"#.utf8)
        userDefaults.set(futureProfiles, forKey: "providerProfilesV1")
        #expect(cleanReloaded.providerProfilesAreEditable == false)
        #expect(cleanReloaded.addProviderProfile(ProviderProfile(name: "Blocked", baseURL: "https://example.com/v1", modelName: "m")) == false)
        #expect(cleanReloaded.updateProviderProfile(otherProfile) == false)
        #expect(try cleanReloaded.deleteProviderProfile(id: otherProfile.id, keychainStore: keychain) == false)
        #expect(try keychain.hasSecret(for: .profile(otherProfile.id)))
    }

    @Test
    func modifierTriggerAndHybridModePersistMigrateAndReconcileDowngradesWithoutWriteBack() throws {
        #expect(ModifierTrigger.allCases == [.off, .fn, .rightCommand, .rightOption])
        #expect(ModifierTrigger.allCases.map(\.id) == ["off", "fn", "rightCommand", "rightOption"])
        #expect(ModifierTrigger.allCases.map(\.displayName) == ["Off", "Fn", "Right ⌘", "Right ⌥"])
        #expect(ModifierTrigger.allCases.map(\.spokenName) == ["Off", "Fn", "Right Command", "Right Option"])
        #expect(HotkeyMode.allCases == [.hold, .toggle, .hybrid])
        #expect(HotkeyMode.allCases.map(\.id) == ["hold", "toggle", "hybrid"])
        #expect(HotkeyMode.allCases.map(\.displayName) == ["Hold to talk", "Press to toggle", "Hybrid"])

        // Pure reconciliation matrix.
        #expect(ModifierTrigger.stored(raw: nil, legacyFn: false) == .off)
        #expect(ModifierTrigger.stored(raw: nil, legacyFn: true) == .fn)
        #expect(ModifierTrigger.stored(raw: "leftOption", legacyFn: false) == .off)
        #expect(ModifierTrigger.stored(raw: "leftOption", legacyFn: true) == .off)
        #expect(ModifierTrigger.stored(raw: "fn", legacyFn: true) == .fn)
        #expect(ModifierTrigger.stored(raw: "fn", legacyFn: false) == .off)
        #expect(ModifierTrigger.stored(raw: "off", legacyFn: false) == .off)
        #expect(ModifierTrigger.stored(raw: "off", legacyFn: true) == .fn)
        #expect(ModifierTrigger.stored(raw: "rightCommand", legacyFn: false) == .rightCommand)
        #expect(ModifierTrigger.stored(raw: "rightCommand", legacyFn: true) == .fn)
        #expect(ModifierTrigger.stored(raw: "rightOption", legacyFn: false) == .rightOption)
        #expect(ModifierTrigger.stored(raw: "rightOption", legacyFn: true) == .fn)

        let suiteName = testDomainName("ModifierTriggerSettings")
        let defaults = try #require(TestDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is .off and does not write back on init.
        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.modifierTrigger == .off)
        #expect(initial.dictateWithFnKey == false)
        #expect(defaults.object(forKey: "modifierTrigger") == nil)

        // Setting hybrid and modifier triggers persists both canonical and legacy mirror keys.
        initial.hotkeyMode = .hybrid
        initial.modifierTrigger = .rightCommand
        #expect(defaults.string(forKey: "hotkeyMode") == "hybrid")
        #expect(defaults.string(forKey: "modifierTrigger") == "rightCommand")
        #expect(defaults.bool(forKey: "dictateWithFnKey") == false)
        #expect(initial.dictateWithFnKey == false)

        // Compatibility setter preserves non-Fn trigger when setting false, switches to .fn on true, and clears .fn on false.
        initial.dictateWithFnKey = false
        #expect(initial.modifierTrigger == .rightCommand)
        initial.dictateWithFnKey = true
        #expect(initial.modifierTrigger == .fn)
        #expect(defaults.string(forKey: "modifierTrigger") == "fn")
        #expect(defaults.bool(forKey: "dictateWithFnKey") == true)
        initial.dictateWithFnKey = false
        #expect(initial.modifierTrigger == .off)
        #expect(defaults.string(forKey: "modifierTrigger") == "off")
        #expect(defaults.bool(forKey: "dictateWithFnKey") == false)

        initial.modifierTrigger = .rightOption
        let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloaded.hotkeyMode == .hybrid)
        #expect(reloaded.modifierTrigger == .rightOption)

        // Upgrade from Syrup 1.1: legacy Bool true with no modifierTrigger key loads .fn without write-back.
        defaults.removeObject(forKey: "modifierTrigger")
        defaults.set(true, forKey: "dictateWithFnKey")
        let upgraded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(upgraded.modifierTrigger == .fn)
        #expect(defaults.object(forKey: "modifierTrigger") == nil)

        // Downgrade edit: Syrup 1.1 turns Fn off while modifierTrigger was "fn".
        defaults.set("fn", forKey: "modifierTrigger")
        defaults.set(false, forKey: "dictateWithFnKey")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).modifierTrigger == .off)

        // Downgrade edit: Syrup 1.1 turns Fn on while modifierTrigger was "rightCommand".
        defaults.set("rightCommand", forKey: "modifierTrigger")
        defaults.set(true, forKey: "dictateWithFnKey")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).modifierTrigger == .fn)

        // Unknown future trigger reads as .off without overwriting UserDefaults.
        defaults.set("futureKey", forKey: "modifierTrigger")
        defaults.set(false, forKey: "dictateWithFnKey")
        let future = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(future.modifierTrigger == .off)
        #expect(defaults.string(forKey: "modifierTrigger") == "futureKey")
    }

    @Test
    func backgroundAudioModeMirrorsLegacyFlagAndReconcilesReadOnlyOnLoad() throws {
        let suiteName = testDomainName("BackgroundAudioSettings")
        let defaults = try #require(TestDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is .keepPlaying without writing defaults.
        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.backgroundAudioMode == .keepPlaying)
        #expect(initial.lowerOtherAudioWhileRecording == false)

        // Writing each mode writes both canonical string and legacy Bool, and reloads cleanly.
        for (mode, expectedLegacy) in [
            (BackgroundAudioMode.lower, true),
            (.mute, true),
            (.keepPlaying, false),
        ] {
            initial.backgroundAudioMode = mode
            #expect(defaults.string(forKey: "backgroundAudioMode") == mode.rawValue)
            #expect(defaults.object(forKey: "lowerOtherAudioWhileRecording") as? Bool == expectedLegacy)
            #expect(initial.lowerOtherAudioWhileRecording == expectedLegacy)
            let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
            #expect(reloaded.backgroundAudioMode == mode)
            #expect(reloaded.lowerOtherAudioWhileRecording == expectedLegacy)
        }

        // Legacy upgrade: only legacy Bool true -> loads as .lower without writing canonical key.
        defaults.removeObject(forKey: "backgroundAudioMode")
        defaults.set(true, forKey: "lowerOtherAudioWhileRecording")
        let upgraded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(upgraded.backgroundAudioMode == .lower)
        #expect(defaults.object(forKey: "backgroundAudioMode") == nil)

        // Downgrade edit: mute + legacy false -> loads as .keepPlaying without overwriting defaults.
        defaults.set("mute", forKey: "backgroundAudioMode")
        defaults.set(false, forKey: "lowerOtherAudioWhileRecording")
        let downgradedOff = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(downgradedOff.backgroundAudioMode == .keepPlaying)
        #expect(defaults.string(forKey: "backgroundAudioMode") == "mute")

        // Unknown future raw value is preserved untouched on load.
        defaults.set("futureMode", forKey: "backgroundAudioMode")
        defaults.set(true, forKey: "lowerOtherAudioWhileRecording")
        let futureOn = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(futureOn.backgroundAudioMode == .lower)
        #expect(defaults.string(forKey: "backgroundAudioMode") == "futureMode")
    }

    @Test
    func raiseMicrophoneVolumeWhileRecordingUsesStrictBoolWithoutWritingBackNonBooleans() throws {
        let suiteName = testDomainName("RaiseMicVolumeSetting")
        let defaults = try #require(TestDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.raiseMicrophoneVolumeWhileRecording == false)

        initial.raiseMicrophoneVolumeWhileRecording = true
        #expect(defaults.object(forKey: "raiseMicrophoneVolumeWhileRecording") as? Bool == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).raiseMicrophoneVolumeWhileRecording)

        initial.raiseMicrophoneVolumeWhileRecording = false
        #expect(defaults.object(forKey: "raiseMicrophoneVolumeWhileRecording") as? Bool == false)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).raiseMicrophoneVolumeWhileRecording == false)

        // Non-Bool values read false and are not written back.
        defaults.set(1, forKey: "raiseMicrophoneVolumeWhileRecording")
        let intLoaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(intLoaded.raiseMicrophoneVolumeWhileRecording == false)
        #expect((defaults.object(forKey: "raiseMicrophoneVolumeWhileRecording") as? Int) == 1)

        defaults.set("true", forKey: "raiseMicrophoneVolumeWhileRecording")
        let stringLoaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(stringLoaded.raiseMicrophoneVolumeWhileRecording == false)
        #expect(defaults.string(forKey: "raiseMicrophoneVolumeWhileRecording") == "true")
    }
}

private struct FrozenVersionHeaderMirror: Decodable {
    let version: Int
}

/// Frozen mirror of pre-Unit-4 `WorkflowList` decoding (accepts versions 1...3 and only 3 `WorkflowKind` cases).
private struct FrozenThreeCaseWorkflowListMirror: Decodable {
    static let maxSupportedVersion = 3

    enum Kind: Decodable {
        case translation(targetLanguage: String, tonePreset: TonePreset, customToneText: String)
        case custom(instruction: String, enforceOutputContract: Bool)
        case transcribeOnly(cleanup: Bool, spokenSymbols: Bool)

        private enum CodingKeys: String, CodingKey { case translation, custom, transcribeOnly }
        private enum OptionKeys: String, CodingKey {
            case targetLanguage, tonePreset, customToneText, instruction, enforceOutputContract, cleanup, spokenSymbols
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.allKeys.count == 1, let key = container.allKeys.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected one workflow kind"))
            }
            let options = try container.nestedContainer(keyedBy: OptionKeys.self, forKey: key)
            switch key {
            case .translation:
                self = .translation(
                    targetLanguage: try options.decode(String.self, forKey: .targetLanguage),
                    tonePreset: try options.decode(TonePreset.self, forKey: .tonePreset),
                    customToneText: try options.decode(String.self, forKey: .customToneText)
                )
            case .custom:
                self = .custom(
                    instruction: try options.decode(String.self, forKey: .instruction),
                    enforceOutputContract: try options.decode(Bool.self, forKey: .enforceOutputContract)
                )
            case .transcribeOnly:
                self = .transcribeOnly(
                    cleanup: try options.decode(Bool.self, forKey: .cleanup),
                    spokenSymbols: try options.decodeIfPresent(Bool.self, forKey: .spokenSymbols) ?? false
                )
            }
        }
    }

    struct WorkflowItem: Decodable {
        let id: UUID
        let name: String
        let kind: Kind
    }

    let version: Int
    let workflows: [WorkflowItem]
    let activeWorkflowID: UUID
}
