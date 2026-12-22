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
        #expect(panel.windowNumber > 0)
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
        let workspaceCenter = CountingNotificationCenter()
        let appCenter = CountingNotificationCenter()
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
        #expect(spyWindow.lastSetFrameDisplay == true)

        spyWindow.onKeyEvent?(.ignored)
        spyWindow.onKeyEvent?(.moveDown)
        #expect(spyWindow.lastModel?.state.highlightedWorkflowID == state.rows[1].id)
        #expect(results.isEmpty)

        // Capture onKeyEvent closure before teardown to verify stale key events are ignored after dismiss.
        let capturedKeyClosure = spyWindow.onKeyEvent

        // Simulate reentrant windowDidResignKey inside orderOutWindow: must not fire a second result.
        spyWindow.fireResignDuringOrderOut = true
        spyWindow.onKeyEvent?(.chooseHighlighted)
        #expect(results == [.chosen(state.rows[1].id)])
        #expect(spyWindow.orderOutCount == 1)
        #expect(spyWindow.onKeyEvent == nil)
        #expect(spyWindow.onCancelOperation == nil)
        #expect(spyWindow.onDidResignKey == nil)
        #expect(workspaceCenter.removeObserverCount == 2)
        #expect(appCenter.removeObserverCount == 1)
        spyWindow.fireResignDuringOrderOut = false

        // Stale key event and redundant dismiss do nothing and never double-remove observers.
        capturedKeyClosure?(.chooseHighlighted)
        controller.dismiss()
        #expect(results == [.chosen(state.rows[1].id)])
        #expect(workspaceCenter.removeObserverCount == 2)
        #expect(appCenter.removeObserverCount == 1)

        // Posting notifications after session end does nothing (observers were torn down).
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(results == [.chosen(state.rows[1].id)])
        #expect(spyWindow.orderOutCount == 2)

        // 2. Mouse click through model.onChoose delivers .chosen and tears down.
        results.removeAll()
        #expect(controller.present(state) { results.append($0) } == true)
        #expect(makeCount == 1) // Reuses existing window.
        spyWindow.lastModel?.onChoose?(state.rows[2].id)
        #expect(results == [.chosen(state.rows[2].id)])
        #expect(spyWindow.orderOutCount == 3)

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

        // 7. Re-presenting replaces prior session (tearing down its observers) without firing old callback;
        //    external dismiss tears down observers and does not call onResult.
        var firstResults: [WorkflowSwitcherResult] = []
        var secondResults: [WorkflowSwitcherResult] = []
        let wsRemovalsBeforeRepresent = workspaceCenter.removeObserverCount
        let appRemovalsBeforeRepresent = appCenter.removeObserverCount
        #expect(controller.present(state) { firstResults.append($0) } == true)
        #expect(controller.present(state) { secondResults.append($0) } == true)
        #expect(workspaceCenter.removeObserverCount == wsRemovalsBeforeRepresent + 2)
        #expect(appCenter.removeObserverCount == appRemovalsBeforeRepresent + 1)
        #expect(firstResults.isEmpty)
        let orderOutBeforeDismiss = spyWindow.orderOutCount
        controller.dismiss()
        #expect(workspaceCenter.removeObserverCount == wsRemovalsBeforeRepresent + 4)
        #expect(appCenter.removeObserverCount == appRemovalsBeforeRepresent + 2)
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(secondResults.isEmpty)
        #expect(spyWindow.orderOutCount == orderOutBeforeDismiss + 1)

        // 8. Screen loss (nil visibleScreenFrame) refuses presentation and orders out existing window.
        screenFrame = nil
        let orderOutBeforeScreenLoss = spyWindow.orderOutCount
        #expect(controller.present(state) { results.append($0) } == false)
        #expect(results.isEmpty)
        #expect(spyWindow.orderOutCount == orderOutBeforeScreenLoss + 1)
    }

    @Test func prewarmingBuildsTheCueUnseenAndTheFirstRecordingReusesIt() throws {
        let screen = NSRect(x: 100, y: 50, width: 1440, height: 900)
        var panels: [OffscreenRecordingCuePanel] = []
        var controlPanelCount = 0
        let controller = RecordingCueController(
            visibleScreenFrame: { screen },
            makeParentPanel: { model in
                let panel = OffscreenRecordingCuePanel(
                    contentRect: NSRect(origin: .zero, size: RecordingCueLayout.parentPanelSize),
                    ignoresMouseEvents: true
                )
                panel.contentView = NSHostingView(rootView: RecordingCueView(model: model))
                panels.append(panel)
                return panel
            },
            makeControlPanel: { _, frame in
                controlPanelCount += 1
                return OffscreenRecordingCuePanel(contentRect: frame, ignoresMouseEvents: false)
            }
        )
        defer { controller.apply(.hidden) }

        controller.prewarm()
        controller.prewarm()
        let panel = try #require(panels.first)
        #expect(panels.count == 1)
        #expect(panel.isVisible == false)
        #expect(panel.alphaValue == 0)
        #expect(panel.isKeyWindow == false)
        #expect(controller.model.phase == .hidden)

        controller.apply(.recording(caption: nil))
        #expect(panels.count == 1)
        #expect(panel.isVisible)
        #expect(controlPanelCount == 0)

        // Nothing to build once it exists, whether or not it is showing.
        controller.prewarm()
        #expect(panels.count == 1)
        #expect(panel.isVisible)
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
        #expect(parent.windowNumber > 0)
        #expect(parent.lastSetFrameDisplay == true)
        #expect(parent.frame.origin == NSPoint(
            x: screen.midX - RecordingCueLayout.parentPanelSize.width / 2,
            y: screen.minY + RecordingCueLayout.bottomMargin
        ))
        #expect(parent.canBecomeKey == false)
        #expect(parent.canBecomeMain == false)
        #expect(parent.isOpaque == false)
        #expect(parent.backgroundColor == .clear)
        #expect(parent.hasShadow == false)
        #expect(parent.isMovable == false)
        #expect(parent.ignoresMouseEvents == true)
        #expect(parent.becomesKeyOnlyIfNeeded == false)
        #expect(parent.level == .statusBar)
        #expect(parent.hidesOnDeactivate == false)
        #expect(parent.isReleasedWhenClosed == false)
        #expect(parent.animationBehavior == .none)
        #expect(parent.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])
        #expect(controller.isPointerOverInteractiveControl() == false)

        // Zero-sized SwiftUI slot updates are ignored; non-zero update before interaction is stored without creating child.
        controller.updateControlSlotRect(CGRect(x: 20, y: 20, width: 0, height: 22))
        controller.updateControlSlotRect(CGRect(x: 20, y: 20, width: 52, height: 0))
        #expect(childCreated == 0)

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
        #expect(model.controls == .finishAndCancel)
        let child = try #require(childRef)
        #expect(child.windowNumber > 0)
        #expect(child.lastSetFrameDisplay == true)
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
        child.ignoresMouseEvents = true
        #expect(controller.isPointerOverInteractiveControl() == false)
        child.ignoresMouseEvents = false
        pointer = NSPoint(x: child.frame.minX - 5, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == false)

        // 3. Measured SwiftUI control slot rect via model callback updates child window position accurately
        //    and deduplicates equal rects.
        let swiftUISlot = CGRect(x: 280, y: 60, width: 52, height: 22)
        let setFrameBeforeSlot = child.setFrameCount
        model.onControlSlotRectChanged?(swiftUISlot)
        #expect(child.setFrameCount == setFrameBeforeSlot + 1)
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
        // Duplicate equal rect does not re-sync frame.
        model.onControlSlotRectChanged?(swiftUISlot)
        #expect(child.setFrameCount == setFrameBeforeSlot + 1)

        // 4. Transition .finishAndCancel -> .cancelOnly shrinks child window to rightmost Cancel button ONLY
        //    so Finish region becomes click-through immediately and Cancel stays at exact same maxX!
        let cancelMaxXBefore = child.frame.maxX
        let cancelOnly = RecordingCueInteraction(
            runID: runID,
            controls: .cancelOnly,
            onPressBegan: {},
            onAction: { _ in }
        )
        controller.setInteraction(cancelOnly)
        #expect(childCreated == 1)
        #expect(model.controls == .cancelOnly)
        #expect(child.frame.width == RecordingCueLayout.buttonSize)
        #expect(child.frame.maxX == cancelMaxXBefore)
        // Pointer over former Finish spot is now outside child window -> false!
        pointer = NSPoint(x: expectedFullFrame.minX + 4, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == false)
        // Pointer over Cancel spot is inside -> true!
        pointer = NSPoint(x: child.frame.midX, y: child.frame.midY)
        #expect(controller.isPointerOverInteractiveControl() == true)

        // Passing controls == .none detaches immediately and clears activeInteraction.
        let noneInteraction = RecordingCueInteraction(runID: runID, controls: .none, onPressBegan: {}, onAction: { _ in })
        controller.setInteraction(noneInteraction)
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)
        #expect(model.interaction == nil)
        // Slot rect update while interaction is nil stores rect without resurrecting child!
        let preStoredSlot = CGRect(x: 260, y: 58, width: 52, height: 22)
        controller.updateControlSlotRect(preStoredSlot)
        #expect(child.isVisible == false)
        // Re-enabling interaction immediately uses that stored slot rect and restores ignoresMouseEvents = false.
        controller.setInteraction(finishAndCancel)
        #expect(child.isVisible == true)
        #expect(child.ignoresMouseEvents == false)
        let preStoredAppKit = RecordingCueLayout.appKitRect(
            fromSwiftUIRect: preStoredSlot,
            parentHeight: RecordingCueLayout.parentPanelSize.height
        )
        #expect(child.frame.origin == NSPoint(x: parent.frame.minX + preStoredAppKit.minX, y: parent.frame.minY + preStoredAppKit.minY))

        // 5. Synchronous revocation on .success clears activeInteraction, measuredSlot, and detaches immediately!
        controller.apply(.success)
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)
        #expect(model.interaction == nil)
        #expect(controller.isPointerOverInteractiveControl() == false)
        // Late geometry update after .success must NOT resurrect child!
        controller.updateControlSlotRect(CGRect(x: 240, y: 56, width: 52, height: 22))
        #expect(child.isVisible == false)

        // Setting interaction during .success is ignored cleanly.
        controller.setInteraction(finishAndCancel)
        #expect(child.isVisible == false)
        #expect(model.interaction == nil)

        // Verify measured slot was reset on .success by moving to .processing -> .error -> .recording -> .hidden.
        controller.apply(.processing)
        controller.updateControlSlotRect(CGRect(x: 290, y: 55, width: 52, height: 22))
        controller.setInteraction(cancelOnly)
        #expect(child.isVisible == true)
        #expect(child.ignoresMouseEvents == false)

        // .error revokes synchronously, clears activeInteraction and measuredControlSlotRect!
        controller.apply(.error("Failed"))
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)
        controller.updateControlSlotRect(CGRect(x: 245, y: 55, width: 52, height: 22))
        #expect(child.isVisible == false)
        controller.setInteraction(cancelOnly)
        #expect(child.isVisible == false)

        // Entering .processing after .error with no new slot uses default slot (proves .error cleared measuredControlSlotRect).
        controller.apply(.processing)
        controller.setInteraction(cancelOnly)
        let defaultCancelFrame = try #require(RecordingCueLayout.controlWindowFrame(
            parentFrame: parent.frame,
            controls: .cancelOnly,
            slotRectInParent: nil
        ))
        // Note: updateControlSlotRect above during .error stored (245, 55); let's check .recording resets measuredControlSlotRect!
        controller.apply(.recording(caption: nil))
        controller.setInteraction(finishAndCancel)
        #expect(child.frame == expectedFullFrame)

        // Set custom slot during .recording, then apply .hidden -> revokes synchronously and clears both activeInteraction & measuredSlot!
        controller.updateControlSlotRect(CGRect(x: 270, y: 54, width: 52, height: 22))
        controller.apply(.hidden)
        #expect(child.ignoresMouseEvents == true)
        #expect(child.isVisible == false)
        #expect(parent.attachedChildren.isEmpty)
        controller.updateControlSlotRect(CGRect(x: 275, y: 54, width: 52, height: 22))
        #expect(child.isVisible == false)

        // Check .hidden cleared measuredSlot (before any post-.hidden update) and .success cleared measuredSlot cleanly.
        controller.apply(.recording(caption: nil))
        controller.updateControlSlotRect(CGRect(x: 270, y: 54, width: 52, height: 22))
        controller.apply(.hidden)
        controller.apply(.processing)
        controller.setInteraction(cancelOnly)
        #expect(child.frame == defaultCancelFrame)

        controller.updateControlSlotRect(CGRect(x: 270, y: 54, width: 52, height: 22))
        controller.apply(.success)
        controller.apply(.processing)
        controller.setInteraction(cancelOnly)
        #expect(child.frame == defaultCancelFrame)

        controller.updateControlSlotRect(CGRect(x: 270, y: 54, width: 52, height: 22))
        controller.apply(.error("Boom"))
        controller.apply(.processing)
        controller.setInteraction(cancelOnly)
        #expect(child.frame == defaultCancelFrame)

        controller.apply(.hidden)

        // Default panel factories produce properly configured non-activating panels offscreen.
        let defaultParent = RecordingCueController.defaultParentPanel(model: model)
        #expect(defaultParent.windowNumber > 0)
        #expect(defaultParent.ignoresMouseEvents == true)
        #expect(defaultParent.canBecomeKey == false)
        #expect(defaultParent.contentView != nil)
        #expect(defaultParent.contentView?.autoresizingMask == [.width, .height])

        let defaultChild = RecordingCueController.defaultControlPanel(model: model, frame: expectedFullFrame)
        #expect(defaultChild.windowNumber > 0)
        #expect(defaultChild.ignoresMouseEvents == false)
        #expect(defaultChild.becomesKeyOnlyIfNeeded == true)
        #expect(defaultChild.canBecomeKey == false)
        #expect(defaultChild.contentView is FirstMouseHostingView<RecordingCueControlsOverlayView>)
        #expect(defaultChild.contentView?.autoresizingMask == [.width, .height])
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

        func bgAlpha(_ view: NSView) -> CGFloat? {
            view.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.alphaComponent }
        }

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
        #expect(bgAlpha(button) == 0.16)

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

        // Nil binding ignores mouse events; dragging without a pending press does not highlight.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 11, y: 11)))
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == false)
        #expect(pressBeganCount == 0)
        #expect(triggeredActions.isEmpty)

        // Configure Finish binding: resting alpha is 0.24; press -> 0.38; inside release fires once and resets -> 0.24.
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
        #expect(bgAlpha(button) == 0.24)

        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(pressBeganCount == 1)
        #expect(button.isHighlighted == true)
        #expect(bgAlpha(button) == 0.38)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == false)
        #expect(bgAlpha(button) == 0.24)
        #expect(triggeredActions == [.finish])
        // Second mouseUp without a new mouseDown must not fire again.
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish])

        // Drag outside + release outside cancels without firing action.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(pressBeganCount == 2)
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 50, y: 50)))
        #expect(button.isHighlighted == false)
        #expect(bgAlpha(button) == 0.24)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 50, y: 50)))
        #expect(triggeredActions == [.finish])

        // Drag outside then back inside + release fires action.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 50, y: 50)))
        #expect(button.isHighlighted == false)
        button.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == true)
        #expect(bgAlpha(button) == 0.38)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish])

        // Mid-press configure with SAME (runID, action) preserves pending press and highlight.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.configure(binding: finishBinding, symbolName: "checkmark", accessibilityLabel: "Finish", toolTip: "Finish")
        #expect(button.isHighlighted == true)
        #expect(bgAlpha(button) == 0.38)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish, .finish])

        // Mid-press configure with DIFFERENT runID (same action) invalidates pending press.
        let otherRunFinish = FirstMouseButton.Binding(
            runID: UUID(),
            action: .finish,
            onPressBegan: { pressBeganCount += 1 },
            onAction: { triggeredActions.append($0) }
        )
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.configure(binding: otherRunFinish, symbolName: "checkmark", accessibilityLabel: "Finish", toolTip: "Finish")
        #expect(button.isHighlighted == false)
        #expect(bgAlpha(button) == 0.24)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish, .finish])

        // Mid-press configure with SAME runID (different action: Cancel) invalidates pending press and sets Cancel alpha 0.16.
        let cancelBinding = FirstMouseButton.Binding(
            runID: otherRunFinish.runID,
            action: .cancel,
            onPressBegan: { pressBeganCount += 1 },
            onAction: { triggeredActions.append($0) }
        )
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        button.configure(binding: cancelBinding, symbolName: "xmark", accessibilityLabel: "Cancel", toolTip: "Cancel")
        #expect(button.isHighlighted == false)
        #expect(bgAlpha(button) == 0.16)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish, .finish])

        // Mid-press invalidation with nil binding clears pending press so mouseUp is inert.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, at: NSPoint(x: 11, y: 11)))
        #expect(button.isHighlighted == true)
        button.configure(binding: nil, symbolName: "checkmark", accessibilityLabel: "Finish", toolTip: "Finish")
        #expect(button.isHighlighted == false)
        button.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: 11, y: 11)))
        #expect(triggeredActions == [.finish, .finish, .finish])

        // RecordingCueModel.triggerAccessibilityAction respects controls policy.
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .cancelOnly,
            onPressBegan: {},
            onAction: { triggeredActions.append($0) }
        )
        model.triggerAccessibilityAction(.finish)
        #expect(triggeredActions == [.finish, .finish, .finish])
        model.triggerAccessibilityAction(.cancel)
        #expect(triggeredActions == [.finish, .finish, .finish, .cancel])
        model.interaction = RecordingCueInteraction(
            runID: runID,
            controls: .finishAndCancel,
            onPressBegan: {},
            onAction: { triggeredActions.append($0) }
        )
        model.triggerAccessibilityAction(.finish)
        #expect(triggeredActions == [.finish, .finish, .finish, .cancel, .finish])
    }
}

@MainActor
private final class OffscreenRecordingCuePanel: RecordingCuePanel {
    private(set) var attachedChildren: [NSWindow] = []
    private(set) var setFrameCount = 0
    private(set) var lastSetFrameDisplay: Bool?
    private weak var fakeParent: NSWindow?
    private var orderedVisible = false

    override var isVisible: Bool { orderedVisible }
    override var parent: NSWindow? {
        get { fakeParent }
        set { fakeParent = newValue }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        setFrameCount += 1
        lastSetFrameDisplay = flag
        super.setFrame(frameRect, display: flag)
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

private final class CountingNotificationCenter: NotificationCenter, @unchecked Sendable {
    private(set) var removeObserverCount = 0

    override func removeObserver(_ observer: Any) {
        removeObserverCount += 1
        super.removeObserver(observer)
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
    private(set) var lastSetFrameDisplay: Bool?

    func updateContent(model: WorkflowSwitcherModel) {
        lastModel = model
    }

    func setFrame(_ frameRect: NSRect, display flag: Bool) {
        frame = frameRect
        lastSetFrameDisplay = flag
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
