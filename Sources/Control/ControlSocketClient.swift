import Darwin
import Foundation

protocol ControlTransport: Sendable {
    func send(_ request: ControlRequest) throws -> ControlResponse
}

/// Same-UID `AF_UNIX` client for talking to the running Syrup control server.
struct ControlSocketClient: ControlTransport, Sendable {
    /// Syrup gives a provider 300 s to start its answer, then lets a slow model finish writing it.
    /// This allows as long again for the writing, so Syrup's own timeout is the one reported.
    static let transformReadTimeoutSeconds = 600
    /// Every other command is answered as soon as the app's main actor is free.
    static let controlReadTimeoutSeconds = 10

    let socketPath: String
    /// Nil picks the limit from the command.
    let readTimeoutSeconds: Int?
    let writeTimeoutSeconds: Int
    let expectedPeerUID: uid_t

    init(
        socketPath: String = ControlSocketAddress.defaultSocketPath(),
        readTimeoutSeconds: Int? = nil,
        writeTimeoutSeconds: Int = 5,
        expectedPeerUID: uid_t = geteuid()
    ) {
        self.socketPath = socketPath
        self.readTimeoutSeconds = readTimeoutSeconds
        self.writeTimeoutSeconds = writeTimeoutSeconds
        self.expectedPeerUID = expectedPeerUID
    }

    func readTimeoutSeconds(for action: ControlAction) -> Int {
        readTimeoutSeconds
            ?? (action == .transform ? Self.transformReadTimeoutSeconds : Self.controlReadTimeoutSeconds)
    }

    func send(_ request: ControlRequest) throws -> ControlResponse {
        var address = try ControlSocketAddress.makeSockAddr(path: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd != -1 else {
            throw ControlSocketError.ioError
        }
        defer { Darwin.close(fd) }

        try ControlSocketAddress.configureSocket(
            fd,
            readTimeoutSeconds: readTimeoutSeconds(for: request.action),
            writeTimeoutSeconds: writeTimeoutSeconds
        )

        let connectStatus = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectStatus == 0 else {
            switch errno {
            case ENOENT, ECONNREFUSED:
                throw ControlSocketError.unreachable
            default:
                throw ControlSocketError.ioError
            }
        }

        try ControlSocketAddress.verifyPeerUID(fd, expectedUID: expectedPeerUID)

        let encoded = try ControlWire.encode(request)
        do {
            try ControlSocketIO.writeFrame(encoded, to: fd)
        } catch ControlSocketError.ioError {
            // If the server sent an early structured response (such as `busy`) and closed before
            // the client finished writing, surface that response instead of a generic I/O error.
            if let earlyBytes = try? ControlSocketIO.readFrame(from: fd),
               let earlyResponse = try? ControlWire.decode(ControlResponse.self, from: earlyBytes) {
                return earlyResponse
            }
            throw ControlSocketError.ioError
        }
        let responseBytes = try ControlSocketIO.readFrame(from: fd)
        do {
            return try ControlWire.decode(ControlResponse.self, from: responseBytes)
        } catch {
            throw ControlSocketError.invalidFrame
        }
    }
}
