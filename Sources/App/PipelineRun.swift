import Foundation

enum RunStopReason: Equatable, Sendable {
    case hotkey
    case menu
    case cue
    case durationLimit
    case failure
}

@MainActor
protocol ProcessActivityControlling {
    func beginActivity(options: ProcessInfo.ActivityOptions, reason: String) -> any NSObjectProtocol
    func endActivity(_ activity: any NSObjectProtocol)
}

extension ProcessInfo: ProcessActivityControlling {}

/// All mutable work owned by one trigger. Superseded runs clean up their own
/// resources; they never acquire ownership of the next run's state.
@MainActor
final class PipelineRun {
    enum RecordingPhase: Equatable {
        case capturing
        case releaseTail
        case stopping
    }

    /// What the page in the browser can still change while its address is being read.
    enum PendingWebsiteRoute {
        case workflow
        /// The page may name a selected-text workflow, so the microphone waits for the answer too.
        case workflowAndInput
    }

    let id = UUID()
    let triggerWorkflowID: UUID?
    let triggeredAt: ContinuousClock.Instant
    /// Set until the run's workflow is certain. What the workflow decides (the properties `apply` sets)
    /// is provisional until then.
    private(set) var pendingWebsiteRoute: PendingWebsiteRoute?
    private(set) var configuration: RunConfiguration
    let hotkeyMode: HotkeyMode
    let isPreQualifiedModifierHold: Bool
    var isLatched: Bool
    private let holdsPaste: Bool
    private(set) var autoPasteEnabled = false
    private(set) var streamingDeliveryEnabled = false
    private(set) var typeInsteadOfPaste = false
    let sendsAfterPaste: Bool
    let triggerTargetProcessID: pid_t?
    let showRecordingCue: Bool
    let showLiveTranscript: Bool
    let transformsOnPause: Bool
    private(set) var pauseTransformationEligible = false
    private(set) var providerSnapshot: TransformerSnapshot?
    private(set) var speechModel = SpeechModelSelection.empty
    var pauseCheckTask: Task<Void, Never>?
    var pauseAttempt: PauseTransformationAttempt?
    var pauseAttemptCount = 0
    var pauseOutcome: PauseTransformationOutcome?
    private(set) var pauseAudio: PauseAudioCapture?
    var pauseCheckedQuiet = false
    var quietSince: ContinuousClock.Instant?
    var lastLoudAt: ContinuousClock.Instant
    var transformationInstruction = ""
    let preferFastTranscription: Bool
    let enhanceBatchAudio: Bool
    let glossaryBlock: String?
    private(set) var smartSpacingEnabled = false
    let matchesSentenceAtCaret: Bool
    let protectedTerms: [String]
    let pinsDeliveryTarget: Bool
    private(set) var backgroundAudio = BackgroundAudioMode.keepPlaying
    var changesOtherAudio: Bool { backgroundAudio != .keepPlaying }
    private(set) var raisesMicrophoneVolume = false
    /// Opt-ins frozen at the trigger, so turning one on mid-run never applies to that run. Turning one
    /// off mid-run still wins: the run checks the live setting again before it keeps anything.
    let keepsUsageStats: Bool
    /// True only when an opt-in `syrup://` link started this run, so links cannot stop or cancel
    /// physical-hotkey runs.
    let startedByDeepLink: Bool
    /// True when this run transcribes a local media file (or retries a failed file record).
    /// Always copy-only, never touches audio hardware, editor capture, or live streaming delivery.
    let isFileInput: Bool
    /// When true, records produced by this run stay in memory even if history persistence is enabled
    /// (for example, reprocessing or retrying a pre-opt-in volatile record).
    let forcesMemoryOnlyHistory: Bool
    var deliveryTarget: DeliveryTarget?
    var task: Task<Void, Never>?
    var startSoundTask: Task<Void, Never>?
    var recordingDurationTask: Task<Void, Never>?
    var stopWaiter: CheckedContinuation<Void, Never>?
    var recordingPhase = RecordingPhase.capturing
    var isMicrophoneOpen = false
    /// The shortcut was let go before the minimum hold while the input was still undecided. That ends a
    /// recording, but it is how a selected-text workflow is started.
    var wasReleasedEarly = false
    var lastBufferWasQuiet = false
    var consecutiveQuietDuration: Duration = .zero
    var releasedAt: ContinuousClock.Instant?
    var lastLevelAt: ContinuousClock.Instant?
    /// Time between audio buffers that were louder than the quiet level.
    var voicedDuration: Duration = .zero
    var releaseTailDeadline: Task<Void, Never>?
    var failure: (any Error)?
    /// The failed history record this run appended, so its notification offers that record's actions.
    var failedRecordID: UUID?
    var deliveryCommitted = false
    var streamingTypist: (any StreamingTyping)?
    var preparedTransformer: Task<any TextTransformer, Never>?
    private let activities: any ProcessActivityControlling
    private var activity: (any NSObjectProtocol)?

