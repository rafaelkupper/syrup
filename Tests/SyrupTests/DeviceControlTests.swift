import AudioToolbox
import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import Syrup

struct DeviceControlTests {
    @Test func inputVolumeReadsMainElementAndWritesInInputScopeOnly() throws {
        let hw = FakeAudioHardware()
        hw.registerDevice(uid: "mic-main", id: 10)
        hw.setFloat32Property(
            object: 10,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeInput,
            element: kAudioObjectPropertyElementMain,
            value: 0.4,
            settable: true
        )
        // Per-channel property also exists, but main element wins when settable.
        hw.setStreamChannels(object: 10, scope: kAudioDevicePropertyScopeInput, byteSize: 32, count: 2)
        hw.setFloat32Property(
            object: 10,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeInput,
            element: 1,
            value: 0.9,
            settable: true
        )

        let controller = CoreAudioInputVolumeController(hardware: hw)
        let read = try controller.volume(for: "mic-main")
        #expect(read == InputVolume(deviceUID: "mic-main", channels: [0: 0.4]))

        try controller.setVolume(InputVolume(deviceUID: "mic-main", channels: [0: 1.0]))
        #expect(try controller.volume(for: "mic-main") == InputVolume(deviceUID: "mic-main", channels: [0: 1.0]))
        #expect(hw.observedScopes.contains(kAudioDevicePropertyScopeOutput) == false)
    }

    @Test func inputVolumeFallsBackToSettableChannelsSkipsReadOnlyAndWritesAscending() throws {
        let hw = FakeAudioHardware()
        hw.registerDevice(uid: "mic-multi", id: 20)
        // Main volume exists but is NOT settable.
        hw.setFloat32Property(
            object: 20,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeInput,
            element: kAudioObjectPropertyElementMain,
            value: 0.5,
            settable: false
        )
        hw.setStreamChannels(object: 20, scope: kAudioDevicePropertyScopeInput, byteSize: 48, count: 3)
        hw.setFloat32Property(object: 20, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 1, value: 0.25, settable: true)
        hw.setFloat32Property(object: 20, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 2, value: 0.5, settable: false)
        hw.setFloat32Property(object: 20, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 3, value: 0.75, settable: true)

        let controller = CoreAudioInputVolumeController(hardware: hw)
        let read = try controller.volume(for: "mic-multi")
        #expect(read == InputVolume(deviceUID: "mic-multi", channels: [1: 0.25, 3: 0.75]))

        try controller.setVolume(InputVolume(deviceUID: "mic-multi", channels: [3: 0.9, 1: 0.8]))
        #expect(hw.floatWriteElements == [1, 3])
        #expect(try controller.volume(for: "mic-multi") == InputVolume(deviceUID: "mic-multi", channels: [1: 0.8, 3: 0.9]))
        #expect(hw.observedScopes.contains(kAudioDevicePropertyScopeOutput) == false)
    }

    @Test func inputVolumeHandlesUnknownDeviceZeroChannelsAndNoSettableElements() throws {
        let hw = FakeAudioHardware()
        let controller = CoreAudioInputVolumeController(hardware: hw)

        // Unknown UID -> nil on read, no-op on write.
        #expect(try controller.volume(for: "missing") == nil)
        try controller.setVolume(InputVolume(deviceUID: "missing", channels: [0: 1.0]))
        #expect(hw.floatWriteElements.isEmpty)

        // Zero stream config size -> nil (even if channel properties exist behind the stream config).
        hw.registerDevice(uid: "zero-size", id: 21)
        hw.setStreamChannels(object: 21, scope: kAudioDevicePropertyScopeInput, byteSize: 0, count: 2)
        hw.setFloat32Property(object: 21, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 1, value: 0.5, settable: true)
        #expect(try controller.volume(for: "zero-size") == nil)

        // Zero channels -> nil.
        hw.registerDevice(uid: "zero-ch", id: 22)
        hw.setStreamChannels(object: 22, scope: kAudioDevicePropertyScopeInput, byteSize: 32, count: 0)
        #expect(try controller.volume(for: "zero-ch") == nil)

        // Non-zero channels, none settable -> nil.
        hw.registerDevice(uid: "fixed-gain", id: 23)
        hw.setStreamChannels(object: 23, scope: kAudioDevicePropertyScopeInput, byteSize: 32, count: 2)
        #expect(try controller.volume(for: "fixed-gain") == nil)
    }

