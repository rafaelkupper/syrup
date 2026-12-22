import Darwin
import Foundation

enum ControlSocketError: Error, Equatable, Sendable {
    case pathTooLong
    case unreachable
    case inUse
    case unsafeDirectory
    case nonSocketAtPath
    case peerRejected
    case frameTooLarge
    case invalidFrame
    /// The peer neither sent nor took a byte before `SO_RCVTIMEO` or `SO_SNDTIMEO` ran out.
    case timedOut
    case ioError
}

/// Socket path validation, `sockaddr_un` construction, and same-UID peer/socket options.
enum ControlSocketAddress {
    static let maximumSunPathUTF8Bytes = 103

    static func defaultSocketPath(fileManager: FileManager = .default) -> String {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(
                path: "Library/Application Support",
                directoryHint: .isDirectory
            )
        return support
            .appending(path: "Syrup/Control/control.sock", directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }

    static func makeSockAddr(path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.isEmpty == false, bytes.count <= maximumSunPathUTF8Bytes else {
            throw ControlSocketError.pathTooLong
        }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
            raw[bytes.count] = 0
        }
        return address
    }

    static func configureSocket(
        _ fd: Int32,
        readTimeoutSeconds: Int,
        writeTimeoutSeconds: Int
    ) throws {
        var noSigPipe: Int32 = 1
        guard setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw ControlSocketError.ioError
        }
        try setTimeout(fd, option: SO_RCVTIMEO, seconds: readTimeoutSeconds)
        try setTimeout(fd, option: SO_SNDTIMEO, seconds: writeTimeoutSeconds)
    }

    static func verifyPeerUID(_ fd: Int32, expectedUID: uid_t = geteuid()) throws {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == expectedUID else {
            throw ControlSocketError.peerRejected
        }
    }

    private static func setTimeout(_ fd: Int32, option: Int32, seconds: Int) throws {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        guard setsockopt(
            fd,
            SOL_SOCKET,
            option,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        ) == 0 else {
            throw ControlSocketError.ioError
        }
    }
}
