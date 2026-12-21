import AudioToolbox
import CoreAudio
import Foundation

struct InputVolume: Equatable, Sendable {
    let deviceUID: String
    let channels: [UInt32: Float32]
}

protocol InputVolumeControlling: Sendable {
    /// Returns nil when the device is disconnected or has no settable input volume control.
    func volume(for deviceUID: String) throws -> InputVolume?
    func setVolume(_ volume: InputVolume) throws
}

typealias InputVolumeError = OutputVolumeError

struct OutputMute: Equatable, Sendable {
    let deviceUID: String
    let elements: [UInt32: Bool]
}

protocol OutputMuteControlling: Sendable {
    /// Returns nil when there is no default output device or it has no settable mute control.
    func defaultOutputMute() throws -> OutputMute?
    func mute(for deviceUID: String) throws -> OutputMute?
    func setMute(_ mute: OutputMute) throws
}

/// Shared CoreAudio element discovery and status-to-error translation for input volume and output mute.
struct DeviceControl: Sendable {
    let hardware: any AudioHardwareAccessing
    let scope: AudioObjectPropertyScope

    func defaultDevice(selector: AudioObjectPropertySelector) throws -> (device: AudioDeviceID, uid: String)? {
        let deviceAddress = address(selector, scope: kAudioObjectPropertyScopeGlobal)
        let deviceResult = hardware.uint32(AudioObjectID(kAudioObjectSystemObject), deviceAddress)
        guard deviceResult.status == noErr else { throw OutputVolumeError.readFailed(deviceResult.status) }
        guard deviceResult.value != kAudioObjectUnknown else { return nil }

        let uidAddress = address(kAudioDevicePropertyDeviceUID, scope: kAudioObjectPropertyScopeGlobal)
        let uidResult = hardware.string(deviceResult.value, uidAddress)
        guard uidResult.status == noErr else { throw OutputVolumeError.readFailed(uidResult.status) }
        guard let uid = uidResult.value, uid.isEmpty == false else { return nil }
        return (deviceResult.value, uid)
    }

    func deviceID(for uid: String) throws -> AudioDeviceID? {
        let result = hardware.device(forUID: uid)
        guard result.status == noErr else { throw OutputVolumeError.readFailed(result.status) }
        return result.device == kAudioObjectUnknown ? nil : result.device
    }

    func settableElements(
        on device: AudioDeviceID,
        mainSelector: AudioObjectPropertySelector,
        channelSelector: AudioObjectPropertySelector
    ) throws -> [UInt32] {
        if try isSettable(device, address: address(mainSelector, element: kAudioObjectPropertyElementMain)) {
            return [kAudioObjectPropertyElementMain]
        }
        let count = try channelCount(on: device)
        guard count > 0 else { return [] }
        var elements: [UInt32] = []
        for channel in UInt32(1)...count {
            if try isSettable(device, address: address(channelSelector, element: channel)) {
                elements.append(channel)
            }
        }
        return elements
    }

    func isSettable(_ device: AudioDeviceID, address: AudioObjectPropertyAddress) throws -> Bool {
        guard hardware.hasProperty(device, address) else { return false }
        let result = hardware.isSettable(device, address)
        guard result.status == noErr else { throw OutputVolumeError.readFailed(result.status) }
        return result.settable
    }

    func channelCount(on device: AudioDeviceID) throws -> UInt32 {
        let streamAddress = address(kAudioDevicePropertyStreamConfiguration)
        let sizeResult = hardware.propertyDataSize(device, streamAddress)
        guard sizeResult.status == noErr else { throw OutputVolumeError.readFailed(sizeResult.status) }
        guard sizeResult.size > 0 else { return 0 }
        let countResult = hardware.streamChannelCount(device, streamAddress, byteSize: sizeResult.size)
        guard countResult.status == noErr else { throw OutputVolumeError.readFailed(countResult.status) }
        return countResult.count
    }

    func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope? = nil,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope ?? self.scope, mElement: element)
    }
}

struct CoreAudioInputVolumeController: InputVolumeControlling {
    private let control: DeviceControl

    init(hardware: any AudioHardwareAccessing) {
        self.control = DeviceControl(hardware: hardware, scope: kAudioDevicePropertyScopeInput)
    }

    func volume(for deviceUID: String) throws -> InputVolume? {
        guard let device = try control.deviceID(for: deviceUID) else { return nil }
        let elements = try control.settableElements(
            on: device,
            mainSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            channelSelector: kAudioDevicePropertyVolumeScalar
        )
        guard elements.isEmpty == false else { return nil }
        var channels: [UInt32: Float32] = [:]
        for element in elements {
            let result = control.hardware.float32(device, volumeAddress(element: element))
            guard result.status == noErr else { throw InputVolumeError.readFailed(result.status) }
            channels[element] = result.value
        }
        return InputVolume(deviceUID: deviceUID, channels: channels)
    }

    func setVolume(_ volume: InputVolume) throws {
        guard let device = try control.deviceID(for: volume.deviceUID) else { return }
        for channel in volume.channels.keys.sorted() {
            let status = control.hardware.setFloat32(
                volume.channels[channel]!,
                on: device,
                volumeAddress(element: channel)
            )
            guard status == noErr else { throw InputVolumeError.writeFailed(status) }
        }
    }

    private func volumeAddress(element: UInt32) -> AudioObjectPropertyAddress {
        control.address(
            element == kAudioObjectPropertyElementMain
                ? kAudioHardwareServiceDeviceProperty_VirtualMainVolume
                : kAudioDevicePropertyVolumeScalar,
            element: element
        )
    }
}

struct CoreAudioOutputMuteController: OutputMuteControlling {
    private let control: DeviceControl

    init(hardware: any AudioHardwareAccessing) {
        self.control = DeviceControl(hardware: hardware, scope: kAudioDevicePropertyScopeOutput)
    }

    func defaultOutputMute() throws -> OutputMute? {
        guard let defaultOutput = try control.defaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            return nil
        }
        return try mute(device: defaultOutput.device, uid: defaultOutput.uid)
    }

    func mute(for deviceUID: String) throws -> OutputMute? {
        guard let device = try control.deviceID(for: deviceUID) else { return nil }
        return try mute(device: device, uid: deviceUID)
    }

    func setMute(_ mute: OutputMute) throws {
        guard let device = try control.deviceID(for: mute.deviceUID) else { return }
        for element in mute.elements.keys.sorted() {
            let status = control.hardware.setUInt32(
                mute.elements[element]! ? 1 : 0,
                on: device,
                control.address(kAudioDevicePropertyMute, element: element)
            )
            guard status == noErr else { throw OutputVolumeError.writeFailed(status) }
        }
    }

    private func mute(device: AudioDeviceID, uid: String) throws -> OutputMute? {
        let elements = try control.settableElements(
            on: device,
            mainSelector: kAudioDevicePropertyMute,
            channelSelector: kAudioDevicePropertyMute
        )
        guard elements.isEmpty == false else { return nil }
        var states: [UInt32: Bool] = [:]
        for element in elements {
            let result = control.hardware.uint32(device, control.address(kAudioDevicePropertyMute, element: element))
            guard result.status == noErr else { throw OutputVolumeError.readFailed(result.status) }
            states[element] = result.value != 0
        }
        return OutputMute(deviceUID: uid, elements: states)
    }
}
