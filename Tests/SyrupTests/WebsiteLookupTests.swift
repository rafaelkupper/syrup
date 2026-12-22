import Foundation
import Synchronization
import Testing
@testable import Syrup

/// The page in the browser can decide the workflow, but the browser can take a while to name it. A run
/// starts at once, asks beside the microphone and off the main actor, and stops waiting after a limit.
@MainActor
struct WebsiteLookupTests {
    @Test func theMicrophoneOpensWhileThePageIsStillBeingRead() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }

        rig.state.triggerPressed()
        #expect(rig.state.pipelineState == .recording)
        await eventually { rig.recorder.startCallCount == 1 && rig.browser.lookups == [WebsiteRig.browserPID] }
        #expect(rig.browser.wasAskedOnMainThread == false)
        #expect(rig.state.activeRun?.pendingWebsiteRoute == .workflow)

        rig.browser.answer()
        await rig.finishDictation()
        #expect(await rig.transformer.receivedInstruction?.contains("Issues") == true)
        #expect(rig.pasteboard.writes == ["Result"])
        #expect(rig.browser.lookups.count == 1)
    }

    @Test func aBrowserThatStopsAnsweringLeavesTheRunOnItsAppRoute() async {
        let rig = WebsiteRig(limit: .milliseconds(20))
        defer { rig.cleanUp() }
        let web = rig.addWorkflow("Web")
        rig.settings.workflowList.routeCategory(.browsers, to: web.id)

        rig.state.triggerPressed()
        await eventually { rig.state.activeRun?.pendingWebsiteRoute == nil }
        #expect(rig.state.activeRun?.configuration.workflowID == web.id)

        // An answer that comes after the limit changes nothing.
        rig.browser.answer()
        await eventually { rig.browser.answerCount == 1 }
        await rig.finishDictation()
        #expect(await rig.transformer.receivedInstruction?.contains("Web") == true)
        #expect(rig.pasteboard.writes == ["Result"])
    }

    @Test func aPageWithoutARouteKeepsTheDefaultWorkflow() async {
        let rig = WebsiteRig(page: "https://example.com/")
        defer { rig.cleanUp() }
        rig.browser.answer()

        rig.state.triggerPressed()
        await rig.finishDictation()
        #expect(await rig.transformer.receivedInstruction?.contains("General") == true)
        #expect(rig.browser.lookups.count == 1)
    }

    /// Nothing the default workflow asks for may happen before the page is known: not its provider, and
    /// not its change to other audio.
    @Test(arguments: [false, true])
    func theRunUsesOnlyWhatThePagesWorkflowAsksFor(pageLowersAudio: Bool) async {
        let audio = VolumeControllerFake(channels: [0: 0.8])
        defer { audio.cleanUp() }
        let rig = WebsiteRig(audio: audio)
        defer { rig.cleanUp() }
        rig.settings.updateWorkflow(id: rig.general.id) {
            $0.translationProvider = .openAICompatible
            $0.backgroundAudio = pageLowersAudio ? .keepPlaying : .lower
        }
        rig.settings.updateWorkflow(id: rig.issues.id) {
            $0.translationProvider = .claudeCLI
            $0.backgroundAudio = pageLowersAudio ? .lower : .keepPlaying
        }

        rig.state.triggerPressed()
        await eventually { rig.state.activeRun?.isMicrophoneOpen == true }
        #expect(rig.provider.requested.isEmpty)
        #expect(rig.state.outputVolume.pending == nil)

        rig.browser.answer()
        await eventually { rig.state.activeRun?.pendingWebsiteRoute == nil }
        #expect(rig.state.recordingCueCaption == "Issues")
        #expect(rig.provider.requested == [.claudeCLI])

        await rig.finishDictation()
        await rig.state.waitForPendingWork()
        // Lowered and restored, or never touched.
        #expect(audio.writes.count == (pageLowersAudio ? 2 : 0))
        #expect(rig.provider.requested == [.claudeCLI])
    }

    @Test func routesCountAsTheyWereAtThePress() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }

        rig.state.triggerPressed()
        await eventually { rig.browser.lookups.count == 1 }
        rig.settings.workflowList.routeWebsite("linear.app", to: nil)
        rig.browser.answer()
        await eventually { rig.state.activeRun?.pendingWebsiteRoute == nil }
        #expect(rig.state.activeRun?.configuration.workflowID == rig.issues.id)
        rig.state.cancelRequested()
    }

    @Test func cancellingNeverWaitsForTheBrowser() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }

        rig.state.triggerPressed()
        await eventually { rig.browser.lookups.count == 1 }
        rig.state.escapePressed()
        #expect(rig.state.pipelineState == .idle)
        // The run ends completely while the browser still says nothing.
        var hasEnded = false
        Task {
            await rig.state.waitForPendingWork()
            hasEnded = true
        }
        await eventually { hasEnded }
        #expect(rig.browser.answerCount == 0)

        // The next press starts at once, and the first answer does not reach it.
        rig.state.triggerPressed()
        #expect(rig.state.pipelineState == .recording)
        await eventually { rig.browser.lookups.count == 2 }
        rig.browser.answer()
        await rig.finishDictation()
        #expect(rig.pasteboard.writes == ["Result"])
        #expect(rig.provider.requested.count == 1)
    }

    // MARK: - Holding a modifier key

    @Test func holdingAModifierAsksForTheAppAndThePageOnce() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }

        let release = rig.holdRightCommand()
        #expect(rig.state.pipelineState == .recording)
        #expect(rig.frontmostReads == 1)
        rig.browser.answer()
        await eventually { rig.recorder.startCallCount == 1 && rig.state.activeRun?.pendingWebsiteRoute == nil }
        #expect(rig.state.activeRun?.configuration.workflowID == rig.issues.id)
        release()
        await rig.finishReleaseTail()

        #expect(rig.pasteboard.writes == ["Result"])
        #expect(rig.browser.lookups == [WebsiteRig.browserPID])
    }

    /// Such a hold only ever records, so on a page that runs a selected-text workflow it ends quietly.
    @Test func holdingAModifierOnASelectedTextPageDoesNothing() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }
        rig.settings.updateWorkflow(id: rig.issues.id) { $0.input = .selection }

        let release = rig.holdRightCommand()
        await eventually { rig.browser.lookups.count == 1 }
        rig.browser.answer()
        await eventually { rig.state.pipelineState == .idle }
        release()
        await rig.state.waitForPendingWork()

        #expect(rig.recorder.startCallCount == 0)
        #expect(rig.selectionReader.captureCallCount == 0)
        #expect(rig.feedback.errorMessages.isEmpty)
        #expect(rig.pasteboard.writes.isEmpty)
    }

    // MARK: - Pages that run a selected-text workflow

    @Test func aSelectedTextPageNeverOpensTheMicrophone() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }
        rig.settings.updateWorkflow(id: rig.issues.id) { $0.input = .selection }

        rig.state.triggerPressed()
        await eventually { rig.browser.lookups.count == 1 }
        #expect(rig.state.activeRun?.pendingWebsiteRoute == .workflowAndInput)
        rig.browser.answer()
        await settleRun(rig.state)

        #expect(rig.recorder.startCallCount == 0)
        #expect(await rig.transformer.receivedText == "Selected text")
        #expect(rig.pasteboard.writes == ["Result"])
    }

    @Test func aVoicePageRecordsWhenTheDefaultWorkflowUsesSelectedText() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }
        rig.settings.updateWorkflow(id: rig.general.id) { $0.input = .selection }
        rig.browser.answer()

        rig.state.triggerPressed()
        await eventually { rig.recorder.startCallCount == 1 }
        await rig.finishDictation()

        #expect(rig.selectionReader.captureCallCount == 0)
        #expect(await rig.transformer.receivedText == "dictated")
        #expect(rig.pasteboard.writes == ["Result"])
    }

    /// Letting go before the shortest hold discards a recording, but it is how a selected-text workflow
    /// is started, so a release that comes before the answer has to wait for it.
    @Test(arguments: [WorkflowInput.voice, .selection])
    func aQuickReleaseCountsOnceTheInputIsKnown(pageInput: WorkflowInput) async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }
        rig.settings.hotkeyMode = .hold
        // One route of each kind, so the press alone cannot tell.
        let other = rig.addWorkflow("Other")
        rig.settings.workflowList.routeWebsite("docs.example.com", to: other.id)
        rig.settings.updateWorkflow(id: pageInput == .voice ? other.id : rig.issues.id) { $0.input = .selection }

        rig.state.triggerPressed()
        await eventually { rig.browser.lookups.count == 1 }
        rig.clock.advance(by: .milliseconds(100))
        rig.state.triggerReleased()
        #expect(rig.state.pipelineState == .recording)

        rig.browser.answer()
        await settleRun(rig.state)
        await rig.state.waitForPendingWork()
        #expect(rig.recorder.startCallCount == 0)
        #expect(rig.pasteboard.writes == (pageInput == .voice ? [] : ["Result"]))
        #expect(rig.feedback.errorMessages.isEmpty)
    }

    /// In hybrid mode a quick release keeps a recording open. Selected text has none to keep open.
    @Test func aSelectedTextPageClearsTheHandsFreeLatch() async {
        let rig = WebsiteRig()
        defer { rig.cleanUp() }
        rig.settings.hotkeyMode = .hybrid
        rig.settings.updateWorkflow(id: rig.issues.id) { $0.input = .selection }

        rig.state.triggerPressed()
        rig.state.triggerReleased()
        #expect(rig.state.isHybridRecordingLatched)
        await eventually { rig.browser.lookups.count == 1 }
        rig.browser.answer()
        await eventually { rig.state.pipelineState != .recording }
        #expect(rig.state.isHybridRecordingLatched == false)
        await settleRun(rig.state)
        #expect(rig.recorder.startCallCount == 0)
        #expect(rig.pasteboard.writes == ["Result"])
    }

    // MARK: - Early transformation

    /// It needs the audio from the first word, so an undecided run keeps a copy until it knows whether
    /// its workflow can use one.
    @Test(arguments: [false, true])
    func anUndecidedRunKeepsAudioUntilItsWorkflowIsKnown(workflowCanUseIt: Bool) {
        let settings = makeTestSettings()
        settings.transformsOnPause = true
        let configuration = settings.runConfiguration(workflowID: nil)
        let run = PipelineRun(
            configuration: configuration, triggerWorkflowID: nil, triggeredAt: .now, settings: settings,
            activities: SpyProcessActivity(), pendingWebsiteRoute: .workflow
        )
        defer { run.endActivity() }
        #expect(run.pauseTransformationEligible == false)
        #expect(run.pauseAudio?.isCapturing == true)

        run.settleWebsiteRoute(
            on: configuration, isVoiceInput: true, settings: settings,
            providerSnapshot: TransformerSnapshot(permitsUnfinalizedInput: workflowCanUseIt) { _ in
                FakeTextTransformer(.success(""))
            },
            speechModel: .empty
        )
        #expect(run.pendingWebsiteRoute == nil)
        #expect(run.pauseTransformationEligible == workflowCanUseIt)
        #expect(run.pauseAudio?.isCapturing == workflowCanUseIt)
    }
}

