import Foundation
import Darwin
import DurnProtocol

/// Input Service → Core Service 的本机 IPC 客户端。
/// 采用 Unix Domain Socket + 4 字节长度前缀 JSON；请求超时不会阻塞输入事件线程。
public final class IPCClient {
    public let socketPath: String
    public var defaultTimeoutMs: Int

    private var fd: Int32 = -1
    private let lock = NSLock()

    public init(socketPath: String, defaultTimeoutMs: Int = 500) {
        self.socketPath = socketPath
        self.defaultTimeoutMs = defaultTimeoutMs
    }

    deinit {
        disconnect()
    }

    public func connect() throws {
        lock.lock()
        defer { lock.unlock() }
        try connectLocked()
    }

    public func disconnect() {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 {
            close(fd)
            fd = -1
        }
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0
    }

    public func call(_ message: IPCMessage, timeoutMs: Int? = nil) throws -> IPCMessage {
        lock.lock()
        defer { lock.unlock() }

        let timeout = timeoutMs ?? defaultTimeoutMs
        do {
            if fd < 0 {
                try connectLocked()
            }
            let frame = try IPCFraming.encodeFrame(message)
            try SocketIO.writeAll(frame, to: fd, timeoutMs: timeout)
            guard let response = try SocketIO.readFrame(from: fd, timeoutMs: timeout) else {
                throw IPCError.unexpectedEOF
            }
            guard response.requestID == message.requestID else {
                throw IPCError.invalidMessage("response request_id mismatch")
            }
            return response
        } catch {
            // 失败后关闭连接，下一次调用自动重连（Core Service 重启可恢复）。
            if fd >= 0 {
                close(fd)
                fd = -1
            }
            throw error
        }
    }

    private func connectLocked() throws {
        if fd >= 0 { return }
        let address = try SocketIO.makeAddress(path: socketPath)
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw IPCError.createFailed(String(cString: strerror(errno)))
        }
        SocketIO.setNoSigPipe(socketFD)

        var mutableAddress = address
        let result = withUnsafePointer(to: &mutableAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(socketFD, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let message = String(cString: strerror(errno))
            close(socketFD)
            throw IPCError.connectFailed(message)
        }
        fd = socketFD
    }
}
