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
