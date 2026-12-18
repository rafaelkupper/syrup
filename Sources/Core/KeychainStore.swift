import Foundation
import OSLog
import Synchronization

enum KeychainStoreError: Error, Equatable {
    case readFailed
    case saveFailed
    case deleteFailed
}

/// The API key in a 0600 file under Application Support (legacy name; not the macOS Keychain).
/// Access is serialized by a lock. Every load reads the file, so a corrupted or unreadable key is
/// reported instead of masked by an earlier read.
/// Unchecked because `FileManager` is not `Sendable`; every file access happens inside the lock.
final class KeychainStore: @unchecked Sendable {

    enum Account: Hashable, Sendable {
        case defaultServer
        case profile(UUID)
    }

    private static let defaultService = "org.syrup.SyrupApp"
    private static let defaultAccount = "apiKey"

    private let service: String
    private let account: String
    private let fileManager: FileManager
    private let directoryURL: URL
    private let fileURL: URL
    private let lock = Mutex(())
    private let logger: Logger

    init(
        service: String = KeychainStore.defaultService,
        account: String = KeychainStore.defaultAccount,
        storageDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.service = service
        self.account = account
        self.fileManager = fileManager
        let rootDirectory = storageDirectory ?? Self.defaultStorageDirectory(fileManager: fileManager)
        self.directoryURL = rootDirectory.appendingPathComponent(Self.safePathComponent(service), isDirectory: true)
        self.fileURL = directoryURL
            .appendingPathComponent(Self.safePathComponent(account), isDirectory: false)
            .appendingPathExtension("secret")
        self.logger = Logger(subsystem: service, category: "APIKeyStore")
    }

    func save(_ key: String) throws {
        try save(key, for: .defaultServer)
    }

    func load() throws -> String? {
        try load(for: .defaultServer)
    }

    func delete() throws {
        try delete(for: .defaultServer)
    }

    func save(_ key: String, for account: Account) throws {
        try lock.withLock { _ in try saveLocked(key, for: account) }
    }

    func load(for account: Account) throws -> String? {
        try lock.withLock { _ in try loadLocked(for: account) }
    }

    func delete(for account: Account) throws {
        try lock.withLock { _ in try deleteLocked(for: account) }
    }

    func hasSecret(for account: Account) throws -> Bool {
        try lock.withLock { _ in try hasSecretLocked(for: account) }
    }

    private func fileURL(for account: Account) -> URL {
        switch account {
        case .defaultServer:
            fileURL
        case .profile(let id):
            directoryURL
                .appendingPathComponent(
                    Self.safePathComponent("profile-\(id.uuidString.lowercased())"),
                    isDirectory: false
                )
                .appendingPathExtension("secret")
        }
    }

    private func saveLocked(_ key: String, for account: Account) throws {
        let targetURL = fileURL(for: account)
        do {
            try prepareDirectoryLocked()
            try Data(key.utf8).write(to: targetURL, options: .atomic)
            try setPOSIXPermissions(0o600, at: targetURL)
        } catch {
            logFileError("API key save failed", error: error)
            throw KeychainStoreError.saveFailed
        }
    }

    private func loadLocked(for account: Account) throws -> String? {
        do {
            let data = try Data(contentsOf: fileURL(for: account))
            guard let key = String(data: data, encoding: .utf8) else {
                throw KeychainStoreError.readFailed
            }
            return key
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            logFileError("API key load failed", error: error)
            throw KeychainStoreError.readFailed
        }
    }

    private func deleteLocked(for account: Account) throws {
        do {
            try fileManager.removeItem(at: fileURL(for: account))
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        } catch {
            logFileError("API key delete failed", error: error)
            throw KeychainStoreError.deleteFailed
        }
    }

    private func hasSecretLocked(for account: Account) throws -> Bool {
        do {
            _ = try fileManager.attributesOfItem(atPath: fileURL(for: account).path)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        } catch {
            throw KeychainStoreError.readFailed
        }
    }

    private func prepareDirectoryLocked() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try setPOSIXPermissions(0o700, at: directoryURL.deletingLastPathComponent())
        try setPOSIXPermissions(0o700, at: directoryURL)
    }

    private func setPOSIXPermissions(_ permissions: Int, at url: URL) throws {
        try fileManager.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
    }

    private func logFileError(_ message: StaticString, error: Error) {
        let nsError = error as NSError
        logger.error("\(message) with \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
    }

    private static func defaultStorageDirectory(fileManager: FileManager) -> URL {
        let baseDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return baseDirectory
            .appendingPathComponent("Syrup", isDirectory: true)
            .appendingPathComponent("Secrets", isDirectory: true)
    }

    private static func safePathComponent(_ text: String) -> String {
        let allowedCharacters = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: ".-_"))
        let sanitized = text
            .components(separatedBy: allowedCharacters.inverted)
            .filter { $0.isEmpty == false }
            .joined(separator: "_")
        return sanitized.isEmpty ? "default" : sanitized
    }
}
