import AppKit
import Foundation

/// A result fitted to the sentence at the cursor. `text` is what the clipboard and editor receive;
/// `context` is the cursor read that produced it, reused so smart spacing does not read again.
struct FittedText {
    let text: String
    let context: CaretContext?
}

/// How finished text reaches the editor once it is on the clipboard: sentence fit, the delay before
/// pasting, smart spacing, typed or Command-V delivery, and the notices when delivery stops early.
/// `AppState` decides when a run delivers; this type decides how.
@MainActor
final class DeliveryCoordinator {
    private let autoPaster: any AutoPasting
    private let feedback: any AppFeedbackProviding
    private let metrics: any PipelineMetricsRecording
    private let streamingTypistFactory: () -> any StreamingTyping
    private let autoPasteDelayNanoseconds: UInt64
    private let autoPasteSleeper: AutoPasteSleeper
    private let captureDeliveryTarget: @MainActor (pid_t?) async -> DeliveryTarget?
    private let frontmostApplication: @MainActor (Bool) -> (bundleID: String?, processID: pid_t?)
    private let defaultTypeInsteadOfPaste: @MainActor () -> Bool
    private var didNotifyAutoPasteNotTrusted = false

    init(
        autoPaster: any AutoPasting,
        feedback: any AppFeedbackProviding,
        metrics: any PipelineMetricsRecording,
        streamingTypistFactory: @escaping () -> any StreamingTyping,
        autoPasteDelayNanoseconds: UInt64,
        autoPasteSleeper: @escaping AutoPasteSleeper,
        captureDeliveryTarget: @escaping @MainActor (pid_t?) async -> DeliveryTarget?,
        frontmostApplication: @escaping @MainActor (Bool) -> (bundleID: String?, processID: pid_t?),
        defaultTypeInsteadOfPaste: @escaping @MainActor () -> Bool = { false }
    ) {
        self.autoPaster = autoPaster
        self.feedback = feedback
        self.metrics = metrics
        self.streamingTypistFactory = streamingTypistFactory
        self.autoPasteDelayNanoseconds = autoPasteDelayNanoseconds
        self.autoPasteSleeper = autoPasteSleeper
        self.captureDeliveryTarget = captureDeliveryTarget
        self.frontmostApplication = frontmostApplication
        self.defaultTypeInsteadOfPaste = defaultTypeInsteadOfPaste
    }

    /// A pinned run delivers only while the editor captured at the trigger still has focus.
    func targetIsCurrent(_ run: PipelineRun) async -> Bool {
        guard run.pinsDeliveryTarget, let target = run.deliveryTarget else { return run.pinsDeliveryTarget == false }
        return await target.isCurrent()
    }

    /// Match the sentence at the cursor. The clipboard and any paste carry the fitted text, and history
    /// keeps the exact result so Copy Last and Paste Last can fit it again elsewhere. The cursor is read
    /// once, just before the clipboard write: at the pinned editor while it is still current, otherwise
    /// in the app in front, where a manual Command-V would land.
    func sentenceFit(for text: String, run: PipelineRun, knownContext: CaretContext? = nil) async -> FittedText {
        guard run.matchesSentenceAtCaret, autoPaster.isTrusted else { return FittedText(text: text, context: nil) }
        var context = knownContext
        if context == nil {
            let target: DeliveryTarget?
            if let pinned = run.deliveryTarget, await pinned.isCurrent() {
                target = pinned
            } else if let processID = frontmostApplication(false).processID,
                      processID != ProcessInfo.processInfo.processIdentifier {
                target = await captureDeliveryTarget(processID)
            } else {
                target = nil
            }
            context = await target?.caretContext(readsSentence: true)
        }
        guard let context else { return FittedText(text: text, context: nil) }
        return FittedText(text: SentenceFit.apply(text, context: context, protectedTerms: run.protectedTerms), context: context)
    }

    /// Pastes a run's committed result into its editor when auto-paste is on.
    /// Returns whether text actually reached the target editor.
    @discardableResult
    func autoPaste(
        _ text: String, run: PipelineRun, knownContext: CaretContext?,
        isCurrentRun: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        guard isCurrentRun(), run.autoPasteEnabled else { return false }
        if run.pinsDeliveryTarget, run.deliveryTarget == nil {
            notifyNoCapturedTarget()
            return false
        }
        guard await targetIsCurrent(run), isCurrentRun() else {
            if isCurrentRun() { feedback.notifyError(message: "The editor changed - the full result was copied.") }
            return false
        }
        metrics.begin(.autoPaste, runID: run.id)
        defer { metrics.end(.autoPaste, runID: run.id) }
        return try await pasteCompletedText(
            text, contextTarget: run.smartSpacingEnabled ? run.deliveryTarget : nil,
            usesSpacing: run.smartSpacingEnabled, knownContext: knownContext,
            typeInsteadOfPaste: run.typeInsteadOfPaste,
            canContinue: isCurrentRun,
            targetIsCurrent: { [weak self, weak run] in
                guard let self, let run else { return false }
                return await self.targetIsCurrent(run)
            }
        )
    }

