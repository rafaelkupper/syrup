import Carbon.HIToolbox
import CoreGraphics
import Foundation

struct ModifierTriggerDescriptor: Equatable, Sendable {
    let keyCode: CGKeyCode
    let otherFlags: CGEventFlags
    let oppositeKeyCode: CGKeyCode?
    let checksMouse: Bool
}

/// Pure hardware descriptor and `.hidSystemState` sampler for standalone modifier triggers.
/// Uses only zero-TCC `CGEventSource` state reads — never an event tap or global monitor.
enum ModifierTriggerHardware {
    static func descriptor(for trigger: ModifierTrigger) -> ModifierTriggerDescriptor? {
        switch trigger {
        case .off:
            nil
        case .fn:
            ModifierTriggerDescriptor(
                keyCode: CGKeyCode(kVK_Function),
                otherFlags: [.maskCommand, .maskControl, .maskAlternate, .maskShift],
                oppositeKeyCode: nil,
                checksMouse: false
            )
        case .rightCommand:
            ModifierTriggerDescriptor(
                keyCode: CGKeyCode(kVK_RightCommand),
                otherFlags: [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn],
                oppositeKeyCode: CGKeyCode(kVK_Command),
                checksMouse: true
            )
        case .rightOption:
            ModifierTriggerDescriptor(
                keyCode: CGKeyCode(kVK_RightOption),
                otherFlags: [.maskCommand, .maskControl, .maskShift, .maskSecondaryFn],
                oppositeKeyCode: CGKeyCode(kVK_Option),
                checksMouse: true
            )
        }
    }

    static func sample(
        for trigger: ModifierTrigger,
        isKeyDown: (CGKeyCode) -> Bool,
        flags: () -> CGEventFlags,
        isButtonDown: (CGMouseButton) -> Bool,
        secondsSince: (CGEventType) -> TimeInterval,
        uptime: () -> TimeInterval,
        ignoreLeftMouse: Bool = false
    ) -> FnKeySample {
        let time = uptime()
        guard let descriptor = descriptor(for: trigger) else {
            return FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: .infinity, time: time)
        }

        let targetDown = isKeyDown(descriptor.keyCode)
        let currentFlags = flags()
        let oppositeDown = descriptor.oppositeKeyCode.map(isKeyDown) ?? false
        let mouseDown = descriptor.checksMouse && (
            (ignoreLeftMouse == false && isButtonDown(.left))
                || isButtonDown(.right)
                || isButtonDown(.center)
        )
        let hasOtherModifiers = currentFlags.isDisjoint(with: descriptor.otherFlags) == false
            || oppositeDown
            || mouseDown

        var secondsSinceInterference = secondsSince(.keyDown)
        if descriptor.checksMouse {
            // Deliberately excludes .scrollWheel so trackpad momentum coasting never cancels dictation.
            if ignoreLeftMouse == false {
                secondsSinceInterference = min(secondsSinceInterference, secondsSince(.leftMouseDown))
            }
            secondsSinceInterference = min(
                secondsSinceInterference,
                secondsSince(.rightMouseDown),
                secondsSince(.otherMouseDown)
            )
        }

        return FnKeySample(
            isFnDown: targetDown,
            hasOtherModifiers: hasOtherModifiers,
            secondsSinceKeyDown: secondsSinceInterference,
            time: time
        )
    }

    nonisolated static func systemSample(
        for trigger: ModifierTrigger,
        ignoreLeftMouse: Bool = false
    ) -> FnKeySample {
        sample(
            for: trigger,
            isKeyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
            flags: { CGEventSource.flagsState(.hidSystemState) },
            isButtonDown: { CGEventSource.buttonState(.hidSystemState, button: $0) },
            secondsSince: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) },
            uptime: { ProcessInfo.processInfo.systemUptime },
            ignoreLeftMouse: ignoreLeftMouse
        )
    }

    nonisolated static func systemLeftMouseDownCount() -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
    }
}

