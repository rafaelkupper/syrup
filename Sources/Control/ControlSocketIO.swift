import Darwin
import Foundation

/// Length-prefixed (`UInt32` big-endian) binary frame reader/writer over POSIX descriptors.
enum ControlSocketIO {
    typealias ReadFn = (Int32, UnsafeMutableRawPointer?, Int) -> Int
    typealias WriteFn = (Int32, UnsafeRawPointer?, Int) -> Int

    static func writeFrame(
        _ payload: Data,
        to fd: Int32,
        maximumBytes: Int = ControlWire.maximumFrameBytes
    ) throws {
        guard payload.isEmpty == false, payload.count <= maximumBytes else {
            throw ControlSocketError.frameTooLarge
        }
        var length = UInt32(payload.count).bigEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        try writeAll(header, to: fd)
        try writeAll(payload, to: fd)
    }

    static func readFrame(
        from fd: Int32,
        maximumBytes: Int = ControlWire.maximumFrameBytes
    ) throws -> Data {
        let header = try readExact(4, from: fd)
        let length = header.withUnsafeBytes { raw in
            UInt32(bigEndian: raw.loadUnaligned(as: UInt32.self))
        }
        guard length > 0 else {
            throw ControlSocketError.invalidFrame
        }
        guard Int(length) <= maximumBytes else {
            throw ControlSocketError.frameTooLarge
        }
        return try readExact(Int(length), from: fd)
    }

    static func writeAll(
        _ data: Data,
        to fd: Int32,
        writeCall: WriteFn = Darwin.write
    ) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = writeCall(fd, base.advanced(by: offset), data.count - offset)
                switch written {
                case 1...:
                    offset += written
                case -1 where errno == EINTR:
                    continue
                case -1 where errno == EAGAIN:
                    throw ControlSocketError.timedOut
                default:
                    throw ControlSocketError.ioError
                }
            }
        }
    }

    static func readExact(
        _ count: Int,
        from fd: Int32,
        readCall: ReadFn = Darwin.read
    ) throws -> Data {
        var buffer = Data(count: count)
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < count {
                let received = readCall(fd, base.advanced(by: offset), count - offset)
                switch received {
                case 1...:
                    offset += received
                case 0:
                    throw ControlSocketError.invalidFrame
                case -1 where errno == EINTR:
                    continue
                case -1 where errno == EAGAIN:
                    throw ControlSocketError.timedOut
                default:
                    throw ControlSocketError.ioError
                }
            }
        }
        return buffer
    }
}
