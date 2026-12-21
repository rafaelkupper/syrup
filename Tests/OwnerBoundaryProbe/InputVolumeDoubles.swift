import Foundation
import Synchronization

// Compiled only by OwnerBoundaryContractTests, beside the unmodified production InputVolumeChain.swift.
enum InputVolumeError: Error { case writeFailed(Int32) }
actor InputVolumeBooster {
    func raise(deviceUID: String) throws { throw InputVolumeError.writeFailed(321) }
    func restore() throws {}
    func restoreAfterCrash() throws {}
}
struct Logger: Sendable {
    static let errors = Mutex<[String]>([])
    init(subsystem: String, category: String) {}
    func error(_ message: String) { Self.errors.withLock { $0.append(message) } }
}
enum LogPrivacy { case `public` }
extension String.StringInterpolation {
    mutating func appendInterpolation(_ value: String, privacy: LogPrivacy) { appendLiteral(value) }
}

@main struct InputVolumeProbe {
    @MainActor static func main() async throws {
        let chain = InputVolumeChain(booster: InputVolumeBooster())
        chain.raise(deviceUID: "usb-mic")
        await chain.pending?.value
        let report: [String: Any] = [
            "inputVolumeErrors": Logger.errors.withLock { $0 }
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
