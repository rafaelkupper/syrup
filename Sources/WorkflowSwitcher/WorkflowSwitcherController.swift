import AppKit
import SwiftUI

/// Layout geometry for the pre-recording keyboard workflow switcher panel.
enum WorkflowSwitcherLayout {
    static let panelWidth: CGFloat = 420
    static let headerHeight: CGFloat = 34
    static let rowHeight: CGFloat = 38
    static let rowSpacing: CGFloat = 2
    static let listVerticalPadding: CGFloat = 6
    static let maxVisibleRows = 9
    static let routeBannerHeight: CGFloat = 38
    static let footerHeight: CGFloat = 30
    static let dividerHeight: CGFloat = 1

    static func listHeight(rowCount: Int) -> CGFloat {
        let visibleRows = min(max(rowCount, 1), maxVisibleRows)
        let rowsHeight = CGFloat(visibleRows) * rowHeight
        let spacingHeight = CGFloat(max(visibleRows - 1, 0)) * rowSpacing
        return rowsHeight + spacingHeight + listVerticalPadding * 2
    }

    static func panelSize(for state: WorkflowSwitcherState) -> NSSize {
        var height = headerHeight
            + dividerHeight
            + listHeight(rowCount: state.rows.count)
            + dividerHeight
            + footerHeight
        if state.routeNote != nil {
            height += dividerHeight + routeBannerHeight
        }
        return NSSize(width: panelWidth, height: height)
    }

    static func panelFrame(for state: WorkflowSwitcherState, in visibleFrame: NSRect) -> NSRect {
        let size = panelSize(for: state)
        let originX = (visibleFrame.midX - size.width / 2).rounded()
        let rawY = (visibleFrame.minY + (visibleFrame.height - size.height) * 0.62).rounded()
        let clampedY = min(max(rawY, visibleFrame.minY), max(visibleFrame.minY, visibleFrame.maxY - size.height))
        return NSRect(origin: NSPoint(x: originX, y: clampedY), size: size)
    }
}

@MainActor
protocol WorkflowSwitcherPresenting: AnyObject {
    @discardableResult
    func present(
        _ state: WorkflowSwitcherState,
        onResult: @escaping @MainActor (WorkflowSwitcherResult) -> Void
    ) -> Bool
    func dismiss()
}

/// Window abstraction injected into `WorkflowSwitcherController` so tests can verify presentation,
/// key refusal, resign reentrancy, and observer teardown offscreen without ordering global panels.
@MainActor
protocol WorkflowSwitcherWindowing: AnyObject {
    var frame: NSRect { get }
    var onKeyEvent: ((WorkflowSwitcherKey) -> Void)? { get set }
    var onCancelOperation: (() -> Void)? { get set }
    var onDidResignKey: (() -> Void)? { get set }
    func updateContent(model: WorkflowSwitcherModel)
    func setFrame(_ frameRect: NSRect, display flag: Bool)
    func presentKeyWindow() -> Bool
    func orderOutWindow()
}

/// Non-activating borderless key panel that intercepts keyboard navigation directly and blocks
/// menu key equivalents (such as Command-Q) while open, without ever activating `NSApp`.
@MainActor
class WorkflowSwitcherPanel: NSPanel, WorkflowSwitcherWindowing {
    var onKeyEvent: ((WorkflowSwitcherKey) -> Void)?
    var onCancelOperation: (() -> Void)?
    var onDidResignKey: (() -> Void)?

    private final class DelegateProxy: NSObject, NSWindowDelegate {
        weak var owner: WorkflowSwitcherPanel?

        func windowDidResignKey(_ notification: Notification) {
            owner?.onDidResignKey?()
        }
    }

    private let delegateProxy = DelegateProxy()

    init(contentRect: NSRect = NSRect(x: 0, y: 0, width: WorkflowSwitcherLayout.panelWidth, height: 120)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        delegateProxy.owner = self
        delegate = delegateProxy
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let mapped = Self.mapKeyEvent(event)
            onKeyEvent?(mapped)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let mapped = Self.mapKeyEvent(event)
        if mapped != .ignored {
            onKeyEvent?(mapped)
        }
        // Swallow unhandled equivalents too so shortcuts like Command-Q never hit Syrup's hidden menu.
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }

    func updateContent(model: WorkflowSwitcherModel) {
        let hostingView = NSHostingView(rootView: WorkflowSwitcherView(model: model))
        hostingView.autoresizingMask = [.width, .height]
        contentView = hostingView
    }

    func presentKeyWindow() -> Bool {
        // Never activate NSApp: ordering front + making key on a non-activating panel keeps the user's editor active.
        orderFrontRegardless()
        makeKey()
        return isKeyWindow
    }

    func orderOutWindow() {
        orderOut(nil)
    }

    static func mapKeyEvent(_ event: NSEvent) -> WorkflowSwitcherKey {
        WorkflowSwitcherKeyMap.map(
            keyCode: event.keyCode,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: keyModifiers(from: event.modifierFlags),
            isRepeat: event.isARepeat
        )
    }

