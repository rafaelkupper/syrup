import Foundation
import Testing
@testable import Syrup

struct BackgroundAudioModeTests {
    @Test func rawValuesIDsAndDisplayNamesArePinned() {
        #expect(BackgroundAudioMode.allCases == [.keepPlaying, .lower, .mute])
        #expect(BackgroundAudioMode.allCases.map(\.rawValue) == ["keepPlaying", "lower", "mute"])
        #expect(BackgroundAudioMode.allCases.map(\.id) == ["keepPlaying", "lower", "mute"])
        #expect(BackgroundAudioMode.allCases.map(\.displayName) == ["Keep playing", "Lower", "Mute"])
    }

    @Test(arguments: [
        (nil as String?, false, BackgroundAudioMode.keepPlaying),
        (nil, true, .lower),
        ("keepPlaying", false, .keepPlaying),
        ("keepPlaying", true, .lower),
        ("lower", false, .keepPlaying),
        ("lower", true, .lower),
        ("mute", false, .keepPlaying),
        ("mute", true, .mute),
        ("futureMode", false, .keepPlaying),
        ("futureMode", true, .lower),
    ])
    func storedReconcilesLegacyFlagAndCanonicalString(
        raw: String?,
        legacyLowers: Bool,
        expected: BackgroundAudioMode
    ) {
        #expect(BackgroundAudioMode.stored(raw: raw, legacyLowers: legacyLowers) == expected)
    }

    @Test func workflowBackgroundAudioEncodingDecodingNormalizationAndListVersion() throws {
        // Without override: JSON omits `backgroundAudio` key completely (byte-identical to pre-change schema).
        let plain = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        #expect(plain.backgroundAudio == nil)
        let plainData = try JSONEncoder().encode(plain)
        let plainObject = try #require(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(plainObject.keys.contains("backgroundAudio") == false)
        #expect(try JSONDecoder().decode(Workflow.self, from: plainData) == plain)

        // All explicit modes round-trip and do not bump WorkflowList version.
        for mode in BackgroundAudioMode.allCases {
            let workflow = Workflow(
                id: UUID(),
                name: "Voice",
                kind: .custom(instruction: "Do X", enforceOutputContract: true),
                dictationLocaleID: "en-US",
                translationProvider: nil,
                backgroundAudio: mode
            )
            let data = try JSONEncoder().encode(workflow)
            let decoded = try JSONDecoder().decode(Workflow.self, from: data)
            #expect(decoded == workflow)
            #expect(decoded.backgroundAudio == mode)
            #expect(WorkflowList(workflows: [workflow]).version == WorkflowList.baseVersion)
        }

        // Unknown raw string and explicit null decode leniently to nil.
        for rawValue in ["pause", NSNull()] as [Any] {
            var object = plainObject
            object["backgroundAudio"] = rawValue
            let data = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(Workflow.self, from: data)
            #expect(decoded.backgroundAudio == nil)
        }

        // Selection input clears backgroundAudio on init, decode, direct mutation, and WorkflowList.updateWorkflow.
        let selectionInit = Workflow(
            id: UUID(),
            name: "Selection",
            kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection,
            backgroundAudio: .mute
        )
        #expect(selectionInit.backgroundAudio == nil)

        var selectionJSON = plainObject
        selectionJSON["input"] = "selection"
        selectionJSON["backgroundAudio"] = "mute"
        let decodedSelection = try JSONDecoder().decode(
            Workflow.self,
            from: JSONSerialization.data(withJSONObject: selectionJSON)
        )
        #expect(decodedSelection.input == .selection)
        #expect(decodedSelection.backgroundAudio == nil)

        var directMutated = Workflow(
            id: UUID(),
            name: "Voice",
            kind: .custom(instruction: "Fix", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            backgroundAudio: .lower
        )
        directMutated.input = .selection
        #expect(directMutated.backgroundAudio == nil)

        var transcribe = Workflow(
            id: UUID(),
            name: "Transcribe",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            backgroundAudio: .mute
        )
        transcribe.input = .selection
        #expect(transcribe.input == .voice)
        #expect(transcribe.backgroundAudio == .mute)

        var list = WorkflowList(workflows: [
            Workflow(
                id: UUID(),
                name: "Voice",
                kind: .custom(instruction: "Fix", enforceOutputContract: true),
                dictationLocaleID: "en-US",
                translationProvider: nil,
                backgroundAudio: .mute
            )
        ])
        list.updateWorkflow(id: list.workflows[0].id) { $0.input = .selection }
        #expect(list.workflows[0].backgroundAudio == nil)
    }

    @MainActor @Test func duplicateWorkflowPreservesBackgroundAudio() throws {
        let suite = testDomainName("DuplicateBackgroundAudio")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let id = settings.activeWorkflow.id
        settings.updateWorkflow(id: id) { $0.backgroundAudio = .mute }

        let copyID = try #require(settings.duplicateWorkflow(id: id))
        #expect(settings.workflow(id: copyID).backgroundAudio == .mute)
    }

    @Test func runConfigurationBuilderCarriesBackgroundAudioThroughVoiceAndRevisionOnly() throws {
        let workflow = Workflow(
            id: UUID(),
            name: "Voice",
            kind: .custom(instruction: "Fix", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            backgroundAudio: .mute
        )
        let inputs = RunInputs(
            workflow: workflow,
            provider: .openAICompatible,
            glossary: GlossaryList(),
            dictation: .off,
            speechVocabulary: []
        )

        let voiceConfig = RunConfigurationBuilder.configuration(for: inputs)
        #expect(voiceConfig.backgroundAudio == .mute)

        let revisionTrigger = RunConfigurationBuilder.revision(of: voiceConfig, base: "Original")
        #expect(revisionTrigger.backgroundAudio == .mute)

        let revisionFinal = RunConfigurationBuilder.revision(
            revisionTrigger,
            adjustment: "shorter",
            glossaryBlock: nil
        )
        #expect(revisionFinal.backgroundAudio == .mute)

        let retry = try #require(RunConfigurationBuilder.retry(
            transformation: .custom(workflowName: "Voice", instruction: "Fix", prompt: .init(base: "Fix", enforcesOutputContract: true)),
            transcript: "hello",
            output: nil,
            provider: .openAICompatible,
            activeWorkflow: workflow,
            glossary: GlossaryList(),
            dictation: .off
        ))
        #expect(retry.configuration.backgroundAudio == nil)

        let textTransform = try #require(RunConfigurationBuilder.textTransformation(
            workflow: workflow,
            provider: .openAICompatible,
            glossary: GlossaryList()
        ))
        #expect(textTransform.backgroundAudio == nil)

        let reprocess = try #require(RunConfigurationBuilder.reprocess(
            workflow: workflow,
            provider: .openAICompatible,
            glossary: GlossaryList(),
            dictation: .off
        ))
        #expect(reprocess.backgroundAudio == nil)
    }
}
