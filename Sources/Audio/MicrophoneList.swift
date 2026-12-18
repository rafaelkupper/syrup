import Foundation
import Observation

/// Live list of audio input devices, scanned off the main actor and refreshed on CoreAudio device changes.
@MainActor
@Observable
final class MicrophoneList {
    /// `nil` until the first scan finishes; preserves the last completed list during re-scans.
    private(set) var devices: [AudioInputDevice]?
    private(set) var isMonitoringDeviceChanges = false

    @ObservationIgnored private let catalog: any AudioInputDeviceCataloging
    @ObservationIgnored private let register: @MainActor (@escaping @Sendable () -> Void) -> (@MainActor () -> Void)?
    @ObservationIgnored private var removeListener: (@MainActor () -> Void)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    init(
        catalog: any AudioInputDeviceCataloging = CoreAudioInputDeviceCatalog(),
        register: @escaping @MainActor (@escaping @Sendable () -> Void) -> (@MainActor () -> Void)? = CoreAudioInputDeviceCatalog.observeDeviceList
    ) {
        self.catalog = catalog
        self.register = register
    }

    func refresh() {
        generation &+= 1
        let currentGeneration = generation
        scanTask?.cancel()
        let catalog = self.catalog
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let scanned = catalog.inputDevices()
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                self.devices = scanned
            }
        }
    }

    func startMonitoring() {
        guard removeListener == nil else { return }
        removeListener = register { [weak self] in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        isMonitoringDeviceChanges = removeListener != nil
        refresh()
    }

    func stopMonitoring() {
        removeListener?()
        removeListener = nil
        scanTask?.cancel()
        isMonitoringDeviceChanges = false
    }
}
