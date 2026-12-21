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

    let id = UUID()
    let triggerWorkflowID: UUID?
    let triggeredAt: ContinuousClock.Instant
    let configuration: RunConfiguration
    let hotkeyMode: HotkeyMode
    let isPreQualifiedModifierHold: Bool
    var isLatched: Bool
    let autoPasteEnabled: Bool
    let streamingDeliveryEnabled: Bool
    let typeInsteadOfPaste: Bool
    let sendsAfterPaste: Bool
    let triggerTargetProcessID: pid_t?
    let showRecordingCue: Bool
    let showLiveTranscript: Bool
    let transformsOnPause: Bool
    let pauseTransformationEligible: Bool
    let providerSnapshot: TransformerSnapshot?
    let speechModel: SpeechModelSelection
    var pauseCheckTask: Task<Void, Never>?
    var pauseAttempt: PauseTransformationAttempt?
    var pauseAttemptCount = 0
    var pauseOutcome: PauseTransformationOutcome?
    let pauseAudio: PauseAudioCapture?
    var pauseCheckedQuiet = false
    var quietSince: ContinuousClock.Instant?
    var lastLoudAt: ContinuousClock.Instant
    var transformationInstruction: String
    let preferFastTranscription: Bool
    let enhanceBatchAudio: Bool
    let glossaryBlock: String?
    let smartSpacingEnabled: Bool
    let matchesSentenceAtCaret: Bool
    let protectedTerms: [String]
    let pinsDeliveryTarget: Bool
    let backgroundAudio: BackgroundAudioMode
    var changesOtherAudio: Bool { backgroundAudio != .keepPlaying }
    let raisesMicrophoneVolume: Bool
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
    var lastBufferWasQuiet = false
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
        forcesMemoryOnlyHistory: Bool = false
    ) {
        self.configuration = configuration
        self.triggerWorkflowID = triggerWorkflowID
        self.triggeredAt = triggeredAt
        let pastes = configuration.deliveryOverride.resolvesPaste(global: settings.autoPasteEnabled) && !holdsPaste
        let resolvedHotkeyMode = hotkeyModeOverride ?? settings.hotkeyMode
        hotkeyMode = resolvedHotkeyMode
        self.isPreQualifiedModifierHold = isPreQualifiedModifierHold
        isLatched = startedFromRevisionMenu && resolvedHotkeyMode == .hybrid
        self.isFileInput = isFileInput
        autoPasteEnabled = isFileInput ? false : pastes
        streamingDeliveryEnabled = isFileInput ? false : (pastes && settings.streamingDeliveryEnabled)
        typeInsteadOfPaste = isFileInput ? false : (pastes && settings.typeInsteadOfPaste)
        self.sendsAfterPaste = isFileInput ? false : sendsAfterPaste
        self.triggerTargetProcessID = isFileInput ? nil : triggerTargetProcessID
        showRecordingCue = settings.showRecordingCue
        showLiveTranscript = isFileInput ? false : settings.showLiveTranscript
        preferFastTranscription = settings.preferFastTranscription
        enhanceBatchAudio = settings.enhanceBatchAudio
        transformsOnPause = settings.transformsOnPause
        self.providerSnapshot = providerSnapshot
        self.speechModel = speechModel
        pauseTransformationEligible = transformsOnPause && isVoiceInput && !isFileInput
            && configuration.purpose == .dictation && speechModel.transcriber == nil
            && configuration.provider.isCommandLine == false && providerSnapshot?.permitsUnfinalizedInput == true
        pauseAudio = pauseTransformationEligible ? PauseAudioCapture() : nil
        lastLoudAt = triggeredAt
        transformationInstruction = configuration.instruction
        smartSpacingEnabled = isFileInput ? false : (pastes && settings.smartSpacingEnabled)
        // The fit shapes the clipboard too, so it does not need automatic paste. Onboarding's Taste page
        // holds paste while Syrup itself is frontmost, and there is no editor to fit.
        matchesSentenceAtCaret = isFileInput ? false : (settings.matchesSentenceAtCaret && holdsPaste == false)
        protectedTerms = settings.glossaryList.terms.map(\.term)
        pinsDeliveryTarget = isFileInput ? false : settings.pinDeliveryTarget
        backgroundAudio = (isVoiceInput && !isFileInput) ? (configuration.backgroundAudio ?? settings.backgroundAudioMode) : .keepPlaying
        raisesMicrophoneVolume = isVoiceInput && !isFileInput && settings.raiseMicrophoneVolumeWhileRecording
        keepsUsageStats = settings.keepsUsageStats
        self.startedByDeepLink = startedByDeepLink
        self.forcesMemoryOnlyHistory = forcesMemoryOnlyHistory
        if case .transcribeOnly = configuration.purpose {
            glossaryBlock = nil
        } else {
            glossaryBlock = PromptBuilder.glossaryBlock(for: settings.glossaryList)
        }
        self.activities = activities
        activity = activities.beginActivity(options: .userInitiated, reason: "Syrup is processing a request")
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
