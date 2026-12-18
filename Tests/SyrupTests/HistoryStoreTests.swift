import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryStoreTests {
    @Test
    func appendOrdersNewestFirstAndTrimsCapacity() throws {
        let store = HistoryStore(capacity: 2)
        let first = record(transcript: "one")
        let second = record(transcript: "two")
        let third = record(transcript: "three")

        store.append(first)
        store.append(second)
        store.append(third)

        #expect(store.records.map(\.transcript) == ["three", "two"])
    }

    @Test
    func clearRemovesMemoryAndPersistedFile() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(persistenceEnabled: true, storageDirectory: directory)

        store.append(record(transcript: "persisted"))
        await store.clear()

        #expect(store.records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "history.json").path(percentEncoded: false)) == false)
    }

    @Test
    func persistenceRoundTripsOnlyWhenEnabled() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let enabled = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        enabled.append(record(transcript: "saved"))

        await enabled.flush()
        let reloaded = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        #expect(reloaded.records.map(\.transcript) == ["saved"])

        let disabled = HistoryStore(persistenceEnabled: false, storageDirectory: directory)
        #expect(disabled.records.isEmpty)
    }

    @Test
    func turningPersistenceOnKeepsOnlyResultsMadeAfterwards() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        store.append(record(transcript: "kept, then opted out"))
        #expect(await store.setPersistenceEnabled(false))
        store.append(record(transcript: "made while off"))

        #expect(await store.setPersistenceEnabled(true))
        await store.flush()
        #expect(HistoryStore(persistenceEnabled: true, storageDirectory: directory).records.isEmpty)

        store.append(record(transcript: "made after turning it on"))
        await store.flush()
        #expect(store.records.map(\.transcript) == ["made after turning it on", "made while off", "kept, then opted out"])
        let reloaded = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        #expect(reloaded.records.map(\.transcript) == ["made after turning it on"])
    }

    @Test
    func disablingPersistenceDeletesFile() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        store.append(record(transcript: "saved"))

        await store.setPersistenceEnabled(false)

        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "history.json").path(percentEncoded: false)) == false)
    }

    @Test
    func corruptFileLoadsAsEmpty() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "history.json"))

        let store = HistoryStore(persistenceEnabled: true, storageDirectory: directory)

        #expect(store.records.isEmpty)
    }

    @Test
    func recordCodableRoundTripPreservesSnapshot() throws {
        let original = record(transcript: "bom dia")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DictationRecord.self, from: data)

        #expect(decoded == original)
    }

    @Test
    func providerMetadataRoundTripsAndLegacyFailureRemainsReadable() throws {
        let original = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "fixture", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "fixture failure"), provider: .appleOnDevice
        )
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(DictationRecord.self, from: data) == original)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "provider")
        let decoded = try JSONDecoder().decode(
            DictationRecord.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        #expect(decoded.provider == nil)
        #expect(decoded.canRetry)
        #expect(decoded.canRetryWithOriginalProvider == false)
        #expect(decoded.transformation == original.transformation)
    }

    @Test
    func revisionSnapshotCodableRoundTripPreservesAdjustmentAndInstruction() throws {
        let original = DictationRecord.TransformationSnapshot.revision(
            adjustment: "mais curto\ne mais simpatico",
            instruction: PromptBuilder.compose(
                base: PromptBuilder.revisionInstruction(adjustment: "mais curto\ne mais simpatico"),
                glossary: nil,
                context: nil,
                contract: PromptBuilder.outputContract
            )
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            DictationRecord.TransformationSnapshot.self,
            from: data
        )

        #expect(decoded == original)
    }

    @Test
    func polishSnapshotCodableRoundTripDisplayNameAndUnknownIntensityFallback() throws {
        let original = DictationRecord.TransformationSnapshot.polish(
            workflowName: "Clean Email",
            intensity: .heavy,
            toneInstruction: TonePreset.concise.instruction()
        )
        #expect(original.displayName == "Clean Email")

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            DictationRecord.TransformationSnapshot.self,
            from: data
        )
        #expect(decoded == original)

        let unknownIntensityBlob = Data(
            #"{"polish":{"workflowName":"Polish","intensity":"ultra","toneInstruction":""}}"#.utf8
        )
        let decodedFallback = try JSONDecoder().decode(
            DictationRecord.TransformationSnapshot.self,
            from: unknownIntensityBlob
        )
        #expect(decodedFallback == .polish(workflowName: "Polish", intensity: .standard, toneInstruction: ""))
    }

    @Test
    func preWaveZeroRecordBlobStillDecodesAfterSnapshotCasesAreAdded() throws {
        let blob = Data(
            #"{"id":"00000000-0000-0000-0000-000000000001","finishedAt":0,"transcript":"bom dia","output":"good morning","transformation":{"translation":{"targetLanguage":"English","toneInstruction":""}},"outcome":{"success":{}}}"#.utf8
        )

        let decoded = try JSONDecoder().decode(DictationRecord.self, from: blob)

        #expect(decoded.id == UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        #expect(decoded.transformation == .translation(targetLanguage: "English", toneInstruction: ""))
        #expect(decoded.outcome == .success)
    }

    @Test
    func snapshotCasesGuardFallbackAndRetryBehavior() {
        let revision = failedRecord(transformation: .revision(
            adjustment: "shorter",
            instruction: "Revise the text."
        ))
        let contextual = failedRecord(transformation: .contextual(
            workflowName: "Reply Draft",
            instruction: "Draft a reply."
        ))
        let translation = failedRecord(transformation: .translation(
            targetLanguage: "English",
            toneInstruction: ""
        ))
        let polish = failedRecord(transformation: .polish(
            workflowName: "Polish",
            intensity: .standard,
            toneInstruction: ""
        ))

        #expect(revision.canUseTranscriptFallback == false)
        #expect(revision.canRetry)
        #expect(contextual.canUseTranscriptFallback == false)
        #expect(contextual.canRetry == false)
        #expect(translation.canUseTranscriptFallback)
        #expect(translation.canRetry)
        #expect(polish.canUseTranscriptFallback)
        #expect(polish.canRetry)
        #expect(polish.canCopyFromHistory)
    }

    @Test
    func transcribeProvenanceDistinguishesLocalTranscribeFromUnknownProviderContextual() throws {
        let transcribe = DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_234),
            transcript: "bom dia",
            output: "Bom dia.",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success,
            provider: nil
        )
        #expect(transcribe.isTranscribeOnly)
        #expect(transcribe.reprocessableTranscript == "bom dia")

        let roundTripped = try JSONDecoder().decode(DictationRecord.self, from: JSONEncoder().encode(transcribe))
        #expect(roundTripped == transcribe)
        #expect(roundTripped.isTranscribeOnly)

        // Legacy Transcribe record (no isTranscribeOnly key, no provider key) infers true.
        var legacyTranscribe = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(transcribe)) as? [String: Any])
        legacyTranscribe.removeValue(forKey: "isTranscribeOnly")
        legacyTranscribe.removeValue(forKey: "provider")
        let decodedLegacy = try JSONDecoder().decode(
            DictationRecord.self,
            from: JSONSerialization.data(withJSONObject: legacyTranscribe)
        )
        #expect(decodedLegacy.isTranscribeOnly)
        #expect(decodedLegacy.reprocessableTranscript == "bom dia")

        // Unknown future provider on an empty-instruction contextual record must not become Transcribe.
        var unknownProvider = legacyTranscribe
        unknownProvider["provider"] = "some_future_provider"
        let decodedUnknown = try JSONDecoder().decode(
            DictationRecord.self,
            from: JSONSerialization.data(withJSONObject: unknownProvider)
        )
        #expect(decodedUnknown.provider == nil)
        #expect(decodedUnknown.isTranscribeOnly == false)
        #expect(decodedUnknown.reprocessableTranscript == nil)

        // Even with explicit isTranscribeOnly true, a raw provider key disqualifies it.
        var unknownWithExplicitTrue = unknownProvider
        unknownWithExplicitTrue["isTranscribeOnly"] = true
        let decodedUnknownExplicit = try JSONDecoder().decode(
            DictationRecord.self,
            from: JSONSerialization.data(withJSONObject: unknownWithExplicitTrue)
        )
        #expect(decodedUnknownExplicit.isTranscribeOnly == false)

        // Explicit isTranscribeOnly false without a provider key stays false.
        var explicitFalse = legacyTranscribe
        explicitFalse["isTranscribeOnly"] = false
        let decodedExplicitFalse = try JSONDecoder().decode(
            DictationRecord.self,
            from: JSONSerialization.data(withJSONObject: explicitFalse)
        )
        #expect(decodedExplicitFalse.isTranscribeOnly == false)

        // Legacy non-contextual record with no provider key and no isTranscribeOnly key stays false.
        let legacyTranslate = Data(
            #"{"id":"00000000-0000-0000-0000-000000000002","finishedAt":0,"transcript":"bom dia","output":"good morning","transformation":{"translation":{"targetLanguage":"English","toneInstruction":""}},"outcome":{"success":{}}}"#.utf8
        )
        #expect(try JSONDecoder().decode(DictationRecord.self, from: legacyTranslate).isTranscribeOnly == false)

        // Explicit init shapes.
        let explicitFalseInit = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "oi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: nil, isTranscribeOnly: false
        )
        #expect(explicitFalseInit.isTranscribeOnly == false)

        let explicitTrueWrongProvider = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "oi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: .openAICompatible, isTranscribeOnly: true
        )
        #expect(explicitTrueWrongProvider.isTranscribeOnly == false)

        let failedContextual = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "oi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .failed(message: "err"), provider: nil, isTranscribeOnly: true
        )
        #expect(failedContextual.isTranscribeOnly == false)

        let nonEmptyInstruction = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "oi",
            transformation: .contextual(workflowName: "Reply", instruction: "Draft reply"),
            outcome: .success, provider: nil, isTranscribeOnly: true
        )
        #expect(nonEmptyInstruction.isTranscribeOnly == false)

        let blankTranscript = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "   \n ", output: "oi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: nil, isTranscribeOnly: true
        )
        #expect(blankTranscript.isTranscribeOnly == false)

        let blankOutput = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "  ",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: nil, isTranscribeOnly: true
        )
        #expect(blankOutput.isTranscribeOnly == false)
    }

    @Test
    func copyableAndReprocessableAccessorsRespectRecordShapeAndOutcome() {
        let successTranslation = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "bom dia", output: "Good morning",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        #expect(successTranslation.copyableOutput == "Good morning")
        #expect(successTranslation.copyableTranscript == "bom dia")
        #expect(successTranslation.reprocessableTranscript == "bom dia")

        let failedTranslation = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "bom dia", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "err"), provider: .openAICompatible
        )
        #expect(failedTranslation.copyableOutput == nil)
        #expect(failedTranslation.copyableTranscript == "bom dia")
        #expect(failedTranslation.reprocessableTranscript == "bom dia")

        let polish = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "uh oi", output: "Oi.",
            transformation: .polish(workflowName: "Polish", intensity: .standard, toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        #expect(polish.reprocessableTranscript == "uh oi")

        let custom = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "draft this", output: "Drafted.",
            transformation: .custom(workflowName: "Mail", instruction: "Draft"),
            outcome: .success, provider: .openAICompatible
        )
        #expect(custom.reprocessableTranscript == "draft this")

        let failedRevision = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "shorter", output: "Previous output",
            transformation: .revision(adjustment: "shorter", instruction: "Revise"),
            outcome: .failed(message: "err"), provider: .openAICompatible
        )
        #expect(failedRevision.copyableOutput == "Previous output")
        #expect(failedRevision.copyableTranscript == "shorter")
        #expect(failedRevision.reprocessableTranscript == nil)

        let failedContextual = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "context voice", output: "ignored",
            transformation: .contextual(workflowName: "Reply Draft", instruction: "Reply"),
            outcome: .failed(message: "err"), provider: .openAICompatible
        )
        #expect(failedContextual.copyableOutput == nil)
        #expect(failedContextual.copyableTranscript == nil)
        #expect(failedContextual.reprocessableTranscript == nil)

        let selectionOnly = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "", output: "Summary",
            transformation: .contextual(workflowName: "Summarize Selection", instruction: "Summarize"),
            outcome: .success, provider: .openAICompatible
        )
        #expect(selectionOnly.copyableOutput == "Summary")
        #expect(selectionOnly.copyableTranscript == nil)
        #expect(selectionOnly.reprocessableTranscript == nil)

        let blankFields = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: " \t\n", output: "  ",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: .openAICompatible
        )
        #expect(blankFields.copyableOutput == nil)
        #expect(blankFields.copyableTranscript == nil)
        #expect(blankFields.reprocessableTranscript == nil)
    }

    private func record(transcript: String) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_234),
            transcript: transcript,
            output: "output \(transcript)",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success
        )
    }

    private func failedRecord(
        transformation: DictationRecord.TransformationSnapshot
    ) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            finishedAt: Date(timeIntervalSince1970: 1_234),
            transcript: "input",
            output: nil,
            transformation: transformation,
            outcome: .failed(message: "failed")
        )
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SyrupHistoryTests"), directoryHint: .isDirectory)
    }
}
