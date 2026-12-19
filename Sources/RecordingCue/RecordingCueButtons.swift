import AppKit
import SwiftUI

/// Pure geometry constants shared between the parent recording cue capsule and its child hit window.
enum RecordingCueLayout {
    static let parentPanelSize = NSSize(width: 460, height: 92)
    static let bottomMargin: CGFloat = 24
    static let pillBottomPadding: CGFloat = 2
    static let pillHorizontalPadding: CGFloat = 14
    static let pillVerticalPadding: CGFloat = 7
    static let pillMinContentHeight: CGFloat = 22
    static let waveWidth: CGFloat = 56
    static let rowSpacing: CGFloat = 10
    static let buttonSize: CGFloat = 22
    static let buttonSpacing: CGFloat = 8
    static let controlSlotWidth: CGFloat = buttonSize * 2 + buttonSpacing

    /// Fallback trailing slot rect in parent-panel AppKit coordinates (bottom-left origin)
    /// used before SwiftUI reports a measured slot rect.
    static func defaultControlSlotRect(parentSize: NSSize = parentPanelSize) -> NSRect {
        let contentWidth = waveWidth + rowSpacing + controlSlotWidth
        let pillWidth = contentWidth + pillHorizontalPadding * 2
        let pillHeight = pillMinContentHeight + pillVerticalPadding * 2
        let pillMinX = ((parentSize.width - pillWidth) / 2).rounded()
        let slotMinX = pillMinX + pillWidth - pillHorizontalPadding - controlSlotWidth
        let slotMinY = pillBottomPadding + ((pillHeight - buttonSize) / 2).rounded()
        return NSRect(x: slotMinX, y: slotMinY, width: controlSlotWidth, height: buttonSize)
    }

    /// Converts a SwiftUI top-left rect inside the parent panel into AppKit bottom-left coordinates.
    static func appKitRect(fromSwiftUIRect rect: CGRect, parentHeight: CGFloat) -> NSRect {
        NSRect(
            x: rect.minX.rounded(),
            y: (parentHeight - rect.maxY).rounded(),
            width: rect.width.rounded(),
            height: rect.height.rounded()
        )
    }

    /// Screen-space frame for the tightly sized child hit window:
    /// - `.finishAndCancel`: covers both Finish and Cancel (`52 × 22`).
    /// - `.cancelOnly`: covers ONLY the rightmost Cancel button (`22 × 22`), leaving the former
    ///   Finish region immediately click-through so double-clicking Finish can never hit Cancel.
    static func controlWindowFrame(
        parentFrame: NSRect,
        controls: RecordingCueControls,
        slotRectInParent: NSRect?
    ) -> NSRect? {
        let slot = slotRectInParent ?? defaultControlSlotRect(parentSize: parentFrame.size)
        switch controls {
        case .none:
            return nil
        case .finishAndCancel:
            return NSRect(
                x: parentFrame.minX + slot.minX,
                y: parentFrame.minY + slot.minY,
                width: controlSlotWidth,
                height: buttonSize
            )
        case .cancelOnly:
            return NSRect(
                x: parentFrame.minX + slot.maxX - buttonSize,
                y: parentFrame.minY + slot.minY,
                width: buttonSize,
                height: buttonSize
            )
        }
    }
}

/// Hosting view for the interactive cue child window that accepts first-mouse clicks
/// without activating Syrup or dragging the window.
@MainActor
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Borderless AppKit button that delivers single-click Finish / Cancel actions on first mouse
/// without taking key focus or activating Syrup. Captures `(action, runID)` at mouse-down,
/// notifies `onPressBegan`, and fires `onAction` once on inside-release; drag-out or
/// invalidation clears the pending press cleanly.
@MainActor
final class FirstMouseButton: NSButton {
    struct Binding {
        let runID: UUID
        let action: RecordingCueAction
        let onPressBegan: @MainActor () -> Void
        let onAction: @MainActor (RecordingCueAction) -> Void
    }

    private struct PendingPress: Equatable {
        let runID: UUID
        let action: RecordingCueAction
    }

    private var activeBinding: Binding?
    private var pendingPress: PendingPress?