/// Pure two-ordering left-click arbitrator for Right ⌘ / Right ⌥ holds over the interactive cue.
/// Excludes only left mouse button / left-down recency for a claimed or one-poll-deferred cue click,
/// while leaving keyboard chords, opposite modifiers, and right/center clicks untouched.
struct CueLeftClickArbitrator: Equatable {
    private var seededLeftDownCount: UInt32?
    private var claimedLeftDownCount: UInt32?
    private var deferredLeftDownCount: UInt32?

    mutating func seed(leftDownCount: UInt32) {
        seededLeftDownCount = leftDownCount
        claimedLeftDownCount = nil
        deferredLeftDownCount = nil
    }

    mutating func claimClick(leftDownCount: UInt32) {
        claimedLeftDownCount = leftDownCount
        deferredLeftDownCount = nil
        seededLeftDownCount = leftDownCount
    }

    mutating func shouldIgnoreLeftMouse(
        ownsCapturingRun: Bool,
        leftDownCount: UInt32,
        isPointerOverControl: () -> Bool
    ) -> Bool {
        guard ownsCapturingRun else {
            seededLeftDownCount = nil
            claimedLeftDownCount = nil
            deferredLeftDownCount = nil
            return false
        }

        if claimedLeftDownCount == leftDownCount {
            return true
        }
        claimedLeftDownCount = nil

        if deferredLeftDownCount == leftDownCount {
            deferredLeftDownCount = nil
            seededLeftDownCount = leftDownCount
            return false
        }
        deferredLeftDownCount = nil

        if seededLeftDownCount != leftDownCount, isPointerOverControl() {
            deferredLeftDownCount = leftDownCount
            return true
        }

        seededLeftDownCount = leftDownCount
        return false
    }
}

struct FnKeySample: Equatable {
    var isFnDown: Bool
    var hasOtherModifiers: Bool
    var secondsSinceKeyDown: TimeInterval
    var time: TimeInterval
}

enum FnKeyEvent: Equatable {
    case pressed
    /// Emitted once per clean press once held for at least `FnKeyGesture.maximumTap`.
    case holdQualified
    case released(heldFor: TimeInterval, completesDoubleTap: Bool = false)
    /// The modifier was used with another key or click, so it was not meant for Syrup.
    case combined
}

/// A standalone modifier key alone is a gesture. With any other key, modifier, or click it belongs
/// to macOS or the app in front.
struct FnKeyGesture {
    /// Longest press that counts as a tap. It matches the shortest hold `AppState` keeps as a dictation.
    static let maximumTap: TimeInterval = 0.3
    /// Longest gap from releasing the first tap to pressing the second.
    static let doubleTapWindow: TimeInterval = 0.35

    private enum Phase {
        case up
        case active(pressedAt: TimeInterval, followsTap: Bool, holdQualified: Bool)
        case ignoring
    }

    private var phase = Phase.up
    private var lastTapEndedAt: TimeInterval?
    private var previousUpTime: TimeInterval?

    /// Initializes the gesture from the physical key state when monitoring starts or switches triggers,
    /// so an already-held key never misfires a press.
    mutating func prime(isDown: Bool) {
        lastTapEndedAt = nil
        previousUpTime = nil
        phase = isDown ? .ignoring : .up
    }

    /// Suppresses an active or just-started modifier press when a registered Carbon shortcut claims it.
    mutating func suppressCurrentPress(isKeyDown: Bool) {
        lastTapEndedAt = nil
        switch phase {
        case .active:
            phase = .ignoring
        case .up:
            if isKeyDown {
                phase = .ignoring
            }
        case .ignoring:
            break
        }
    }

