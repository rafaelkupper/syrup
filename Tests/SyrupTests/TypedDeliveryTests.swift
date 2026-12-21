import Foundation
import Testing
@testable import Syrup

@MainActor
struct TypedDeliveryTests {
    @Test(arguments: [["result", " more"], ["x"], [String(repeating: "word ", count: 50), "end"]])
    func streamingSmartSpacingSurvivesTheRealTypist(deltas: [String]) async {
        let suite = testDomainName("FollowUpReview")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        settings.streamingDeliveryEnabled = true
        settings.smartSpacingEnabled = true
        let clipboard = SpyPasteboard()
        var posted: [TypingStep] = []
        let typist = StreamingTypist(
            trustStatus: { true }, secureInputStatus: { false },
            frontmostApplicationID: { "review.fixture.editor" },
            eventPoster: { posted.append($0); return true }
        )
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeStreamingTextTransformer(deltas: deltas),
            pasteboard: clipboard, feedback: SpyFeedback(), autoPaster: SpyAutoPaster(),
            streamingTypistFactory: { typist }, maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0, recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("review.fixture.editor", 1) },
            captureDeliveryTarget: { _ in
                DeliveryTarget(checkCurrent: { true }, spacingProbe: { true })
            }
        )
        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)
        let delivered = posted.map { step in
            switch step { case .text(let text): text; case .lineBreak: "\n" }
        }.joined()
        #expect(clipboard.writes == [deltas.joined()])
        #expect(delivered == " " + deltas.joined())
    }

    @Test(arguments: [(ownProcess: true, expectedPastes: 0), (ownProcess: false, expectedPastes: 1)])
    func onboardingHoldsPasteOnlyWhileSyrupIsInFront(ownProcess: Bool, expectedPastes: Int) async {
        let suite = testDomainName("FollowUpReview")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        let processID = ownProcess ? ProcessInfo.processInfo.processIdentifier : 1
        let state = AppState.fixture(
            settings: settings, audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("olá")),
            pasteboard: clipboard, feedback: SpyFeedback(), autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0, recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("review.fixture.editor", processID) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )
        state.holdsPasteForOnboarding = true
        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)
        #expect(clipboard.writes == ["olá"])
        #expect(paster.pasteCount == expectedPastes)
    }

    @Test func repeatedSpacingRequestPostsOnlyOneSpace() async throws {
        var posted = ""
        let typist = StreamingTypist(trustStatus: { true }, secureInputStatus: { false },
                                    frontmostApplicationID: { "fixture" }, eventPoster: {
            if case .text(let text) = $0 { posted += text }
            return true
        })
        try typist.start()
        typist.addLeadingSpace()
        typist.addLeadingSpace()
        typist.append("  \"word\"  ")
        await typist.waitForQueuedFlushes()
        await typist.finish()
        #expect(posted == " word")
    }

    @Test func typeInsteadOfPasteSettingDefaultsPersistsStrictBoolWithoutInitWriteBack() throws {
        let suite = testDomainName("TypeInsteadOfPasteSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.typeInsteadOfPaste == false)
        #expect(defaults.object(forKey: "typeInsteadOfPaste") == nil)

        initial.typeInsteadOfPaste = true
        let storedTrue = try #require(defaults.object(forKey: "typeInsteadOfPaste") as? NSNumber)
        #expect(CFGetTypeID(storedTrue) == CFBooleanGetTypeID())
        #expect(storedTrue.boolValue == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).typeInsteadOfPaste == true)

        initial.typeInsteadOfPaste = false
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).typeInsteadOfPaste == false)

        defaults.set(1, forKey: "typeInsteadOfPaste")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).typeInsteadOfPaste == false)
        let storedOne = try #require(defaults.object(forKey: "typeInsteadOfPaste") as? NSNumber)
        #expect(CFGetTypeID(storedOne) != CFBooleanGetTypeID())

        defaults.set("true", forKey: "typeInsteadOfPaste")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).typeInsteadOfPaste == false)
        #expect(defaults.object(forKey: "typeInsteadOfPaste") as? String == "true")
    }

    @Test func typeInsteadOfPasteTypesDirectlyWhileWritingClipboardAndSkippingCommandV() async {
        let suite = testDomainName("TypeInsteadOfPasteDirect")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        settings.typeInsteadOfPaste = true
        settings.smartSpacingEnabled = true

        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        let feedback = SpyFeedback()
        var posted: [TypingStep] = []
        let typistFactory: () -> any StreamingTyping = {
            StreamingTypist(
                trustStatus: { true },
                secureInputStatus: { false },
                frontmostApplicationID: { "fixture.editor" },
                eventPoster: { posted.append($0); return true }
            )
        }
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("ola")),
            transformer: FakeTextTransformer(.success("Hello, café!")),
            pasteboard: clipboard,
            feedback: feedback,
            autoPaster: paster,
            streamingTypistFactory: typistFactory,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("fixture.editor", 101) },
            captureDeliveryTarget: { _ in
                DeliveryTarget(checkCurrent: { true }, spacingProbe: { true })
            }
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)

        let typed = posted.map { step in
            switch step { case .text(let text): text; case .lineBreak: "\n" }
        }.joined()
        #expect(clipboard.writes == ["Hello, café!"])
        #expect(typed == " Hello, café!")
        #expect(paster.pasteCount == 0)
        #expect(feedback.errorMessages.isEmpty)
        #expect(feedback.autoPasteSecureInputCount == 0)
    }

    @Test func typeInsteadOfPasteRefusesSecureEventInputAndKeepsClipboard() async {
        let suite = testDomainName("TypeInsteadOfPasteSecure")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        settings.typeInsteadOfPaste = true

        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        let feedback = SpyFeedback()
        var posted: [TypingStep] = []
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("secret")),
            transformer: FakeTextTransformer(.success("Do not type into password")),
            pasteboard: clipboard,
            feedback: feedback,
            autoPaster: paster,
            streamingTypistFactory: {
                StreamingTypist(
                    trustStatus: { true },
                    secureInputStatus: { true },
                    frontmostApplicationID: { "fixture.editor" },
                    eventPoster: { posted.append($0); return true }
                )
            },
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("fixture.editor", 101) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await settle(state)

        #expect(clipboard.writes == ["Do not type into password"])
        #expect(posted.isEmpty)
        #expect(paster.pasteCount == 0)
        #expect(feedback.autoPasteSecureInputCount == 1)
    }

    @Test func typeInsteadOfPasteIsFrozenAtTriggerAndSkippedWhenAutoPasteIsOff() async {
        let suite = testDomainName("TypeInsteadOfPasteFrozen")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        settings.typeInsteadOfPaste = false

        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        var typedTexts: [String] = []
        let transcriber = FakeTranscriber(.suspended)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: transcriber,
            transformer: FakeTextTransformer(.success("First run")),
            pasteboard: clipboard,
            feedback: SpyFeedback(),
            autoPaster: paster,
            streamingTypistFactory: {
                StreamingTypist(
                    trustStatus: { true },
                    secureInputStatus: { false },
                    frontmostApplicationID: { "fixture.editor" },
                    eventPoster: {
                        if case .text(let s) = $0 { typedTexts.append(s) }
                        return true
                    }
                )
            },
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("fixture.editor", 101) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        // Start with typeInsteadOfPaste == false, flip to true mid-run -> must still use Command-V.
        state.triggerPressed()
        await transcriber.waitForCall()
        settings.typeInsteadOfPaste = true
        state.triggerReleased()
        await transcriber.succeed("hello")
        await settle(state)
        #expect(clipboard.writes == ["First run"])
        #expect(paster.pasteCount == 1)
        #expect(typedTexts.isEmpty)

        // Now start with typeInsteadOfPaste == true and flip to false mid-run -> must still type.
        state.triggerPressed()
        await eventually { state.pipelineState == .recording }
        settings.typeInsteadOfPaste = false
        state.triggerReleased()
        await eventually { await transcriber.callCount == 2 }
        await transcriber.succeed("second")
        await settle(state)
        #expect(paster.pasteCount == 1)
        #expect(typedTexts.joined() == "First run")

        // When autoPasteEnabled == false, typeInsteadOfPaste == true does not type or paste.
        settings.autoPasteEnabled = false
        settings.typeInsteadOfPaste = true
        typedTexts.removeAll()
        state.triggerPressed()
        await eventually { state.pipelineState == .recording }
        state.triggerReleased()
        await eventually { await transcriber.callCount == 3 }
        await transcriber.succeed("third")
        await settle(state)
        #expect(paster.pasteCount == 1)
        #expect(typedTexts.isEmpty)
        #expect(clipboard.writes.count == 3)
    }

    @Test func pasteLastHonorsTypeInsteadOfPaste() async {
        let suite = testDomainName("TypeInsteadOfPasteLast")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.autoPasteEnabled = true
        settings.typeInsteadOfPaste = true

        let history = HistoryStore()
        history.append(successfulRecord(output: "Pasted by typing"))
        let clipboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        var typed = ""
        let state = AppState.fixture(
            settings: settings,
            history: history,
            pasteboard: clipboard,
            feedback: SpyFeedback(),
            autoPaster: paster,
            streamingTypistFactory: {
                StreamingTypist(
                    trustStatus: { true },
                    secureInputStatus: { false },
                    frontmostApplicationID: { "fixture.editor" },
                    eventPoster: {
                        if case .text(let s) = $0 { typed += s }
                        return true
                    }
                )
            },
            autoPasteDelayNanoseconds: 0,
            frontmostApplication: { _ in ("fixture.editor", 101) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        await state.pasteLastResult()
        #expect(clipboard.writes == ["Pasted by typing"])
        #expect(typed == "Pasted by typing")
        #expect(paster.pasteCount == 0)
    }

    private func settle(_ state: AppState) async {
        await settleRun(state)
    }
}
