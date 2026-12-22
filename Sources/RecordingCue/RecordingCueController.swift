import AppKit
import SwiftUI

/// What the floating cue should be showing, derived from the pipeline state.
enum RecordingCueState: Equatable, Sendable {
    case hidden
    case recording(caption: String?)
    case processing
    case success
    case error(String)
}

@MainActor
protocol RecordingCuePresenting: AnyObject, Sendable {
    func apply(_ state: RecordingCueState)
    func updateLevel(_ level: Double)
    func updateTranscript(_ text: String)
    func updateOutput(_ text: String) -> Bool
    func setCancelConfirmation(_ isPending: Bool)
    func setCancelShortcutLabel(_ label: String?)
    func setProcessingLabel(_ label: String?)
    func setInteraction(_ interaction: RecordingCueInteraction?)
    func isPointerOverInteractiveControl() -> Bool
    /// Builds what the first cue needs ahead of time, showing nothing.
    func prewarm()
}

extension RecordingCuePresenting {
    func updateOutput(_ text: String) -> Bool { false }
    func setCancelConfirmation(_ isPending: Bool) {}
    func setCancelShortcutLabel(_ label: String?) {}
    func setProcessingLabel(_ label: String?) {}
    func setInteraction(_ interaction: RecordingCueInteraction?) {}
    func isPointerOverInteractiveControl() -> Bool { false }
    func prewarm() {}
}

/// Non-activating borderless floating panel used for both the click-through recording cue
/// and its tightly sized interactive control child window. Never takes key or main focus.
@MainActor
class RecordingCuePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect, ignoresMouseEvents: Bool) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        self.ignoresMouseEvents = ignoresMouseEvents
        isMovable = false
        becomesKeyOnlyIfNeeded = ignoresMouseEvents == false
        animationBehavior = .none
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
    }
}

/// Owns the floating bottom-center cue: a borderless, click-through panel that
/// joins every Space and mirrors the pipeline — live wave while recording, a
/// breathing line while processing, then a success or error flash. When optional
/// interactive controls are enabled, attaches a tightly sized non-activating child
/// hit window solely over the trailing Finish/Cancel strip.
@MainActor
final class RecordingCueController: RecordingCuePresenting {
    private static let fadeDuration: TimeInterval = 0.18
    /// The cue shows one line cut at its start, so only the end of a long text is ever visible. Laying
    /// out just that end keeps each update's cost the same however long the dictation gets.
    static let maximumPreviewCharacters = 300

    let model: RecordingCueModel
    private let typewriterIntervalNanoseconds: UInt64
    private let mouseLocation: @MainActor () -> NSPoint
    private let visibleScreenFrame: @MainActor () -> NSRect?
    private let makeParentPanelFactory: @MainActor (RecordingCueModel) -> RecordingCuePanel
    private let makeControlPanelFactory: @MainActor (RecordingCueModel, NSRect) -> RecordingCuePanel

    private(set) var panel: RecordingCuePanel?
    private(set) var controlPanel: RecordingCuePanel?
    private var currentState: RecordingCueState = .hidden
    private var activeInteraction: RecordingCueInteraction?
    private var measuredControlSlotRect: NSRect?
    private var hideTask: Task<Void, Never>?
    private var typewriter = TranscriptTypewriter()
    private var typewriterGeneration = 0
    private var typewriterTask: Task<Void, Never>?