    init(
        configuration: RunConfiguration,
        triggerWorkflowID: UUID?,
        triggeredAt: ContinuousClock.Instant,
        settings: AppSettings,
        hotkeyModeOverride: HotkeyMode? = nil,
        startedFromRevisionMenu: Bool = false,
        isPreQualifiedModifierHold: Bool = false,
        holdsPaste: Bool = false,
        sendsAfterPaste: Bool = false,
        triggerTargetProcessID: pid_t? = nil,
        startedByDeepLink: Bool = false,
        activities: any ProcessActivityControlling,
        isVoiceInput: Bool = true,
        isFileInput: Bool = false,
        providerSnapshot: TransformerSnapshot? = nil,
        speechModel: SpeechModelSelection = .empty,
        forcesMemoryOnlyHistory: Bool = false,
        pendingWebsiteRoute: PendingWebsiteRoute? = nil
    ) {
        self.configuration = configuration
        self.triggerWorkflowID = triggerWorkflowID
        self.triggeredAt = triggeredAt
        self.pendingWebsiteRoute = pendingWebsiteRoute
        let resolvedHotkeyMode = hotkeyModeOverride ?? settings.hotkeyMode
        hotkeyMode = resolvedHotkeyMode
        self.isPreQualifiedModifierHold = isPreQualifiedModifierHold
        isLatched = startedFromRevisionMenu && resolvedHotkeyMode == .hybrid
        self.isFileInput = isFileInput
        self.holdsPaste = holdsPaste
        self.sendsAfterPaste = isFileInput ? false : sendsAfterPaste
        self.triggerTargetProcessID = isFileInput ? nil : triggerTargetProcessID
        showRecordingCue = settings.showRecordingCue
        showLiveTranscript = isFileInput ? false : settings.showLiveTranscript
        preferFastTranscription = settings.preferFastTranscription
        enhanceBatchAudio = settings.enhanceBatchAudio
        transformsOnPause = settings.transformsOnPause
        lastLoudAt = triggeredAt
        // The fit shapes the clipboard too, so it does not need automatic paste. Onboarding's Taste page
        // holds paste while Syrup itself is frontmost, and there is no editor to fit.
        matchesSentenceAtCaret = isFileInput ? false : (settings.matchesSentenceAtCaret && holdsPaste == false)
        protectedTerms = settings.glossaryList.terms.map(\.term)
        pinsDeliveryTarget = isFileInput ? false : settings.pinDeliveryTarget
        keepsUsageStats = settings.keepsUsageStats
        self.startedByDeepLink = startedByDeepLink
        self.forcesMemoryOnlyHistory = forcesMemoryOnlyHistory
        if case .transcribeOnly = configuration.purpose {
            glossaryBlock = nil
        } else {
            glossaryBlock = PromptBuilder.glossaryBlock(for: settings.glossaryList)
        }
        self.activities = activities
        apply(
            configuration, isVoiceInput: isVoiceInput, settings: settings,
            providerSnapshot: providerSnapshot, speechModel: speechModel
        )
        // The capture has to hear the whole recording, so an undecided run starts one in case it is used.
        if pauseTransformationEligible || (pendingWebsiteRoute != nil && transformsOnPause) {
            pauseAudio = PauseAudioCapture()
        }
        activity = activities.beginActivity(options: .userInitiated, reason: "Syrup is processing a request")
    }