    @Test func inputVolumeMapsEveryHALErrorAndStopsOnFirstWriteFailure() {
        let hw = FakeAudioHardware()
        let controller = CoreAudioInputVolumeController(hardware: hw)

        hw.deviceForUIDStatus = -101
        expectReadFailed(-101) { _ = try controller.volume(for: "any") }
        expectReadFailed(-101) { try controller.setVolume(InputVolume(deviceUID: "any", channels: [0: 1.0])) }
        hw.deviceForUIDStatus = noErr

        hw.registerDevice(uid: "err-dev", id: 30)
        hw.setFloat32Property(
            object: 30,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeInput,
            element: 0,
            value: 0.5,
            settable: true
        )
        hw.isSettableStatus = -102
        expectReadFailed(-102) { _ = try controller.volume(for: "err-dev") }
        hw.isSettableStatus = noErr

        hw.floatReadStatus = -103
        expectReadFailed(-103) { _ = try controller.volume(for: "err-dev") }
        hw.floatReadStatus = noErr

        // Stream config size & count errors when main is not settable.
        hw.registerDevice(uid: "err-stream", id: 31)
        hw.dataSizeStatus = -104
        expectReadFailed(-104) { _ = try controller.volume(for: "err-stream") }
        hw.dataSizeStatus = noErr

        hw.setStreamChannels(object: 31, scope: kAudioDevicePropertyScopeInput, byteSize: 32, count: 2)
        hw.streamCountStatus = -105
        expectReadFailed(-105) { _ = try controller.volume(for: "err-stream") }
        hw.streamCountStatus = noErr

        // Write failure stops immediately at first failing element.
        hw.registerDevice(uid: "err-write", id: 32)
        hw.setStreamChannels(object: 32, scope: kAudioDevicePropertyScopeInput, byteSize: 32, count: 2)
        hw.setFloat32Property(object: 32, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 1, value: 0.2, settable: true)
        hw.setFloat32Property(object: 32, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: 2, value: 0.3, settable: true)
        hw.floatWriteFailStatus = -106
        expectWriteFailed(-106) {
            try controller.setVolume(InputVolume(deviceUID: "err-write", channels: [2: 1.0, 1: 1.0]))
        }
        #expect(hw.floatWriteElements == [1])
    }

    @Test func outputMuteReadsMainOrChannelsMapsZeroOneAndWritesAscending() throws {
        let hw = FakeAudioHardware()
        hw.registerDevice(uid: "speakers", id: 40)
        hw.setDefaultOutput(device: 40, uid: "speakers")
        hw.setUInt32Property(
            object: 40,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput,
            element: 0,
            value: 0,
            settable: true
        )

        let controller = CoreAudioOutputMuteController(hardware: hw)
        #expect(try controller.defaultOutputMute() == OutputMute(deviceUID: "speakers", elements: [0: false]))
        try controller.setMute(OutputMute(deviceUID: "speakers", elements: [0: true]))
        #expect(hw.uint32Writes == [.init(element: 0, value: 1)])
        #expect(try controller.mute(for: "speakers") == OutputMute(deviceUID: "speakers", elements: [0: true]))
        try controller.setMute(OutputMute(deviceUID: "speakers", elements: [0: false]))
        #expect(hw.uint32Writes == [.init(element: 0, value: 1), .init(element: 0, value: 0)])
        #expect(try controller.mute(for: "speakers") == OutputMute(deviceUID: "speakers", elements: [0: false]))

        // Per-channel mute when element 0 is not settable.
        hw.registerDevice(uid: "dac", id: 41)
        hw.setDefaultOutput(device: 41, uid: "dac")
        hw.setStreamChannels(object: 41, scope: kAudioDevicePropertyScopeOutput, byteSize: 32, count: 2)
        hw.setUInt32Property(object: 41, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: 1, value: 2, settable: true)
        hw.setUInt32Property(object: 41, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: 2, value: 0, settable: true)
        #expect(try controller.defaultOutputMute() == OutputMute(deviceUID: "dac", elements: [1: true, 2: false]))

        hw.clearWriteHistory()
        try controller.setMute(OutputMute(deviceUID: "dac", elements: [2: true, 1: false]))
        #expect(hw.uint32Writes == [.init(element: 1, value: 0), .init(element: 2, value: 1)])
        #expect(hw.observedScopes.contains(kAudioDevicePropertyScopeInput) == false)
    }

