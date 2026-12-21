import Carbon.HIToolbox
import Foundation

@MainActor
protocol EscapeKeyMonitoring: AnyObject {
    var isRunning: Bool { get }
    func start(onPress: @escaping () -> Void)
    func stop()
}

/// Registers bare Escape as a scoped Carbon hotkey (zero TCC permissions) only while a run is
/// cancellable and no custom Cancel shortcut is bound. Unregistered immediately when idle, paused,
/// or replaced by a custom Cancel shortcut so Escape stays free for Vim, terminals, and other apps.
@MainActor
final class CarbonEscapeKeyMonitor: EscapeKeyMonitoring {
    private static let signature: OSType = 0x53595250 // "SYRP"
    private static let hotKeyIDValue: UInt32 = 1

    nonisolated(unsafe) private var eventHandler: EventHandlerRef?
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    private var onPress: (() -> Void)?
    private(set) var isRunning = false

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    func start(onPress: @escaping () -> Void) {
        self.onPress = onPress
        guard isRunning == false else { return }
        guard let dispatcher = GetEventDispatcherTarget() else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var installedHandler: EventHandlerRef?
        let handlerStatus = InstallEventHandler(
            dispatcher,
            carbonEscapeHotKeyCallback,
            1,
            &eventType,
            userData,
            &installedHandler
        )
        guard handlerStatus == noErr, let installedHandler else {
            return
        }

        var registeredHotKey: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            hotKeyID,
            dispatcher,
            0,
            &registeredHotKey
        )
        guard registerStatus == noErr, let registeredHotKey else {
            RemoveEventHandler(installedHandler)
            return
        }

        eventHandler = installedHandler
        hotKeyRef = registeredHotKey
        isRunning = true
    }

    func stop() {
        onPress = nil
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        isRunning = false
    }

    fileprivate func handleHotKey(signature: OSType, id: UInt32) -> OSStatus {
        guard signature == Self.signature,
              id == Self.hotKeyIDValue
        else {
            return OSStatus(eventNotHandledErr)
        }
        onPress?()
        return noErr
    }
}

private func carbonEscapeHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else {
        return OSStatus(eventNotHandledErr)
    }
    let signature = hotKeyID.signature
    let id = hotKeyID.id
    let monitor = Unmanaged<CarbonEscapeKeyMonitor>.fromOpaque(userData).takeUnretainedValue()
    return MainActor.assumeIsolated {
        monitor.handleHotKey(signature: signature, id: id)
    }
}
