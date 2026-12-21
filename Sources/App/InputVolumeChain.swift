import Foundation
import OSLog

/// Every change to the microphone input volume, run one after another on a single chain, so a raise
/// and its restore never cross, and neither recording nor delivery waits for the chain. A failed
/// change is logged with its error code only and never fails a run. Without a booster, nothing is queued.
@MainActor
final class InputVolumeChain {
    private static let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "InputVolume")
    private let booster: InputVolumeBooster?
    /// The newest change. It waits for the one before it, so awaiting it awaits them all.
    private(set) var pending: Task<Void, Never>?

    init(booster: InputVolumeBooster?) {
        self.booster = booster
    }

    func raise(deviceUID: String) {
        enqueue { try await $0.raise(deviceUID: deviceUID) }
    }

    func restore() {
        enqueue { try await $0.restore() }
    }

    func restoreAfterCrash() {
        enqueue { try await $0.restoreAfterCrash() }
    }

    private func enqueue(_ change: @escaping @Sendable (InputVolumeBooster) async throws -> Void) {
        guard let booster else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            do {
                try await change(booster)
            } catch {
                let code = (error as? InputVolumeError).map { String(describing: $0) } ?? "unknown"
                Self.logger.error("input_volume_failed error=\(code, privacy: .public)")
            }
        }
    }
}
