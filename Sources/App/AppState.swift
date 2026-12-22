import AppKit
import Foundation
import Observation

typealias ErrorResetSleeper = @Sendable (UInt64) async throws -> Void
typealias FeedbackFlashSleeper = @Sendable (UInt64) async throws -> Void
typealias RecordingDurationSleeper = @Sendable (UInt64) async throws -> Void
typealias AutoPasteSleeper = @Sendable (UInt64) async throws -> Void

/// Owns the pipeline state and the active run, and orchestrates each run: which events start or stop
/// it (`PipelineTransitions`), recording and transcription, transformation, and committing the result.
/// Each other concern has its own owner, which `AppState` composes and calls:
/// - `StatusIndicator`: the menu bar icon, the recording cue, the success flash, and the error reset.
/// - `ResultActions`: Copy and Paste Last, and the result kept after a failed clipboard write.
/// - `DeliveryCoordinator`: how committed text reaches the editor.
/// - `SpeechReadiness`: speech locales and models for the workflows a person can start.
/// - `OutputVolumeChain`: lowering and restoring other audio while recording.
@MainActor
@Observable
final class AppState {
    typealias PipelineState = Syrup.PipelineState

    static let minimumHold: Duration = .milliseconds(300)

    /// A finished transformation on its way out. History keeps `output`, so Copy Last and revisions
    /// see the exact result; the clipboard and editor receive `fitted.text`.
    struct CompletedOutput {
        let output: String
        let fitted: FittedText
        let transcript: String
        let configuration: RunConfiguration
    }

    // MARK: - Pipeline state

    private(set) var pipelineState: PipelineState = .idle {
        willSet {
            if newValue != .recording {
                activeModifierLatchTrigger = nil
                disarmCancelConfirmation()
            }
        }
        didSet {
            hotkeyController?.pipelineStateChanged()
            status.syncRecordingCue()
            syncRecordingCueInteraction()
        }
    }
    enum ProcessingPhase { case transcribing, translating }

    /// The run phase files move a run on through this; only this file sets other states.
    func enterProcessing(_ phase: ProcessingPhase) {
        pipelineState = switch phase {
        case .transcribing: .transcribing
        case .translating: .translating
        }
    }

    /// Set while the onboarding's try-it page is open, so its first result lands there and not in Syrup's own window.
    var holdsPasteForOnboarding = false

    // MARK: - Hotkeys

    /// A modifier-key double-tap latch keeping a recording open after release, and which trigger latched it.
    var activeModifierLatchTrigger: ModifierTrigger? {
        didSet {
            if activeModifierLatchTrigger != nil, pipelineState == .recording {
                status.syncRecordingCue()
            }
        }
    }
    /// Compatibility projection for the active modifier latch.
    var isFnRecordingLatched: Bool {
        get { activeModifierLatchTrigger != nil }
        set { activeModifierLatchTrigger = newValue ? .fn : nil }
    }
    /// A hybrid-mode recording latched open by a short tap or menu revision start, waiting for a second press to finish.
    var isHybridRecordingLatched = false

    private(set) var pauseReasons: Set<PauseReason> = [] {
        didSet {
            // Only the change from listening to paused ends a run. Revise, Retry, and Run again work
            // while paused, so a second reason coming or going must leave their run alone.
            if isHotkeyPaused != (oldValue.isEmpty == false) {
                if isHotkeyPaused {
                    dismissWorkflowSwitcher()
                    if activeRun?.isFileInput != true {
                        cancelRequested()
                    }
                }
                hotkeyController?.setListening(isHotkeyPaused == false)
            }
            syncRecordingCueInteraction()
        }
    }

    var isHotkeyPaused: Bool {
        get { pauseReasons.isEmpty == false }
        set { setHotkeysPaused(newValue, reason: .manual) }
    }

    func setHotkeysPaused(_ paused: Bool, reason: PauseReason) {
        if paused {
            pauseReasons.insert(reason)
        } else {
            pauseReasons.remove(reason)
            if reason == .manual {
                pauseReasons.remove(.link)
            }
        }
    }
    @ObservationIgnored private var hotkeyController: HotkeyController?

    // MARK: - Owners

    @ObservationIgnored let status: StatusIndicator
    @ObservationIgnored let results: ResultActions
    @ObservationIgnored let delivery: DeliveryCoordinator
    @ObservationIgnored let speech: SpeechReadiness
    @ObservationIgnored let outputVolume: OutputVolumeChain
    @ObservationIgnored let inputVolume: InputVolumeChain

    // MARK: - Services

    let settings: AppSettings
    let transcriberAssetManager: TranscriberAssetManager
    let history: HistoryStore
    let autoPaster: any AutoPasting
    let usageStats: UsageStatsStore
    @ObservationIgnored let keychainStore: KeychainStore
    @ObservationIgnored let audioRecorder: any AudioRecording
    @ObservationIgnored let mediaAudioReaderFactory: any MediaAudioReaderFactory
    @ObservationIgnored private let mediaFileOpenCoordinator: MediaFileOpenCoordinator
    @ObservationIgnored let transcriber: any Transcriber
    @ObservationIgnored let transformerProvider: any TransformerSnapshotting
    @ObservationIgnored let pasteboard: any PasteboardWriting
    @ObservationIgnored let feedback: any AppFeedbackProviding
    @ObservationIgnored let metrics: any PipelineMetricsRecording
    @ObservationIgnored let captureDeliveryTarget: @MainActor (pid_t?) async -> DeliveryTarget?
    @ObservationIgnored let frontmostApplication: @MainActor (Bool) -> (bundleID: String?, processID: pid_t?)
    /// Asks the browser for its page address and can wait on it, so it never runs on the main actor.
    @ObservationIgnored let frontmostBrowserURL: @Sendable (pid_t) async -> String?
    /// How long a run waits for that address before it goes on without a website route.
    @ObservationIgnored private let websiteLookupLimit: Duration
    @ObservationIgnored let selectionReader: any SelectionReading
    @ObservationIgnored let maximumRecordingDurationNanoseconds: UInt64?
    @ObservationIgnored let recordingDurationSleeper: RecordingDurationSleeper
    @ObservationIgnored let recordingClock: any RecordingClock
    @ObservationIgnored let processActivity: any ProcessActivityControlling
    @ObservationIgnored let streamingTypistFactory: () -> any StreamingTyping
    @ObservationIgnored let recordingCue: (any RecordingCuePresenting)?
    @ObservationIgnored let workflowSwitcher: (any WorkflowSwitcherPresenting)?
    @ObservationIgnored let automation: AutomationRuntime?

    // MARK: - Run tracking

    private struct CancelConfirmationWindow: Equatable {
        let runID: UUID
        let deadline: ContinuousClock.Instant
    }

    private var cancelConfirmationWindow: CancelConfirmationWindow?
    var isConfirmingCancel: Bool { cancelConfirmationWindow != nil }
    private(set) var customCancelShortcutLabel: String?
    @ObservationIgnored private var cancelConfirmationTask: Task<Void, Never>?
    var workflowSwitcherSession: WorkflowSwitcherSession?
    var hasPendingFileOpenRequest = false

