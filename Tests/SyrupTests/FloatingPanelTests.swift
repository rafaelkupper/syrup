import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Syrup

@MainActor
struct FloatingPanelTests {
    private func sampleState(count: Int = 3, routedName: String? = nil) throws -> WorkflowSwitcherState {
        let rows = (1...count).map { index in
            WorkflowSwitcherRow(
                id: UUID(),
                name: "Workflow \(index)",
                kind: .transcribeOnly(cleanup: true),
                input: index == 2 ? .selection : .voice,
                ordinal: index <= 9 ? index : nil,
                isActive: index == 1,
                isRoutedAppWorkflow: routedName != nil && index == 1
            )
        }
        return try #require(
            WorkflowSwitcherState(rows: rows, activeID: rows[0].id, routedWorkflowName: routedName)
        )
    }

    private func makeKeyDownEvent(
        keyCode: UInt16,
        characters: String = "",
        charactersIgnoringModifiers: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            isARepeat: isRepeat,
            keyCode: keyCode
        ))
    }

    @Test func workflowSwitcherPanelConfigurationAndKeyHandlingOffscreen() throws {
        let panel = OffscreenSpyWorkflowSwitcherPanel()
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey == true)
        #expect(panel.canBecomeMain == false)
        #expect(panel.isOpaque == false)
        #expect(panel.backgroundColor == .clear)
        #expect(panel.hasShadow == true)
        #expect(panel.level == .statusBar)
        #expect(panel.hidesOnDeactivate == false)
        #expect(panel.isReleasedWhenClosed == false)
        #expect(panel.isMovable == false)
        #expect(panel.animationBehavior == .none)
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])

        // Delegate resign-key forwarding.
        var resignCount = 0
        panel.onDidResignKey = { resignCount += 1 }
        panel.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(resignCount == 1)

        // Content hosting view setup offscreen and resize tracking.
        let state = try sampleState()
        let model = WorkflowSwitcherModel(state: state)
        let size = WorkflowSwitcherLayout.panelSize(for: state)
        panel.setFrame(NSRect(origin: .zero, size: size), display: false)
        panel.updateContent(model: model)
        let hostingView = try #require(panel.contentView as? NSHostingView<WorkflowSwitcherView>)
        #expect(hostingView.frame == NSRect(origin: .zero, size: size))
        #expect(hostingView.autoresizingMask == [.width, .height])

        // presentKeyWindow orders front + makes key without activating NSApp, and orderOutWindow orders out.
        panel.becomesKey = true
        #expect(panel.presentKeyWindow() == true)
        #expect(panel.orderFrontCount == 1)
        #expect(panel.makeKeyCount == 1)
        panel.becomesKey = false
        #expect(panel.presentKeyWindow() == false)
        panel.orderOutWindow()
        #expect(panel.orderOutCount == 1)

        // sendEvent intercepts .keyDown and forwards non-key events to super.
        var receivedKeys: [WorkflowSwitcherKey] = []
        panel.onKeyEvent = { receivedKeys.append($0) }
        var cancelCount = 0
        panel.onCancelOperation = { cancelCount += 1 }

        let downArrow = try makeKeyDownEvent(keyCode: 125, modifiers: [.numericPad, .function])
        panel.sendEvent(downArrow)
        #expect(receivedKeys == [.moveDown])

        let keyUp = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125
        ))
        panel.sendEvent(keyUp)
        #expect(receivedKeys == [.moveDown])

        // performKeyEquivalent swallows Command-Q (returns true without invoking onKeyEvent)
        // and forwards handled key equivalents (e.g., Esc or Ctrl-N).
        let cmdQ = try makeKeyDownEvent(keyCode: 12, characters: "q", charactersIgnoringModifiers: "q", modifiers: [.command])
        #expect(panel.performKeyEquivalent(with: cmdQ) == true)
        #expect(receivedKeys == [.moveDown])

        let ctrlN = try makeKeyDownEvent(keyCode: 45, characters: "\u{0E}", charactersIgnoringModifiers: "n", modifiers: [.control])
        #expect(panel.performKeyEquivalent(with: ctrlN) == true)
        #expect(receivedKeys == [.moveDown, .moveDown])

        #expect(panel.performKeyEquivalent(with: keyUp) == false)

        // cancelOperation notifies dismiss handler.
        panel.cancelOperation(nil)
        #expect(cancelCount == 1)

        // keyModifiers maps shift, control, option, command and ignores numericPad/function/capsLock.
        #expect(WorkflowSwitcherPanel.keyModifiers(from: [.shift, .numericPad, .function]) == [.shift])
        #expect(WorkflowSwitcherPanel.keyModifiers(from: [.control, .option, .command]) == [.control, .option, .command])
        #expect(WorkflowSwitcherPanel.keyModifiers(from: [.capsLock]) == [])
    }

    @Test func workflowSwitcherLayoutAndScreenSelection() throws {
        #expect(WorkflowSwitcherLayout.listHeight(rowCount: 0) == WorkflowSwitcherLayout.listHeight(rowCount: 1))
        #expect(WorkflowSwitcherLayout.listHeight(rowCount: 1) == 50)
        #expect(WorkflowSwitcherLayout.listHeight(rowCount: 3) == 130)
        #expect(WorkflowSwitcherLayout.listHeight(rowCount: 9) == WorkflowSwitcherLayout.listHeight(rowCount: 15))

        let plain = try sampleState(count: 2, routedName: nil)
        let routed = try sampleState(count: 2, routedName: "Slack")
        let plainSize = WorkflowSwitcherLayout.panelSize(for: plain)
        let routedSize = WorkflowSwitcherLayout.panelSize(for: routed)
        #expect(plainSize.width == 420)
        #expect(routedSize.height == plainSize.height + WorkflowSwitcherLayout.dividerHeight + WorkflowSwitcherLayout.routeBannerHeight)

        let screen = NSRect(x: 100, y: 50, width: 1440, height: 900)
        let frame = WorkflowSwitcherLayout.panelFrame(for: plain, in: screen)
        #expect(frame.width == 420)
        #expect(frame.midX == screen.midX)
        #expect(frame.minY > screen.minY + 300)
        #expect(frame.maxY <= screen.maxY)

        // Tiny visible screen clamps Y cleanly to visibleFrame.minY.
        let tiny = NSRect(x: 0, y: 20, width: 400, height: 80)
        let clamped = WorkflowSwitcherLayout.panelFrame(for: routed, in: tiny)
        #expect(clamped.minY == tiny.minY)

        // Screen selection: mouse screen -> main fallback -> first screen fallback -> nil.
        let s1 = (frame: NSRect(x: 0, y: 0, width: 1000, height: 800), visibleFrame: NSRect(x: 0, y: 40, width: 1000, height: 760))
        let s2 = (frame: NSRect(x: 1000, y: 0, width: 1000, height: 800), visibleFrame: NSRect(x: 1000, y: 20, width: 1000, height: 780))
        #expect(WorkflowSwitcherController.selectVisibleScreenFrame(
            mouseLocation: NSPoint(x: 1200, y: 200), screens: [s1, s2], mainVisibleFrame: s1.visibleFrame
        ) == s2.visibleFrame)
        #expect(WorkflowSwitcherController.selectVisibleScreenFrame(
            mouseLocation: NSPoint(x: -50, y: -50), screens: [s1, s2], mainVisibleFrame: s2.visibleFrame
        ) == s2.visibleFrame)
        #expect(WorkflowSwitcherController.selectVisibleScreenFrame(
            mouseLocation: NSPoint(x: -50, y: -50), screens: [s1, s2], mainVisibleFrame: nil
        ) == s1.visibleFrame)
        #expect(WorkflowSwitcherController.selectVisibleScreenFrame(
            mouseLocation: .zero, screens: [], mainVisibleFrame: nil
        ) == nil)
    }

    @Test func workflowSwitcherControllerHandlesNavigationClickRefusalReentrancyAndObservers() throws {
        let spyWindow = SpyWorkflowSwitcherWindow()
        var screenFrame: NSRect? = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        var makeCount = 0
        let controller = WorkflowSwitcherController(
            makeWindow: {
                makeCount += 1
                return spyWindow
            },
            visibleScreenFrame: { screenFrame },
            workspaceNotificationCenter: workspaceCenter,
            appNotificationCenter: appCenter
        )

        // 1. Navigate with keyboard and confirm with Return.
        let state = try sampleState(count: 3)
        var results: [WorkflowSwitcherResult] = []
        let opened = controller.present(state) { results.append($0) }
        #expect(opened == true)
        #expect(makeCount == 1)
        #expect(spyWindow.presentCount == 1)
        #expect(spyWindow.frame == WorkflowSwitcherLayout.panelFrame(for: state, in: screenFrame!))

        spyWindow.onKeyEvent?(.ignored)
        spyWindow.onKeyEvent?(.moveDown)
        #expect(spyWindow.lastModel?.state.highlightedWorkflowID == state.rows[1].id)
        #expect(results.isEmpty)

        // Simulate reentrant windowDidResignKey inside orderOutWindow: must not fire a second result.
        spyWindow.fireResignDuringOrderOut = true
        spyWindow.onKeyEvent?(.chooseHighlighted)
        #expect(results == [.chosen(state.rows[1].id)])
        #expect(spyWindow.orderOutCount == 1)
        #expect(spyWindow.onKeyEvent == nil)
        #expect(spyWindow.onCancelOperation == nil)
        #expect(spyWindow.onDidResignKey == nil)
        spyWindow.fireResignDuringOrderOut = false

        // Posting notifications after session end does nothing (observers were torn down).
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(results == [.chosen(state.rows[1].id)])
        #expect(spyWindow.orderOutCount == 1)

        // 2. Mouse click through model.onChoose delivers .chosen and tears down.
        results.removeAll()
        #expect(controller.present(state) { results.append($0) } == true)
        #expect(makeCount == 1) // Reuses existing window.
        spyWindow.lastModel?.onChoose?(state.rows[2].id)
        #expect(results == [.chosen(state.rows[2].id)])
        #expect(spyWindow.orderOutCount == 2)

        // 3. Escape key and cancelOperation deliver .dismissed.
        results.removeAll()
        #expect(controller.present(state) { results.append($0) } == true)
        spyWindow.onKeyEvent?(.dismiss)
        #expect(results == [.dismissed])

        results.removeAll()
        #expect(controller.present(state) { results.append($0) } == true)
        spyWindow.onCancelOperation?()
        #expect(results == [.dismissed])

        // 4. Resign key dismisses.
        results.removeAll()
        #expect(controller.present(state) { results.append($0) } == true)
        spyWindow.onDidResignKey?()
        #expect(results == [.dismissed])

        // 5. Workspace activation, space change, and screen change each dismiss once.
        for trigger in [
            { workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil) },
            { workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) },
            { appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil) },
        ] {
            results.removeAll()
            #expect(controller.present(state) { results.append($0) } == true)
            trigger()
            #expect(results == [.dismissed])
        }

        // 6. Key refusal tears down observers, orders out, returns false, never invokes onResult.
        results.removeAll()
        spyWindow.allowsKey = false
        let orderOutBeforeRefusal = spyWindow.orderOutCount
        #expect(controller.present(state) { results.append($0) } == false)
        #expect(results.isEmpty)
        #expect(spyWindow.orderOutCount == orderOutBeforeRefusal + 1)
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(results.isEmpty)
        spyWindow.allowsKey = true

        // 7. Re-presenting replaces prior session without firing old callback; external dismiss does not call onResult.
        var firstResults: [WorkflowSwitcherResult] = []
        var secondResults: [WorkflowSwitcherResult] = []
        #expect(controller.present(state) { firstResults.append($0) } == true)
        #expect(controller.present(state) { secondResults.append($0) } == true)
        #expect(firstResults.isEmpty)
        let orderOutBeforeDismiss = spyWindow.orderOutCount
        controller.dismiss()
        #expect(secondResults.isEmpty)
        #expect(spyWindow.orderOutCount == orderOutBeforeDismiss + 1)

        // 8. Screen loss (nil visibleScreenFrame) refuses presentation and orders out existing window.
        screenFrame = nil
        let orderOutBeforeScreenLoss = spyWindow.orderOutCount
        #expect(controller.present(state) { results.append($0) } == false)
        #expect(results.isEmpty)
        #expect(spyWindow.orderOutCount == orderOutBeforeScreenLoss + 1)
    }

    @Test func recordingCueChildHitWindowLifecyclePositioningAndPointerHitTestingOffscreen() throws {
        let model = RecordingCueModel()
        var pointer = NSPoint.zero
        let screen = NSRect(x: 100, y: 50, width: 1440, height: 900)
        var parentCreated = 0
        var childCreated = 0
        var parentRef: OffscreenRecordingCuePanel?
        var childRef: OffscreenRecordingCuePanel?

        let controller = RecordingCueController(
            model: model,
            typewriterIntervalNanoseconds: 1_000_000,
            mouseLocation: { pointer },
            visibleScreenFrame: { screen },
            makeParentPanel: { model in
                parentCreated += 1
                let panel = OffscreenRecordingCuePanel(
                    contentRect: NSRect(origin: .zero, size: RecordingCueLayout.parentPanelSize),
                    ignoresMouseEvents: true
                )
                parentRef = panel
                let host = NSHostingView(rootView: RecordingCueView(model: model))
                host.autoresizingMask = [.width, .height]
                panel.contentView = host
                return panel
            },
            makeControlPanel: { model, frame in
                childCreated += 1
                let panel = OffscreenRecordingCuePanel(contentRect: frame, ignoresMouseEvents: false)
                childRef = panel
                let host = FirstMouseHostingView(rootView: RecordingCueControlsOverlayView(model: model))
                host.autoresizingMask = [.width, .height]
                panel.contentView = host
                return panel
            }
        )

        // 1. Default click-through path NEVER creates a child window, and parent always ignores mouse events.
        controller.apply(.recording(caption: nil))
        #expect(parentCreated == 1)
        #expect(childCreated == 0)
        let parent = try #require(parentRef)
        #expect(parent.canBecomeKey == false)
        #expect(parent.canBecomeMain == false)
        #expect(parent.isMovable == false)
        #expect(parent.ignoresMouseEvents == true)
        #expect(parent.becomesKeyOnlyIfNeeded == false)
        #expect(parent.level == .statusBar)
        #expect(parent.hidesOnDeactivate == false)
        #expect(parent.isReleasedWhenClosed == false)
        #expect(parent.animationBehavior == .none)
        #expect(parent.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])
        #expect(controller.isPointerOverInteractiveControl() == false)

        // 2. Enabling .finishAndCancel lazily creates tightly sized non-activating child panel attached above parent.
        let runID = UUID()
        let finishAndCancel = RecordingCueInteraction(
            runID: runID,
            controls: .finishAndCancel,
            onPressBegan: {},
            onAction: { _ in }
        )
        controller.setInteraction(finishAndCancel)
        #expect(childCreated == 1)
        let child = try #require(childRef)
        #expect(child.canBecomeKey == false)
        #expect(child.canBecomeMain == false)
        #expect(child.isMovable == false)
        #expect(child.becomesKeyOnlyIfNeeded == true)
        #expect(child.ignoresMouseEvents == false)
        #expect(parent.attachedChildren.contains(where: { $0 === child }))
        #expect(parent.ignoresMouseEvents == true)

        let expectedFullFrame = try #require(RecordingCueLayout.controlWindowFrame(
            parentFrame: parent.frame,
            controls: .finishAndCancel,
            slotRectInParent: nil
        ))
        #expect(child.frame == expectedFullFrame)
        #expect(child.frame.size == NSSize(width: RecordingCueLayout.controlSlotWidth, height: RecordingCueLayout.buttonSize))

        // Pointer hit-test checks visibility, ignoresMouseEvents, and exact frame containment.
        pointer = NSPoint(x: child.frame.midX, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == true)
        pointer = NSPoint(x: child.frame.minX - 5, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == false)

        // 3. Measured SwiftUI control slot rect updates child window position accurately.
        let swiftUISlot = CGRect(x: 280, y: 60, width: 52, height: 22)
        controller.updateControlSlotRect(swiftUISlot)
        let expectedMeasuredAppKit = RecordingCueLayout.appKitRect(
            fromSwiftUIRect: swiftUISlot,
            parentHeight: RecordingCueLayout.parentPanelSize.height
        )
        #expect(child.frame == NSRect(
            x: parent.frame.minX + expectedMeasuredAppKit.minX,
            y: parent.frame.minY + expectedMeasuredAppKit.minY,
            width: RecordingCueLayout.controlSlotWidth,
            height: RecordingCueLayout.buttonSize
        ))

        // 4. Transition .finishAndCancel -> .cancelOnly shrinks child window to rightmost Cancel button ONLY
        // so Finish region becomes click-through immediately and Cancel stays at exact same maxX!
        let cancelMaxXBefore = child.frame.maxX
        let cancelOnly = RecordingCueInteraction(
            runID: runID,
            controls: .cancelOnly,
            onPressBegan: {},
            onAction: { _ in }
        )
        controller.setInteraction(cancelOnly)
        #expect(childCreated == 1)
        #expect(child.frame.width == RecordingCueLayout.buttonSize)
        #expect(child.frame.maxX == cancelMaxXBefore)
        // Pointer over former Finish spot is now outside child window -> false!
        pointer = NSPoint(x: expectedFullFrame.minX + 4, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == false)
        // Pointer over Cancel spot is inside -> true!
        pointer = NSPoint(x: child.frame.midX, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == true)

        // 5. Synchronous revocation on .success / .error / .hidden / setInteraction(nil) detaches & disables immediately!
        controller.apply(.success)
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)
        #expect(model.interaction == nil)
        #expect(controller.isPointerOverInteractiveControl() == false)

        // Setting interaction during .success / .error / .hidden is ignored cleanly.
        controller.setInteraction(finishAndCancel)
        #expect(child.isVisible == false)
        #expect(model.interaction == nil)

        controller.apply(.error("Failed"))
        controller.setInteraction(cancelOnly)
        #expect(child.isVisible == false)

        controller.apply(.processing)
        controller.setInteraction(cancelOnly)
        #expect(child.isVisible == true)
        #expect(child.ignoresMouseEvents == false)

        // Applying .hidden revokes child synchronously (never waiting for 250 ms fade-out task!).
        controller.apply(.hidden)
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)

        // Default panel factories produce properly configured non-activating panels offscreen.
        let defaultParent = RecordingCueController.defaultParentPanel(model: model)
        #expect(defaultParent.ignoresMouseEvents == true)
        #expect(defaultParent.canBecomeKey == false)
        #expect(defaultParent.contentView is NSHostingView<AnyView> || defaultParent.contentView != nil)

        let defaultChild = RecordingCueController.defaultControlPanel(model: model, frame: expectedFullFrame)
        #expect(defaultChild.ignoresMouseEvents == false)
        #expect(defaultChild.becomesKeyOnlyIfNeeded == true)
        #expect(defaultChild.canBecomeKey == false)
        #expect(defaultChild.contentView is FirstMouseHostingView<RecordingCueControlsOverlayView>)
    }

    @Test func firstMouseButtonAndHostingViewHandlePressDragCancelAndInvalidationOffscreen() throws {
        let model = RecordingCueModel()
        let runID = UUID()
        var pressBeganCount = 0
        var triggeredActions: [RecordingCueAction] = []
        model.phase = .recording(caption: nil)
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .finishAndCancel,
            onPressBegan: { pressBeganCount += 1 },
            onAction: { triggeredActions.append($0) }
        )

        // Host overlay view in FirstMouseHostingView and lay out offscreen to exercise NSViewRepresentable.
        let hostingView = FirstMouseHostingView(rootView: RecordingCueControlsOverlayView(model: model))
        #expect(hostingView.acceptsFirstMouse(for: nil) == true)
        #expect(hostingView.mouseDownCanMoveWindow == false)
        hostingView.frame = NSRect(x: 0, y: 0, width: RecordingCueLayout.controlSlotWidth, height: RecordingCueLayout.buttonSize)
        hostingView.layoutSubtreeIfNeeded()

        func findButtons(in view: NSView) -> [FirstMouseButton] {
            var found: [FirstMouseButton] = []
            if let button = view as? FirstMouseButton { found.append(button) }
            for subview in view.subviews { found.append(contentsOf: findButtons(in: subview)) }
            return found
        }

        let hostedButtons = findButtons(in: hostingView)
        #expect(hostedButtons.count == 2)
        #expect(Set(hostedButtons.compactMap { $0.accessibilityLabel() }) == [
            "Finish recording and deliver",
            "Cancel and discard recording",
        ])

        // Update model to .processing + .cancelOnly and re-layout to exercise updateNSView.
        model.phase = .processing
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .cancelOnly,
            onPressBegan: { pressBeganCount += 1 },
            onAction: { triggeredActions.append($0) }
        )
        hostingView.rootView = RecordingCueControlsOverlayView(model: model)
        hostingView.layoutSubtreeIfNeeded()
        let updatedButtons = findButtons(in: hostingView)
        #expect(updatedButtons.count == 1)
        #expect(updatedButtons[0].accessibilityLabel() == "Cancel processing")

        // Direct FirstMouseButton state machine testing inside an offscreen window.
        let button = FirstMouseButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        #expect(button.acceptsFirstMouse(for: nil) == true)
        #expect(button.acceptsFirstResponder == false)
        #expect(button.needsPanelToBecomeKey == false)
        #expect(button.mouseDownCanMoveWindow == false)
        #expect(button.isBordered == false)
        #expect(button.bezelStyle == .regularSquare)
        #expect(button.imagePosition == .imageOnly)
        #expect(button.wantsLayer == true)
        #expect(button.layer?.cornerRadius == 11)
        #expect(button.layer?.masksToBounds == true)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 60, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(button)

        func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ))
        }

        // Nil binding ignores mouse events.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(pressBeganCount == 0)
        #expect(triggeredActions.isEmpty)

        // Configure Finish binding: press + inside release fires once.
        let finishBinding = FirstMouseButton.Binding(
            runID: runID,
            action: .finish,
            onPressBegan: { pressBeganCount += 1 },
            onAction: { triggeredActions.append($0) }
        )
        button.configure(binding: finishBinding, symbolName: "checkmark", accessibilityLabel: "Finish", toolTip: "Finish")
        #expect(button.image != nil)
        #expect(button.contentTintColor == .white)
        #expect(button.toolTip == "Finish")
        #expect(button.accessibilityLabel() == "Finish")

        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(pressBeganCount == 1)
        #expect(button.isHighlighted == true)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == false)
        #expect(triggeredActions == [.finish])

        // Drag outside + release outside cancels without firing action.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(pressBeganCount == 2)
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 50, y: 50)))
        #expect(button.isHighlighted == false)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 50, y: 50)))
        #expect(triggeredActions == [.finish])

        // Drag outside then back inside + release fires action.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 50, y: 50)))
        #expect(button.isHighlighted == false)
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == true)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish])

        // Mid-press invalidation (new runID or nil binding) clears pending press so mouseUp is inert.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == true)
        button.configure(binding: nil, symbolName: "checkmark", accessibilityLabel: "Finish", toolTip: "Finish")
        #expect(button.isHighlighted == false)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish])

        // RecordingCueModel.triggerAccessibilityAction respects controls policy.
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .cancelOnly,
            onPressBegan: {},
            onAction: { triggeredActions.append($0) }
        )
        model.triggerAccessibilityAction(.finish)
        #expect(triggeredActions == [.finish, .finish])
        model.triggerAccessibilityAction(.cancel)
        #expect(triggeredActions == [.finish, .finish, .cancel])
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .finishAndCancel,
            onPressBegan: {},
            onAction: { triggeredActions.append($0) }
        )
        model.triggerAccessibilityAction(.finish)
        #expect(triggeredActions == [.finish, .finish, .cancel, .finish])
    }
}