/// A browser in front with one website route, from linear.app to the Issues workflow. The default
/// workflow is General. The browser answers when the test says so.
@MainActor
private final class WebsiteRig {
    static let browserPID: pid_t = 101

    let settings = makeTestSettings()
    let general: Workflow
    let issues: Workflow
    let browser: StubBrowser
    let recorder = FakeRecorder()
    let selectionReader = FakeSelectionReader(.text("Selected text"))
    let transformer = FakeTextTransformer(.success("Result"))
    let provider: ProviderSpy
    let pasteboard = SpyPasteboard()
    let feedback = SpyFeedback()
    let clock = ManualRecordingClock()
    private(set) var frontmostReads = 0
    private var monitor: FnKeyMonitor?
    private let audio: VolumeControllerFake?
    private let limit: Duration

    private(set) lazy var state = AppState.fixture(
        settings: settings,
        audioRecorder: recorder,
        transcriber: FakeTranscriber(.success("dictated")),
        transformerProvider: provider,
        pasteboard: pasteboard,
        feedback: feedback,
        maximumRecordingDurationNanoseconds: 0,
        recordingClock: clock,
        selectionReader: selectionReader,
        outputDucker: audio?.makeDucker(),
        frontmostApplication: { [weak self] _ in
            self?.frontmostReads += 1
            return ("com.apple.Safari", Self.browserPID)
        },
        frontmostBrowserURL: { [browser] in await browser.url(for: $0) },
        websiteLookupLimit: limit
    )