    static func keyModifiers(from flags: NSEvent.ModifierFlags) -> WorkflowSwitcherKeyModifiers {
        var result: WorkflowSwitcherKeyModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }
}

/// Presents the non-activating keyboard workflow switcher panel and manages its session observers.
@MainActor
final class WorkflowSwitcherController: WorkflowSwitcherPresenting {
    private let makeWindow: @MainActor () -> any WorkflowSwitcherWindowing
    private let visibleScreenFrame: @MainActor () -> NSRect?
    private let workspaceNotificationCenter: NotificationCenter
    private let appNotificationCenter: NotificationCenter

    private var window: (any WorkflowSwitcherWindowing)?
    private var model: WorkflowSwitcherModel?
    private var activeResultHandler: (@MainActor (WorkflowSwitcherResult) -> Void)?
    private var workspaceObserverTokens: [NSObjectProtocol] = []
    private var appObserverTokens: [NSObjectProtocol] = []

    init(
        makeWindow: @escaping @MainActor () -> any WorkflowSwitcherWindowing = { WorkflowSwitcherPanel() },
        visibleScreenFrame: @escaping @MainActor () -> NSRect? = WorkflowSwitcherController.defaultVisibleScreenFrame,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        appNotificationCenter: NotificationCenter = .default
    ) {
        self.makeWindow = makeWindow
        self.visibleScreenFrame = visibleScreenFrame
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.appNotificationCenter = appNotificationCenter
    }

    @discardableResult
    func present(
        _ state: WorkflowSwitcherState,
        onResult: @escaping @MainActor (WorkflowSwitcherResult) -> Void
    ) -> Bool {
        tearDownSession()
        guard let visibleFrame = visibleScreenFrame() else {
            window?.orderOutWindow()
            return false
        }

        let targetWindow = window ?? makeWindow()
        window = targetWindow

        let model = WorkflowSwitcherModel(state: state)
        self.model = model
        activeResultHandler = onResult

        model.onChoose = { [weak self] workflowID in
            self?.finish(with: .chosen(workflowID))
        }
        targetWindow.onKeyEvent = { [weak self] key in
            self?.handleKey(key)
        }
        targetWindow.onCancelOperation = { [weak self] in
            self?.finish(with: .dismissed)
        }
        targetWindow.onDidResignKey = { [weak self] in
            self?.finish(with: .dismissed)
        }

        let frame = WorkflowSwitcherLayout.panelFrame(for: state, in: visibleFrame)
        targetWindow.setFrame(frame, display: true)
        targetWindow.updateContent(model: model)
        installSessionObservers()

        guard targetWindow.presentKeyWindow() else {
            tearDownSession()
            targetWindow.orderOutWindow()
            return false
        }
        return true
    }

    func dismiss() {
        tearDownSession()
        window?.orderOutWindow()
    }

    private func handleKey(_ key: WorkflowSwitcherKey) {
        guard let model, activeResultHandler != nil else { return }
        switch model.state.reduce(key) {
        case .none, .highlight:
            break
        case .choose(let workflowID):
            finish(with: .chosen(workflowID))
        case .dismiss:
            finish(with: .dismissed)
        }
    }

    private func finish(with result: WorkflowSwitcherResult) {
        guard let handler = activeResultHandler else { return }
        tearDownSession()
        window?.orderOutWindow()
        handler(result)
    }

    private func installSessionObservers() {
        let activateToken = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(with: .dismissed)
            }
        }
        let spaceToken = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(with: .dismissed)
            }
        }
        workspaceObserverTokens = [activateToken, spaceToken]

        let screenToken = appNotificationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(with: .dismissed)
            }
        }
        appObserverTokens = [screenToken]
    }

    private func tearDownSession() {
        activeResultHandler = nil
        model?.onChoose = nil
        window?.onKeyEvent = nil
        window?.onCancelOperation = nil
        window?.onDidResignKey = nil
        for token in workspaceObserverTokens {
            workspaceNotificationCenter.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()
        for token in appObserverTokens {
            appNotificationCenter.removeObserver(token)
        }
        appObserverTokens.removeAll()
    }

    static func selectVisibleScreenFrame(
        mouseLocation: NSPoint,
        screens: [(frame: NSRect, visibleFrame: NSRect)],
        mainVisibleFrame: NSRect?
    ) -> NSRect? {
        screens.first(where: { $0.frame.contains(mouseLocation) })?.visibleFrame
            ?? mainVisibleFrame
            ?? screens.first?.visibleFrame
    }

    private static func defaultVisibleScreenFrame() -> NSRect? {
        selectVisibleScreenFrame(
            mouseLocation: NSEvent.mouseLocation,
            screens: NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) },
            mainVisibleFrame: NSScreen.main?.visibleFrame
        )
    }
}
