import AVFoundation
import Foundation
import Testing
@testable import Syrup

@MainActor
struct WorkflowDeliveryTests {
    // MARK: - Model & persistence

    @Test(arguments: [
        (WorkflowDeliveryOverride.inherit, false, false),
        (.inherit, true, true),
        (.paste, false, true),
        (.paste, true, true),
        (.copyOnly, false, false),
        (.copyOnly, true, false),
    ])
    func deliveryOverrideResolvesPasteTruthTable(
        override: WorkflowDeliveryOverride,
        global: Bool,
        expected: Bool
    ) {
        #expect(override.resolvesPaste(global: global) == expected)
        #expect(WorkflowDeliveryOverride.inherit.rawValue == "default")
        #expect(WorkflowDeliveryOverride.paste.rawValue == "paste")
        #expect(WorkflowDeliveryOverride.copyOnly.rawValue == "copyOnly")
    }

    @Test func deliveryOverrideDecodesMissingNullAndUnknownAsInheritAndRejectsNonStrings() throws {
        let suite = testDomainName("DeliveryDecode")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let base = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        var dict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])

        // Missing key
        dict.removeValue(forKey: "deliveryOverride")
        let decodedMissing = try JSONDecoder().decode(Workflow.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(decodedMissing.deliveryOverride == .inherit)

        // Null value
        dict["deliveryOverride"] = NSNull()
        let decodedNull = try JSONDecoder().decode(Workflow.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(decodedNull.deliveryOverride == .inherit)

        // Unknown raw string (from a newer build)
        dict["deliveryOverride"] = "future_delivery_mode"
        let decodedUnknown = try JSONDecoder().decode(Workflow.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(decodedUnknown.deliveryOverride == .inherit)

        // Non-string JSON types remain decode errors and trigger unreadable backup on load
        for invalid in [123 as Any, true as Any, ["paste"] as Any] {
            dict["deliveryOverride"] = invalid
            let invalidWorkflowData = try JSONSerialization.data(withJSONObject: dict)
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(Workflow.self, from: invalidWorkflowData)
            }
        }

        dict["deliveryOverride"] = 42
        let corruptListObj: [String: Any] = [
            "version": WorkflowList.currentVersion,
            "workflows": [dict],
            "appRouting": [:],
            "activeWorkflowID": base.id.uuidString,
        ]
        let corruptBlob = try JSONSerialization.data(withJSONObject: corruptListObj)
        defaults.set(corruptBlob, forKey: "workflowListV3")
        _ = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let backupKey = AppSettings.unusableBlobBackupKey(for: corruptBlob, key: "workflowListV3")
        #expect(defaults.data(forKey: backupKey) == corruptBlob)
    }

    @Test func deliveryOverrideRoundTripsAcrossAllKindsAndSurvivesNormalization() throws {
        let kinds: [(WorkflowKind, WorkflowInput, Bool)] = [
            (.translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""), .voice, false),
            (.polish(intensity: .standard, tonePreset: .neutral, customToneText: ""), .voice, false),
            (.polish(intensity: .light, tonePreset: .friendly, customToneText: ""), .selection, false),
            (.custom(instruction: "Summarize.", enforceOutputContract: true), .selection, false),
            (.custom(instruction: "Reply.", enforceOutputContract: true), .voice, true),
            (.transcribeOnly(cleanup: true), .voice, false),
        ]
        for override in WorkflowDeliveryOverride.allCases {
            for (kind, input, includeContext) in kinds {
                var workflow = Workflow(
                    id: UUID(),
                    name: "W",
                    kind: kind,
                    dictationLocaleID: "en-US",
                    translationProvider: nil,
                    input: input,
                    includeSelectionContext: includeContext,
                    deliveryOverride: override
                )
                let decoded = try JSONDecoder().decode(Workflow.self, from: JSONEncoder().encode(workflow))
                #expect(decoded == workflow)
                #expect(decoded.deliveryOverride == override)

                // Switching to transcribeOnly triggers normalizeInput() and must not clear deliveryOverride
                workflow.kind = .transcribeOnly(cleanup: false)
                #expect(workflow.deliveryOverride == override)
            }
        }
    }

    @Test func preChangeV3V1AndFutureBlobsKeepCompatibilityGuarantees() throws {
        let suite = testDomainName("DeliveryCompat")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Pre-change V3 blob without deliveryOverride loads cleanly as .inherit with no unreadable backup
        let id = "00000000-0000-0000-0000-000000000010"
        let preChangeV3 = Data(
            #"{"version":3,"workflows":[{"id":"\#(id)","name":"Existing","kind":{"custom":{"instruction":"Polish.","enforceOutputContract":true}},"dictationLocaleID":"en-US","translationProvider":null,"input":"selection","includeSelectionContext":false}],"appRouting":{},"activeWorkflowID":"\#(id)"}"#.utf8
        )
        defaults.set(preChangeV3, forKey: "workflowListV3")
        let loadedV3 = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(loadedV3.activeWorkflow.deliveryOverride == .inherit)
        #expect(loadedV3.activeWorkflow.input == .selection)
        let backups = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("workflowListV3.unreadable.") }
        #expect(backups.isEmpty)

        // Unit 2 encoded blob decodes with a pre-change V3 mirror that does not know deliveryOverride
        loadedV3.updateWorkflow(id: loadedV3.activeWorkflow.id) { $0.deliveryOverride = .copyOnly }
        let unit2Blob = try #require(defaults.data(forKey: "workflowListV3"))
        let mirror = try JSONDecoder().decode(PreUnit2WorkflowListMirror.self, from: unit2Blob)
        #expect(mirror.version == 3)
        #expect(mirror.workflows.map(\.name) == ["Existing"])

        // V1 legacy import decodes cleanly as .inherit
        defaults.removePersistentDomain(forName: suite)
        let legacyV1 = Data(
            #"{"version":1,"workflows":[{"id":"\#(id)","name":"V1 Flow","kind":{"custom":{"instruction":"Help.","enforceOutputContract":true}},"dictationLocaleID":"en-US","translationProvider":null}],"activeWorkflowID":"\#(id)"}"#.utf8
        )
        defaults.set(legacyV1, forKey: "workflowListV1")
        let loadedV1 = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(loadedV1.activeWorkflow.deliveryOverride == .inherit)
        #expect(loadedV1.activeWorkflow.name == "V1 Flow")

        // Future version-99 blob preserves exact bytes across edit and duplicate
        defaults.removePersistentDomain(forName: suite)
        let futureBlob = Data(#"{"version":99,"workflows":[{"kind":{"unknown":{}}}]}"#.utf8)
        defaults.set(futureBlob, forKey: "workflowListV3")
        let futureSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        futureSettings.updateWorkflow(id: futureSettings.activeWorkflow.id) { $0.deliveryOverride = .paste }
        futureSettings.duplicateWorkflow(id: futureSettings.activeWorkflow.id)
        #expect(defaults.data(forKey: "workflowListV3") == futureBlob)
    }

    @Test func duplicateWorkflowPreservesDeliveryOverrideAndAllFieldsExceptIDAndName() throws {
        let suite = testDomainName("DeliveryDuplicate")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        for override in WorkflowDeliveryOverride.allCases {
            let source = Workflow(
                id: UUID(),
                name: "Source \(override.rawValue)",
                kind: .custom(instruction: "Do something.", enforceOutputContract: true),
                dictationLocaleID: "en-US",
                translationProvider: .claudeCLI,
                input: .selection,
                includeSelectionContext: true,
                speechEngine: .apple,
                corrections: [Correction(heard: "sirup", replacement: "Syrup")],
                deliveryOverride: override
            )
            settings.workflowList = WorkflowList(workflows: [source], appRouting: ["com.example.app": source.id])

            let duplicateID = try #require(settings.duplicateWorkflow(id: source.id))
            let duplicate = settings.workflow(id: duplicateID)

            #expect(duplicate.id != source.id)
            #expect(duplicate.name == "\(source.name) Copy")
            #expect(duplicate.deliveryOverride == override)
            #expect(settings.activeWorkflow.id == duplicateID)
            #expect(settings.workflowList.appRouting == ["com.example.app": source.id])

            var sourceJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
            var dupJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(duplicate)) as? [String: Any])
            sourceJSON.removeValue(forKey: "id")
            sourceJSON.removeValue(forKey: "name")
            dupJSON.removeValue(forKey: "id")
            dupJSON.removeValue(forKey: "name")
            #expect(NSDictionary(dictionary: sourceJSON).isEqual(to: dupJSON))
        }
    }

    @Test func workflowTemplateForwardsDeliveryOverride() {
        for override in WorkflowDeliveryOverride.allCases {
            let template = WorkflowTemplate(
                id: "t-\(override.rawValue)",
                name: "T",
                kind: .custom(instruction: "Run.", enforceOutputContract: true),
                deliveryOverride: override
            )
            #expect(template.deliveryOverride == override)
            #expect(template.workflow(dictationLocaleID: "en-US").deliveryOverride == override)
        }
    }

    @Test func appSettingsPastesResultAndPastesForAnyWorkflow() throws {
        let suite = testDomainName("DeliverySettingsHelpers")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let defaultFlow = makeWorkflow("Default", override: .inherit)
        let pasteFlow = makeWorkflow("Paste", override: .paste)
        let copyFlow = makeWorkflow("Copy", override: .copyOnly)
        let copyFlow2 = makeWorkflow("Copy 2", override: .copyOnly)

        // Global off, all Default
        settings.autoPasteEnabled = false
        settings.workflowList = WorkflowList(workflows: [defaultFlow])
        #expect(settings.pastesForAnyWorkflow == false)
        #expect(settings.pastesResult(workflowID: defaultFlow.id) == false)

        // Global off, one Paste + one Default
        settings.workflowList = WorkflowList(workflows: [defaultFlow, pasteFlow], activeWorkflowID: defaultFlow.id)
        #expect(settings.pastesForAnyWorkflow)
        #expect(settings.pastesResult(workflowID: defaultFlow.id) == false)
        #expect(settings.pastesResult(workflowID: pasteFlow.id))

        // Global on, all Copy only
        settings.autoPasteEnabled = true
        settings.workflowList = WorkflowList(workflows: [copyFlow, copyFlow2], activeWorkflowID: copyFlow.id)
        #expect(settings.pastesForAnyWorkflow == false)
        #expect(settings.pastesResult(workflowID: copyFlow.id) == false)
        #expect(settings.pastesResult(workflowID: copyFlow2.id) == false)

        // Global on, active Copy only + inactive Default
        settings.workflowList = WorkflowList(workflows: [copyFlow, defaultFlow], activeWorkflowID: copyFlow.id)
        #expect(settings.pastesForAnyWorkflow)
        #expect(settings.pastesResult(workflowID: copyFlow.id) == false)
        #expect(settings.pastesResult(workflowID: defaultFlow.id))
        // Unknown ID falls back to active workflow (Copy only)
        #expect(settings.pastesResult(workflowID: UUID()) == false)
    }

    // MARK: - RunConfigurationBuilder & PipelineRun matrix

    @Test(arguments: WorkflowDeliveryOverride.allCases)
    func runConfigurationBuilderPropagatesDeliveryOverrideAcrossAllEntryPoints(
        override: WorkflowDeliveryOverride
    ) throws {
        let workflow = makeWorkflow("Flow", override: override, includeSelectionContext: true)
        let inputs = RunInputs(
            workflow: workflow,
            provider: .openAICompatible,
            glossary: GlossaryList(),
            dictation: .off,
            speechVocabulary: []
        )

        let initial = RunConfigurationBuilder.configuration(for: inputs)
        #expect(initial.deliveryOverride == override)

        let withContext = RunConfigurationBuilder.configuration(for: inputs, contextText: "Selected")
        #expect(withContext.deliveryOverride == override)

        let revisionStart = RunConfigurationBuilder.revision(of: initial, base: "Original")
        #expect(revisionStart.deliveryOverride == override)

        let revisionFinal = RunConfigurationBuilder.revision(revisionStart, adjustment: "Shorter", glossaryBlock: nil)
        #expect(revisionFinal.deliveryOverride == override)

        let retry = try #require(RunConfigurationBuilder.retry(
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            transcript: "oi",
            output: nil,
            provider: .openAICompatible,
            activeWorkflow: workflow,
            glossary: GlossaryList(),
            dictation: .off
        ))
        #expect(retry.configuration.deliveryOverride == override)
    }

    @Test(arguments: [
        (false, WorkflowDeliveryOverride.inherit, false),
        (false, .inherit, true),
        (false, .paste, false),
        (false, .paste, true),
        (false, .copyOnly, false),
        (false, .copyOnly, true),
        (true, .inherit, false),
        (true, .inherit, true),
        (true, .paste, false),
        (true, .paste, true),
        (true, .copyOnly, false),
        (true, .copyOnly, true),
    ])
    func pipelineRunFreezesDeliveryFlagsAcross12RowMatrix(
        global: Bool,
        override: WorkflowDeliveryOverride,
        holdsPaste: Bool
    ) throws {
        let suite = testDomainName("PipelineRunMatrix")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = global
        settings.streamingDeliveryEnabled = true
        settings.smartSpacingEnabled = true
        settings.matchesSentenceAtCaret = true
        settings.pinDeliveryTarget = true
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.deliveryOverride = override }

        let expectedPastes = override.resolvesPaste(global: global) && !holdsPaste
        let config = settings.runConfiguration(workflowID: nil)
        let run = PipelineRun(
            configuration: config,
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            holdsPaste: holdsPaste,
            activities: SpyProcessActivity()
        )
        defer { run.endActivity() }

        #expect(run.autoPasteEnabled == expectedPastes)
        #expect(run.streamingDeliveryEnabled == expectedPastes)
        #expect(run.smartSpacingEnabled == expectedPastes)
        #expect(run.needsDeliveryTarget == expectedPastes)
        #expect(run.matchesSentenceAtCaret == !holdsPaste)

        // Opposing spacing / streaming preferences verify independent && gates
        settings.streamingDeliveryEnabled = false
        settings.smartSpacingEnabled = true
        let spacingOnly = PipelineRun(
            configuration: config,
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            holdsPaste: holdsPaste,
            activities: SpyProcessActivity()
        )
        defer { spacingOnly.endActivity() }
        #expect(spacingOnly.autoPasteEnabled == expectedPastes)
        #expect(spacingOnly.streamingDeliveryEnabled == false)
        #expect(spacingOnly.smartSpacingEnabled == expectedPastes)

        settings.streamingDeliveryEnabled = true
        settings.smartSpacingEnabled = false
        let streamingOnly = PipelineRun(
            configuration: config,
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            holdsPaste: holdsPaste,
            activities: SpyProcessActivity()
        )
        defer { streamingOnly.endActivity() }
        #expect(streamingOnly.autoPasteEnabled == expectedPastes)
        #expect(streamingOnly.streamingDeliveryEnabled == expectedPastes)
        #expect(streamingOnly.smartSpacingEnabled == false)
    }

    // MARK: - Real AppState delivery behavior

    @Test(arguments: [false, true])
    func forcedPasteWithGlobalOffDeliversAtomicallyAndByStreaming(streaming: Bool) async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = false
        settings.streamingDeliveryEnabled = streaming
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.deliveryOverride = .paste }

        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let typist = SpyStreamingTypist()
        typist.postsTextOnAppend = true
        let state = makeState(
            settings: settings,
            transformer: FakeStreamingTextTransformer(atomicOutput: "Forced paste", deltas: ["Forced ", "paste"]),
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            streamingTypistFactory: { typist }
        )

        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)

        #expect(pasteboard.writes == ["Forced paste"])
        if streaming {
            #expect(typist.startCount == 1)
            #expect(typist.appendedDeltas == ["Forced ", "paste"])
            #expect(autoPaster.pasteCount == 0)
        } else {
            #expect(typist.startCount == 0)
            #expect(autoPaster.pasteCount == 1)
        }
    }

    @Test func forcedCopyOnlyWithGlobalOnSkipsCapturePasteAndTypistWhileUpdatingPreview() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.smartSpacingEnabled = true
        settings.pinDeliveryTarget = true
        settings.showRecordingCue = true
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.deliveryOverride = .copyOnly }

        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let typist = SpyStreamingTypist()
        let cue = DeliveryPreviewCueSpy()
        var captureCount = 0
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("bom dia")),
            transformer: FakeStreamingTextTransformer(atomicOutput: "Copied preview", deltas: ["Copied ", "preview"]),
            pasteboard: pasteboard,
            feedback: SpyFeedback(),
            autoPaster: autoPaster,
            streamingTypistFactory: { typist },
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            recordingCue: cue,
            captureDeliveryTarget: { _ in
                captureCount += 1
                return DeliveryTarget(checkCurrent: { true })
            }
        )

        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)

        #expect(pasteboard.writes == ["Copied preview"])
        #expect(captureCount == 0)
        #expect(autoPaster.pasteCount == 0)
        #expect(typist.startCount == 0)
        #expect(cue.outputs == ["Copied ", "Copied preview"])
    }

    @Test func routedAndDedicatedTriggersOverrideActiveWorkflowDelivery() async {
        let settings = makeTestSettings()
        let copyActive = makeWorkflow("Copy Active", override: .copyOnly)
        let pasteRouted = makeWorkflow("Paste Routed", override: .paste)
        settings.workflowList = WorkflowList(
            workflows: [copyActive, pasteRouted],
            activeWorkflowID: copyActive.id,
            appRouting: ["com.routed.app": pasteRouted.id]
        )
        settings.autoPasteEnabled = false

        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Output")),
            pasteboard: pasteboard,
            feedback: SpyFeedback(),
            autoPaster: autoPaster,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("com.routed.app", 42) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        // Primary trigger routes to pasteRouted (.paste) -> pastes even though active is .copyOnly and global is off
        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)
        #expect(autoPaster.pasteCount == 1)

        // Dedicated trigger for copyActive (.copyOnly) with global on -> copies only
        settings.autoPasteEnabled = true
        state.triggerPressed(workflowID: copyActive.id)
        state.triggerReleased(workflowID: copyActive.id)
        await settleRun(state)
        #expect(autoPaster.pasteCount == 1)

        // Dedicated trigger for pasteRouted (.paste) with global off -> pastes
        settings.autoPasteEnabled = false
        state.triggerPressed(workflowID: pasteRouted.id)
        state.triggerReleased(workflowID: pasteRouted.id)
        await settleRun(state)
        #expect(autoPaster.pasteCount == 2)
        #expect(pasteboard.writes == ["Output", "Output", "Output"])
    }

    @Test func midRunDeliveryOverrideEditFreezesUntilNextRun() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = false
        let activeID = settings.activeWorkflow.id
        settings.updateWorkflow(id: activeID) {
            $0.deliveryOverride = .paste
            $0.includeSelectionContext = true
        }

        let reader = DeliverySuspendedSelectionReader()
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let state = makeState(
            settings: settings,
            transformer: FakeTextTransformer(.success("Frozen")),
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            selectionReader: reader
        )

        // Run 1 starts with .paste; flip to .copyOnly while selection read is suspended -> run 1 still pastes
        state.triggerPressed()
        await eventually("Selection read never started") { reader.isWaiting }
        settings.updateWorkflow(id: activeID) { $0.deliveryOverride = .copyOnly }
        reader.resume(with: .text("context"))
        state.triggerReleased()
        await settleRun(state)
        #expect(autoPaster.pasteCount == 1)

        // Run 2 starts with .copyOnly -> copies only
        state.triggerPressed()
        await eventually("Second selection read never started") { reader.isWaiting }
        reader.resume(with: .text("context"))
        state.triggerReleased()
        await settleRun(state)
        #expect(autoPaster.pasteCount == 1)
        #expect(pasteboard.writes == ["Frozen", "Frozen"])
    }

    @Test func revisionAndRetryFollowActiveWorkflowDeliveryOverride() async throws {
        // Case 1: global off + active .paste -> both revision and retry paste
        let settingsPaste = makeTestSettings()
        settingsPaste.autoPasteEnabled = false
        settingsPaste.updateWorkflow(id: settingsPaste.activeWorkflow.id) { $0.deliveryOverride = .paste }
        let historyPaste = HistoryStore()
        historyPaste.append(successfulRecord(output: "Earlier"))
        let failedPasteID = UUID()
        historyPaste.append(DictationRecord(
            id: failedPasteID,
            finishedAt: .now,
            transcript: "oi",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Failed"),
            provider: .openAICompatible
        ))
        let paster1 = SpyAutoPaster(isTrusted: true)
        let state1 = makeState(
            settings: settingsPaste,
            transformer: FakeTextTransformer(.success("Updated")),
            history: historyPaste,
            autoPaster: paster1
        )
        state1.startRevision()
        await Task.yield()
        state1.revisionTriggerReleased()
        await settleRun(state1)
        #expect(paster1.pasteCount == 1)

        state1.retryTranslation(recordID: failedPasteID)
        await settleRun(state1)
        #expect(paster1.pasteCount == 2)

        // Case 2: global on + active .copyOnly -> both revision and retry copy only
        let settingsCopy = makeTestSettings()
        settingsCopy.autoPasteEnabled = true
        settingsCopy.updateWorkflow(id: settingsCopy.activeWorkflow.id) { $0.deliveryOverride = .copyOnly }
        let historyCopy = HistoryStore()
        historyCopy.append(successfulRecord(output: "Earlier"))
        let failedCopyID = UUID()
        historyCopy.append(DictationRecord(
            id: failedCopyID,
            finishedAt: .now,
            transcript: "oi",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Failed"),
            provider: .openAICompatible
        ))
        let paster2 = SpyAutoPaster(isTrusted: true)
        let clipboard2 = SpyPasteboard()
        let state2 = makeState(
            settings: settingsCopy,
            transformer: FakeTextTransformer(.success("Updated")),
            pasteboard: clipboard2,
            history: historyCopy,
            autoPaster: paster2
        )
        state2.startRevision()
        await Task.yield()
        state2.revisionTriggerReleased()
        await settleRun(state2)
        state2.retryTranslation(recordID: failedCopyID)
        await settleRun(state2)
        #expect(paster2.pasteCount == 0)
        #expect(clipboard2.writes == ["Updated", "Updated"])
    }

    @Test func onboardingTasteHoldsForcedPaste() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = false
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.deliveryOverride = .paste }

        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Taste output")),
            pasteboard: pasteboard,
            feedback: SpyFeedback(),
            autoPaster: autoPaster,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("org.syrup.SyrupApp", selfPID) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )
        state.holdsPasteForOnboarding = true

        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)

        #expect(pasteboard.writes == ["Taste output"])
        #expect(autoPaster.pasteCount == 0)
    }

    @Test func pasteLastRemainsGlobalOnly() async {
        // Global off + active .paste -> Paste Last copies only
        let settingsOff = makeTestSettings()
        settingsOff.autoPasteEnabled = false
        settingsOff.updateWorkflow(id: settingsOff.activeWorkflow.id) { $0.deliveryOverride = .paste }
        let historyOff = HistoryStore()
        historyOff.append(successfulRecord(output: "Last result"))
        let clipboardOff = SpyPasteboard()
        let pasterOff = SpyAutoPaster(isTrusted: true)
        let stateOff = makeState(settings: settingsOff, pasteboard: clipboardOff, history: historyOff, autoPaster: pasterOff)
        await stateOff.pasteLastResult()
        #expect(clipboardOff.writes == ["Last result"])
        #expect(pasterOff.pasteCount == 0)

        // Global on + active .copyOnly -> Paste Last still pastes
        let settingsOn = makeTestSettings()
        settingsOn.autoPasteEnabled = true
        settingsOn.updateWorkflow(id: settingsOn.activeWorkflow.id) { $0.deliveryOverride = .copyOnly }
        let historyOn = HistoryStore()
        historyOn.append(successfulRecord(output: "Last result"))
        let clipboardOn = SpyPasteboard()
        let pasterOn = SpyAutoPaster(isTrusted: true)
        let stateOn = makeState(settings: settingsOn, pasteboard: clipboardOn, history: historyOn, autoPaster: pasterOn)
        await stateOn.pasteLastResult()
        #expect(clipboardOn.writes == ["Last result"])
        #expect(pasterOn.pasteCount == 1)
    }

    // MARK: - Helpers

    private func makeWorkflow(
        _ name: String,
        override: WorkflowDeliveryOverride,
        includeSelectionContext: Bool = false
    ) -> Workflow {
        Workflow(
            id: UUID(),
            name: name,
            kind: .custom(instruction: name, enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            includeSelectionContext: includeSelectionContext,
            deliveryOverride: override
        )
    }
}