    override var acceptsFirstResponder: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = RecordingCueLayout.buttonSize / 2
        layer?.masksToBounds = true
        updateAppearance(pressed: false)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func configure(
        binding: Binding?,
        symbolName: String,
        accessibilityLabel: String,
        toolTip: String
    ) {
        if let pending = pendingPress,
           binding?.runID != pending.runID || binding?.action != pending.action {
            cancelPendingPress()
        }
        activeBinding = binding
        let configuration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(configuration)
        contentTintColor = .white
        self.toolTip = toolTip
        setAccessibilityLabel(accessibilityLabel)
        updateAppearance(pressed: isHighlighted)
    }

    func cancelPendingPress() {
        pendingPress = nil
        isHighlighted = false
        updateAppearance(pressed: false)
    }

    override func mouseDown(with event: NSEvent) {
        guard let binding = activeBinding else { return }
        pendingPress = PendingPress(runID: binding.runID, action: binding.action)
        isHighlighted = true
        updateAppearance(pressed: true)
        binding.onPressBegan()
    }

    override func mouseDragged(with event: NSEvent) {
        guard pendingPress != nil else { return }
        let inside = containsWindowPoint(event.locationInWindow)
        isHighlighted = inside
        updateAppearance(pressed: inside)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press = pendingPress else { return }
        let inside = containsWindowPoint(event.locationInWindow)
        cancelPendingPress()
        guard inside,
              let binding = activeBinding,
              binding.runID == press.runID,
              binding.action == press.action
        else { return }
        binding.onAction(press.action)
    }

    private func containsWindowPoint(_ windowPoint: NSPoint) -> Bool {
        bounds.contains(convert(windowPoint, from: nil))
    }

    private func updateAppearance(pressed: Bool) {
        let isFinish = activeBinding?.action == .finish
        let fillAlpha: CGFloat = pressed ? 0.38 : (isFinish ? 0.24 : 0.16)
        layer?.backgroundColor = NSColor.white.withAlphaComponent(fillAlpha).cgColor
    }
}

struct FirstMouseButtonRepresentable: NSViewRepresentable {
    let binding: FirstMouseButton.Binding?
    let symbolName: String
    let accessibilityLabel: String
    let toolTip: String

    func makeNSView(context: Context) -> FirstMouseButton {
        let button = FirstMouseButton(frame: NSRect(
            origin: .zero,
            size: NSSize(width: RecordingCueLayout.buttonSize, height: RecordingCueLayout.buttonSize)
        ))
        button.configure(
            binding: binding,
            symbolName: symbolName,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip
        )
        return button
    }

    func updateNSView(_ nsView: FirstMouseButton, context: Context) {
        nsView.configure(
            binding: binding,
            symbolName: symbolName,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip
        )
    }
}

struct RecordingCueControlsOverlayView: View {
    let model: RecordingCueModel

    var body: some View {
        HStack(spacing: RecordingCueLayout.buttonSpacing) {
            if model.controls.allowsFinish {
                FirstMouseButtonRepresentable(
                    binding: binding(for: .finish),
                    symbolName: "checkmark",
                    accessibilityLabel: "Finish recording and deliver",
                    toolTip: "Finish recording"
                )
                .frame(width: RecordingCueLayout.buttonSize, height: RecordingCueLayout.buttonSize)
            }
            if model.controls.allowsCancel {
                FirstMouseButtonRepresentable(
                    binding: binding(for: .cancel),
                    symbolName: "xmark",
                    accessibilityLabel: cancelAccessibilityLabel,
                    toolTip: "Cancel"
                )
                .frame(width: RecordingCueLayout.buttonSize, height: RecordingCueLayout.buttonSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }

    private var cancelAccessibilityLabel: String {
        model.phase == .processing ? "Cancel processing" : "Cancel and discard recording"
    }

    private func binding(for action: RecordingCueAction) -> FirstMouseButton.Binding? {
        guard let interaction = model.interaction else { return nil }
        return FirstMouseButton.Binding(
            runID: interaction.runID,
            action: action,
            onPressBegan: interaction.onPressBegan,
            onAction: interaction.onAction
        )
    }
}
