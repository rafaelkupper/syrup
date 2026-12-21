import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

@MainActor
struct DictateAndSendTests {
    // MARK: - AutoPaster.postReturnKey()

    @Test func autoPasterPostReturnKeyEnforcesTrustAndSecureInputAndUsesUnshiftedReturn() throws {
        var postedCount = 0
        var trusted = false
        var secureInput = false
        let paster = AutoPaster(
            trustStatus: { trusted },
            trustRequester: {},
            secureInputStatus: { secureInput },
            frontmostBundleURL: { nil },
            keyCodeResolver: { 9 },
            eventPoster: { _ in true },
            returnEventPoster: {
                postedCount += 1
                return true
            }
        )

        // Untrusted -> refused.
        #expect(paster.postReturnKey() == false)
        #expect(postedCount == 0)

        // Trusted + secure input -> refused.
        trusted = true
        secureInput = true
        #expect(paster.postReturnKey() == false)
        #expect(postedCount == 0)

        // Trusted + non-secure -> posts single Return.
        secureInput = false
        #expect(paster.postReturnKey() == true)
        #expect(postedCount == 1)

        // Real CGEvent factory produces unshifted kVK_Return with empty modifier flags.
        let (down, up) = try #require(AutoPaster.returnKeyEvents())
        #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Return))
        #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Return))
        #expect(down.flags == [])
        #expect(up.flags == [])
    }

    // MARK: - Pure PipelineTransitions

