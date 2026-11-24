import Foundation
import Darwin
import DurnProtocol

public enum IPCError: Error, CustomStringConvertible {
    case invalidSocketPath(String)
    case createFailed(String)
    case bindFailed(String)
    case listenFailed(String)
    case connectFailed(String)
    case sendFailed(String)
    case receiveFailed(String)
    case timeout
    case frameTooLarge(Int)
    case unexpectedEOF
    case invalidMessage(String)
    case peerRejected(String)
    case notRunning

    public var description: String {
        switch self {
        case .invalidSocketPath(let path): return "invalid socket path: \(path)"
        case .createFailed(let message): return "socket create failed: \(message)"
        case .bindFailed(let message): return "socket bind failed: \(message)"
        case .listenFailed(let message): return "socket listen failed: \(message)"
        case .connectFailed(let message): return "socket connect failed: \(message)"
        case .sendFailed(let message): return "socket send failed: \(message)"
        case .receiveFailed(let message): return "socket receive failed: \(message)"
        case .timeout: return "ipc timeout"
        case .frameTooLarge(let size): return "ipc frame too large: \(size)"
        case .unexpectedEOF: return "unexpected end of ipc stream"
        case .invalidMessage(let message): return "invalid ipc message: \(message)"
        case .peerRejected(let message): return "ipc peer rejected: \(message)"
        case .notRunning: return "ipc server not running"
        }
    }
}

public enum IPCFraming {
    public static let maxFrameSize = 4 * 1024 * 1024
    public static let headerSize = 4

    public static func encodeFrame(_ message: IPCMessage) throws -> Data {
        let payload = try message.encoded()
        guard payload.count <= maxFrameSize else {
            throw IPCError.frameTooLarge(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(payload)
        return data
    }

    public static func decodeFrame(_ payload: Data) throws -> IPCMessage {
        do {
            return try IPCMessage.decode(payload)
        } catch {
            throw IPCError.invalidMessage(error.localizedDescription)
        }
    }
}

enum SocketIO {
    static func setNoSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func writeAll(_ data: Data, to fd: Int32, timeoutMs: Int) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                guard waitWritable(fd, timeoutMs: timeoutMs) else { throw IPCError.timeout }
                let written = send(fd, base.advanced(by: offset), data.count - offset, 0)
                if written <= 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    throw IPCError.sendFailed(String(cString: strerror(errno)))
                }
                offset += written
            }
        }
    }

    static func readExact(_ count: Int, from fd: Int32, timeoutMs: Int) throws -> Data {
        var data = Data()
        data.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: min(count, 64 * 1024))
        var remaining = count
        while remaining > 0 {
            guard waitReadable(fd, timeoutMs: timeoutMs) else { throw IPCError.timeout }
            let chunk = min(buffer.count, remaining)
            let received = recv(fd, &buffer, chunk, 0)
            if received == 0 { throw IPCError.unexpectedEOF }
            if received < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw IPCError.receiveFailed(String(cString: strerror(errno)))
            }
            data.append(buffer, count: received)
            remaining -= received
        }
        return data
    }

    static func readFrame(from fd: Int32, timeoutMs: Int) throws -> IPCMessage? {
        let header: Data
        do {
            header = try readExact(4, from: fd, timeoutMs: timeoutMs)
        } catch IPCError.unexpectedEOF {
            return nil
        }
        let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        let size = Int(length)
        guard size > 0, size <= IPCFraming.maxFrameSize else {
            throw IPCError.frameTooLarge(size)
        }
        let payload = try readExact(size, from: fd, timeoutMs: timeoutMs)
        return try IPCFraming.decodeFrame(payload)
    }

    static func waitReadable(_ fd: Int32, timeoutMs: Int) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, Int32(timeoutMs))
        return result > 0
    }

    static func waitWritable(_ fd: Int32, timeoutMs: Int) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let result = poll(&descriptor, 1, Int32(timeoutMs))
        return result > 0
    }

    static func makeAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            throw IPCError.invalidSocketPath(path)
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                for index in 0..<bytes.count {
                    destination[index] = CChar(bitPattern: bytes[index])
                }
                destination[bytes.count] = 0
            }
        }
        return address
    }
}