    @Test func outputMuteHandlesMissingDevicesEmptyUIDNoControlAndAllHALErrorCodes() throws {
        let hw = FakeAudioHardware()
        let controller = CoreAudioOutputMuteController(hardware: hw)

        // Default output unknown -> nil.
        hw.setDefaultOutput(device: AudioDeviceID(kAudioObjectUnknown), uid: nil)
        #expect(try controller.defaultOutputMute() == nil)

        // Default output with nil or empty UID -> nil.
        hw.setDefaultOutput(device: 50, uid: nil)
        #expect(try controller.defaultOutputMute() == nil)
        hw.setDefaultOutput(device: 50, uid: "")
        #expect(try controller.defaultOutputMute() == nil)

        // Default output with no settable mute control -> nil.
        hw.registerDevice(uid: "hdmi", id: 51)
        hw.setDefaultOutput(device: 51, uid: "hdmi")
        hw.setStreamChannels(object: 51, scope: kAudioDevicePropertyScopeOutput, byteSize: 32, count: 2)
        #expect(try controller.defaultOutputMute() == nil)

        // Unknown device on mute(for:) / setMute -> nil / no-op.
        #expect(try controller.mute(for: "gone") == nil)
        try controller.setMute(OutputMute(deviceUID: "gone", elements: [0: true]))
        #expect(hw.uint32Writes.isEmpty)

        // Error mapping on default device lookup, UID lookup, read, and write.
        hw.uint32ReadStatus = -201
        expectReadFailed(-201) { _ = try controller.defaultOutputMute() }
        hw.uint32ReadStatus = noErr

        hw.stringReadStatus = -202
        expectReadFailed(-202) { _ = try controller.defaultOutputMute() }
        hw.stringReadStatus = noErr

        hw.setUInt32Property(object: 51, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: 0, value: 0, settable: true)
        hw.uint32ReadFailForNonSystem = -203
        expectReadFailed(-203) { _ = try controller.defaultOutputMute() }
        expectReadFailed(-203) { _ = try controller.mute(for: "hdmi") }
        hw.uint32ReadFailForNonSystem = noErr

        hw.uint32WriteFailStatus = -204
        hw.clearWriteHistory()
        expectWriteFailed(-204) {
            try controller.setMute(OutputMute(deviceUID: "hdmi", elements: [2: true, 1: true]))
        }
        #expect(hw.uint32Writes == [.init(element: 1, value: 1)])
    }