    @ObservationIgnored var activeRun: PipelineRun?
    var activeRunID: UUID? { activeRun?.id }
    private var isRevisionRun: Bool { activeRun?.configuration.purpose.isRevision == true }
    /// Run tasks that have not returned yet, keyed by run ID. See `launch`.
    @ObservationIgnored private var runTasks: [UUID: Task<Void, Never>] = [:]
    /// Single-flight side-channel text transformation task (AppIntents / CLI).
    @ObservationIgnored var activeAutomationTransformTask: Task<String, any Error>?
    @ObservationIgnored private var pendingShowSettings = false
    @ObservationIgnored var showSettingsWindow: (() -> Void)? {
        didSet {
            if let showSettingsWindow, pendingShowSettings {
                pendingShowSettings = false
                showSettingsWindow()
            }
        }
    }
    @ObservationIgnored var foregroundActivityChanged: ((Bool) -> Void)?
    /// Once-per-launch notices from the selection read at a run's start (`resolveRunContext`).
    @ObservationIgnored private var didNotifyEmptySelectionContext = false
    @ObservationIgnored private var didNotifyUntrustedSelectionContext = false
    @ObservationIgnored private var didRequestSelectionAccessibilityTrust = false

    /// Every service is injected. Production wiring lives in `AppState.production` at the entry point,
    /// so a test cannot reach the real clipboard, paste, notifications, or microphone by omission.
    init(
        settings: AppSettings,
        transcriberAssetManager: TranscriberAssetManager,
        history: HistoryStore,
        keychainStore: KeychainStore,
        audioRecorder: any AudioRecording,
        mediaAudioReaderFactory: any MediaAudioReaderFactory = AssetAudioReaderFactory(),
        mediaFileChooser: any MediaFileChoosing = SystemMediaFileChooser(),
        transcriber: any Transcriber,
        speechModels: [SpeechEngine: InstalledSpeechModel],
        usageStats: UsageStatsStore,
        transformerProvider: any TransformerSnapshotting,
        pasteboard: any PasteboardWriting,
        feedback: any AppFeedbackProviding,
        metrics: any PipelineMetricsRecording,
        autoPaster: any AutoPasting,
        streamingTypistFactory: @escaping () -> any StreamingTyping,
        selectionReader: any SelectionReading,
        processActivity: any ProcessActivityControlling,
        recordingCue: (any RecordingCuePresenting)?,
        workflowSwitcher: (any WorkflowSwitcherPresenting)? = nil,
        automation: AutomationRuntime? = nil,
        outputDucker: OutputDucker?,
        inputVolumeBooster: InputVolumeBooster?,
        frontmostApplication: @escaping @MainActor (Bool) -> (bundleID: String?, processID: pid_t?),
        frontmostBrowserURL: @escaping @Sendable (pid_t) async -> String? = { _ in nil },
        // Below `minimumHold`, so a press is never judged too short before its workflow is known.
        websiteLookupLimit: Duration = .milliseconds(250),
        captureDeliveryTarget: @escaping @MainActor (pid_t?) async -> DeliveryTarget?,
        errorResetDelayNanoseconds: UInt64 = 4_000_000_000,
        errorResetSleeper: @escaping ErrorResetSleeper = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        feedbackFlashDurationNanoseconds: UInt64 = 1_000_000_000,
        feedbackFlashSleeper: @escaping FeedbackFlashSleeper = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        maximumRecordingDurationNanoseconds: UInt64? = nil,
        recordingDurationSleeper: @escaping RecordingDurationSleeper = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        autoPasteDelayNanoseconds: UInt64 = 50_000_000,
        autoPasteSleeper: @escaping AutoPasteSleeper = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        recordingClock: any RecordingClock = ContinuousRecordingClock(),
        installHotkeys: Bool = false
    ) {
        self.settings = settings
        self.transcriberAssetManager = transcriberAssetManager
        self.history = history
        self.keychainStore = keychainStore
        self.audioRecorder = audioRecorder
        self.mediaAudioReaderFactory = mediaAudioReaderFactory
        self.mediaFileOpenCoordinator = MediaFileOpenCoordinator(chooser: mediaFileChooser)
        self.transcriber = transcriber
        self.speech = SpeechReadiness(settings: settings, assetManager: transcriberAssetManager, models: speechModels)
        self.usageStats = usageStats
        self.transformerProvider = transformerProvider
        self.pasteboard = pasteboard
        self.feedback = feedback
        self.metrics = metrics
        self.autoPaster = autoPaster
        self.captureDeliveryTarget = captureDeliveryTarget
        self.frontmostApplication = frontmostApplication
        self.frontmostBrowserURL = frontmostBrowserURL
        self.websiteLookupLimit = websiteLookupLimit
        self.selectionReader = selectionReader
        self.streamingTypistFactory = streamingTypistFactory
        let delivery = DeliveryCoordinator(
            autoPaster: autoPaster,
            feedback: feedback,
            metrics: metrics,
            streamingTypistFactory: streamingTypistFactory,
            autoPasteDelayNanoseconds: autoPasteDelayNanoseconds,
            autoPasteSleeper: autoPasteSleeper,
            captureDeliveryTarget: captureDeliveryTarget,
            frontmostApplication: frontmostApplication,
            defaultTypeInsteadOfPaste: { settings.typeInsteadOfPaste }
        )
        let status = StatusIndicator(
            settings: settings,
            feedback: feedback,
            recordingCue: recordingCue,
            flashDurationNanoseconds: feedbackFlashDurationNanoseconds,
            flashSleeper: feedbackFlashSleeper,
            errorResetDelayNanoseconds: errorResetDelayNanoseconds,
            errorResetSleeper: errorResetSleeper
        )
        self.delivery = delivery
        self.status = status
        self.results = ResultActions(
            history: history,
            settings: settings,
            pasteboard: pasteboard,
            autoPaster: autoPaster,
            delivery: delivery,
            status: status,
            captureDeliveryTarget: captureDeliveryTarget,
            frontmostApplication: frontmostApplication
        )
        self.maximumRecordingDurationNanoseconds = maximumRecordingDurationNanoseconds
        self.recordingDurationSleeper = recordingDurationSleeper
        self.recordingClock = recordingClock
        self.processActivity = processActivity
        self.recordingCue = recordingCue
        self.workflowSwitcher = workflowSwitcher
        self.automation = automation
        settings.privacyOptIns.attach(history: history)
        self.outputVolume = OutputVolumeChain(ducker: outputDucker)
        self.inputVolume = InputVolumeChain(booster: inputVolumeBooster)

        status.source = self
        results.host = self
        settings.onWorkflowListChanged = { [weak self] in
            self?.dismissWorkflowSwitcher()
        }
        settings.onShowRecordingCueChanged = { [weak self] in
            self?.status.syncRecordingCue()
            self?.syncRecordingCueInteraction()
        }
        settings.onInteractiveRecordingCueChanged = { [weak self] in
            self?.syncRecordingCueInteraction()
        }
        settings.onAutomationAccessChanged = { [weak self] in
            self?.automation?.syncAccess()
        }
        history.onRecordsRemoved = { [weak results] removedIDs in
            results?.handleRecordsRemoved(removedIDs)
        }
        if let appFeedback = feedback as? AppFeedback {
            appFeedback.actionHandler = self
        }

        if installHotkeys {
            self.installHotkeys()
            settings.keepEverydayVerdictsReady()
            prewarmRecordingCue(after: .seconds(1))
        }
        automation?.install(host: self)
    }

