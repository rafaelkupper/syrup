import IOKit

enum LidState: Sendable, CaseIterable {
    case open
    case closed
    case unknown
}

protocol LidStateReading: Sendable {
    func lidState() -> LidState
}

struct IOKitLidStateReader: LidStateReading {
    func lidState() -> LidState {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return .unknown }
        defer { IOObjectRelease(service) }
        guard let closed = IORegistryEntryCreateCFProperty(
            service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? Bool else { return .unknown }
        return closed ? .closed : .open
    }
}

enum InputResolution {
    static func resolve(
        devices: [AudioInputDevice],
        savedUID: String,
        defaultUID: String?,
        lidState: LidState,
        avoidBluetoothMicrophone: Bool = true,
        starredUIDs: [String] = [],
        excludedUIDs: Set<String> = []
    ) throws -> String? {
        let connectedInputs = devices.filter { $0.channelCount > 0 }
        if connectedInputs.isEmpty == false,
           connectedInputs.allSatisfy({ excludedUIDs.contains($0.id) }) {
            throw AudioRecordingError.onlyExcludedMicrophonesAvailable
        }
        let allowed = devices.filter { excludedUIDs.contains($0.id) == false }
        let lidClosed = lidState == .closed
        let starredPick = starredUIDs.first { uid in
            allowed.contains { device in
                device.id == uid
                    && device.channelCount > 0
                    && (lidClosed == false || device.id != AudioInputDevice.builtInMicrophoneID)
            }
        }
        var selectedUID = allowed.first { $0.id == savedUID }?.id ?? starredPick
        if selectedUID == nil {
            if let defaultUID, excludedUIDs.contains(defaultUID) {
                selectedUID = preferredAllowedFallback(in: allowed, lidClosed: lidClosed)
                if selectedUID == nil {
                    throw AudioRecordingError.onlyExcludedMicrophonesAvailable
                }
            } else if savedUID.isEmpty, avoidBluetoothMicrophone,
                      devices.first(where: { $0.id == defaultUID })?.isBluetooth == true {
                let builtIn = allowed.first {
                    $0.id == AudioInputDevice.builtInMicrophoneID && $0.channelCount > 0 && lidClosed == false
                }
                let alternative = allowed.first {
                    $0.isRealInput && !$0.isBluetooth
                        && (lidClosed == false || $0.id != AudioInputDevice.builtInMicrophoneID)
                }
                selectedUID = builtIn?.id ?? alternative?.id ?? defaultUID
            }
        }
        guard lidClosed,
              (selectedUID ?? defaultUID) == AudioInputDevice.builtInMicrophoneID else {
            return selectedUID
        }
        if let replacement = starredPick ?? allowed.first(where: {
            $0.id != AudioInputDevice.builtInMicrophoneID && $0.channelCount > 0
        })?.id {
            return replacement
        }
        let hasExcludedExternal = devices.contains {
            $0.id != AudioInputDevice.builtInMicrophoneID && $0.channelCount > 0
        }
        throw hasExcludedExternal
            ? AudioRecordingError.onlyExcludedMicrophonesAvailable
            : AudioRecordingError.builtInMicrophoneUnavailableWithClosedLid
    }

    private static func preferredAllowedFallback(
        in allowed: [AudioInputDevice],
        lidClosed: Bool
    ) -> String? {
        let builtIn = allowed.first {
            $0.id == AudioInputDevice.builtInMicrophoneID && $0.channelCount > 0 && lidClosed == false
        }
        let realNonBluetooth = allowed.first {
            $0.isRealInput && !$0.isBluetooth
                && (lidClosed == false || $0.id != AudioInputDevice.builtInMicrophoneID)
        }
        let anyInput = allowed.first {
            $0.channelCount > 0
                && (lidClosed == false || $0.id != AudioInputDevice.builtInMicrophoneID)
        }
        return builtIn?.id ?? realNonBluetooth?.id ?? anyInput?.id
    }
}