    mutating func advance(_ sample: FnKeySample) -> FnKeyEvent? {
        switch phase {
        case .up:
            guard sample.isFnDown else {
                previousUpTime = sample.time
                return nil
            }
            let followsTap = lastTapEndedAt.map { sample.time - $0 <= Self.doubleTapWindow } ?? false
            lastTapEndedAt = nil
            let priorWindow = previousUpTime.map { sample.time - $0 } ?? 0
            let recentKeyBeforeDown = priorWindow > 0 && sample.secondsSinceKeyDown <= priorWindow
            if sample.hasOtherModifiers || recentKeyBeforeDown {
                phase = .ignoring
                return nil
            }
            phase = .active(pressedAt: sample.time, followsTap: followsTap, holdQualified: false)
            return .pressed
        case .active(let pressedAt, let followsTap, let holdQualified):
            // Check combination before release so a chord + modifier release inside one 30 ms poll still combines.
            if sample.hasOtherModifiers || sample.secondsSinceKeyDown < sample.time - pressedAt {
                phase = sample.isFnDown ? .ignoring : .up
                previousUpTime = sample.time
                return .combined
            }
            guard sample.isFnDown else {
                phase = .up
                previousUpTime = sample.time
                let heldFor = sample.time - pressedAt
                let isTap = heldFor < Self.maximumTap
                let completesDoubleTap = followsTap && isTap
                lastTapEndedAt = isTap && completesDoubleTap == false ? sample.time : nil
                return .released(heldFor: heldFor, completesDoubleTap: completesDoubleTap)
            }
            if holdQualified == false, sample.time - pressedAt >= Self.maximumTap {
                phase = .active(pressedAt: pressedAt, followsTap: followsTap, holdQualified: true)
                return .holdQualified
            }
            return nil
        case .ignoring:
            if sample.isFnDown == false {
                phase = .up
                previousUpTime = sample.time
            }
            return nil
        }
    }
}

/// Reads the configured standalone modifier key by polling, and only while enabled and listening.
///
/// Carbon hotkeys, which every other Syrup shortcut uses, need a non-modifier key, so they cannot express
/// a modifier alone. An event tap or global key monitor could, but it would add a permission. These state reads need none.
@MainActor
final class FnKeyMonitor {
    private static let pollInterval: TimeInterval = 0.03

    var onEvent: ((FnKeyEvent) -> Void)?
    var shouldIgnoreLeftMouseForPoll: ((UInt32) -> Bool)?
    private(set) var targetTrigger: ModifierTrigger
    private let sampleProvider: (ModifierTrigger, Bool) -> FnKeySample
    private let leftMouseDownCountProvider: () -> UInt32
    private var gesture = FnKeyGesture()
    private var timer: Timer?

    var isRunning: Bool { timer != nil }

    convenience init(sample: @escaping () -> FnKeySample) {
        self.init(trigger: .fn, sample: { _, _ in sample() })
    }

    convenience init(
        trigger: ModifierTrigger = .fn,
        sample: @escaping (ModifierTrigger) -> FnKeySample
    ) {
        self.init(trigger: trigger, sample: { trigger, _ in sample(trigger) })
    }

    init(
        trigger: ModifierTrigger = .fn,
        sample: @escaping (ModifierTrigger, Bool) -> FnKeySample = ModifierTriggerHardware.systemSample(for:ignoreLeftMouse:),
        leftMouseDownCount: @escaping () -> UInt32 = ModifierTriggerHardware.systemLeftMouseDownCount
    ) {
        self.targetTrigger = trigger
        self.sampleProvider = sample
        self.leftMouseDownCountProvider = leftMouseDownCount
    }

    func setTargetTrigger(_ trigger: ModifierTrigger) {
        targetTrigger = trigger
    }

    func currentLeftMouseDownCount() -> UInt32 {
        leftMouseDownCountProvider()
    }

    func start() {
        guard timer == nil else { return }
        gesture = FnKeyGesture()
        gesture.prime(isDown: sampleProvider(targetTrigger, false).isFnDown)
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func suppressCurrentPress() {
        gesture.suppressCurrentPress(isKeyDown: sampleProvider(targetTrigger, false).isFnDown)
    }

    func poll() {
        let ignoreLeftMouse = shouldIgnoreLeftMouseForPoll?(leftMouseDownCountProvider()) ?? false
        if let event = gesture.advance(sampleProvider(targetTrigger, ignoreLeftMouse)) {
            onEvent?(event)
        }
    }

    nonisolated static func systemSample(for trigger: ModifierTrigger = .fn) -> FnKeySample {
        ModifierTriggerHardware.systemSample(for: trigger)
    }
}