    private func expectReadFailed(_ expected: OSStatus, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected OutputVolumeError.readFailed(\(expected))")
        } catch OutputVolumeError.readFailed(let code) {
            #expect(code == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func expectWriteFailed(_ expected: OSStatus, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected OutputVolumeError.writeFailed(\(expected))")
        } catch OutputVolumeError.writeFailed(let code) {
            #expect(code == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

private final class FakeAudioHardware: AudioHardwareAccessing {
    struct PropertyKey: Hashable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement
    }

    struct UInt32Write: Equatable, Sendable {
        let element: UInt32
        let value: UInt32
    }

    struct State {
        var uidToDevice: [String: AudioDeviceID] = [:]
        var strings: [PropertyKey: String] = [:]
        var floats: [PropertyKey: (value: Float32, settable: Bool)] = [:]
        var uints: [PropertyKey: (value: UInt32, settable: Bool)] = [:]
        var streamConfigs: [PropertyKey: (byteSize: UInt32, count: UInt32)] = [:]
        var observedScopes: Set<AudioObjectPropertyScope> = []
        var floatWriteElements: [UInt32] = []
        var uint32Writes: [UInt32Write] = []

        var deviceForUIDStatus: OSStatus = noErr
        var isSettableStatus: OSStatus = noErr
        var floatReadStatus: OSStatus = noErr
        var floatWriteFailStatus: OSStatus = noErr
        var uint32ReadStatus: OSStatus = noErr
        var uint32ReadFailForNonSystem: OSStatus = noErr
        var uint32WriteFailStatus: OSStatus = noErr
        var stringReadStatus: OSStatus = noErr
        var dataSizeStatus: OSStatus = noErr
        var streamCountStatus: OSStatus = noErr
    }

    private let state = Mutex(State())

    var observedScopes: Set<AudioObjectPropertyScope> { state.withLock { $0.observedScopes } }
    var floatWriteElements: [UInt32] { state.withLock { $0.floatWriteElements } }
    var uint32Writes: [UInt32Write] { state.withLock { $0.uint32Writes } }

    var deviceForUIDStatus: OSStatus {
        get { state.withLock { $0.deviceForUIDStatus } }
        set { state.withLock { $0.deviceForUIDStatus = newValue } }
    }
    var isSettableStatus: OSStatus {
        get { state.withLock { $0.isSettableStatus } }
        set { state.withLock { $0.isSettableStatus = newValue } }
    }
    var floatReadStatus: OSStatus {
        get { state.withLock { $0.floatReadStatus } }
        set { state.withLock { $0.floatReadStatus = newValue } }
    }
    var floatWriteFailStatus: OSStatus {
        get { state.withLock { $0.floatWriteFailStatus } }
        set { state.withLock { $0.floatWriteFailStatus = newValue } }
    }
    var uint32ReadStatus: OSStatus {
        get { state.withLock { $0.uint32ReadStatus } }
        set { state.withLock { $0.uint32ReadStatus = newValue } }
    }
    var uint32ReadFailForNonSystem: OSStatus {
        get { state.withLock { $0.uint32ReadFailForNonSystem } }
        set { state.withLock { $0.uint32ReadFailForNonSystem = newValue } }
    }
    var uint32WriteFailStatus: OSStatus {
        get { state.withLock { $0.uint32WriteFailStatus } }
        set { state.withLock { $0.uint32WriteFailStatus = newValue } }
    }
    var stringReadStatus: OSStatus {
        get { state.withLock { $0.stringReadStatus } }
        set { state.withLock { $0.stringReadStatus = newValue } }
    }
    var dataSizeStatus: OSStatus {
        get { state.withLock { $0.dataSizeStatus } }
        set { state.withLock { $0.dataSizeStatus = newValue } }
    }
    var streamCountStatus: OSStatus {
        get { state.withLock { $0.streamCountStatus } }
        set { state.withLock { $0.streamCountStatus = newValue } }
    }

    func registerDevice(uid: String, id: AudioDeviceID) {
        state.withLock { $0.uidToDevice[uid] = id }
    }

    func setDefaultOutput(device: AudioDeviceID, uid: String?) {
        state.withLock { s in
            let defaultKey = PropertyKey(
                object: AudioObjectID(kAudioObjectSystemObject),
                selector: kAudioHardwarePropertyDefaultOutputDevice,
                scope: kAudioObjectPropertyScopeGlobal,
                element: kAudioObjectPropertyElementMain
            )
            s.uints[defaultKey] = (device, false)
            let uidKey = PropertyKey(
                object: device,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal,
                element: kAudioObjectPropertyElementMain
            )
            s.strings[uidKey] = uid
        }
    }

    func setFloat32Property(
        object: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement,
        value: Float32,
        settable: Bool
    ) {
        state.withLock {
            $0.floats[PropertyKey(object: object, selector: selector, scope: scope, element: element)] = (value, settable)
        }
    }

    func setUInt32Property(
        object: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement,
        value: UInt32,
        settable: Bool
    ) {
        state.withLock {
            $0.uints[PropertyKey(object: object, selector: selector, scope: scope, element: element)] = (value, settable)
        }
    }

    func setStreamChannels(
        object: AudioObjectID,
        scope: AudioObjectPropertyScope,
        byteSize: UInt32,
        count: UInt32
    ) {
        state.withLock {
            $0.streamConfigs[PropertyKey(
                object: object,
                selector: kAudioDevicePropertyStreamConfiguration,
                scope: scope,
                element: kAudioObjectPropertyElementMain
            )] = (byteSize, count)
        }
    }

    func clearWriteHistory() {
        state.withLock {
            $0.floatWriteElements.removeAll()
            $0.uint32Writes.removeAll()
        }
    }

    func hasProperty(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return s.floats[key] != nil || s.uints[key] != nil || s.strings[key] != nil || s.streamConfigs[key] != nil
        }
    }

