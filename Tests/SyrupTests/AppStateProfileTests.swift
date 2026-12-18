import Foundation
import Testing
@testable import Syrup

@MainActor
struct AppStateProfileTests {
    @Test
    func dictationSelectionReviseAndRunAgainThreadOpenAIProfileIDAndRecordItInHistory() async throws {
        let settings = makeTestSettings()
        let profile = ProviderProfile(
            name: "Fast Groq",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        #expect(settings.addProviderProfile(profile))
        let activeID = settings.activeWorkflow.id
        settings.updateWorkflow(id: activeID) {
            $0.translationProvider = .openAICompatible
            $0.openAIProfileID = profile.id
        }

        let selectionWorkflow = Workflow(
            id: UUID(),
            name: "Summarize Selection",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            openAIProfileID: profile.id,
            input: .selection
        )
        settings.workflowList.append(selectionWorkflow, activate: false)

        let tracker = ProfileSnapshotTrackingProvider(transformer: FakeTextTransformer(.success("Transformed")))
        let history = HistoryStore()
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello world")),
            transformerProvider: tracker,
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            selectionReader: FakeSelectionReader(.text("selected body"))
        )

        // 1. Voice dictation threads profile ID and records it in history.
        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)

        #expect(tracker.requested.count == 1)
        #expect(tracker.requested[0].provider == .openAICompatible)
        #expect(tracker.requested[0].profileID == profile.id)
        let voiceRecord = try #require(history.records.first)
        #expect(voiceRecord.provider == .openAICompatible)
        #expect(voiceRecord.openAIProfileID == profile.id)

        // 2. Revise inherits the active workflow's profile ID.
        state.revisionTriggerPressed()
        state.revisionTriggerReleased()
        await settleRun(state)

        #expect(tracker.requested.count == 2)
        #expect(tracker.requested[1].provider == .openAICompatible)
        #expect(tracker.requested[1].profileID == profile.id)
        #expect(history.records.first?.openAIProfileID == profile.id)

        // 3. Selection workflow threads its profile ID.
        state.triggerPressed(workflowID: selectionWorkflow.id)
        await settleRun(state)

        #expect(tracker.requested.count == 3)
        #expect(tracker.requested[2].provider == .openAICompatible)
        #expect(tracker.requested[2].profileID == profile.id)
        #expect(history.records.first?.openAIProfileID == profile.id)

        // 4. Run again threads target workflow's profile ID.
        state.runAgain(recordID: voiceRecord.id, workflowID: activeID)
        await settleRun(state)