    @Test func dictateAndSendTransitionsSupportHoldToggleHybridAndIsolateFromDictate() {
        #expect(PipelineTransitions.command(
            for: .dictateAndSendPressed, in: .idle, run: nil, hasLastResult: false
        ) == .startDictateAndSend)
        #expect(PipelineTransitions.command(
            for: .dictateAndSendPressed, in: .error("oops"), run: nil, hasLastResult: false
        ) == .startDictateAndSend)

        let sendHold = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil,
            deliveryCommitted: false, isLatched: false, sendsAfterPaste: true
        )
        let sendToggle = ActiveRunTraits(
            isRevision: false, hotkeyMode: .toggle, triggerWorkflowID: nil,
            deliveryCommitted: false, isLatched: false, sendsAfterPaste: true
        )
        let sendHybridUnlatched = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hybrid, triggerWorkflowID: nil,
            deliveryCommitted: false, isLatched: false, sendsAfterPaste: true
        )
        let sendHybridLatched = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hybrid, triggerWorkflowID: nil,
            deliveryCommitted: false, isLatched: true, sendsAfterPaste: true
        )
        let normalHold = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil,
            deliveryCommitted: false, isLatched: false, sendsAfterPaste: false
        )
        let sendCommitted = ActiveRunTraits(
            isRevision: false, hotkeyMode: .hold, triggerWorkflowID: nil,
            deliveryCommitted: true, isLatched: false, sendsAfterPaste: true
        )

        // Hold mode
        #expect(PipelineTransitions.command(for: .dictateAndSendReleased, in: .recording, run: sendHold, hasLastResult: false) == .stopRecording)
        #expect(PipelineTransitions.command(for: .triggerReleased(workflowID: nil), in: .recording, run: sendHold, hasLastResult: false) == .ignore)
        #expect(PipelineTransitions.command(for: .dictateAndSendReleased, in: .recording, run: normalHold, hasLastResult: false) == .ignore)

        // Toggle mode
        #expect(PipelineTransitions.command(for: .dictateAndSendPressed, in: .recording, run: sendToggle, hasLastResult: false) == .stopRecording)
        #expect(PipelineTransitions.command(for: .dictateAndSendReleased, in: .recording, run: sendToggle, hasLastResult: false) == .ignore)
        #expect(PipelineTransitions.command(for: .triggerPressed(workflowID: nil), in: .recording, run: sendToggle, hasLastResult: false) == .ignore)

        // Hybrid mode
        #expect(PipelineTransitions.command(for: .dictateAndSendReleased, in: .recording, run: sendHybridUnlatched, hasLastResult: false) == .latchOrStopRecording)
        #expect(PipelineTransitions.command(for: .dictateAndSendPressed, in: .recording, run: sendHybridUnlatched, hasLastResult: false) == .ignore)
        #expect(PipelineTransitions.command(for: .dictateAndSendPressed, in: .recording, run: sendHybridLatched, hasLastResult: false) == .stopRecording)
        #expect(PipelineTransitions.command(for: .dictateAndSendReleased, in: .recording, run: sendHybridLatched, hasLastResult: false) == .ignore)

        // Processing cancel vs committed ignore
        #expect(PipelineTransitions.command(for: .dictateAndSendPressed, in: .transcribing, run: sendHold, hasLastResult: false) == .cancelRun)
        #expect(PipelineTransitions.command(for: .dictateAndSendPressed, in: .translating, run: sendCommitted, hasLastResult: false) == .ignore)
    }

    // MARK: - Strict 4-condition safety gate

    @Test(arguments: [true, false])
    func dictateAndSendSendsReturnAfterPasteWhenSamePIDRegardlessOfPinSetting(pinDeliveryTarget: Bool) async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = pinDeliveryTarget

        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster(isTrusted: true)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("oi")),
            transformer: FakeTextTransformer(.success("Hello team")),
            pasteboard: pasteboard,
            feedback: SpyFeedback(),
            autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("com.tinyspeck.slackmacgap", 4242) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        state.dictateAndSendTriggerPressed()
        #expect(state.activeRun?.sendsAfterPaste == true)
        #expect(state.recordingCueCaption == "Dictate & Send")
        await Task.yield()
        state.dictateAndSendTriggerReleased()
        await settleRun(state)

        #expect(pasteboard.writes == ["Hello team"])
        #expect(paster.pasteCount == 1)
        #expect(paster.returnKeyCount == 1)
    }

    @Test func regularDictateNeverSendsReturn() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = true

        let paster = SpyAutoPaster(isTrusted: true)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("oi")),
            transformer: FakeTextTransformer(.success("Regular text")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("com.apple.Notes", 777) },
            captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
        )

        state.triggerPressed()
        #expect(state.activeRun?.sendsAfterPaste == false)
        await Task.yield()
        state.triggerReleased()
        await settleRun(state)

        #expect(paster.pasteCount == 1)
        #expect(paster.returnKeyCount == 0)
    }

    @Test func dictateAndSendNeverSendsReturnWhenAutoPasteIsOffOrUntrustedOrSecureInput() async {
        // 1. Clipboard-only (auto-paste off)
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = false
            let paster = SpyAutoPaster(isTrusted: true)
            let pasteboard = SpyPasteboard()
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Copied only")),
                pasteboard: pasteboard,
                feedback: SpyFeedback(),
                autoPaster: paster,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("com.apple.Notes", 777) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(pasteboard.writes == ["Copied only"])
            #expect(paster.pasteCount == 0)
            #expect(paster.returnKeyCount == 0)
        }

        // 2. Accessibility untrusted
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.pinDeliveryTarget = false
            let paster = SpyAutoPaster(isTrusted: false, pasteError: AutoPasteError.notTrusted)
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Untrusted")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("com.apple.Notes", 777) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(paster.returnKeyCount == 0)
        }

        // 3. Secure Event Input active when Return is attempted
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.pinDeliveryTarget = false
            let paster = SpyAutoPaster(isTrusted: true)
            paster.isSecureInputActive = true
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Password box")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("com.apple.Notes", 777) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(paster.returnKeyCount == 0)
        }
    }

    @Test func dictateAndSendBlocksReturnWhenAppPIDChangesEvenWithPinningOff() async {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = false

        var activePID: pid_t = 100
        let transcriber = FakeTranscriber(.suspended)
        let paster = SpyAutoPaster(isTrusted: true)
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: transcriber,
            transformer: FakeTextTransformer(.success("Do not send to Terminal")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: FastForwardClock(),
            frontmostApplication: { _ in ("app.\(activePID)", activePID) }
        )

        state.dictateAndSendTriggerPressed()
        await transcriber.waitForCall()
        // User switches apps mid-run (PID 100 -> PID 200).
        activePID = 200
        state.dictateAndSendTriggerReleased()
        await transcriber.succeed("oi")
        await settleRun(state)

        // Paste may occur because global pinDeliveryTarget is off, but Return MUST be blocked!
        #expect(paster.pasteCount == 1)
        #expect(paster.returnKeyCount == 0)
    }

    @Test func dictateAndSendBlocksReturnWhenTriggerPIDIsMissingOrSwitchesDuringPostPasteDelay() async {
        // 1. Trigger PID nil fails closed.
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.pinDeliveryTarget = false
            let paster = SpyAutoPaster(isTrusted: true)
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Unknown app")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in (nil, nil) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(paster.pasteCount == 1)
            #expect(paster.returnKeyCount == 0)
        }

        // 2. App switches during the settle delay between paste and Return.
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.pinDeliveryTarget = false
            var activePID: pid_t = 300
            var sleepCount = 0
            let paster = SpyAutoPaster(isTrusted: true)
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Late switch")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 10,
                autoPasteSleeper: { _ in
                    await MainActor.run {
                        sleepCount += 1
                        if sleepCount == 2 { activePID = 999 }
                    }
                },
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("app.\(activePID)", activePID) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(paster.pasteCount == 1)
            #expect(paster.returnKeyCount == 0)
        }
    }

    @Test func dictateAndSendWorksWithTypeInsteadOfPasteAndStreamingAndBlocksOnPartialStream() async {
        // 1. Direct typing (F6 + F7)
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.typeInsteadOfPaste = true
            settings.pinDeliveryTarget = true

            var typed = ""
            let paster = SpyAutoPaster(isTrusted: true)
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeTextTransformer(.success("Typed and sent")),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                streamingTypistFactory: {
                    StreamingTypist(
                        trustStatus: { true },
                        secureInputStatus: { false },
                        frontmostApplicationID: { "fixture.chat" },
                        eventPoster: {
                            if case .text(let s) = $0 { typed += s }
                            return true
                        }
                    )
                },
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("fixture.chat", 555) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(typed == "Typed and sent")
            #expect(paster.pasteCount == 0)
            #expect(paster.returnKeyCount == 1)
        }

        // 2. Clean streaming delivery -> sends Return once complete.
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.streamingDeliveryEnabled = true
            settings.pinDeliveryTarget = true

            let paster = SpyAutoPaster(isTrusted: true)
            var typed = ""
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeStreamingTextTransformer(deltas: ["Hello ", "chat"]),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                streamingTypistFactory: {
                    StreamingTypist(
                        trustStatus: { true },
                        secureInputStatus: { false },
                        frontmostApplicationID: { "fixture.chat" },
                        eventPoster: {
                            if case .text(let s) = $0 { typed += s }
                            return true
                        }
                    )
                },
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("fixture.chat", 555) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(typed == "Hello chat")
            #expect(paster.returnKeyCount == 1)
        }

        // 3. Streaming stopped early (focusChanged) -> does NOT send Return.
        do {
            let settings = makeTestSettings()
            settings.autoPasteEnabled = true
            settings.streamingDeliveryEnabled = true
            settings.pinDeliveryTarget = true

            let paster = SpyAutoPaster(isTrusted: true)
            let spyTypist = SpyStreamingTypist()
            spyTypist.postsTextOnAppend = true
            spyTypist.stopAfterFirstAppend = .focusChanged
            let state = AppState.fixture(
                settings: settings,
                audioRecorder: FakeRecorder(),
                transcriber: FakeTranscriber(.success("oi")),
                transformer: FakeStreamingTextTransformer(deltas: ["Partial ", "text"]),
                pasteboard: SpyPasteboard(),
                feedback: SpyFeedback(),
                autoPaster: paster,
                streamingTypistFactory: { spyTypist },
                maximumRecordingDurationNanoseconds: 0,
                autoPasteDelayNanoseconds: 0,
                recordingClock: FastForwardClock(),
                frontmostApplication: { _ in ("fixture.chat", 555) },
                captureDeliveryTarget: { _ in DeliveryTarget(checkCurrent: { true }) }
            )
            state.dictateAndSendTriggerPressed()
            await Task.yield()
            state.dictateAndSendTriggerReleased()
            await settleRun(state)
            #expect(paster.returnKeyCount == 0)
        }
    }

    @Test func dictateAndSendWorksInToggleHybridAndViaHotkeyController() async {
        // Hybrid short tap latches, second press stops and sends Return.
        let settings = makeTestSettings()
        settings.hotkeyMode = .hybrid
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = false

        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let paster = SpyAutoPaster(isTrusted: true)
        let registration = RegistrationSpy()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("oi")),
            transformer: FakeTextTransformer(.success("Hybrid sent")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: paster,
            maximumRecordingDurationNanoseconds: 0,
            autoPasteDelayNanoseconds: 0,
            recordingClock: clock,
            frontmostApplication: { _ in ("fixture.chat", 888) }
        )
        state.installHotkeys(registration: registration)
        #expect(registration.enabled.contains(.dictateAndSend))

        // Press & quick release -> latches.
        registration.fireKeyDown(.dictateAndSend)
        await eventually { recorder.startCount == 1 }
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        clock.advance(by: .milliseconds(100))
        registration.fireKeyUp(.dictateAndSend)
        await eventually { state.isHybridRecordingLatched == true }
        #expect(state.pipelineState == .recording)

        // Second press stops, pastes, and sends Return.
        registration.fireKeyDown(.dictateAndSend)
        await settleRun(state)
        #expect(paster.pasteCount == 1)
        #expect(paster.returnKeyCount == 1)
    }
}