private struct PreUnit2WorkflowListMirror: Decodable {
    struct MirrorWorkflow: Decodable {
        let id: UUID
        let name: String
        let kind: WorkflowKind
        let dictationLocaleID: String
        let translationProvider: TranslationProvider?
        let input: WorkflowInput?
        let includeSelectionContext: Bool?
        let speechEngine: SpeechEngine?
        let corrections: [Correction]?
    }
    let version: Int
    let workflows: [MirrorWorkflow]
    let appRouting: [String: UUID]?
    let activeWorkflowID: UUID
}

@MainActor
private final class DeliveryPreviewCueSpy: RecordingCuePresenting {
    private(set) var outputs: [String] = []
    func apply(_ state: RecordingCueState) {}
    func updateLevel(_ level: Double) {}
    func updateTranscript(_ text: String) {}
    func updateOutput(_ text: String) -> Bool {
        outputs.append(text)
        return true
    }
}

@MainActor
private final class DeliverySuspendedSelectionReader: SelectionReading {
    private var continuation: CheckedContinuation<RunSelectionCapture, Never>?
    var isWaiting: Bool { continuation != nil }

    func captureForRun(processID: pid_t?) async -> RunSelectionCapture {
        await withCheckedContinuation { continuation = $0 }
    }

    func resume(with selection: SelectionCapture) {
        continuation?.resume(returning: RunSelectionCapture(selection: selection))
        continuation = nil
    }
}