        #expect(tracker.requested.count == 4)
        #expect(tracker.requested[3].provider == .openAICompatible)
        #expect(tracker.requested[3].profileID == profile.id)
        #expect(history.records.first?.openAIProfileID == profile.id)
    }

    @Test
    func missingProfileFailsClosedOnRunAndOriginalRetryWithoutFallback() async throws {
        let settings = makeTestSettings()
        let deletedProfileID = UUID()
        let activeID = settings.activeWorkflow.id
        settings.updateWorkflow(id: activeID) {
            $0.translationProvider = .openAICompatible
            $0.openAIProfileID = deletedProfileID
        }

        let transformer = FakeTextTransformer(.success("must not run"))
        let tracker = ProfileSnapshotTrackingProvider(transformer: transformer)
        let feedback = SpyFeedback()
        let history = HistoryStore()
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformerProvider: tracker,
            pasteboard: SpyPasteboard(),
            feedback: feedback,
            autoPaster: SpyAutoPaster(),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        // Dictation with a missing profile fails closed with no transformer call.
        state.triggerPressed()
        state.triggerReleased()
        await settleRun(state)

        #expect(tracker.requested.isEmpty)
        #expect(await transformer.callCount == 0)
        #expect(state.pipelineState == .error("This workflow's provider profile is missing. Choose another in Settings."))

        // Original-provider retry of a failed record whose profile is missing fails closed without fallback,
        // and the failure notification does not offer original Retry.
        let failedRecord = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "failed utterance",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Offline"),
            provider: .openAICompatible,
            openAIProfileID: deletedProfileID
        )
        history.append(failedRecord)
        state.clearErrorAfterCopy()

        state.retryTranslation(recordID: failedRecord.id)
        await settleRun(state)

        #expect(tracker.requested.isEmpty)
        #expect(await transformer.callCount == 0)
        #expect(state.pipelineState == .error("This workflow's provider profile is missing. Choose another in Settings."))
        #expect(feedback.transformationFailures.last?.allowsRetry == false)
    }

    @Test
    func retryPreservesProfileDisablesPauseAudioAndSupportsExplicitAlternateTargets() async throws {
        let settings = makeTestSettings()
        settings.transformsOnPause = true
        let profileA = ProviderProfile(name: "Profile A", baseURL: "http://127.0.0.1:11434/v1", modelName: "m-a")
        let profileB = ProviderProfile(name: "Profile B", baseURL: "https://api.groq.com/openai/v1", modelName: "m-b")
        #expect(settings.addProviderProfile(profileA))
        #expect(settings.addProviderProfile(profileB))

        let failedOnA = DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "oi mundo",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Timed out"),
            provider: .openAICompatible,
            openAIProfileID: profileA.id
        )
        let history = HistoryStore()
        history.append(failedOnA)

        let tracker = ProfileSnapshotTrackingProvider(
            transformer: FakeTextTransformer(.success("Hello world")),
            permitsUnfinalizedInput: true
        )
        let paster = SpyAutoPaster()
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("unused")),
            transformerProvider: tracker,
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        // 1. Original-provider retry keeps profileA and passes isVoiceInput: false (no pause audio).
        state.retryTranslation(recordID: failedOnA.id)
        #expect(state.activeRun?.pauseTransformationEligible == false)
        #expect(state.activeRun?.pauseAudio == nil)
        await settleRun(state)

        #expect(tracker.requested.last?.provider == .openAICompatible)
        #expect(tracker.requested.last?.profileID == profileA.id)
        #expect(history.records.first?.openAIProfileID == profileA.id)

        // 2. Explicit alternate retry with default OpenAI-compatible discards record.openAIProfileID.
        state.retryTranslation(recordID: failedOnA.id, using: .openAICompatible, openAIProfileID: nil)
        await settleRun(state)

        #expect(tracker.requested.last?.provider == .openAICompatible)
        #expect(tracker.requested.last?.profileID == nil)
        #expect(history.records.first?.provider == .openAICompatible)
        #expect(history.records.first?.openAIProfileID == nil)

        // 3. Explicit alternate retry from Settings with profileB uses profileB and holds paste even when auto-paste is on.
        settings.autoPasteEnabled = true
        state.retryFromSettings(recordID: failedOnA.id, using: .openAICompatible, openAIProfileID: profileB.id)
        await settleRun(state)

        #expect(paster.pasteCount == 0)
        #expect(tracker.requested.last?.provider == .openAICompatible)
        #expect(tracker.requested.last?.profileID == profileB.id)
        #expect(history.records.first?.openAIProfileID == profileB.id)

        // 4. Explicit alternate retry with non-OpenAI provider clears profileID and still holds paste.
        state.retryFromSettings(recordID: failedOnA.id, using: .appleOnDevice, openAIProfileID: profileB.id)
        await settleRun(state)

        #expect(paster.pasteCount == 0)

        #expect(tracker.requested.last?.provider == .appleOnDevice)
        #expect(tracker.requested.last?.profileID == nil)
        #expect(history.records.first?.provider == .appleOnDevice)
        #expect(history.records.first?.openAIProfileID == nil)
    }

    @Test
    func dictationRecordOpenAIProfileIDAndRetryTargetsBehaveConsistently() throws {
        let profileA = ProviderProfile(name: "Groq", baseURL: "https://api.groq.com/openai/v1", modelName: "m-a")
        let profileB = ProviderProfile(name: "Ollama", baseURL: "http://localhost:11434/v1", modelName: "m-b")
        let missingID = UUID()

        // DictationRecord keeps openAIProfileID only for .openAICompatible on init and decode.
        let openAIRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "t", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: .openAICompatible, openAIProfileID: profileA.id
        )
        #expect(openAIRecord.openAIProfileID == profileA.id)

        let appleRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "t", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: .appleOnDevice, openAIProfileID: profileA.id
        )
        #expect(appleRecord.openAIProfileID == nil)

        let encoded = try JSONEncoder().encode(openAIRecord)
        let decoded = try JSONDecoder().decode(DictationRecord.self, from: encoded)
        #expect(decoded.openAIProfileID == profileA.id)

        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["openAIProfileID"] = nil
        let legacyDecoded = try JSONDecoder().decode(DictationRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacyDecoded.openAIProfileID == nil)

        json["provider"] = "codex_cli"
        json["openAIProfileID"] = profileA.id.uuidString
        let nonOpenAIDecoded = try JSONDecoder().decode(DictationRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(nonOpenAIDecoded.openAIProfileID == nil)

        // Retry availability and target lists.
        let settings = makeTestSettings()
        let emptyTargets = settings.retryTargets(for: appleRecord, claudeInstalled: false)
        #expect(emptyTargets.map(\.label) == ["OpenAI-compatible", "Codex CLI"])
        #expect(emptyTargets.map(\.id) == ["openai_compatible", "codex_cli"])

        #expect(settings.addProviderProfile(profileA))
        #expect(settings.addProviderProfile(profileB))

        // Failed on profileA: original Retry shown; alternatives include Default OpenAI, other providers, and profileB (not profileA).
        #expect(settings.canRetryWithOriginalProvider(for: openAIRecord))
        let targetsForA = settings.retryTargets(for: openAIRecord, claudeInstalled: false)
        #expect(targetsForA == [
            RetryTarget(provider: .openAICompatible, openAIProfileID: nil, label: "OpenAI-compatible (Default)"),
            RetryTarget(provider: .codexCLI, openAIProfileID: nil, label: "Codex CLI"),
            RetryTarget(provider: .appleOnDevice, openAIProfileID: nil, label: "Apple On-Device"),
            RetryTarget(provider: .openAICompatible, openAIProfileID: profileB.id, label: "Ollama"),
        ])
        #expect(targetsForA.last?.id == "openai_compatible:\(profileB.id.uuidString)")

        // Failed on default OpenAI: original Retry shown; alternatives exclude default OpenAI but include both profiles.
        let defaultOpenAIRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "t", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: .openAICompatible, openAIProfileID: nil
        )
        #expect(settings.canRetryWithOriginalProvider(for: defaultOpenAIRecord))
        let targetsForDefault = settings.retryTargets(for: defaultOpenAIRecord, claudeInstalled: false)
        #expect(targetsForDefault.map(\.label) == ["Codex CLI", "Apple On-Device", "Groq", "Ollama"])

        // Failed on deleted profile: original Retry hidden; alternatives include default OpenAI + all current profiles.
        let deletedProfileRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "t", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: .openAICompatible, openAIProfileID: missingID
        )
        #expect(settings.canRetryWithOriginalProvider(for: deletedProfileRecord) == false)
        let targetsForDeleted = settings.retryTargets(for: deletedProfileRecord, claudeInstalled: false)
        #expect(targetsForDeleted.map(\.label) == [
            "OpenAI-compatible (Default)", "Codex CLI", "Apple On-Device", "Groq", "Ollama",
        ])

        // Legacy record with nil provider: original Retry hidden.
        let legacyNilRecord = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "t", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: nil
        )
        #expect(settings.canRetryWithOriginalProvider(for: legacyNilRecord) == false)
    }
}

@MainActor
private final class ProfileSnapshotTrackingProvider: TransformerSnapshotting {
    struct Request: Equatable {
        let provider: TranslationProvider
        let profileID: UUID?
    }

    private(set) var requested: [Request] = []
    let transformer: any TextTransformer
    let permitsUnfinalizedInput: Bool

    init(transformer: any TextTransformer, permitsUnfinalizedInput: Bool = false) {
        self.transformer = transformer
        self.permitsUnfinalizedInput = permitsUnfinalizedInput
    }

    func snapshot(for provider: TranslationProvider) -> TransformerSnapshot {
        snapshot(for: provider, openAIProfileID: nil)
    }

    func snapshot(for provider: TranslationProvider, openAIProfileID: UUID?) -> TransformerSnapshot {
        requested.append(Request(provider: provider, profileID: openAIProfileID))
        let transformer = self.transformer
        return TransformerSnapshot(permitsUnfinalizedInput: permitsUnfinalizedInput) { _ in transformer }
    }
}
