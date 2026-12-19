import Darwin
import Foundation
import Synchronization

/// Hardened same-UID `AF_UNIX` socket server for the embedded `syrup` CLI.
/// Uses self-pipes for instant 0ms accept/completion/disconnect/shutdown wakeup (no polling sleeps)
/// and runs blocking POSIX socket I/O on dedicated threads so Swift's cooperative pool never blocks.
final class ControlSocketServer: Sendable {
    typealias RequestHandler = @Sendable (ControlRequest) async -> ControlResponse

    static let defaultMaximumConcurrentConnections = 8
    static let defaultReadTimeoutSeconds = 2
    static let defaultWriteTimeoutSeconds = 5

    private struct State {
        var isRunning = false
        var listenFD: Int32 = -1
        var wakeReadFD: Int32 = -1
        var wakeWriteFD: Int32 = -1
        var activeHandlers: [UUID: Task<Void, Never>] = [:]
        var activeConnectionCount = 0
    }

    let socketPath: String
    private let maximumConcurrentConnections: Int
    private let readTimeoutSeconds: Int
    private let writeTimeoutSeconds: Int
    private let expectedDirectoryUID: uid_t
    private let expectedPeerUID: uid_t
    private let handler: RequestHandler
    private let state = Mutex(State())
    private let shutdownCondition = NSCondition()
    private let acceptExited = Mutex(true)

    init(
        socketPath: String = ControlSocketAddress.defaultSocketPath(),
        maximumConcurrentConnections: Int = defaultMaximumConcurrentConnections,
        readTimeoutSeconds: Int = defaultReadTimeoutSeconds,
        writeTimeoutSeconds: Int = defaultWriteTimeoutSeconds,
        expectedDirectoryUID: uid_t = geteuid(),
        expectedPeerUID: uid_t = geteuid(),
        handler: @escaping RequestHandler
    ) {
        self.socketPath = socketPath
        self.maximumConcurrentConnections = maximumConcurrentConnections
        self.readTimeoutSeconds = readTimeoutSeconds
        self.writeTimeoutSeconds = writeTimeoutSeconds
        self.expectedDirectoryUID = expectedDirectoryUID
        self.expectedPeerUID = expectedPeerUID
        self.handler = handler
    }

    var isRunning: Bool {
        state.withLock { $0.isRunning }
    }

    func start() throws {
        if isRunning { return }

        var address = try ControlSocketAddress.makeSockAddr(path: socketPath)
        try prepareDirectory(for: socketPath)
        try prepareSocketPath(socketPath)

        let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else {
            throw ControlSocketError.ioError
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(listenFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let bindStatus = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(listenFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindStatus == 0 else {
            Darwin.close(listenFD)
            throw ControlSocketError.ioError
        }

        guard Darwin.chmod(socketPath, 0o600) == 0 else {
            Darwin.close(listenFD)
            _ = Darwin.unlink(socketPath)
            throw ControlSocketError.ioError
        }

        guard Darwin.listen(listenFD, Int32(maximumConcurrentConnections)) == 0 else {
            Darwin.close(listenFD)
            _ = Darwin.unlink(socketPath)
            throw ControlSocketError.ioError
        }

        var wakePipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&wakePipe) == 0 else {
            Darwin.close(listenFD)
            _ = Darwin.unlink(socketPath)
            throw ControlSocketError.ioError
        }

        state.withLock { s in
            s.isRunning = true
            s.listenFD = listenFD
            s.wakeReadFD = wakePipe[0]
            s.wakeWriteFD = wakePipe[1]
        }
        acceptExited.withLock { $0 = false }

        let thread = Thread { [self] in
            self.runAcceptLoop(listenFD: listenFD, wakeReadFD: wakePipe[0])
        }
        thread.name = "org.syrup.control.accept"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let snapshot: (wasRunning: Bool, wakeWriteFD: Int32, tasks: [Task<Void, Never>]) = state.withLock { s in
            guard s.isRunning else { return (false, -1, []) }
            s.isRunning = false
            let tasks = Array(s.activeHandlers.values)
            s.activeHandlers.removeAll()
            return (true, s.wakeWriteFD, tasks)
        }
        guard snapshot.wasRunning else { return }

        for task in snapshot.tasks {
            task.cancel()
        }
        if snapshot.wakeWriteFD >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(snapshot.wakeWriteFD, &byte, 1)
        }

        shutdownCondition.lock()
        while acceptExited.withLock({ $0 }) == false {
            shutdownCondition.wait()
        }
        shutdownCondition.unlock()

        let fds: (Int32, Int32, Int32) = state.withLock { s in
            let current = (s.listenFD, s.wakeReadFD, s.wakeWriteFD)
            s.listenFD = -1
            s.wakeReadFD = -1
            s.wakeWriteFD = -1
            return current
        }
        if fds.0 >= 0 { Darwin.close(fds.0) }
        if fds.1 >= 0 { Darwin.close(fds.1) }
        if fds.2 >= 0 { Darwin.close(fds.2) }
        _ = Darwin.unlink(socketPath)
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
            guard errno == ENOENT else {
                throw ControlSocketError.unsafeDirectory
            }
            guard Darwin.mkdir(directoryPath, 0o700) == 0 else {
                throw ControlSocketError.unsafeDirectory
            }
            guard Darwin.lstat(directoryPath, &st) == 0 else {
                throw ControlSocketError.unsafeDirectory
            }
        }

        let fileType = st.st_mode & S_IFMT
        guard fileType == S_IFDIR, st.st_uid == expectedDirectoryUID else {
            throw ControlSocketError.unsafeDirectory
        }
        guard Darwin.chmod(directoryPath, 0o700) == 0 else {
            throw ControlSocketError.unsafeDirectory
        }
    }

