import Foundation
import Darwin

public struct SyncPeer: Equatable {
    public var key: String
    public var deviceID: String
    public var name: String
    public var channel: SyncChannel
    /// 局域网：host:port；蓝牙：MCPeerID.displayName
    public var endpoint: String

    public init(key: String, deviceID: String, name: String,
                channel: SyncChannel, endpoint: String) {
        self.key = key
        self.deviceID = deviceID
        self.name = name
        self.channel = channel
        self.endpoint = endpoint
    }
}

public protocol LANTransportDelegate: AnyObject {
    /// endpoint 是本次连接的真实来源地址；接收端回包时必须用它，
    /// 不能依赖 Bonjour 是否已经发现对方，否则配对确认会单向丢失。
    func lanTransport(_ transport: LANTransport, didReceive envelope: SyncEnvelope,
                      fromDeviceID deviceID: String, endpoint: String?)
    func lanTransport(_ transport: LANTransport, didUpdatePeers peers: [SyncPeer])
}

/// 同一局域网通道：Bonjour 广播 _durn-sync._tcp + TCP 长度前缀帧。
/// 只用 Foundation + POSIX socket，不依赖 Network.framework，便于在命令行自检里复用。
/// 数据不经过任何服务器：一端监听，另一端直连。
public final class LANTransport: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    public weak var delegate: LANTransportDelegate?

    private let identity: DeviceIdentity
    private let queue = DispatchQueue(label: "com.durn.sync.lan", attributes: .concurrent)
    private let lock = NSLock()
    private var running = false
    private var listenFD: Int32 = -1
    /// 真实监听端口：Bonjour 无法解析时，诊断可直连同一个 socket，
    /// 走的仍是生产 send / accept 路径，不伪造任何传输结果。
    public private(set) var boundPort: Int = 0
    private var published: NetService?
    private let browser = NetServiceBrowser()
    private var resolving: [String: NetService] = [:]
    private var peersByKey: [String: SyncPeer] = [:]

    public init(identity: DeviceIdentity) {
        self.identity = identity
        super.init()
        browser.delegate = self
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    public var peers: [SyncPeer] {
        lock.lock(); defer { lock.unlock() }
        return Array(peersByKey.values).sorted { $0.name < $1.name }
    }

    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { stop(); return }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_port = 0
        address.sin_addr.s_addr = 0
        let bindResult = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else { close(fd); stop(); return }

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard nameResult == 0 else { close(fd); stop(); return }

        let port = Int(UInt16(bigEndian: bound.sin_port))
        lock.lock()
        listenFD = fd
        boundPort = port
        lock.unlock()

        let service = NetService(domain: "local.", type: "_durn-sync._tcp.",
                                 name: "Durn-\(identity.deviceID.prefix(8))", port: Int32(port))
        service.delegate = self
        service.setTXTRecord(NetService.data(fromTXTRecord: [
            "id": Data(identity.deviceID.utf8),
            "n": Data(identity.deviceName.utf8),
            "v": Data("1".utf8)
        ]))
        service.schedule(in: .main, forMode: .default)
        service.publish()
        published = service

        browser.schedule(in: .main, forMode: .default)
        browser.searchForServices(ofType: "_durn-sync._tcp.", inDomain: "local.")

        queue.async { [weak self] in self?.acceptLoop() }
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        boundPort = 0
        running = false
        let service = published
        published = nil
        peersByKey.removeAll()
        resolving.removeAll()
        lock.unlock()

        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        service?.stop()
        service?.remove(from: .main, forMode: .default)
        browser.stop()
        browser.remove(from: .main, forMode: .default)
        delegate?.lanTransport(self, didUpdatePeers: [])
    }

    /// 向指定 endpoint（host:port）发送一个信封；每次同步单独建连，不常驻连接。
    public func send(_ envelope: SyncEnvelope, to endpoint: String) {
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        let parts = endpoint.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]) else { return }
        let host = String(parts[0])
        queue.async { self.connectAndSend(host: host, port: port, payload: data) }
    }

    // MARK: - Socket

    private func acceptLoop() {
        while isRunning {
            let fd = currentListenFD()
            guard fd >= 0 else { break }
            let client = accept(fd, nil, nil)
            if client < 0 {
                if isRunning { Thread.sleep(forTimeInterval: 0.05) }
                continue
            }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            queue.async { [weak self] in
                self?.readFrame(from: client)
                close(client)
            }
        }
    }

    private func currentListenFD() -> Int32 {
        lock.lock(); defer { lock.unlock() }
        return listenFD
    }

    private func readFrame(from fd: Int32) {
        let replyEndpoint = peerEndpoint(fd)
        guard let header = readExact(fd, 4) else { return }
        let length = header.withUnsafeBytes { raw -> UInt32 in
            let bytes = raw.bindMemory(to: UInt8.self)
            return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        }
        guard length > 0, length <= 8 * 1024 * 1024,
              let body = readExact(fd, Int(length)),
              let envelope = try? JSONDecoder().decode(SyncEnvelope.self, from: body) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.lanTransport(self, didReceive: envelope,
                                        fromDeviceID: envelope.deviceID,
                                        endpoint: replyEndpoint)
        }
    }

    /// 本次连接的真实来源 host:port，用于不依赖 Bonjour 的回包。
    private func peerEndpoint(_ fd: Int32) -> String? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getpeername(fd, $0, &length)
            }
        }
        guard result == 0 else { return nil }
        var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var raw = address.sin_addr
        guard inet_ntop(AF_INET, &raw, &host, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return "\(String(cString: host)):\(UInt16(bigEndian: address.sin_port))"
    }

    private func readExact(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var received = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while received < count {
                let n = recv(fd, base.advanced(by: received), count - received, 0)
                if n <= 0 { return false }
                received += n
            }
            return true
        }
        return ok ? data : nil
    }

    private func connectAndSend(host: String, port: Int, payload: Data) {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let address = info else { return }
        defer { freeaddrinfo(info) }

        let fd = socket(address.pointee.ai_family, address.pointee.ai_socktype, address.pointee.ai_protocol)
        guard fd >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        guard connect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen) == 0 else {
            close(fd)
            return
        }

        var frame = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(Data($0)) }
        frame.append(payload)
        frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < frame.count {
                let n = Darwin.send(fd, base.advanced(by: sent), frame.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
        close(fd)
    }

    // MARK: - Bonjour

    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard service.name != published?.name else { return }
        service.delegate = self
        resolving[service.name] = service
        service.resolve(withTimeout: 5)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        lock.lock()
        peersByKey = peersByKey.filter { $0.value.name != service.name }
        let snapshot = Array(peersByKey.values)
        lock.unlock()
        resolving.removeValue(forKey: service.name)
        delegate?.lanTransport(self, didUpdatePeers: snapshot)
    }

    public func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0 else { return }
        let txt = sender.txtRecordData().flatMap { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let peerID = txt["id"].flatMap { String(data: $0, encoding: .utf8) } ?? sender.name
        let name = txt["n"].flatMap { String(data: $0, encoding: .utf8) } ?? sender.name
        let endpoint = "\(host):\(sender.port)"
        let peer = SyncPeer(key: "lan|\(peerID)", deviceID: peerID, name: name,
                            channel: .lan, endpoint: endpoint)
        lock.lock()
        peersByKey[peer.key] = peer
        let snapshot = Array(peersByKey.values)
        lock.unlock()
        delegate?.lanTransport(self, didUpdatePeers: snapshot)
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.removeValue(forKey: sender.name)
    }
}