@MainActor
private final class OffscreenRecordingCuePanel: RecordingCuePanel {
    private(set) var attachedChildren: [NSWindow] = []
    private weak var fakeParent: NSWindow?
    private var orderedVisible = false

    override var isVisible: Bool { orderedVisible }
    override var parent: NSWindow? {
        get { fakeParent }
        set { fakeParent = newValue }
    }

    override func orderFrontRegardless() {
        orderedVisible = true
    }

    override func orderOut(_ sender: Any?) {
        orderedVisible = false
    }

    override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        if let child = childWin as? OffscreenRecordingCuePanel {
            child.fakeParent = self
            child.orderedVisible = true
        }
        if attachedChildren.contains(where: { $0 === childWin }) == false {
            attachedChildren.append(childWin)
        }
    }

    override func removeChildWindow(_ childWin: NSWindow) {
        if let child = childWin as? OffscreenRecordingCuePanel {
            child.fakeParent = nil
        }
        attachedChildren.removeAll { $0 === childWin }
    }
}

@MainActor
private final class OffscreenSpyWorkflowSwitcherPanel: WorkflowSwitcherPanel {
    var orderFrontCount = 0
    var makeKeyCount = 0
    var orderOutCount = 0
    var becomesKey = true

    override var isKeyWindow: Bool { becomesKey }
    override func orderFrontRegardless() { orderFrontCount += 1 }
    override func makeKey() { makeKeyCount += 1 }
    override func orderOut(_ sender: Any?) { orderOutCount += 1 }
}

@MainActor
private final class SpyWorkflowSwitcherWindow: WorkflowSwitcherWindowing {
    var frame: NSRect = .zero
    var onKeyEvent: ((WorkflowSwitcherKey) -> Void)?
    var onCancelOperation: (() -> Void)?
    var onDidResignKey: (() -> Void)?

    var allowsKey = true
    var fireResignDuringOrderOut = false
    private(set) var presentCount = 0
    private(set) var orderOutCount = 0
    private(set) var lastModel: WorkflowSwitcherModel?

    func updateContent(model: WorkflowSwitcherModel) {
        lastModel = model
    }

    func setFrame(_ frameRect: NSRect, display flag: Bool) {
        frame = frameRect
    }

    func presentKeyWindow() -> Bool {
        presentCount += 1
        return allowsKey
    }

    func orderOutWindow() {
        orderOutCount += 1
        if fireResignDuringOrderOut {
            onDidResignKey?()
        }
    }
}
