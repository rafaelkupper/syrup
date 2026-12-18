import Foundation
import Testing
@testable import Syrup

@Suite(.serialized)
struct KeychainStoreTests {
    @Test
    func saveLoadUpdateAndDeleteRoundTripUsesLocalSecretFile() throws {
        let storageDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(testDomainName("SyrupTests"), isDirectory: true)
        let store = KeychainStore(
            service: "org.syrup.SyrupTests",
            storageDirectory: storageDirectory
        )
        try store.delete()
        defer {
            try? store.delete()
            try? FileManager.default.removeItem(at: storageDirectory)
        }

        let tokenOne = "canary-\(UUID().uuidString)"
        let tokenTwo = "canary-\(UUID().uuidString)"

        #expect(try store.hasSecret(for: .defaultServer) == false)
        #expect(FileManager.default.fileExists(atPath: storageDirectory.path) == false)
        #expect(try store.load() == nil)

        try store.save(tokenOne)
        #expect(try store.hasSecret(for: .defaultServer))
        let matchesOne = try store.load() == tokenOne
        #expect(matchesOne)
        try #expect(secretFilePermissions(for: .defaultServer, under: storageDirectory) == 0o600)
        try #expect(secretDirectoryPermissions(for: .defaultServer, under: storageDirectory) == 0o700)
        try #expect(secretRootDirectoryPermissions(under: storageDirectory) == 0o700)

        try store.save(tokenTwo)
        let matchesTwo = try store.load() == tokenTwo
        #expect(matchesTwo)
        try #expect(secretFilePermissions(for: .defaultServer, under: storageDirectory) == 0o600)
        try #expect(secretDirectoryPermissions(for: .defaultServer, under: storageDirectory) == 0o700)
        try #expect(secretRootDirectoryPermissions(under: storageDirectory) == 0o700)

        try store.delete()
        #expect(try store.hasSecret(for: .defaultServer) == false)
        #expect(try store.load() == nil)
    }

    @Test
    func profileAccountsAreIsolatedAndHasSecretDoesNotReadBytesOrCreateDirectories() throws {
        let storageDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(testDomainName("SyrupTests"), isDirectory: true)
        let store = KeychainStore(
            service: "org.syrup.SyrupTests",
            storageDirectory: storageDirectory
        )
        let profileA = UUID()
        let profileB = UUID()
        let accountA = KeychainStore.Account.profile(profileA)
        let accountB = KeychainStore.Account.profile(profileB)
        defer {
            let fileA = secretFileURL(for: accountA, under: storageDirectory)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileA.path)
            let serviceDir = storageDirectory.appendingPathComponent("org.syrup.SyrupTests", isDirectory: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)
            try? FileManager.default.removeItem(at: storageDirectory)
        }

        let defaultToken = "canary-\(UUID().uuidString)"
        let tokenA = "canary-\(UUID().uuidString)"
        let tokenB = "canary-\(UUID().uuidString)"

        #expect(try store.hasSecret(for: accountA) == false)
        #expect(FileManager.default.fileExists(atPath: storageDirectory.path) == false)

        try store.save(defaultToken, for: .defaultServer)
        try store.save(tokenA, for: accountA)
        try store.save(tokenB, for: accountB)

        #expect(try store.hasSecret(for: .defaultServer))
        #expect(try store.hasSecret(for: accountA))
        #expect(try store.hasSecret(for: accountB))
        let defaultMatches = try store.load(for: .defaultServer) == defaultToken
        let aMatches = try store.load(for: accountA) == tokenA
        let bMatches = try store.load(for: accountB) == tokenB
        #expect(defaultMatches)
        #expect(aMatches)
        #expect(bMatches)

        try #expect(secretFilePermissions(for: accountA, under: storageDirectory) == 0o600)
        try #expect(secretFilePermissions(for: accountB, under: storageDirectory) == 0o600)
        #expect(secretFileURL(for: accountA, under: storageDirectory).lastPathComponent == "profile-\(profileA.uuidString.lowercased()).secret")

        // hasSecret checks metadata only: an unreadable 0000 file still reports true without reading bytes.
        let fileA = secretFileURL(for: accountA, under: storageDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileA.path)
        #expect(try store.hasSecret(for: accountA))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileA.path)

        // Deleting one profile leaves the default server and other profiles untouched.
        try store.delete(for: accountA)
        #expect(try store.hasSecret(for: accountA) == false)
        #expect(try store.load(for: accountA) == nil)
        let defaultStillMatches = try store.load(for: .defaultServer) == defaultToken
        let bStillMatches = try store.load(for: accountB) == tokenB
        #expect(defaultStillMatches)
        #expect(bStillMatches)

        // Deleting an already-absent profile is a no-op.
        try store.delete(for: accountA)

        // Unexpected I/O error fails closed in hasSecret.
        let serviceDir = storageDirectory.appendingPathComponent("org.syrup.SyrupTests", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: serviceDir.path)
        #expect(throws: KeychainStoreError.readFailed) {
            _ = try store.hasSecret(for: accountB)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)
    }

    private func secretFilePermissions(for account: KeychainStore.Account, under storageDirectory: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(
            atPath: secretFileURL(for: account, under: storageDirectory).path
        )
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private func secretDirectoryPermissions(for account: KeychainStore.Account, under storageDirectory: URL) throws -> Int {
        let secretDirectory = secretFileURL(for: account, under: storageDirectory).deletingLastPathComponent()
        let attributes = try FileManager.default.attributesOfItem(atPath: secretDirectory.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private func secretRootDirectoryPermissions(under storageDirectory: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: storageDirectory.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private func secretFileURL(for account: KeychainStore.Account, under storageDirectory: URL) -> URL {
        let filename: String = switch account {
        case .defaultServer:
            "apiKey.secret"
        case .profile(let id):
            "profile-\(id.uuidString.lowercased()).secret"
        }
        return storageDirectory
            .appendingPathComponent("org.syrup.SyrupTests", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }
}
