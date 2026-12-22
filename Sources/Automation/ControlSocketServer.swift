import Darwin
import Foundation
import Synchronization

/// Hardened same-UID `AF_UNIX` socket server for the embedded `syrup` CLI.
/// Uses self-pipes for instant 0ms accept/completion/disconnect/shutdown wakeup (no polling sleeps)
/// and runs blocking POSIX socket I/O on dedicated threads so Swift's cooperative pool never blocks.
final class ControlSocketServer: Sendable {
    typealias RequestHandler = @Sendable (ControlRequest) async -> ControlResponse

    struct Syscalls: Sendable {
        var socket: @Sendable (Int32, Int32, Int32) -> Int32
        var bind: @Sendable (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
        var chmod: @Sendable (String, mode_t) -> Int32
        var listen: @Sendable (Int32, Int32) -> Int32
        var pipe: @Sendable (UnsafeMutablePointer<Int32>) -> Int32
        var poll: @Sendable (UnsafeMutablePointer<pollfd>, nfds_t, Int32) -> Int32
        var accept: @Sendable (Int32) -> Int32
        var write: @Sendable (Int32, UnsafeRawPointer, Int) -> Int
        var close: @Sendable (Int32) -> Int32
        var unlink: @Sendable (String) -> Int32

        static let live = Syscalls(
            socket: { Darwin.socket($0, $1, $2) },
            bind: { Darwin.bind($0, $1, $2) },
            chmod: { Darwin.chmod($0, $1) },
            listen: { Darwin.listen($0, $1) },
            pipe: { Darwin.pipe($0) },
            poll: { Darwin.poll($0, $1, $2) },
            accept: { Darwin.accept($0, nil, nil) },
            write: { Darwin.write($0, $1, $2) },
            close: { Darwin.close($0) },
            unlink: { Darwin.unlink($0) }
        )
    }

    static let defaultMaximumConcurrentConnections = 8
    static let defaultReadTimeoutSeconds = 2
    static let defaultWriteTimeoutSeconds = 5
    static let initialAcceptRetryMilliseconds: Int32 = 10
    static let maximumAcceptRetryMilliseconds: Int32 = 1_000

    private struct RunningSession {
        let listenFD: Int32
        let wakeReadFD: Int32
        let wakeWriteFD: Int32
        let acceptStopped: DispatchSemaphore
    }

    private struct State {
        var session: RunningSession?
        var activeHandlers: [UUID: Task<Void, Never>] = [:]
        var activeConnectionCount = 0
    }

    private final class StateBox: Sendable {
        let mutex = Mutex(State())
    }

    private struct ConnectionConfig: Sendable {
        let maximumConcurrentConnections: Int
        let readTimeoutSeconds: Int
        let writeTimeoutSeconds: Int
        let expectedPeerUID: uid_t
        let syscalls: Syscalls
        let handler: RequestHandler
    }

    let socketPath: String
    private let expectedDirectoryUID: uid_t
    private let config: ConnectionConfig
    private let stateBox = StateBox()

    init(
        socketPath: String = ControlSocketAddress.defaultSocketPath(),
        maximumConcurrentConnections: Int = defaultMaximumConcurrentConnections,
        readTimeoutSeconds: Int = defaultReadTimeoutSeconds,
        writeTimeoutSeconds: Int = defaultWriteTimeoutSeconds,
        expectedDirectoryUID: uid_t = geteuid(),
        expectedPeerUID: uid_t = geteuid(),
        syscalls: Syscalls = .live,
        handler: @escaping RequestHandler
    ) {
        self.socketPath = socketPath
        self.expectedDirectoryUID = expectedDirectoryUID
        self.config = ConnectionConfig(
            maximumConcurrentConnections: maximumConcurrentConnections,
            readTimeoutSeconds: readTimeoutSeconds,
            writeTimeoutSeconds: writeTimeoutSeconds,
            expectedPeerUID: expectedPeerUID,
            syscalls: syscalls,
            handler: handler
        )
    }

    var isRunning: Bool {
        stateBox.mutex.withLock { $0.session != nil }
    }

    var activeHandlerCount: Int {
        stateBox.mutex.withLock { $0.activeHandlers.count }
    }

