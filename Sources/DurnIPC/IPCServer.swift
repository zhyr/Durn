import Foundation
import Darwin
import DurnProtocol

/// 最小本机 IPC 服务端。
/// 安全约束：只接受与当前进程相同 uid 的对端（getpeereid），并设置 SO_NOSIGPIPE。
public final class IPCServer {
    public typealias Handler = (IPCMessage) -> IPCMessage?

    public let socketPath: String
    public var requestTimeoutMs: Int

    private let handler: Handler
    private var listenFD: Int32 = -1
    private let acceptQueue = DispatchQueue(label: "durn.ipc.accept")
    private let connectionQueue = DispatchQueue(label: "durn.ipc.connection", attributes: .concurrent)
    private let stateLock = NSLock()
    private var running = false

    public init(socketPath: String, requestTimeoutMs: Int = 3000, handler: @escaping Handler) {
        self.socketPath = socketPath
        self.requestTimeoutMs = requestTimeoutMs
        self.handler = handler
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !running else { return }

        let address = try SocketIO.makeAddress(path: socketPath)
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.createFailed(String(cString: strerror(errno)))
        }
        SocketIO.setNoSigPipe(fd)

        var mutableAddress = address
        let bindResult = withUnsafePointer(to: &mutableAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw IPCError.bindFailed(message)
        }

        // 只允许当前用户访问 socket 文件。
        chmod(socketPath, 0o600)

        guard listen(fd, 16) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            unlink(socketPath)
            throw IPCError.listenFailed(message)
        }

        listenFD = fd
        running = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        stateLock.unlock()

        guard wasRunning else { return }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        unlink(socketPath)
    }

    private func acceptLoop() {
        while isRunning {
            var clientAddress = sockaddr_un()
            var length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    accept(listenFD, sockaddrPointer, &length)
                }
            }
            guard clientFD >= 0 else {
                if isRunning {
                    usleep(10_000)
                    continue
                }
                break
            }
            SocketIO.setNoSigPipe(clientFD)

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            if getpeereid(clientFD, &peerUID, &peerGID) != 0 || peerUID != getuid() {
                close(clientFD)
                continue
            }

            connectionQueue.async { [weak self] in
                self?.serve(clientFD)
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        while true {
            let message: IPCMessage?
            do {
                message = try SocketIO.readFrame(from: fd, timeoutMs: requestTimeoutMs)
            } catch {
                return
            }
            guard let request = message else { return }

            if request.protocolVersion != IPCMessage.currentProtocolVersion {
                let error = IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "protocol_mismatch", message: "unsupported protocol \(request.protocolVersion)")
                )
                guard let frame = try? IPCFraming.encodeFrame(error) else { return }
                try? SocketIO.writeAll(frame, to: fd, timeoutMs: requestTimeoutMs)
                continue
            }

            guard let response = handler(request) else { continue }
            guard let frame = try? IPCFraming.encodeFrame(response) else { return }
            do {
                try SocketIO.writeAll(frame, to: fd, timeoutMs: requestTimeoutMs)
            } catch {
                return
            }
        }
    }
}