    private func prepareSocketPath(_ path: String) throws {
        var st = stat()
        if Darwin.lstat(path, &st) != 0 {
            if errno == ENOENT { return }
            throw ControlSocketError.ioError
        }
        guard (st.st_mode & S_IFMT) == S_IFSOCK else {
            throw ControlSocketError.nonSocketAtPath
        }
        if isLiveSocket(at: path) {
            throw ControlSocketError.inUse
        }
        guard Darwin.unlink(path) == 0 else {
            throw ControlSocketError.ioError
        }
    }

    private func isLiveSocket(at path: String) -> Bool {
        guard var address = try? ControlSocketAddress.makeSockAddr(path: path) else {
            return false
        }
        let probeFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD >= 0 else { return false }
        defer { Darwin.close(probeFD) }

        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(probeFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return status == 0
    }

    // MARK: - Accept & per-connection handling

    private func runAcceptLoop(listenFD: Int32, wakeReadFD: Int32) {
        defer {
            shutdownCondition.lock()
            acceptExited.withLock { $0 = true }
            shutdownCondition.broadcast()
            shutdownCondition.unlock()
        }

        while isRunning {
            var pollFDs = [
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
            ]
            let ready = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if pollFDs[1].revents != 0 || isRunning == false {
                break
            }
            guard (pollFDs[0].revents & Int16(POLLIN)) != 0 else {
                continue
            }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                continue
            }

            let admitted = state.withLock { s -> Bool in
                guard s.isRunning, s.activeConnectionCount < maximumConcurrentConnections else {
                    return false
                }
                s.activeConnectionCount += 1
                return true
            }
            guard admitted else {
                let busy = ControlResponse.failure(code: "busy", message: "Too many concurrent CLI connections.")
                if let data = try? ControlWire.encode(busy) {
                    try? ControlSocketAddress.configureSocket(
                        clientFD,
                        readTimeoutSeconds: readTimeoutSeconds,
                        writeTimeoutSeconds: writeTimeoutSeconds
                    )
                    try? ControlSocketIO.writeFrame(data, to: clientFD)
                }
                Darwin.close(clientFD)
                continue
            }

            let connectionID = UUID()
            let worker = Thread { [self] in
                self.handleConnection(clientFD, id: connectionID)
            }
            worker.name = "org.syrup.control.client"
            worker.start()
        }
    }

    private func handleConnection(_ clientFD: Int32, id: UUID) {
        defer {
            state.withLock { s in
                s.activeHandlers.removeValue(forKey: id)
                s.activeConnectionCount -= 1
            }
            Darwin.close(clientFD)
        }

        do {
            try ControlSocketAddress.configureSocket(
                clientFD,
                readTimeoutSeconds: readTimeoutSeconds,
                writeTimeoutSeconds: writeTimeoutSeconds
            )
            try ControlSocketAddress.verifyPeerUID(clientFD, expectedUID: expectedPeerUID)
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
        guard Darwin.pipe(&donePipe) == 0 else {
            return
        }
        let doneReadFD = donePipe[0]
        let doneWriteBox = Mutex<Int32>(donePipe[1])
        defer {
            Darwin.close(doneReadFD)
            let fdToClose = doneWriteBox.withLock { fd -> Int32 in
                let previous = fd
                fd = -1
                return previous
            }
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }

        let responseBox = Mutex<ControlResponse?>(nil)
        let handlerClosure = handler
        let task = Task {
            let response = await handlerClosure(request)
            responseBox.withLock { $0 = response }
            doneWriteBox.withLock { fd in
                guard fd >= 0 else { return }
                var signalByte: UInt8 = 1
                _ = Darwin.write(fd, &signalByte, 1)
            }
        }

        let registered = state.withLock { s -> Bool in
            guard s.isRunning else { return false }
            s.activeHandlers[id] = task
            return true
        }
        guard registered else {
            task.cancel()
            return
        }

        // Block in poll on both the completion self-pipe and client disconnect (0ms wakeup).
        while true {
            var pollFDs = [
                pollfd(fd: doneReadFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: clientFD, events: Int16(POLLIN | POLLHUP), revents: 0),
            ]
            let ready = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                task.cancel()
                return
            }
            if pollFDs[0].revents != 0 {
                break
            }
            if pollFDs[1].revents != 0 {
                var peekByte: UInt8 = 0
                let peeked = Darwin.recv(clientFD, &peekByte, 1, MSG_PEEK | MSG_DONTWAIT)
                let disconnected = (pollFDs[1].revents & Int16(POLLHUP | POLLERR)) != 0 || peeked == 0
                if disconnected {
                    task.cancel()
                    return
                }
            }
        }

        if let response = responseBox.withLock({ $0 }) {
            writeResponse(response, to: clientFD)
        }
    }

    private func writeResponse(_ response: ControlResponse, to fd: Int32) {
        guard let encoded = try? ControlWire.encode(response) else { return }
        try? ControlSocketIO.writeFrame(encoded, to: fd)
    }
}