    /// Builds the hidden cue once launch has settled, so the first dictation does not wait for it before
    /// the microphone opens. A run that got there first has already built it.
    @discardableResult
    func prewarmRecordingCue(after delay: Duration) -> Task<Void, Never> {
        Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.activeRun == nil, self.settings.showRecordingCue else { return }
            self.recordingCue?.prewarm()
        }
    }

    func installHotkeys(registration: any HotkeyRegistering = SystemHotkeyRegistration()) {
        guard hotkeyController == nil else { return }
        install(HotkeyController(appState: self, registration: registration))
    }

    /// Installs a controller built elsewhere, so a test can supply its Fn monitor.
    func install(_ controller: HotkeyController) {
        guard hotkeyController == nil else { return }
        hotkeyController = controller
        controller.setCancelShortcutEnabled(pipelineState.allowsCancelShortcut)
        syncCancelShortcutLabel()
        refreshWorkflowHotkeys()
    }

    private var holdsPasteNow: Bool {
        holdsPasteForOnboarding && frontmostApplication(false).processID == ProcessInfo.processInfo.processIdentifier
    }

    func refreshWorkflowHotkeys() {
        hotkeyController?.setModifierTrigger(settings.modifierTrigger)
        hotkeyController?.rebuildWorkflowShortcuts(
            workflowIDs: settings.workflowList.workflows.map(\.id)
        )
        hotkeyController?.refreshCancelShortcut()
        syncCancelShortcutLabel()
        speech.prepareBoundWorkflows()
    }

    private func syncCancelShortcutLabel() {
        let label = hotkeyController?.customCancelShortcutDescription
        customCancelShortcutLabel = label
        recordingCue?.setCancelShortcutLabel(label)
        recordingCue?.setProcessingLabel(recordingCueProcessingLabel)
    }

    /// Selects a workflow as the saved default, prepares its dictation locale, and refreshes
    /// workflow hotkeys. Shared by the menu bar/Home picker and the keyboard workflow switcher HUD.
    @discardableResult
    func selectDefaultWorkflow(id: UUID) -> Bool {
        guard settings.workflowList.workflows.contains(where: { $0.id == id }) else {
            return false
        }
        settings.setActiveWorkflowID(id)
        transcriberAssetManager.prepareSelectedLocale(settings.activeWorkflow.dictationLocaleID)
        refreshWorkflowHotkeys()
        return true
    }

    func refreshDictationLocales() async {
        await speech.refreshDictationLocales()
    }

    func unloadIdleSpeechModels(after interval: Duration) {
        speech.unloadIdleModels(after: interval)
    }

    func warmBoundSpeechModelsOnDemand() {
        speech.warmBoundWorkflowsOnDemand()
    }

    var isMenuBarSymbolAnimated: Bool {
        StatusIndicator.isMenuBarSymbolAnimated(for: pipelineState)
    }

    var recordingCueCaption: String? {
        let base: String?
        if isRevisionRun {
            base = "Revising last result"
        } else if activeRun?.sendsAfterPaste == true {
            if let workflowID = activeRun?.configuration.workflowID,
               workflowID != settings.activeWorkflow.id,
               let workflow = settings.workflowList.workflows.first(where: { $0.id == workflowID }) {
                base = "\(workflow.name) · Send"
            } else {
                base = "Dictate & Send"
            }
        } else if let workflowID = activeRun?.configuration.workflowID,
                  workflowID != settings.activeWorkflow.id,
                  let workflow = settings.workflowList.workflows.first(where: { $0.id == workflowID }) {
            base = workflow.name
        } else {
            base = nil
        }

        let latchHint: String?
        if isHybridRecordingLatched {
            latchHint = "Press again to finish"
        } else if let trigger = activeModifierLatchTrigger {
            latchHint = "Double-tap \(trigger.displayName) to finish"
        } else {
            latchHint = nil
        }

        switch (base, latchHint) {
        case (let base?, let hint?):
            return "\(base) · \(hint)"
        case (let base?, nil):
            return base
        case (nil, let hint?):
            return hint
        case (nil, nil):
            return nil
        }
    }

    var menuBarSymbol: String {
        Self.menuBarSymbol(
            for: pipelineState,
            showingSuccess: status.isShowingSuccess,
            confirmingCancel: isConfirmingCancel
        )
    }

    static func menuBarSymbol(
        for state: PipelineState,
        showingSuccess: Bool,
        confirmingCancel: Bool = false
    ) -> String {
        StatusIndicator.menuBarSymbol(
            for: state,
            showingSuccess: showingSuccess,
            confirmingCancel: confirmingCancel
        )
    }

    // MARK: - Events

    func command(for event: PipelineEvent) -> PipelineCommand {
        PipelineTransitions.command(
            for: event, in: pipelineState,
            run: activeRun?.traits, hasLastResult: lastResult != nil
        )
    }

    private struct RunStartOptions {
        var modeOverride: HotkeyMode? = nil
        var isPreQualifiedModifierHold = false
        /// When the key went down. Nil means now, for a start that has no key press behind it.
        var pressedAt: ContinuousClock.Instant? = nil
        var context: TriggerContext? = nil
    }

    private func perform(
        _ command: PipelineCommand,
        stopReason: RunStopReason = .hotkey,
        startOptions: RunStartOptions = RunStartOptions()
    ) {
        switch command {
        case .ignore:
            break
        case .startRun(let workflowID):
            startRun(workflowID: workflowID, options: startOptions)
        case .startDictateAndSend:
            startRun(workflowID: nil, options: startOptions, sendsAfterPaste: true)
        case .startRevision:
            startRevision(startedFromMenu: stopReason == .menu, pressedAt: startOptions.pressedAt)
        case .latchOrStopRecording:
            latchOrStopRecording()
        case .stopRecording:
            requestStopRecording(stopReason)
        case .cancelRun:
            cancelActiveRun()
        }
    }

    /// `pressedAt` is when the key went down, for a caller that had work to do first. `context` is what
    /// `resolvedWorkflow` returned, for a caller that already had to ask.
    func triggerPressed(
        workflowID: UUID? = nil,
        runMode: HotkeyMode? = nil,
        preQualifiedModifierHold: Bool = false,
        pressedAt: ContinuousClock.Instant? = nil,
        context: TriggerContext? = nil
    ) {
        guard isHotkeyPaused == false else { return }
        perform(
            command(for: .triggerPressed(workflowID: workflowID)),
            startOptions: RunStartOptions(
                modeOverride: runMode,
                isPreQualifiedModifierHold: preQualifiedModifierHold,
                pressedAt: pressedAt,
                context: context
            )
        )
    }

    func triggerReleased(workflowID: UUID? = nil) {
        guard isHotkeyPaused == false else { return }
        perform(command(for: .triggerReleased(workflowID: workflowID)))
    }

    func dictateAndSendTriggerPressed(runMode: HotkeyMode? = nil, pressedAt: ContinuousClock.Instant? = nil) {
        guard isHotkeyPaused == false else { return }
        perform(
            command(for: .dictateAndSendPressed),
            startOptions: RunStartOptions(modeOverride: runMode, pressedAt: pressedAt)
        )
    }

    func dictateAndSendTriggerReleased() {
        guard isHotkeyPaused == false else { return }
        perform(command(for: .dictateAndSendReleased))
    }

    func revisionTriggerPressed(pressedAt: ContinuousClock.Instant? = nil) {
        guard isHotkeyPaused == false else { return }
        perform(command(for: .revisionPressed), startOptions: RunStartOptions(pressedAt: pressedAt))
    }

    func revisionTriggerReleased() {
        guard isHotkeyPaused == false else { return }
        perform(command(for: .revisionReleased))
    }

    var revisionMenuActionTitle: String {
        pipelineState == .recording && isRevisionRun ? "Finish revision" : "Revise last result"
    }

    var canPerformRevisionMenuAction: Bool {
        command(for: .revisionMenu) != .ignore
    }

    func performRevisionMenuAction() {
        perform(command(for: .revisionMenu), stopReason: .menu)
    }

    func cancelRequested() {
        perform(command(for: .cancel))
    }

    var recordingCueControls: RecordingCueControls {
        guard let run = activeRun else { return .none }
        let phase: RecordingCuePhase = switch pipelineState {
        case .recording:
            .recording(caption: nil)
        case .transcribing, .translating:
            .processing
        case .error(let message):
            .error(message)
        case .idle:
            .hidden
        }
        let isCapturingOrTail = run.recordingPhase == .capturing || run.recordingPhase == .releaseTail
        let isStoppingOrProcessing = run.recordingPhase == .stopping || phase == .processing
        return RecordingCueControls.resolve(
            showRecordingCue: settings.showRecordingCue,
            interactiveRecordingCue: settings.interactiveRecordingCue,
            phase: phase,
            isCapturingOrTail: isCapturingOrTail,
            isStoppingOrProcessing: isStoppingOrProcessing,
            hasFailure: run.failure != nil,
            deliveryCommitted: run.deliveryCommitted
        )
    }

    var recordingCueProcessingLabel: String? {
        guard let run = activeRun, run.isFileInput, run.deliveryCommitted == false else {
            return nil
        }
        let stage: String
        switch pipelineState {
        case .transcribing:
            stage = "Transcribing file…"
        case .translating:
            stage = HomeStatus.processingLabel(for: run.configuration.transformation)
        case .idle, .recording, .error:
            return nil
        }
        guard isHotkeyPaused == false else { return stage }
        return "\(stage) · \(RecordingCueCaption.cancelHintText(for: customCancelShortcutLabel))"
    }

    func syncRecordingCueInteraction() {
        guard let recordingCue else { return }
        recordingCue.setProcessingLabel(recordingCueProcessingLabel)
        let controls = recordingCueControls
        guard controls != .none, let runID = activeRun?.id else {
            recordingCue.setInteraction(nil)
            return
        }
        recordingCue.setInteraction(RecordingCueInteraction(
            runID: runID,
            controls: controls,
            onPressBegan: { [weak self] in
                self?.handleRecordingCuePressBegan(runID: runID)
            },
            onAction: { [weak self] action in
                self?.performCueAction(action, runID: runID)
            }
        ))
    }

    func handleRecordingCuePressBegan(runID: UUID) {
        guard activeRun?.id == runID else { return }
        hotkeyController?.notifyCueControlPressBegan()
    }

    func isPointerOverInteractiveRecordingCueControl() -> Bool {
        recordingCue?.isPointerOverInteractiveControl() ?? false
    }

    func performCueAction(_ action: RecordingCueAction, runID: UUID) {
        guard activeRun?.id == runID else { return }
        let controls = recordingCueControls
        switch action {
        case .finish:
            guard controls.allowsFinish else { return }
            finishRecordingExternally()
        case .cancel:
            guard controls.allowsCancel else { return }
            cancelRunExternally()
        }
    }

    func finishRecordingExternally() {
        hotkeyController?.retireModifierGestureForCueAction()
        perform(command(for: .finishRecording), stopReason: .cue)
    }

    func cancelRunExternally() {
        hotkeyController?.retireModifierGestureForCueAction()
        cancelRequested()
    }

    /// Handles a left-click on the custom menu bar status item when `menuBarLeftClickRecords` is on.
    /// Starts a toggle-mode run when idle/error, finishes capture when recording, and respects pause
    /// and in-flight processing cleanly.
    @discardableResult
    func handleMenuBarLeftClick() -> MenuBarLeftClickDecision {
        let decision = MenuBarLeftClickPolicy.decision(
            pipelineState: pipelineState,
            isPaused: isHotkeyPaused,
            recordingPhase: activeRun?.recordingPhase
        )
        switch decision {
        case .startDictation:
            triggerPressed(runMode: .toggle)
        case .stopRecording:
            hotkeyController?.retireModifierGestureForCueAction()
            perform(command(for: .finishRecording), stopReason: .menu)
        case .ignore:
            break
        }
        return decision
    }

    func requestShowSettingsWindow() {
        if let showSettingsWindow {
            showSettingsWindow()
        } else {
            pendingShowSettings = true
        }
    }

    func escapePressed() {
        guard command(for: .cancel) == .cancelRun else { return }
        guard pipelineState == .recording,
              let run = activeRun,
              run.recordingPhase == .capturing,
              run.failure == nil
        else {
            cancelRequested()
            return
        }
        let existingDeadline = cancelConfirmationWindow?.runID == run.id
            ? cancelConfirmationWindow?.deadline
            : nil
        switch CancelConfirmation.decision(
            startedAt: run.triggeredAt,
            now: recordingClock.now,
            currentDeadline: existingDeadline
        ) {
        case .cancelNow:
            cancelRequested()
        case .arm(let deadline):
            armCancelConfirmation(runID: run.id, deadline: deadline)
        }
    }

    private func armCancelConfirmation(runID: UUID, deadline: ContinuousClock.Instant) {
        let wasConfirming = isConfirmingCancel
        cancelConfirmationTask?.cancel()
        let window = CancelConfirmationWindow(runID: runID, deadline: deadline)
        cancelConfirmationWindow = window
        if wasConfirming == false {
            recordingCue?.setCancelConfirmation(true)
        }
        let clock = recordingClock
        cancelConfirmationTask = Task { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            self?.disarmCancelConfirmation(matching: window)
        }
    }

    private func disarmCancelConfirmation(matching window: CancelConfirmationWindow) {
        guard cancelConfirmationWindow == window else { return }
        disarmCancelConfirmation()
    }

    func disarmCancelConfirmation() {
        guard cancelConfirmationWindow != nil else { return }
        cancelConfirmationTask?.cancel()
        cancelConfirmationWindow = nil
        recordingCue?.setCancelConfirmation(false)
    }

    /// Revises the newest successful result, like Copy Last: a failed retry of an older revision keeps
    /// that older base in history, and it must not become what the next revision works on.
    func startRevision(startedFromMenu: Bool = false, pressedAt: ContinuousClock.Instant? = nil) {
        let triggeredAt = pressedAt ?? recordingClock.now
        dismissWorkflowSwitcher()
        guard pipelineState.acceptsNewRun, let baseOutput = results.lastSuccessfulResult else { return }
        startRevisionRun(
            configuration: RunConfigurationBuilder.revision(
                of: settings.runConfiguration(workflowID: nil), base: baseOutput
            ),
            triggeredAt: triggeredAt,
            startedFromMenu: startedFromMenu
        )
    }

    var canStartFileTranscription: Bool {
        pipelineState.acceptsNewRun
            && activeRun == nil
            && results.isPastingLast == false
            && hasPendingFileOpenRequest == false
    }

    var activeFileTranscriptionRunID: UUID? {
        guard let run = activeRun, run.isFileInput, run.deliveryCommitted == false else {
            return nil
        }
        return run.id
    }

    func requestTranscribeFile() {
        mediaFileOpenCoordinator.presentPicker(on: self)
    }

    func handleIncomingFileOpen(_ request: PendingFileOpenRequest) {
        mediaFileOpenCoordinator.handleIncomingOpen(request, on: self)
    }

    func cancelPendingFileOpenUI() {
        mediaFileOpenCoordinator.cancelPendingUI(on: self)
    }

    func cancelFileTranscription(runID: UUID) {
        guard activeRun?.id == runID,
              activeRun?.isFileInput == true,
              activeRun?.deliveryCommitted == false else {
            return
        }
        cancelRunExternally()
    }

    func presentFileRejection(_ error: any Error) {
        if pipelineState.acceptsNewRun && activeRun == nil {
            presentError(error)
            status.scheduleErrorReset(for: UUID())
        } else {
            feedback.notifyError(message: userMessage(for: error))
        }
    }

    private func cancelActiveRun() {
        let shouldStopRecorder = activeRun?.isFileInput != true
        cancelActiveStreamingTypist()
        activeRun?.cancel()
        status.cancelErrorReset()
        if shouldStopRecorder {
            audioRecorder.stop()
        }
        resumeStopWaiter()
        clearRunTracking()
        pipelineState = .idle
    }

    /// Called before the app quits, including Command-Q, logout, and an update relaunch. Ends any
    /// run, puts the output volume back, and writes pending history.
    func prepareForTermination() async {
        cancelPendingFileOpenUI()
        dismissWorkflowSwitcher()
        automation?.shutdown()
        activeAutomationTransformTask?.cancel()
        if activeRun != nil || pipelineState != .idle {
            cancelActiveRun()
        }
        // Runs still unwinding get a bounded wait so quitting never hangs.
        let pending = Array(runTasks.values) + [outputVolume.pending, inputVolume.pending].compactMap { $0 }
        if pending.isEmpty == false {
            _ = try? await withOperationTimeout(.seconds(2), error: CancellationError()) {
                for task in pending { await task.value }
            }
        }
        // A stuck disk write must not hold the quit either; whatever is unwritten is lost, as in a crash.
        _ = try? await withOperationTimeout(.seconds(2), error: CancellationError()) { [usageStats, history] in
            await usageStats.flush()
            await history.flush()
        }
    }

    // MARK: - Results

    var lastResult: String? { results.lastResult }
    var transcriptFallback: String? { results.transcriptFallback }
    var canCopyTranscriptFallback: Bool { results.canCopyTranscriptFallback }
    var canCopyLastResult: Bool { results.canCopyLastResult }
    var canCopyPendingResult: Bool { results.canCopyPendingResult }

    func copyPendingResult() { results.copyPendingResult() }
    func copyTranscriptFallback(recordID: UUID? = nil) { results.copyTranscriptFallback(recordID: recordID) }
    func copyHistoryRecord(recordID: UUID) { results.copyHistoryRecord(recordID: recordID) }
    func copyHistoryOutput(recordID: UUID) { results.copyHistoryOutput(recordID: recordID) }
    func copyHistoryTranscript(recordID: UUID) { results.copyHistoryTranscript(recordID: recordID) }
    func copyHistoryPrompt(recordID: UUID) {
        guard pipelineState.acceptsNewRun,
              let record = history.records.first(where: { $0.id == recordID }),
              let prompt = record.inspectablePrompt else {
            return
        }
        results.copyPlainText(prompt)
    }
    func copyLastResult() { results.copyLastResult() }
    func pasteLastResult() async {
        dismissWorkflowSwitcher()
        await results.pasteLastResult()
    }

    func removeHistoryRecord(id: UUID) {
        guard pipelineState.acceptsNewRun else { return }
        history.remove(id: id)
    }

    func showIdleAfterCopy() {
        pipelineState = .idle
    }

    func clearErrorAfterCopy() {
        if case .error = pipelineState { pipelineState = .idle }
    }

    func previewSound(_ sound: FeedbackSound) {
        guard pipelineState != .recording, settings.soundVolume > 0 else { return }
        feedback.playSound(sound, volume: settings.soundVolume)
    }

    // MARK: - Starting runs

    private func beginRun(_ run: PipelineRun, state: PipelineState) {
        status.cancelErrorReset()
        status.cancelSuccess()
        clearRunTracking()
        syncCancelShortcutLabel()
        activeRun = run
        isHybridRecordingLatched = run.isLatched
        foregroundActivityChanged?(true)
        pipelineState = state
    }

    /// What a trigger starts: a workflow, and the open web page if that can still name another one.
    struct TriggerContext {
        /// The workflow for the exact app in front, for its category, or the default.
        let workflow: Workflow
        let foregroundPID: pid_t?
        var website: Website? = nil
        /// Holding Right ⌘ or Right ⌥ records or does nothing, so it never runs a selected-text workflow.
        var recordsOnly = false

        /// The routes as they were at the trigger, and the browser to ask for its page.
        struct Website {
            let workflowList: WorkflowList
            let bundleID: String
            let processID: pid_t
        }

        /// Every input the run could still end up with.
        var possibleInputs: Set<WorkflowInput> {
            guard let list = website?.workflowList else { return [workflow.input] }
            let routed = Set(list.websiteRouting.values)
            return Set(list.workflows.filter { routed.contains($0.id) }.map(\.input)).union([workflow.input])
        }
    }

    /// Reads only what answers at once. A page address can take a while, so `website` leaves that
    /// question to the run (`settleWebsiteRoute`).
    func resolvedWorkflow(workflowID: UUID? = nil) -> TriggerContext {
        let list = settings.workflowList
        let foreground = frontmostApplication(workflowID == nil && list.hasAnyRouting)
        let resolvedID = workflowID ?? list.routedWorkflowID(for: foreground.bundleID)
        var context = TriggerContext(
            workflow: list.workflows.first { $0.id == resolvedID } ?? settings.activeWorkflow,
            foregroundPID: foreground.processID
        )
        if workflowID == nil, list.websiteRouting.isEmpty == false,
           let bundleID = foreground.bundleID, AppCategory.category(forBundleID: bundleID) == .browsers,
           let processID = foreground.processID {
            context.website = .init(workflowList: list, bundleID: bundleID, processID: processID)
        }
        return context
    }

    private func startRun(workflowID: UUID?, options: RunStartOptions, sendsAfterPaste: Bool = false) {
        // Read before anything else here, so slow setup counts toward the start latency and the hold.
        let triggeredAt = options.pressedAt ?? recordingClock.now
        dismissWorkflowSwitcher()
        launchWorkflowRun(
            options.context ?? resolvedWorkflow(workflowID: workflowID),
            triggerWorkflowID: workflowID,
            triggeredAt: triggeredAt,
            runModeOverride: options.modeOverride,
            preQualifiedModifierHold: options.isPreQualifiedModifierHold,
            holdsPaste: holdsPasteNow,
            sendsAfterPaste: sendsAfterPaste
        )
    }

    func startAutomationRun(
        workflowID: UUID?,
        holdsPaste: Bool,
        startedByDeepLink: Bool
    ) {
        let triggeredAt = recordingClock.now
        dismissWorkflowSwitcher()
        let workflow = workflowID.flatMap { id in
            settings.workflowList.workflows.first { $0.id == id }
        } ?? settings.activeWorkflow
        guard workflow.input == .voice, workflow.includeSelectionContext == false else { return }
        let effectiveHoldsPaste = holdsPaste || holdsPasteNow
        let foregroundPID = effectiveHoldsPaste ? nil : frontmostApplication(false).processID
        launchWorkflowRun(
            TriggerContext(workflow: workflow, foregroundPID: foregroundPID),
            triggerWorkflowID: workflowID,
            triggeredAt: triggeredAt,
            runModeOverride: .toggle,
            holdsPaste: effectiveHoldsPaste,
            startedByDeepLink: startedByDeepLink
        )
    }

    private func launchWorkflowRun(
        _ context: TriggerContext,
        triggerWorkflowID: UUID?,
        triggeredAt: ContinuousClock.Instant,
        runModeOverride: HotkeyMode?,
        preQualifiedModifierHold: Bool = false,
        holdsPaste: Bool,
        sendsAfterPaste: Bool = false,
        startedByDeepLink: Bool = false
    ) {
        let workflow = context.workflow
        let possibleInputs = context.possibleInputs
        let request = RunContextRequest(inputs: settings.runInputs(for: workflow), context: context)
        let configuration = RunConfigurationBuilder.configuration(for: request.inputs)
        // While the page can still name another workflow, no provider or speech model is chosen.
        let isSettled = context.website == nil
        let run = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: triggerWorkflowID,
            triggeredAt: triggeredAt,
            settings: settings,
            hotkeyModeOverride: runModeOverride,
            isPreQualifiedModifierHold: preQualifiedModifierHold,
            holdsPaste: holdsPaste,
            sendsAfterPaste: sendsAfterPaste,
            triggerTargetProcessID: context.foregroundPID,
            startedByDeepLink: startedByDeepLink,
            activities: processActivity,
            isVoiceInput: workflow.input == .voice,
            providerSnapshot: isSettled ? transformationProvider(for: configuration) : nil,
            speechModel: isSettled ? speechModel(for: configuration, input: workflow.input) : .empty,
            pendingWebsiteRoute: isSettled ? nil : (possibleInputs.count == 1 ? .workflow : .workflowAndInput)
        )
        beginRun(run, state: possibleInputs.contains(.voice) ? .recording : .translating)
        if isSettled, request.preparesAfterSelection == false { prepareTransformer(for: run) }
        let runID = run.id
        if possibleInputs.contains(.voice) {
            metrics.begin(.hotkeyToRecordingStarted, runID: runID, startedAt: triggeredAt)
            scheduleRecordingDurationLimit(for: runID)
        }

        if possibleInputs == [.voice] {
            // The microphone opens first. The page, selection, and editor reads run beside it, so a slow
            // Accessibility reply never costs the first words of the dictation.
            let resolved = Task { [weak self] () -> RunConfiguration? in
                await self?.resolveRunContext(run, request)
            }
            launch(run) { state in
                await state.runPipeline(runID: runID, resolvedConfiguration: resolved)
            }
        } else {
            // A selected-text workflow never opens the microphone, so here the page has to answer first.
            launch(run) { state in
                guard let settled = await state.settleWebsiteRoute(run, request) else { return }
                if settled.inputs.workflow.input == .voice {
                    let resolved = Task { [weak state] () -> RunConfiguration? in
                        await state?.resolveRunContext(run, settled)
                    }
                    await state.runPipeline(runID: runID, resolvedConfiguration: resolved)
                } else if let configuration = await state.resolveRunContext(run, settled) {
                    await state.runSelectionPipeline(runID: runID, configuration: configuration)
                }
            }
        }
    }

    private struct RunContextRequest {
        /// Read at the trigger with the rest of the run's settings, not after the selection read.
        let inputs: RunInputs
        let context: TriggerContext
        /// Apple's on-device model takes the selection in its instruction, so it is prepared after the read.
        var preparesAfterSelection: Bool {
            inputs.workflow.includeSelectionContext && inputs.provider == .appleOnDevice
        }
    }

    private func transformationProvider(for configuration: RunConfiguration) -> TransformerSnapshot? {
        configuration.purpose.isTransformation ? providerSnapshot(for: configuration) : nil
    }

    private func speechModel(for configuration: RunConfiguration, input: WorkflowInput) -> SpeechModelSelection {
        input == .voice ? speech.modelSelection(for: configuration) : .empty
    }

    /// Asks the browser for its page off the main actor and gives the run the workflow that page's route
    /// names. A page without a route, or a browser that does not answer in time, keeps the workflow the
    /// run started with. Returns nil when the run has ended.
    private func settleWebsiteRoute(_ run: PipelineRun, _ request: RunContextRequest) async -> RunContextRequest? {
        guard let website = request.context.website else { return request }
        let (readURL, processID) = (frontmostBrowserURL, website.processID)
        let pageURL = try? await withOperationTimeout(websiteLookupLimit, error: CancellationError()) {
            await readURL(processID)
        }
        guard isCurrentRun(run.id), Task.isCancelled == false else { return nil }

        let list = website.workflowList
        let routedID = list.routedWorkflowID(for: website.bundleID, websiteURL: pageURL)
        let workflow = list.workflows.first { $0.id == routedID } ?? request.context.workflow
        // Neither a press too short to record nor a hold on a selected-text page starts anything.
        let startsNothing = workflow.input == .voice ? run.wasReleasedEarly : request.context.recordsOnly
        guard startsNothing == false else {
            cancelRequested()
            return nil
        }

        let isSameWorkflow = workflow.id == request.inputs.workflow.id
        let settled = RunContextRequest(
            inputs: isSameWorkflow ? request.inputs : settings.runInputs(for: workflow),
            context: TriggerContext(workflow: workflow, foregroundPID: request.context.foregroundPID)
        )
        let configuration = RunConfigurationBuilder.configuration(for: settled.inputs)
        run.settleWebsiteRoute(
            on: configuration, isVoiceInput: workflow.input == .voice, settings: settings,
            providerSnapshot: transformationProvider(for: configuration),
            speechModel: speechModel(for: configuration, input: workflow.input)
        )
        if workflow.input == .selection, pipelineState == .recording {
            isHybridRecordingLatched = false
            enterProcessing(.translating)
        }
        status.syncRecordingCue()
        beginBackgroundAudio(for: run)
        if settled.preparesAfterSelection == false { prepareTransformer(for: run) }
        return settled
    }

    /// Reads the selection a workflow asked for and the editor to deliver into, then builds the run's
    /// final configuration. Returns nil when the run ended or could not start.
    private func resolveRunContext(_ run: PipelineRun, _ unsettled: RunContextRequest) async -> RunConfiguration? {
        guard let request = await settleWebsiteRoute(run, unsettled) else { return nil }
        let runID = run.id
        let workflow = request.inputs.workflow
        guard isCurrentRun(runID), Task.isCancelled == false else { return nil }

        var contextText: String?
        if workflow.input == .selection || workflow.includeSelectionContext {
            metrics.begin(.selectionCapture, runID: runID)
            let capture = await selectionReader.captureForRun(processID: request.context.foregroundPID)
            guard isCurrentRun(runID), Task.isCancelled == false else { return nil }
            metrics.end(.selectionCapture, runID: runID)

            if run.needsDeliveryTarget {
                run.deliveryTarget = capture.source
            }
            switch (workflow.input, capture.selection) {
            case (_, .text(let text)):
                contextText = text
            case (.voice, .empty):
                if didNotifyEmptySelectionContext == false {
                    didNotifyEmptySelectionContext = true
                    feedback.notifyError(message: "No selected text — ran without context")
                }
            case (.voice, .notTrusted):
                if didNotifyUntrustedSelectionContext == false {
                    didNotifyUntrustedSelectionContext = true
                    feedback.notifyError(
                        message: "No selected text — grant Accessibility to attach context"
                    )
                }
            case (.selection, .empty):
                failRunStart(PipelineError.noSelectedText, runID: runID)
                return nil
            case (.selection, .notTrusted):
                if didRequestSelectionAccessibilityTrust == false {
                    didRequestSelectionAccessibilityTrust = true
                    autoPaster.requestTrust()
                }
                failRunStart(PipelineError.selectionAccessibilityRequired, runID: runID)
                return nil
            case (.voice, .sourceChanged):
                feedback.notifyError(message: "The selected editor changed - ran without context.")
            case (.selection, .sourceChanged):
                failRunStart(PipelineError.selectionSourceChanged, runID: runID)
                return nil
            }
        }

        if run.needsDeliveryTarget, run.deliveryTarget == nil {
            run.deliveryTarget = await captureDeliveryTarget(request.context.foregroundPID)
        }
        guard isCurrentRun(runID), Task.isCancelled == false else { return nil }

        let configuration = RunConfigurationBuilder.configuration(for: request.inputs, contextText: contextText)
        if request.preparesAfterSelection { prepareTransformer(for: run, instruction: configuration.instruction) }
        return configuration
    }

    /// Admits one local audio or video file for read-only in-memory transcription using the active
    /// voice workflow (or the workflow/provider snapshot approved when opening the file picker).
    /// Always runs copy-only without touching microphone, Accessibility, editor context, or stats.
    @discardableResult
    func startFileTranscription(
        url: URL,
        approvedWorkflow: Workflow? = nil,
        approvedProviderSnapshot: TransformerSnapshot? = nil
    ) -> Bool {
        guard canStartFileTranscription else {
            feedback.notifyError(message: userMessage(for: PipelineError.fileTranscriptionBusy))
            return false
        }
        dismissWorkflowSwitcher()

        do {
            try MediaFileCatalog.validateLocalFileURL(url)
        } catch {
            presentFileRejection(error)
            return false
        }

        let workflow = approvedWorkflow ?? settings.activeWorkflow
        let inputs = settings.runInputs(for: workflow)
        guard let configuration = RunConfigurationBuilder.fileTranscription(for: inputs) else {
            presentFileRejection(PipelineError.fileWorkflowRequiresVoice)
            return false
        }

        let frozenSnapshot: TransformerSnapshot? = configuration.purpose.isTransformation
            ? (approvedProviderSnapshot ?? providerSnapshot(for: configuration))
            : nil
        let run = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: recordingClock.now,
            settings: settings,
            holdsPaste: true,
            sendsAfterPaste: false,
            triggerTargetProcessID: nil,
            startedByDeepLink: false,
            activities: processActivity,
            isVoiceInput: false,
            isFileInput: true,
            providerSnapshot: frozenSnapshot,
            speechModel: speech.modelSelection(for: configuration),
            forcesMemoryOnlyHistory: settings.persistHistory == false
        )
        beginRun(run, state: .transcribing)
        let runID = run.id

        launch(run) { state in
            await state.runFilePipeline(
                runID: runID,
                fileURL: url,
                configuration: configuration,
                prepareTransformerForRun: { [weak state, weak run] in
                    guard let state, let run, state.isCurrentRun(runID) else { return }
                    state.prepareTransformer(for: run)
                }
            )
        }
        return true
    }

    private func startRevisionRun(
        configuration: RunConfiguration, triggeredAt: ContinuousClock.Instant, startedFromMenu: Bool
    ) {
        let run = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: triggeredAt,
            settings: settings,
            startedFromRevisionMenu: startedFromMenu,
            holdsPaste: holdsPasteNow,
            activities: processActivity,
            providerSnapshot: configuration.purpose.isTransformation ? providerSnapshot(for: configuration) : nil,
            speechModel: speech.modelSelection(for: configuration)
        )
        beginRun(run, state: .recording)
        let runID = run.id
        metrics.begin(.hotkeyToRecordingStarted, runID: runID, startedAt: triggeredAt)
        scheduleRecordingDurationLimit(for: runID)
        let foregroundPID = frontmostApplication(false).processID
        prepareTransformer(for: run)
        let resolved = Task { [captureDeliveryTarget] () -> RunConfiguration? in
            if run.needsDeliveryTarget {
                run.deliveryTarget = await captureDeliveryTarget(foregroundPID)
            }
            return configuration
        }
        launch(run) { state in
            await state.runPipeline(runID: runID, resolvedConfiguration: resolved)
        }
    }

    /// Starts a run's task and tracks it until it returns, cancelled or not, so quitting and tests can
    /// wait for a run's work to be over rather than guessing.
    private func launch(_ run: PipelineRun, _ body: @escaping @MainActor (AppState) async -> Void) {
        let id = run.id
        let task = Task { [weak self] in
            guard let self else { return }
            await body(self)
            self.runTasks[id] = nil
        }
        run.task = task
        runTasks[id] = task
    }

    /// Waits for every run task and output-volume change started so far, including those of runs
    /// that were cancelled or superseded.
    /// Finishing work can start more (an ending run restores the output volume), so this repeats until
    /// nothing new has appeared.
    func waitForPendingWork() async {
        var finished: Set<Task<Void, Never>> = []
        while true {
            let pending = (Array(runTasks.values) + [outputVolume.pending, inputVolume.pending].compactMap { $0 })
                .filter { finished.contains($0) == false }
            guard pending.isEmpty == false else { return }
            for task in pending {
                await task.value
                finished.insert(task)
            }
        }
    }

    func providerSnapshot(for configuration: RunConfiguration) -> TransformerSnapshot {
        if let profileID = configuration.openAIProfileID,
           settings.providerProfileList.profile(id: profileID) == nil {
            return .failed(TranslationError.missingProviderProfile)
        }
        return transformerProvider.snapshot(
            for: configuration.provider,
            openAIProfileID: configuration.openAIProfileID
        )
    }

    private func prepareTransformer(for run: PipelineRun, instruction: String? = nil) {
        if case .transcribeOnly = run.configuration.purpose { return }
        metrics.begin(.translationConfiguration, runID: run.id)
        let provider = run.providerSnapshot ?? providerSnapshot(for: run.configuration)
        run.preparedTransformer = Task { [metrics] in
            let transformer = await provider.transformer(instruction: instruction ?? run.configuration.instruction)
            metrics.end(.translationConfiguration, runID: run.id)
            if let failed = transformer as? FailedTextTransformer {
                recordingFailed(failed.error, runID: run.id)
            }
            return transformer
        }
    }

    func finishRunSucceeded(_ runID: UUID) {
        guard isCurrentRun(runID) else { return }
        pipelineState = .idle
        status.showSuccess()
        finishRun(runID)
    }

    /// Cancellation ends quietly; any other error is shown and clears itself after a delay.
    func finishRunFailed(_ runID: UUID, error: any Error) {
        guard isCurrentRun(runID) else { return }
        if error is CancellationError {
            status.cancelSuccess()
            pipelineState = .idle
            finishRun(runID)
        } else {
            presentError(error)
            status.scheduleErrorReset(for: runID)
            finishRun(runID, keepErrorReset: true)
        }
    }

    // MARK: - Retry

    func retryTranslation(recordID: UUID) {
        startRetry(recordID: recordID, using: nil, openAIProfileID: nil, holdsPaste: holdsPasteNow)
    }

    func retryTranslation(
        recordID: UUID,
        using provider: TranslationProvider,
        openAIProfileID: UUID? = nil
    ) {
        startRetry(
            recordID: recordID,
            using: provider,
            openAIProfileID: openAIProfileID,
            holdsPaste: holdsPasteNow
        )
    }

    func retryFromSettings(
        recordID: UUID,
        using provider: TranslationProvider? = nil,
        openAIProfileID: UUID? = nil
    ) {
        startRetry(
            recordID: recordID,
            using: provider,
            openAIProfileID: openAIProfileID,
            holdsPaste: true
        )
    }

    private func startRetry(
        recordID: UUID,
        using provider: TranslationProvider?,
        openAIProfileID: UUID?,
        holdsPaste: Bool
    ) {
        dismissWorkflowSwitcher()
        guard pipelineState.acceptsNewRun,
              let record = history.records.first(where: { $0.id == recordID }),
              record.canRetry,
              let resolvedProvider = provider ?? record.provider else {
            return
        }
        let resolvedProfileID = provider == nil ? record.openAIProfileID : openAIProfileID
        guard let (configuration, inputText) = RunConfigurationBuilder.retry(
            transformation: record.transformation,
            transcript: record.transcript,
            output: record.output,
            provider: resolvedProvider,
            openAIProfileID: resolvedProfileID,
            activeWorkflow: settings.activeWorkflow,
            glossary: settings.glossaryList,
            dictation: settings.dictationOptions(input: .voice, provider: resolvedProvider)
        ) else {
            return
        }

        let effectiveHoldsPaste = holdsPaste || record.isFileTranscription
        let run = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: recordingClock.now,
            settings: settings,
            holdsPaste: effectiveHoldsPaste,
            activities: processActivity,
            isVoiceInput: false,
            isFileInput: record.isFileTranscription,
            providerSnapshot: providerSnapshot(for: configuration),
            forcesMemoryOnlyHistory: history.isMemoryOnly(id: record.id)
        )
        beginRun(run, state: .translating)
        let runID = run.id

        prepareTransformer(for: run)
        let foregroundPID = effectiveHoldsPaste ? nil : frontmostApplication(false).processID
        launch(run) { [captureDeliveryTarget] state in
            if run.needsDeliveryTarget {
                run.deliveryTarget = await captureDeliveryTarget(foregroundPID)
            }
            await state.retryPipeline(
                record: record,
                inputText: inputText,
                configuration: configuration,
                runID: runID
            )
        }
    }

    func runAgain(recordID: UUID, workflowID: UUID) {
        dismissWorkflowSwitcher()
        guard pipelineState.acceptsNewRun,
              history.isChangingPersistence == false,
              let record = history.records.first(where: { $0.id == recordID }),
              let transcript = record.reprocessableTranscript,
              let workflow = settings.workflowList.workflows.first(where: { $0.id == workflowID }) else {
            return
        }
        let provider = settings.provider(for: workflow)
        let dictation = settings.dictationOptions(input: .voice, provider: provider)
        guard let configuration = RunConfigurationBuilder.reprocess(
            workflow: workflow,
            provider: provider,
            glossary: settings.glossaryList,
            dictation: dictation
        ) else {
            return
        }

        let run = PipelineRun(
            configuration: configuration,
            triggerWorkflowID: nil,
            triggeredAt: recordingClock.now,
            settings: settings,
            holdsPaste: true,
            activities: processActivity,
            isVoiceInput: false,
            isFileInput: record.isFileTranscription,
            providerSnapshot: providerSnapshot(for: configuration),
            forcesMemoryOnlyHistory: history.isMemoryOnly(id: record.id)
        )
        beginRun(run, state: .translating)
        let runID = run.id
        prepareTransformer(for: run)
        launch(run) { state in
            await state.retryPipeline(
                record: record,
                inputText: transcript,
                configuration: configuration,
                runID: runID
            )
        }
    }

    @discardableResult
    func appendRecord(
        transcript: String,
        output: String?,
        transformation: DictationRecord.TransformationSnapshot,
        outcome: DictationRecord.Outcome,
        provider: TranslationProvider? = nil
    ) -> UUID {
        appendRecord(
            transcript: transcript,
            output: output,
            transformation: transformation,
            outcome: outcome,
            provider: provider,
            promptSent: nil
        )
    }

    @discardableResult
    func appendRecord(
        transcript: String,
        output: String?,
        transformation: DictationRecord.TransformationSnapshot,
        outcome: DictationRecord.Outcome,
        provider: TranslationProvider? = nil,
        promptSent: String?
    ) -> UUID {
        let id = UUID()
        let isActiveTranscribeOnly: Bool = if case .transcribeOnly? = activeRun?.configuration.purpose {
            true
        } else {
            false
        }
        history.append(
            DictationRecord(
                id: id,
                finishedAt: Date.now,
                transcript: transcript,
                output: output,
                transformation: transformation,
                outcome: outcome,
                provider: isActiveTranscribeOnly ? nil : (provider ?? activeRun?.configuration.provider),
                openAIProfileID: activeRun?.configuration.openAIProfileID,
                duration: outcome == .success ? activeRun?.releasedAt.map { released in
                    let elapsed = released.duration(to: recordingClock.now).components
                    return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                } : nil,
                promptSent: isActiveTranscribeOnly ? nil : promptSent,
                isFileTranscription: activeRun?.isFileInput == true
            ),
            forceMemoryOnly: activeRun?.forcesMemoryOnlyHistory == true
        )
        return id
    }

    // MARK: - Recording control

    private func failRunStart(_ error: Error, runID: UUID) {
        presentError(error)
        status.scheduleErrorReset(for: runID)
        finishRun(runID, keepErrorReset: true)
    }

    // MARK: - Run bookkeeping

    func clearErrorAfterDelay() -> Bool {
        guard activeRunID == nil else { return false }

        if case .error = pipelineState {
            pipelineState = .idle
        }
        return true
    }

    private func finishRun(_ runID: UUID, keepErrorReset: Bool = false) {
        guard activeRunID == runID else { return }

        clearRunTracking()
        if keepErrorReset == false {
            status.cancelErrorReset()
        }
    }

    private func clearRunTracking() {
        results.cancelPendingPaste()
        guard let run = activeRun else { return }
        run.speechModel.takeRelease()?()
        run.cancelPauseTransformation()
        run.preparedTransformer?.cancel()
        if run.pauseTransformationEligible {
            metrics.recordPauseTransformation(run.pauseOutcome ?? (run.pauseAttempt == nil ? .none : .miss),
                attemptCount: run.pauseAttemptCount, runID: run.id)
        }
        run.streamingTypist?.cancel()
        run.startSoundTask?.cancel()
        run.recordingDurationTask?.cancel()
        run.releaseTailDeadline?.cancel()
        run.resumeStopWaiter()
        run.endActivity()
        if run.changesOtherAudio {
            outputVolume.restore()
        }
        if run.raisesMicrophoneVolume {
            inputVolume.restore()
        }
        activeRun = nil
        isHybridRecordingLatched = false
        foregroundActivityChanged?(false)
        metrics.discard(runID: run.id)
    }

    func restoreOutputVolumeAfterCrash() {
        outputVolume.restoreAfterCrash()
        inputVolume.restoreAfterCrash()
    }

    private func cancelActiveStreamingTypist() {
        let typist = activeRun?.streamingTypist
        activeRun?.streamingTypist = nil
        typist?.cancel()
    }

    func cancelStreamingTypist(ifOwnedBy typist: any StreamingTyping) {
        guard isActiveStreamingTypist(typist) else { return }

        activeRun?.streamingTypist = nil
        typist.cancel()
    }

    func clearStreamingTypistOwnership(ifOwnedBy typist: any StreamingTyping) {
        guard isActiveStreamingTypist(typist) else { return }
        activeRun?.streamingTypist = nil
    }

    private func isActiveStreamingTypist(_ typist: any StreamingTyping) -> Bool {
        guard let activeStreamingTypist = activeRun?.streamingTypist else { return false }
        return ObjectIdentifier(activeStreamingTypist) == ObjectIdentifier(typist)
    }

    func isCurrentRun(_ runID: UUID) -> Bool {
        activeRunID == runID
    }

    /// Shows an error. When the active run appended a failed history record, the notification offers
    /// that record's transcript and retry actions; it never matches an older record by its message.
    func presentError(_ error: Error) {
        status.cancelSuccess()
        let message = userMessage(for: error)
        pipelineState = .error(message)
        if let recordID = activeRun?.failedRecordID,
           let record = history.records.first(where: { $0.id == recordID }) {
            feedback.notifyTransformationFailed(
                message: message,
                recordID: record.id,
                allowsTranscriptFallback: record.canUseTranscriptFallback,
                allowsRetry: settings.canRetryWithOriginalProvider(for: record)
            )
        } else {
            feedback.notifyError(message: message)
        }
    }
}

extension AppState: AppFeedbackActionHandling {}

extension AppState: StatusIndicatorSource {}

extension AppState: ResultActionsHost {}
