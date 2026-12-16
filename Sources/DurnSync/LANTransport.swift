import Foundation
import Darwin

public struct SyncPeer: Equatable {
    public var key: String
    public var deviceID: String
    public var name: String
    public var channel: SyncChannel
    /// 局域网：host:port；蓝牙：MCPeerID.displayName
    public var endpoint: String
    /// 对方广播的真实硬件型号；旧版本对端没有该字段时为 nil。
    public var model: DeviceModel?
    /// 对方设备串码摘要（Bonjour / 蓝牙广播里的 d 字段）。
    /// 用于「同名 / 设备 ID 变化」时仍能确认这台机器就是已配对设备。
    public var pairDigest: String?

    public init(key: String, deviceID: String, name: String,
                channel: SyncChannel, endpoint: String,
                model: DeviceModel? = nil, pairDigest: String? = nil) {
        self.key = key
        self.deviceID = deviceID
        self.name = name
        self.channel = channel
        self.endpoint = endpoint
        self.model = model
        self.pairDigest = pairDigest
    }

    /// 同名设备靠型号区分：列表里始终显示「名称 · 型号（年份）」。
    public var displayName: String {
        guard let model else { return name }
        return "\(name) · \(model.displayName)"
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
    // 收帧诊断计数：区分「根本没连上来」「连上来但读帧失败」「读到但解析失败」。
    private var acceptedConnections = 0
    private var framesRead = 0
    private var readFailures = 0
    private var decodeFailures = 0

    /// 供端到端自检定位丢包层：0 个连接 = 对端没连上/没监听；连接数 > 帧数 = 读帧失败。
    public func frameStats() -> (accepted: Int, frames: Int, readFailures: Int, decodeFailures: Int) {
        lock.lock(); defer { lock.unlock() }
        return (acceptedConnections, framesRead, readFailures, decodeFailures)
    }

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
            "m": Data(identity.hardwareModel.utf8),
            "d": Data(identity.digest.utf8),
            "v": Data("1".utf8)
        ]))
        service.schedule(in: .main, forMode: .default)
        service.publish()
        published = service

        browser.schedule(in: .main, forMode: .default)
        browser.searchForServices(ofType: "_durn-sync._tcp.", inDomain: "local.")

        queue.async { [weak self] in self?.acceptLoop() }
    }

    /// 监听 socket 是否仍处于 LISTEN。
    ///
    /// 睡眠唤醒 / Wi-Fi 切换之后底层 socket 可能已被系统关闭，而 `running` 仍是 true：
    /// 旧实现没有检查入口，accept 会一直空转，表现为「进程在跑却永远收不到、也发现不到
    /// 对端」。上层据此做自愈重建。
    public var isListeningHealthy: Bool {
        lock.lock()
        let fd = listenFD
        let alive = running && fd >= 0
        lock.unlock()
        guard alive else { return false }
        // SO_ACCEPTCONN 在 Darwin 上不受支持：实测 getsockopt 返回 -1 / ENOPROTOOPT(42)，
        // 旧实现因此永远得到「不健康」，每 15 秒体检都会重建一次监听并弹一条提示。
        // 改读 TCP_CONNECTION_INFO 的真实链路状态：监听中 tcpi_state == TCPS_LISTEN，
        // socket 已被系统回收时 getsockopt 直接失败（EBADF）。
        var info = tcp_connection_info()
        var size = socklen_t(MemoryLayout<tcp_connection_info>.size)
        guard getsockopt(fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &size) == 0 else {
            return false
        }
        return info.tcpi_state == TCPS_LISTEN
    }

    /// 仅诊断使用：模拟「监听 socket 已失效但 running 仍为 true」的现场。
    public func simulateListenerDeathForDiagnostics() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 { close(fd) }
    }

    /// 重新发起 Bonjour 浏览。
    ///
    /// 长时间运行、睡眠唤醒、Wi-Fi 切换之后，mDNSResponder 可能静默停止回调：
    /// 进程还活着、TCP 监听也还在，但再也发现不到对端，表现为「一直在跑却永远
    /// 显示设备不在线」。旧实现没有任何恢复入口，这里提供显式重启浏览。
    public func restartBrowsing() {
        lock.lock()
        let isRunning = running && listenFD >= 0
        lock.unlock()
        guard isRunning else { return }
        browser.stop()
        browser.searchForServices(ofType: "_durn-sync._tcp.", inDomain: "local.")
    }

    public func stop() {        lock.lock()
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
    /// completion 报告「是否真的完成 TCP 建连并写完整帧」，供配对重发等真实链路重试使用；
    /// 只做远期通知，不会阻塞调用方。
    public func send(_ envelope: SyncEnvelope, to endpoint: String,
                     completion: ((Bool) -> Void)? = nil) {
        func finish(_ ok: Bool) {
            guard let completion else { return }
            DispatchQueue.main.async { completion(ok) }
        }
        guard let data = try? JSONEncoder().encode(envelope) else { finish(false); return }
        let parts = endpoint.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]), !parts[0].isEmpty else {
            finish(false)
            return
        }
        let host = String(parts[0])
        queue.async {
            // 本地网络首包偶发连不上（对端监听刚就绪、Wi-Fi 切换）：同一帧在
            // 传输层先自动重试一次，避免快照 / 传送这类单次消息静默丢失。
            var ok = self.connectAndSend(host: host, port: port, payload: data)
            if !ok {
                Thread.sleep(forTimeInterval: 0.3)
                ok = self.connectAndSend(host: host, port: port, payload: data)
            }
            if let completion {
                DispatchQueue.main.async { completion(ok) }
            }
        }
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
            lock.lock(); acceptedConnections += 1; lock.unlock()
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
        guard let header = readExact(fd, 4) else { recordReadFailure(); return }
        let length = header.withUnsafeBytes { raw -> UInt32 in
            let bytes = raw.bindMemory(to: UInt8.self)
            return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        }
        guard length > 0, length <= 8 * 1024 * 1024,
              let body = readExact(fd, Int(length)) else { recordReadFailure(); return }
        guard let envelope = try? JSONDecoder().decode(SyncEnvelope.self, from: body) else {
            lock.lock(); decodeFailures += 1; lock.unlock()
            return
        }
        lock.lock(); framesRead += 1; lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.lanTransport(self, didReceive: envelope,
                                        fromDeviceID: envelope.deviceID,
                                        endpoint: replyEndpoint)
        }
    }

    private func recordReadFailure() {
        lock.lock(); readFailures += 1; lock.unlock()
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

    /// 真实 TCP 建连 + 完整写入。返回 false 时调用方可以重发：
    /// 本地网络首包偶发不可达时，不能把「发了」当成「送到了」。
    private func connectAndSend(host: String, port: Int, payload: Data) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let address = info else {
            return false
        }
        defer { freeaddrinfo(info) }

        let fd = socket(address.pointee.ai_family, address.pointee.ai_socktype, address.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // 非阻塞 connect + 3 秒超时：阻塞 connect 在本机网络切换 / 对端掉线时
        // 可能挂起数十秒，会让配对请求看起来像「石沉大海」。
        let originalFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK)
        var connected = connect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen) == 0
        if !connected {
            guard errno == EINPROGRESS else { close(fd); return false }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&descriptor, 1, 3000) > 0 else { close(fd); return false }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0,
                  socketError == 0 else { close(fd); return false }
            connected = true
        }
        guard connected else { close(fd); return false }
        _ = fcntl(fd, F_SETFL, originalFlags)

        var frame = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(Data($0)) }
        frame.append(payload)
        let written = frame.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var sent = 0
            while sent < frame.count {
                let n = Darwin.send(fd, base.advanced(by: sent), frame.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
        close(fd)
        return written
    }

    // MARK: - Bonjour

    /// 浏览被系统停掉（网络切换 / mDNS 异常）时必须自愈，否则进程还在跑却永远
    /// 发现不到对端——用户看到的就是「设备不在线」。
    public func netServiceBrowser(_ browser: NetServiceBrowser,
                                  didNotSearch errorDict: [String: NSNumber]) {
        lock.lock()
        let isRunning = running && listenFD >= 0
        lock.unlock()
        guard isRunning else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.restartBrowsing()
        }
    }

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
        let model = txt["m"].flatMap { String(data: $0, encoding: .utf8) }
            .flatMap { $0.isEmpty ? nil : DeviceModel.resolve(identifier: $0) }
        let endpoint = "\(host):\(sender.port)"
        let digest = txt["d"].flatMap { String(data: $0, encoding: .utf8) }
        let peer = SyncPeer(key: "lan|\(peerID)", deviceID: peerID, name: name,
                            channel: .lan, endpoint: endpoint, model: model,
                            pairDigest: (digest?.isEmpty ?? true) ? nil : digest)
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