    init(
        page: String = "https://linear.app/acme/issue/1",
        limit: Duration = .seconds(30),
        audio: VolumeControllerFake? = nil
    ) {
        browser = StubBrowser(page: page)
        provider = ProviderSpy(transformer: transformer)
        self.limit = limit
        self.audio = audio
        general = Self.workflow("General")
        issues = Self.workflow("Issues")
        settings.workflowList = WorkflowList(workflows: [general, issues], activeWorkflowID: general.id)
        settings.workflowList.routeWebsite("linear.app", to: issues.id)
    }

    /// Its instruction is its name, so a test can see which workflow ran.
    private static func workflow(_ name: String) -> Workflow {
        Workflow(
            id: UUID(), name: name, kind: .custom(instruction: name, enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
    }

    func addWorkflow(_ name: String) -> Workflow {
        let workflow = Self.workflow(name)
        settings.workflowList.append(workflow, activate: false)
        return workflow
    }

    /// Speaks for a second, lets go, and waits for the result.
    func finishDictation() async {
        clock.advance(by: .seconds(1))
        state.triggerReleased()
        await finishReleaseTail()
    }

    func finishReleaseTail() async {
        #expect(state.activeRun?.recordingPhase == .releaseTail)
        clock.advance(by: ReleaseTail.deadline)
        await settleRun(state)
    }

    /// Holds Right ⌘ alone for long enough to dictate. The returned closure lets go.
    func holdRightCommand() -> () -> Void {
        settings.hotkeyMode = .hold
        settings.modifierTrigger = .rightCommand
        var sample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        let monitor = FnKeyMonitor(trigger: .rightCommand, sample: { _ in sample })
        self.monitor = monitor
        state.install(HotkeyController(
            appState: state, registration: RegistrationSpy(), fnKeyMonitor: monitor, isTypingInSyrup: { false }
        ))
        func poll(down: Bool, at time: TimeInterval) {
            sample = FnKeySample(isFnDown: down, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: time)
            monitor.poll()
        }
        poll(down: false, at: 1)
        poll(down: true, at: 2)
        poll(down: true, at: 2.35)
        return { poll(down: false, at: 4) }
    }

    func cleanUp() {
        browser.answer()
        monitor?.stop()
    }
}

/// Holds whoever asks for its page until `answer()`, as an app that has stopped answering
/// Accessibility does. After that it answers at once. A lookup waits without holding a thread, because
/// Swift's shared pool has only one per core and every other suite runs on it too.
private final class StubBrowser: Sendable {
    private struct State {
        var lookups: [pid_t] = []
        var answerCount = 0
        var wasAskedOnMainThread = false
    }

    private let state = Mutex(State())
    private let answered = Signal()
    private let page: String

    init(page: String) {
        self.page = page
    }

    var lookups: [pid_t] { state.withLock { $0.lookups } }
    var answerCount: Int { state.withLock { $0.answerCount } }
    var wasAskedOnMainThread: Bool { state.withLock { $0.wasAskedOnMainThread } }

    func url(for processID: pid_t) async -> String? {
        noteLookup(of: processID)
        await answered.wait()
        state.withLock { $0.answerCount += 1 }
        return page
    }

    func answer() {
        answered.fire()
    }

    /// Its own function because async code may not ask which thread it is on.
    private func noteLookup(of processID: pid_t) {
        let isMainThread = Thread.isMainThread
        state.withLock {
            $0.lookups.append(processID)
            $0.wasAskedOnMainThread = $0.wasAskedOnMainThread || isMainThread
        }
    }
}

@MainActor
private final class ProviderSpy: TransformerSnapshotting {
    private(set) var requested: [TranslationProvider] = []
    private let transformer: any TextTransformer

    init(transformer: any TextTransformer) {
        self.transformer = transformer
    }

    func snapshot(for provider: TranslationProvider) -> TransformerSnapshot {
        requested.append(provider)
        return .fixed(transformer)
    }
}