    /// Makes the workflow certain: the one the page named, or the one the run started with.
    func settleWebsiteRoute(
        on configuration: RunConfiguration, isVoiceInput: Bool, settings: AppSettings,
        providerSnapshot: TransformerSnapshot?, speechModel: SpeechModelSelection
    ) {
        pendingWebsiteRoute = nil
        apply(
            configuration, isVoiceInput: isVoiceInput, settings: settings,
            providerSnapshot: providerSnapshot, speechModel: speechModel
        )
        if pauseTransformationEligible == false { pauseAudio?.stop() }
    }

    /// Everything the run's workflow decides, set together.
    private func apply(
        _ configuration: RunConfiguration, isVoiceInput: Bool, settings: AppSettings,
        providerSnapshot: TransformerSnapshot?, speechModel: SpeechModelSelection
    ) {
        self.configuration = configuration
        self.providerSnapshot = providerSnapshot
        self.speechModel = speechModel
        transformationInstruction = configuration.instruction
        let pastes = configuration.deliveryOverride.resolvesPaste(global: settings.autoPasteEnabled)
            && !holdsPaste && !isFileInput
        autoPasteEnabled = pastes
        streamingDeliveryEnabled = pastes && settings.streamingDeliveryEnabled
        typeInsteadOfPaste = pastes && settings.typeInsteadOfPaste
        smartSpacingEnabled = pastes && settings.smartSpacingEnabled
        let records = isVoiceInput && !isFileInput
        backgroundAudio = records ? (configuration.backgroundAudio ?? settings.backgroundAudioMode) : .keepPlaying
        raisesMicrophoneVolume = records && settings.raiseMicrophoneVolumeWhileRecording
        pauseTransformationEligible = transformsOnPause && records
            && configuration.purpose == .dictation && speechModel.transcriber == nil
            && configuration.provider.isCommandLine == false && providerSnapshot?.permitsUnfinalizedInput == true
    }

    /// Smart spacing, caret fit, and pinning all need the editor captured at the trigger.
    var needsDeliveryTarget: Bool {
        autoPasteEnabled && (pinsDeliveryTarget || smartSpacingEnabled || matchesSentenceAtCaret)
    }

    var traits: ActiveRunTraits {
        ActiveRunTraits(
            isRevision: configuration.purpose.isRevision,
            hotkeyMode: hotkeyMode,
            triggerWorkflowID: triggerWorkflowID,
            deliveryCommitted: deliveryCommitted,
            isLatched: isLatched,
            sendsAfterPaste: sendsAfterPaste,
            isFileInput: isFileInput
        )
    }

    func endActivity() {
        guard let activity else { return }
        activities.endActivity(activity)
        self.activity = nil
    }

    func resumeStopWaiter() {
        let waiter = stopWaiter
        stopWaiter = nil
        waiter?.resume()
    }

    func stopPauseTranscription() {
        pauseCheckTask?.cancel()
        pauseCheckTask = nil
        pauseAudio?.stop()
    }

    func cancelPauseTransformation() {
        stopPauseTranscription()
        pauseAttempt?.task.cancel()
    }

    func cancel() {
        cancelPauseTransformation()
        task?.cancel()
        preparedTransformer?.cancel()
        recordingDurationTask?.cancel()
        releaseTailDeadline?.cancel()
        streamingTypist?.cancel()
        resumeStopWaiter()
    }
}
