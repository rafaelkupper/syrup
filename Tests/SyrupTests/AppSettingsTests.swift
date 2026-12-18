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
        settings.lowerOtherAudioWhileRecording = true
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
        #expect(userDefaults.data(forKey: AppSettings.unusableBlobBackupKey(for: corrupt, key: "workflowListV3")) == corrupt)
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
}