    /// Pastes text that is already on the clipboard, already fitted when caret fit is on. Smart spacing
    /// reuses a cursor context read for the fit, or reads its one unit here.
    /// Returns whether the text reached the editor. When it did not, the person has been told why,
    /// and the text is on the clipboard.
    @discardableResult
    func pasteCompletedText(
        _ text: String, contextTarget: DeliveryTarget?,
        usesSpacing: Bool, knownContext: CaretContext?,
        typeInsteadOfPaste: Bool? = nil,
        canContinue: @escaping @MainActor () -> Bool,
        targetIsCurrent: @escaping TypingTargetValidator
    ) async throws -> Bool {
        try await autoPasteSleeper(autoPasteDelayNanoseconds)
        guard canContinue(), Task.isCancelled == false else { throw CancellationError() }
        let targetIsCurrentBeforePaste = await targetIsCurrent()
        guard canContinue(), Task.isCancelled == false else { throw CancellationError() }
        guard targetIsCurrentBeforePaste else {
            feedback.notifyError(message: "The editor changed - the full result was copied.")
            return false
        }
        let spaces = usesSpacing && text.first?.isWhitespace == false
        var context = knownContext
        if spaces, context == nil, let contextTarget, autoPaster.isTrusted {
            context = await contextTarget.caretContext(readsSentence: false)
            guard canContinue(), !Task.isCancelled else { throw CancellationError() }
            let stillCurrent = await targetIsCurrent()
            guard canContinue(), !Task.isCancelled else { throw CancellationError() }
            guard stillCurrent else {
                feedback.notifyError(message: "The editor changed - the full result was copied.")
                return false
            }
        }
        let prefix = spaces && context?.precedingWordCharacter == true ? " " : ""
        let prefersTyping = typeInsteadOfPaste ?? defaultTypeInsteadOfPaste()
        do {
            let strategy = PasteStrategy.effective(autoPaster.strategy, prefersTyping: prefersTyping)
            if strategy == .typeText || !prefix.isEmpty {
                let typist = streamingTypistFactory()
                typist.setTargetValidator { canContinue() ? await targetIsCurrent() : false }
                try await typist.typeText(strategy == .typeText ? prefix + text : prefix)
                notifyIfStopped(typist.stopReason, focusMessage: "The editor changed - the full result was copied.",
                                secureInput: { feedback.notifyAutoPasteSecureInput() })
                if typist.stopReason != nil { return false }
            }
            if case .commandV(let keyCode) = strategy { try autoPaster.paste(keyCode: keyCode) }
            return true
        } catch AutoPasteError.notTrusted {
            notifyNotTrustedOnce()
        } catch AutoPasteError.secureInputActive {
            feedback.notifyAutoPasteSecureInput()
        } catch {
            feedback.notifyError(message: "Typing stopped - the full result was copied.")
        }
        return false
    }

    /// Sends a single synthetic unshifted Return key only when every Dictate & Send safety gate holds:
    /// 1. The run was explicitly started via the Dictate & Send shortcut (`run.sendsAfterPaste`).
    /// 2. Text actually landed in the target editor (`deliveredToTarget`).
    /// 3. The trigger-time target application PID is still frontmost (enforced even when global
    ///    `pinDeliveryTarget` is off) and any pinned target element still holds focus.
    /// 4. Accessibility is trusted and Secure Event Input is inactive (rechecked by `postReturnKey()`).
    @discardableResult
    func sendReturnIfEligible(
        run: PipelineRun,
        deliveredToTarget: Bool,
        isCurrentRun: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        guard run.sendsAfterPaste, deliveredToTarget else { return false }
        guard let expectedPID = run.triggerTargetProcessID else { return false }
        guard isCurrentRun(), Task.isCancelled == false else { throw CancellationError() }
        guard frontmostApplication(false).processID == expectedPID else { return false }
        guard await targetIsCurrent(run) else { return false }
        guard isCurrentRun(), Task.isCancelled == false else { throw CancellationError() }
        if autoPasteDelayNanoseconds > 0 {
            try await autoPasteSleeper(autoPasteDelayNanoseconds)
            guard isCurrentRun(), Task.isCancelled == false else { throw CancellationError() }
        }
        guard frontmostApplication(false).processID == expectedPID else { return false }
        guard await targetIsCurrent(run) else { return false }
        guard isCurrentRun(), Task.isCancelled == false else { throw CancellationError() }
        guard autoPaster.isTrusted else { return false }
        return autoPaster.postReturnKey()
    }

    /// A pinned delivery found no editor to capture, so nothing changed: Accessibility is off, or no
    /// field had focus. Says which, instead of "the editor changed". The result is on the clipboard.
    func notifyNoCapturedTarget() {
        if autoPaster.isTrusted {
            feedback.notifyError(message: "No text field had focus - the result was copied.")
        } else {
            notifyNotTrustedOnce()
        }
    }

    private func notifyNotTrustedOnce() {
        guard didNotifyAutoPasteNotTrusted == false else { return }
        didNotifyAutoPasteNotTrusted = true
        feedback.notifyAutoPasteNotTrusted()
    }

    /// Tells the person why streamed typing stopped before the end; the full result is on the clipboard.
    func notifyStreamingStopped(_ reason: StreamingTypingStopReason) {
        switch reason {
        case .focusChanged: feedback.notifyStreamingFocusChanged()
        case .secureInputActive: feedback.notifyStreamingSecureInput()
        case .eventCreationFailed: feedback.notifyError(message: "Typing stopped - the full result was copied.")
        }
    }

    private func notifyIfStopped(
        _ reason: StreamingTypingStopReason?, focusMessage: String, secureInput: () -> Void
    ) {
        switch reason {
        case .focusChanged: feedback.notifyError(message: focusMessage)
        case .secureInputActive: secureInput()
        case .eventCreationFailed: feedback.notifyError(message: "Typing stopped - the full result was copied.")
        case nil: break
        }
    }
}