    func start() throws {
        if isRunning { return }

        var address = try ControlSocketAddress.makeSockAddr(path: socketPath)
        try prepareDirectory(for: socketPath)
        try prepareSocketPath(socketPath, address: address)

        let syscalls = config.syscalls
        let listenFD = syscalls.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD != -1 else {
            throw ControlSocketError.ioError
        }

        var boundSocket = false
        var started = false
        defer {
            if started == false {
                _ = syscalls.close(listenFD)
                if boundSocket {
                    _ = syscalls.unlink(socketPath)
                }
            }
        }

        let bindStatus = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                syscalls.bind(listenFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindStatus == 0 else {
            throw ControlSocketError.ioError
        }
        boundSocket = true

        guard syscalls.chmod(socketPath, 0o600) == 0,
              syscalls.listen(listenFD, Int32(config.maximumConcurrentConnections)) == 0
        else {
            throw ControlSocketError.ioError
        }

        var wakePipe: [Int32] = [-1, -1]
        guard syscalls.pipe(&wakePipe) == 0 else {
            throw ControlSocketError.ioError
        }

        started = true
        let acceptStopped = DispatchSemaphore(value: 0)
        let session = RunningSession(
            listenFD: listenFD,
            wakeReadFD: wakePipe[0],
            wakeWriteFD: wakePipe[1],
            acceptStopped: acceptStopped
        )
        stateBox.mutex.withLock { $0.session = session }

        let box = stateBox
        let connectionConfig = config
        let thread = Thread {
            Self.runAcceptLoop(
                stateBox: box,
                config: connectionConfig,
                listenFD: listenFD,
                wakeReadFD: wakePipe[0],
                acceptStopped: acceptStopped
            )
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let stopped: (session: RunningSession, tasks: [Task<Void, Never>])? = stateBox.mutex.withLock { s in
            guard let session = s.session else { return nil }
            s.session = nil
            let tasks = Array(s.activeHandlers.values)
            s.activeHandlers.removeAll()
            return (session, tasks)
        }
        guard let stopped else { return }

        let syscalls = config.syscalls
        for task in stopped.tasks {
            task.cancel()
        }
        var byte: UInt8 = 1
        _ = syscalls.write(stopped.session.wakeWriteFD, &byte, 1)

        stopped.session.acceptStopped.wait()
        _ = syscalls.close(stopped.session.listenFD)
        _ = syscalls.close(stopped.session.wakeReadFD)
        _ = syscalls.close(stopped.session.wakeWriteFD)
        _ = syscalls.unlink(socketPath)
    }

    deinit {
        stop()
    }

    // MARK: - Directory & stale-socket hardening

    private func prepareDirectory(for socketPath: String) throws {
        // Use NSString.deletingLastPathComponent so there is no trailing slash; POSIX lstat with
        // a trailing slash follows a symlink instead of reporting S_IFLNK.
        let directoryPath = (socketPath as NSString).deletingLastPathComponent
        let parentPath = (directoryPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: parentPath,
            withIntermediateDirectories: true
        )

        var st = stat()
        if Darwin.lstat(directoryPath, &st) != 0 {
            guard errno == ENOENT,
                  Darwin.mkdir(directoryPath, 0o700) == 0,
                  Darwin.lstat(directoryPath, &st) == 0
            else {
                throw ControlSocketError.unsafeDirectory
            }
        }

        guard (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == expectedDirectoryUID,
              Darwin.chmod(directoryPath, 0o700) == 0
        else {
            throw ControlSocketError.unsafeDirectory
        }
    }

    private func prepareSocketPath(_ path: String, address: sockaddr_un) throws {
        var st = stat()
        if Darwin.lstat(path, &st) != 0 {
            guard errno == ENOENT else { throw ControlSocketError.ioError }
            return
        }
        guard (st.st_mode & S_IFMT) == S_IFSOCK else {
            throw ControlSocketError.nonSocketAtPath
        }
        if isLiveSocket(address: address) {
            throw ControlSocketError.inUse
        }
        guard config.syscalls.unlink(path) == 0 else {
            throw ControlSocketError.ioError
        }
    }

    private func isLiveSocket(address: sockaddr_un) -> Bool {
        let syscalls = config.syscalls
        let probeFD = syscalls.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD != -1 else { return false }
        defer { _ = syscalls.close(probeFD) }

        var addr = address
        let status = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(probeFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return status == 0
    }

    // MARK: - Accept & per-connection handling

    private static func runAcceptLoop(
        stateBox: StateBox,
        config: ConnectionConfig,
        listenFD: Int32,
        wakeReadFD: Int32,
        acceptStopped: DispatchSemaphore
    ) {
        defer {
            acceptStopped.signal()
        }

        let syscalls = config.syscalls
        var acceptRetryMilliseconds = initialAcceptRetryMilliseconds
        while stateBox.mutex.withLock({ $0.session != nil }) {
            var pollFDs = [
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
            ]
            let ready = syscalls.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready == -1 {
                if errno == EINTR { continue }
                break
            }
            if pollFDs[1].revents != 0 {
                break
            }

            let canAccept = (pollFDs[0].revents & Int16(POLLIN)) != 0
            let clientFD = canAccept ? syscalls.accept(listenFD) : -1
            if clientFD == -1 {
                // A listener that stays ready but cannot accept would make this loop spin. Waiting on the
                // wake pipe alone paces the retries and still lets `stop()` in.
                var wakeFD = pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
                _ = syscalls.poll(&wakeFD, 1, acceptRetryMilliseconds)
                acceptRetryMilliseconds = min(acceptRetryMilliseconds * 2, maximumAcceptRetryMilliseconds)
                continue
            }
            acceptRetryMilliseconds = initialAcceptRetryMilliseconds

            let admitted = stateBox.mutex.withLock { s -> Bool in
                guard s.session != nil, s.activeConnectionCount < config.maximumConcurrentConnections else {
                    return false
                }
                s.activeConnectionCount += 1
                return true
            }
            guard admitted else {
                try? ControlSocketAddress.configureSocket(
                    clientFD,
                    readTimeoutSeconds: config.readTimeoutSeconds,
                    writeTimeoutSeconds: config.writeTimeoutSeconds
                )
                writeResponse(.failure(code: "busy", message: "Too many concurrent CLI connections."), to: clientFD)
                _ = syscalls.close(clientFD)
                continue
            }

            let connectionID = UUID()
            let worker = Thread {
                Self.handleConnection(clientFD, id: connectionID, stateBox: stateBox, config: config)
            }
            worker.start()
        }
    }

    func handleConnection(_ clientFD: Int32, id: UUID) {
        Self.handleConnection(clientFD, id: id, stateBox: stateBox, config: config)
    }

    private static func handleConnection(
        _ clientFD: Int32,
        id: UUID,
        stateBox: StateBox,
        config: ConnectionConfig
    ) {
        let syscalls = config.syscalls
        defer {
            stateBox.mutex.withLock { s in
                s.activeHandlers.removeValue(forKey: id)
                s.activeConnectionCount -= 1
            }
            _ = syscalls.close(clientFD)
        }

        do {
            try ControlSocketAddress.configureSocket(
                clientFD,
                readTimeoutSeconds: config.readTimeoutSeconds,
                writeTimeoutSeconds: config.writeTimeoutSeconds
            )
            try ControlSocketAddress.verifyPeerUID(clientFD, expectedUID: config.expectedPeerUID)
        } catch ControlSocketError.peerRejected {
            AutomationLog.record(.controlPeerRejected)
            return
        } catch {
            return
        }

        let request: ControlRequest
        do {
            let payload = try ControlSocketIO.readFrame(from: clientFD)
            request = try ControlWire.decode(ControlRequest.self, from: payload)
        } catch ControlSocketError.frameTooLarge {
            writeResponse(.failure(code: "text_too_long", message: "Request exceeds the 1 MiB limit."), to: clientFD)
            return
        } catch {
            writeResponse(.failure(code: "protocol_error", message: "Invalid control request frame."), to: clientFD)
            return
        }

        var donePipe: [Int32] = [-1, -1]
        guard syscalls.pipe(&donePipe) == 0 else {
            return
        }
        let doneReadFD = donePipe[0]
        let doneWriteBox = Mutex<Int32>(donePipe[1])
        defer {
            _ = syscalls.close(doneReadFD)
            doneWriteBox.withLock { fd in
                _ = syscalls.close(fd)
                fd = -1
            }
        }

        let responseBox = Mutex<ControlResponse?>(nil)
        let handlerClosure = config.handler
        let writeSyscall = syscalls.write
        let task = Task {
            let response = await handlerClosure(request)
            responseBox.withLock { $0 = response }
            doneWriteBox.withLock { fd in
                guard fd != -1 else { return }
                var signalByte: UInt8 = 1
                _ = writeSyscall(fd, &signalByte, 1)
            }
        }

        let registered = stateBox.mutex.withLock { s -> Bool in
            guard s.session != nil else { return false }
            s.activeHandlers[id] = task
            return true
        }
        guard registered else {
            task.cancel()
            return
        }

        // Block in poll on both the completion self-pipe and client disconnect (0ms wakeup).
        // Bytes after the request are read and dropped, up to one more frame's worth. Left unread they
        // make every poll return at once, and polling for POLLHUP alone misses a disconnect behind them.
        var discarded = [UInt8](repeating: 0, count: 4_096)
        var discardedCount = 0
        while true {
            var pollFDs = [
                pollfd(fd: doneReadFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: clientFD, events: Int16(POLLIN | POLLHUP), revents: 0),
            ]
            let ready = syscalls.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready == -1 {
                if errno == EINTR { continue }
                task.cancel()
                return
            }
            if pollFDs[0].revents != 0 {
                break
            }
            if pollFDs[1].revents != 0 {
                let received = Darwin.recv(clientFD, &discarded, discarded.count, MSG_DONTWAIT)
                discardedCount += max(received, 0)
                guard received > 0, discardedCount <= ControlWire.maximumFrameBytes else {
                    task.cancel()
                    return
                }
            }
        }

        if let response = responseBox.withLock({ $0 }) {
            writeResponse(response, to: clientFD)
        }
    }

    private static func writeResponse(_ response: ControlResponse, to fd: Int32) {
        guard let encoded = try? ControlWire.encode(response) else { return }
        try? ControlSocketIO.writeFrame(encoded, to: fd)
    }
}