    func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, settable: Bool) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.isSettableStatus != noErr { return (s.isSettableStatus, false) }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            if let prop = s.floats[key] { return (noErr, prop.settable) }
            if let prop = s.uints[key] { return (noErr, prop.settable) }
            return (noErr, false)
        }
    }

    func float32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: Float32) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.floatReadStatus != noErr { return (s.floatReadStatus, 0) }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return (noErr, s.floats[key]?.value ?? 0)
        }
    }

    func setFloat32(_ value: Float32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            s.floatWriteElements.append(address.mElement)
            if s.floatWriteFailStatus != noErr { return s.floatWriteFailStatus }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            let wasSettable = s.floats[key]?.settable ?? true
            s.floats[key] = (value, wasSettable)
            return noErr
        }
    }

    func uint32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: UInt32) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.uint32ReadStatus != noErr { return (s.uint32ReadStatus, 0) }
            if object != AudioObjectID(kAudioObjectSystemObject), s.uint32ReadFailForNonSystem != noErr {
                return (s.uint32ReadFailForNonSystem, 0)
            }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return (noErr, s.uints[key]?.value ?? 0)
        }
    }

    func setUInt32(_ value: UInt32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            s.uint32Writes.append(UInt32Write(element: address.mElement, value: value))
            if s.uint32WriteFailStatus != noErr { return s.uint32WriteFailStatus }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            let wasSettable = s.uints[key]?.settable ?? true
            s.uints[key] = (value, wasSettable)
            return noErr
        }
    }

    func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: String?) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.stringReadStatus != noErr { return (s.stringReadStatus, nil) }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return (noErr, s.strings[key])
        }
    }

    func device(forUID uid: String) -> (status: OSStatus, device: AudioDeviceID) {
        state.withLock { s in
            if s.deviceForUIDStatus != noErr { return (s.deviceForUIDStatus, AudioDeviceID(kAudioObjectUnknown)) }
            return (noErr, s.uidToDevice[uid] ?? AudioDeviceID(kAudioObjectUnknown))
        }
    }

    func propertyDataSize(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, size: UInt32) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.dataSizeStatus != noErr { return (s.dataSizeStatus, 0) }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return (noErr, s.streamConfigs[key]?.byteSize ?? 0)
        }
    }

    func streamChannelCount(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, byteSize: UInt32) -> (status: OSStatus, count: UInt32) {
        state.withLock { s in
            s.observedScopes.insert(address.mScope)
            if s.streamCountStatus != noErr { return (s.streamCountStatus, 0) }
            let key = PropertyKey(object: object, selector: address.mSelector, scope: address.mScope, element: address.mElement)
            return (noErr, s.streamConfigs[key]?.count ?? 0)
        }
    }
}