    init(
        model: RecordingCueModel = RecordingCueModel(),
        typewriterIntervalNanoseconds: UInt64 = 28_000_000,
        mouseLocation: @escaping @MainActor () -> NSPoint = { NSEvent.mouseLocation },
        visibleScreenFrame: @escaping @MainActor () -> NSRect? = {
            (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        },
        makeParentPanel: @escaping @MainActor (RecordingCueModel) -> RecordingCuePanel = RecordingCueController.defaultParentPanel,
        makeControlPanel: @escaping @MainActor (RecordingCueModel, NSRect) -> RecordingCuePanel = RecordingCueController.defaultControlPanel
    ) {
        self.model = model
        self.typewriterIntervalNanoseconds = typewriterIntervalNanoseconds
        self.mouseLocation = mouseLocation
        self.visibleScreenFrame = visibleScreenFrame
        self.makeParentPanelFactory = makeParentPanel
        self.makeControlPanelFactory = makeControlPanel

        model.onControlSlotRectChanged = { [weak self] rect in
            self?.updateControlSlotRect(rect)
        }
    }

    /// Creating the panel and laying out its view takes longer than the rest of starting a recording,
    /// so this does it before the first one. The panel stays transparent and is never ordered in, so
    /// nothing appears and Syrup is not activated.
    func prewarm() {
        guard panel == nil else { return }
        let panel = makeParentPanelFactory(model)
        panel.alphaValue = 0
        position(panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        self.panel = panel
    }

    func apply(_ state: RecordingCueState) {
        guard state != currentState else { return }
        let previousState = currentState
        currentState = state

        switch state {
        case .hidden:
            activeInteraction = nil
            measuredControlSlotRect = nil
            detachControlPanel()
            typewriterGeneration += 1
            typewriterTask?.cancel()
            typewriterTask = nil
            typewriter.reset()
            model.transcript = ""
            model.processingLabel = nil
            model.phase = .hidden
            fadeOut()
        case .recording(let caption):
            if case .recording = previousState {
                model.phase = .recording(caption: caption)
                return
            }
            measuredControlSlotRect = nil
            model.isOutputPreview = false
            model.processingLabel = nil
            model.level = 0
            model.transcript = ""
            typewriterGeneration += 1
            typewriterTask?.cancel()
            typewriterTask = nil
            typewriter.reset()
            model.recordingStartedAt = Date()
            model.phase = .recording(caption: caption)
            fadeIn(repositioning: previousState == .hidden)
        case .processing:
            typewriterGeneration += 1
            typewriterTask?.cancel()
            typewriterTask = nil
            typewriter.reset()
            model.transcript = ""
            model.isOutputPreview = false
            model.phase = .processing
            fadeIn(repositioning: previousState == .hidden)
        case .success:
            activeInteraction = nil
            measuredControlSlotRect = nil
            detachControlPanel()
            model.processingLabel = nil
            model.phase = .success
            fadeIn(repositioning: previousState == .hidden)
        case .error(let message):
            activeInteraction = nil
            measuredControlSlotRect = nil
            detachControlPanel()
            model.processingLabel = nil
            model.phase = .error(message)
            fadeIn(repositioning: previousState == .hidden)
        }
    }

    func updateLevel(_ level: Double) {
        model.level = level
    }

    func updateTranscript(_ text: String) {
        guard case .recording = currentState else { return }
        typewriter.target = text
        startTypewriterIfNeeded()
    }

    func updateOutput(_ text: String) -> Bool {
        guard currentState == .processing else { return false }
        let preview = String(text.suffix(Self.maximumPreviewCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard preview.isEmpty == false else { return false }
        model.isOutputPreview = true
        model.transcript = preview
        return true
    }

    func setCancelConfirmation(_ isPending: Bool) {
        model.confirmsCancel = isPending
    }

    func setCancelShortcutLabel(_ label: String?) {
        model.cancelShortcutLabel = label
    }

    func setProcessingLabel(_ label: String?) {
        model.processingLabel = label
    }

    func setInteraction(_ interaction: RecordingCueInteraction?) {
        guard let interaction,
              interaction.controls != .none,
              Self.isInteractiveState(currentState)
        else {
            activeInteraction = nil
            detachControlPanel()
            return
        }
        activeInteraction = interaction
        model.interaction = interaction
        syncControlPanel()
    }

    func isPointerOverInteractiveControl() -> Bool {
        guard let controlPanel,
              controlPanel.isVisible,
              controlPanel.ignoresMouseEvents == false
        else {
            return false
        }
        return controlPanel.frame.contains(mouseLocation())
    }

    func updateControlSlotRect(_ swiftUIRect: CGRect) {
        guard swiftUIRect.width > 0, swiftUIRect.height > 0 else { return }
        let converted = RecordingCueLayout.appKitRect(
            fromSwiftUIRect: swiftUIRect,
            parentHeight: RecordingCueLayout.parentPanelSize.height
        )
        guard converted != measuredControlSlotRect else { return }
        measuredControlSlotRect = converted
        if activeInteraction != nil {
            syncControlPanel()
        }
    }

    private static func isInteractiveState(_ state: RecordingCueState) -> Bool {
        switch state {
        case .recording, .processing:
            true
        case .hidden, .success, .error:
            false
        }
    }

    private func syncControlPanel() {
        guard let interaction = activeInteraction,
              let panel,
              let controlFrame = RecordingCueLayout.controlWindowFrame(
                  parentFrame: panel.frame,
                  controls: interaction.controls,
                  slotRectInParent: measuredControlSlotRect
              )
        else {
            return
        }

        let child = controlPanel ?? makeControlPanelFactory(model, controlFrame)
        controlPanel = child
        child.setFrame(controlFrame, display: true)
        child.ignoresMouseEvents = false
        if child.parent !== panel {
            panel.addChildWindow(child, ordered: .above)
        }
    }

    private func detachControlPanel() {
        model.interaction = nil
        guard let controlPanel else { return }
        controlPanel.ignoresMouseEvents = true
        if let panel, controlPanel.parent === panel {
            panel.removeChildWindow(controlPanel)
        }
        controlPanel.orderOut(nil)
    }

    private func startTypewriterIfNeeded() {
        guard typewriterTask == nil else { return }

        typewriterGeneration += 1
        let generation = typewriterGeneration
        typewriterTask = Task { [weak self] in
            while let self, Task.isCancelled == false {
                let hasMore = self.typewriter.advance()
                self.model.transcript = String(self.typewriter.displayed.suffix(Self.maximumPreviewCharacters))
                guard hasMore else { break }
                try? await Task.sleep(nanoseconds: self.typewriterIntervalNanoseconds)
            }
            if self?.typewriterGeneration == generation { self?.typewriterTask = nil }
        }
    }

    private func fadeIn(repositioning: Bool) {
        hideTask?.cancel()
        hideTask = nil

        let panel = panel ?? makeParentPanelFactory(model)
        self.panel = panel
        if repositioning {
            position(panel)
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 1
        }
    }

    private func fadeOut() {
        guard let panel else { return }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, Task.isCancelled == false, self.currentState == .hidden else { return }
            self.panel?.orderOut(nil)
        }
    }

    static func defaultParentPanel(model: RecordingCueModel) -> RecordingCuePanel {
        let panel = RecordingCuePanel(
            contentRect: NSRect(origin: .zero, size: RecordingCueLayout.parentPanelSize),
            ignoresMouseEvents: true
        )
        let hostingView = NSHostingView(
            rootView: RecordingCueView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .coordinateSpace(name: "recordingCuePanel")
        )
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        return panel
    }

    static func defaultControlPanel(model: RecordingCueModel, frame: NSRect) -> RecordingCuePanel {
        let panel = RecordingCuePanel(contentRect: frame, ignoresMouseEvents: false)
        let hostingView = FirstMouseHostingView(rootView: RecordingCueControlsOverlayView(model: model))
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        return panel
    }

    private func position(_ panel: RecordingCuePanel) {
        guard let visibleFrame = visibleScreenFrame() else { return }

        let size = RecordingCueLayout.parentPanelSize
        let origin = NSPoint(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.minY + RecordingCueLayout.bottomMargin
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}
