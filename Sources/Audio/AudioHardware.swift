import AudioToolbox
import CoreAudio
import Foundation

/// Thin HAL boundary for CoreAudio property access so device controllers can be unit-tested
/// deterministically without touching live audio hardware.
protocol AudioHardwareAccessing: Sendable {
    func hasProperty(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool
    func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, settable: Bool)
    func float32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: Float32)
    func setFloat32(_ value: Float32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus
    func uint32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: UInt32)
    func setUInt32(_ value: UInt32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus
    func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: String?)
    func device(forUID uid: String) -> (status: OSStatus, device: AudioDeviceID)
    func propertyDataSize(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, size: UInt32)
    func streamChannelCount(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, byteSize: UInt32) -> (status: OSStatus, count: UInt32)
}

/// Live CoreAudio transport. Performs one HAL call per method and returns raw OSStatus values
/// without policy decisions; all interpretation lives in `DeviceControl`.
struct SystemAudioHardware: AudioHardwareAccessing {
    func hasProperty(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, settable: Bool) {
        var address = address
        var settable = DarwinBoolean(false)
        let status = AudioObjectIsPropertySettable(object, &address, &settable)
        return (status, settable.boolValue)
    }

    func float32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: Float32) {
        var address = address
        var value = Float32()
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return (status, value)
    }

    func setFloat32(_ value: Float32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus {
        var address = address
        var value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    func uint32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: UInt32) {
        var address = address
        var value = UInt32()
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return (status, value)
    }

    func setUInt32(_ value: UInt32, on object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> OSStatus {
        var address = address
        var value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, value: String?) {
        var address = address
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return (status, value as String?)
    }

    func device(forUID uid: String) -> (status: OSStatus, device: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID()
        var cfUID = uid as CFString
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPointer,
                &size,
                &device
            )
        }
        return (status, device)
    }

    func propertyDataSize(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> (status: OSStatus, size: UInt32) {
        var address = address
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size)
        return (status, size)
    }

    func streamChannelCount(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, byteSize: UInt32) -> (status: OSStatus, count: UInt32) {
        var address = address
        var size = byteSize
        let allocated = max(Int(byteSize), MemoryLayout<AudioBufferList>.size)
        let data = UnsafeMutableRawPointer.allocate(
            byteCount: allocated,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { data.deallocate() }
        let _ = data.initializeMemory(as: UInt8.self, repeating: 0, count: allocated)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, data)
        let count = UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(UInt32(0)) { $0 + $1.mNumberChannels }
        return (status, count)
    }
}
