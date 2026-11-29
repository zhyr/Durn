import Foundation

public struct SyncPendingRequest: Equatable {
    public var kind: String          // "pair" | "sync" | "transfer"
    public var deviceID: String
    public var deviceName: String
    public var detail: String
    public var preview: String
    public var payload: [SyncRecord]
    /// 配对请求里对方自己的串码摘要，确认后写入配对表用于后续报文校验。
    public var digest: String
}

public struct SyncStatus: Equatable {
    public var running: Bool
    public var lanRunning: Bool
    public var bluetoothRunning: Bool
    public var deviceCode: String
    public var deviceName: String
    public var discoveredCount: Int
    public var pairedCount: Int
    public var localRecordCount: Int
    public var lastSyncDescription: String
}

/// 同步结果的结构化描述。UI 不再靠字符串猜「成功还是失败」，
/// 全局提示据此选择 info / success / warning / error 与停留时长。
public struct SyncOutcome: Equatable {
    public enum Kind: String, Equatable {
        case info, success, warning, failure
    }

    public var kind: Kind
    public var message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// 同步通道健康快照。把「连接还在不在」从持续状态变成可比较的边沿，
/// 避免每次界面刷新都把同一条状态当成新通知重复推送。
public struct SyncHealthSnapshot: Equatable {
    public var enabled: Bool
    public var lanRequested: Bool
    public var bluetoothRequested: Bool
    public var lanRunning: Bool
    public var bluetoothRunning: Bool
    /// 用户主动停止或关闭同步时不算「断开」，不应弹失败提示。
    public var stoppedByUser: Bool

    public init(enabled: Bool, lanRequested: Bool, bluetoothRequested: Bool,
                lanRunning: Bool, bluetoothRunning: Bool, stoppedByUser: Bool) {
        self.enabled = enabled
        self.lanRequested = lanRequested
        self.bluetoothRequested = bluetoothRequested
        self.lanRunning = lanRunning
        self.bluetoothRunning = bluetoothRunning
        self.stoppedByUser = stoppedByUser
    }
}

public enum SyncHealth {
    /// 返回从上一快照到当前快照中断开的通道名称。
    /// 只有「上次在跑、这次没跑、同步仍启用且通道仍被要求」才算断开；
    /// 首次观察（previous == nil）、主动停止、关闭通道、关闭同步都不算。
    public static func disconnectedChannels(previous: SyncHealthSnapshot?,
                                            current: SyncHealthSnapshot) -> [String] {
        guard let previous,
              previous.enabled, current.enabled,
              !previous.stoppedByUser, !current.stoppedByUser else { return [] }
        var names: [String] = []
        if current.lanRequested && previous.lanRunning && !current.lanRunning {
            names.append("局域网")
        }
        if current.bluetoothRequested && previous.bluetoothRunning && !current.bluetoothRunning {
            names.append("蓝牙")
        }
        return names
    }
}

/// 本地跨设备同步编排器。
///
/// 设计约束（来自 PRD 8.2 / 13.1 / Phase 4）：
/// - 只在用户主动打开「设备与同步」设置页时启动，输入进程不持有它，
///   任何网络行为都不在输入事件的同步关键路径上；
/// - 串码明文永不上线，只传 FNV 摘要；
/// - 配对、数据写入、隔空传送都必须经过接收端确认；
/// - 同步失败不影响本地数据，冲突保留两份不静默覆盖。
public final class LocalSyncCoordinator: NSObject, LANTransportDelegate, BluetoothTransportDelegate {
    private let identityStore: DeviceIdentityStore
    private let store: SyncStore
    private let identity: DeviceIdentity
    private let airTransferCodes: DurnAirTransferCodeStore
    private let lan: LANTransport
    private let bluetooth: BluetoothTransport
    private let lock = NSLock()

    private var lanPeers: [SyncPeer] = []
    /// 最近一次真实入站连接的来源地址。Bonjour 尚未发现对方时，回包仍能送达。
    private var lanReplyEndpoints: [String: String] = [:]
    private var bluetoothPeers: [SyncPeer] = []
    private var lastReceivedFrom: [String: SyncChannel] = [:]

    /// UI 回调：发现设备、状态变化、收到需要人工确认的请求。
    public var onChange: (() -> Void)?
    public var onPendingRequest: ((SyncPendingRequest) -> Void)?
    public private(set) var pending: SyncPendingRequest?
    public private(set) var lastOutcome = SyncOutcome(kind: .info, message: "尚未启动同步")
    /// 结果版本号：每发布一次结果 +1，UI 据此识别「是否是新事件」，
    /// 同一条失败文案重复刷新时不会重复弹提示。
    public private(set) var outcomeRevision = 0
    /// 用户是否主动停止。用于区分「用户关掉」与「通道意外断开」。
    public private(set) var stoppedByUser = false
    public var lastMessage: String { lastOutcome.message }

    /// 同步状态与结果统一从这里写入，保证 UI 拿到的级别与文案同源。
    private func publishOutcome(_ message: String, kind: SyncOutcome.Kind = .info) {
        lastOutcome = SyncOutcome(kind: kind, message: message)
        outcomeRevision += 1
    }

    public init(
        identityStore: DeviceIdentityStore = DeviceIdentityStore(),
        store: SyncStore = SyncStore(),
        airTransferCodes: DurnAirTransferCodeStore = DurnAirTransferCodeStore()
    ) {
        self.identityStore = identityStore
        self.store = store
        self.identity = identityStore.load()
        self.airTransferCodes = airTransferCodes
        self.lan = LANTransport(identity: identity)
        self.bluetooth = BluetoothTransport(identity: identity)
        super.init()
        lan.delegate = self
        bluetooth.delegate = self
    }

    public var deviceCode: String { identity.pairCode }
    public var deviceName: String { identity.deviceName }
    public var deviceID: String { identity.deviceID }
    public var syncStore: SyncStore { store }
    public var airTransferCodeStore: DurnAirTransferCodeStore { airTransferCodes }

    /// 仅诊断使用：真实监听的 TCP 端口。Bonjour 解析失败时用直连端口建立 peer，
    /// 报文仍走生产 send / accept 与长度前缀帧，不伪造任何传输结果。
    public var lanListenPortForDiagnostics: Int { lan.boundPort }

    /// 仅诊断使用：注入一个由真实监听端口构造的 peer。生产代码不要调用。
    public func injectPeerForDiagnostics(_ peer: SyncPeer) {
        lock.lock()
        lanPeers = [peer]
        lock.unlock()
        onChange?()
    }

    // MARK: - 生命周期

    public func start() {
        stoppedByUser = false
        let state = store.state()
        guard state.enabled else {
            // 关闭同步是用户状态选择，不是失败事件；UI 不应弹 warning。
            publishOutcome("同步未启用，默认关闭")
            onChange?()
            return
        }
        if state.lanEnabled { lan.start() }
        if state.bluetoothEnabled { bluetooth.start() }
        // 请求了通道但实际没起来时必须如实报失败，不能显示「已启动」。
        var failed: [String] = []
        if state.lanEnabled && !lan.isRunning { failed.append("局域网") }
        if state.bluetoothEnabled && !bluetooth.isRunning { failed.append("蓝牙") }
        if failed.isEmpty {
            publishOutcome("已启动：\(state.lanEnabled ? "局域网 " : "")\(state.bluetoothEnabled ? "蓝牙" : "")")
        } else {
            publishOutcome("\(failed.joined(separator: " / "))通道未能启动，请检查网络后重试",
                           kind: .failure)
        }
        onChange?()
    }

    public func restart() {
        lan.stop()
        bluetooth.stop()
        start()
    }

    public func stop() {
        stoppedByUser = true
        lan.stop()
        bluetooth.stop()
        publishOutcome("同步已停止")
        onChange?()
    }

    public func updateState(_ mutate: (inout SyncState) -> Void) {
        store.updateState(mutate)
        restart()
    }

    // MARK: - 状态查询

    public var discoveredPeers: [SyncPeer] {
        lock.lock(); defer { lock.unlock() }
        var merged: [String: SyncPeer] = [:]
        for peer in lanPeers + bluetoothPeers { merged[peer.key] = peer }
        return Array(merged.values).sorted { $0.name < $1.name }
    }

    public func isPaired(_ deviceID: String) -> Bool {
        store.state().pairedDevices.contains { $0.deviceID == deviceID && $0.trusted }
    }

    public func status() -> SyncStatus {
        let state = store.state()
        var last = "尚未同步"
        if let date = state.lastSyncAt {
            let formatter = DateFormatter()
            formatter.dateFormat = "MM-dd HH:mm:ss"
            last = formatter.string(from: Date(timeIntervalSince1970: date))
        }
        return SyncStatus(
            running: lan.isRunning || bluetooth.isRunning,
            lanRunning: lan.isRunning,
            bluetoothRunning: bluetooth.isRunning,
            deviceCode: identity.pairCode,
            deviceName: identity.deviceName,
            discoveredCount: discoveredPeers.count,
            pairedCount: state.pairedDevices.count,
            localRecordCount: store.records().count,
            lastSyncDescription: last
        )
    }

    // MARK: - 本地数据接入

    public func ingestLocal(_ records: [SyncRecord]) {
        store.ingest(records)
        onChange?()
    }

    // MARK: - 主动动作

    // MARK: - 隔空传送连接码（K-031）

    /// 生成 / 覆盖本机 6 位连接码；旧码立即失效。
    @discardableResult
    public func issueAirTransferCode(now: Double = Date().timeIntervalSince1970) -> DurnAirTransferCode {
        airTransferCodes.issue(deviceID: identity.deviceID, deviceName: identity.deviceName, now: now)
    }

    public func activeAirTransferCode(now: Double = Date().timeIntervalSince1970) -> DurnAirTransferCode? {
        airTransferCodes.active(at: now)
    }

    public func invalidateAirTransferCode() { airTransferCodes.invalidate() }

    /// 连接码配对的结果：UI 与诊断都用它，避免出现「点了没反应」的假动作。
    public enum AirTransferConnectResult: Equatable {
        case sent(peerName: String)
        case invalidCode
        case noPeers
        case needsPeerSelection
        case peerOffline
    }

    /// 在另一台设备上输入本机连接码后发起真实配对请求。
    /// peerKey 为空时：只有恰好发现一台设备才自动选中，否则要求用户明确选设备。
    public func connect(withAirTransferCode raw: String,
                        peerKey: String? = nil) -> AirTransferConnectResult {
        guard DurnAirTransferCodePolicy.isValidInput(raw) else { return .invalidCode }
        let code = DurnAirTransferCodePolicy.normalize(raw)
        let peers = discoveredPeers
        guard !peers.isEmpty else { return .noPeers }
        let peer: SyncPeer?
        if let peerKey {
            peer = peers.first { $0.key == peerKey }
            guard peer != nil else { return .peerOffline }
        } else if peers.count == 1 {
            peer = peers.first
        } else {
            return .needsPeerSelection
        }
        guard let peer else { return .peerOffline }
        pair(peerKey: peer.key, code: code)
        return .sent(peerName: peer.name)
    }

    /// 向一台已发现的设备发起配对。code 是**对方设备上显示的串码**（持久串码或 6 位连接码）。
    public func pair(peerKey: String, code: String) {
        guard let peer = discoveredPeers.first(where: { $0.key == peerKey }) else {
            publishOutcome("设备不在线", kind: .failure)
            onChange?()
            return
        }
        let digest = DeviceCode.digest(code)
        let envelope = SyncEnvelope(
            kind: .pairRequest,
            deviceID: identity.deviceID,
            deviceName: identity.deviceName,
            pairDigest: identity.digest,
            channel: peer.channel,
            note: digest
        )
        send(envelope, to: peer)
        publishOutcome("已向 \(peer.name) 发送配对请求，等待对方确认")
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .pairRequest, channel: peer.channel,
            peerName: peer.name, scopeNames: [], recordCount: 0, confirmed: true,
            result: "本机发起，串码摘要校验由接收端完成"))
        onChange?()
    }

    /// 向所有已配对且在线的设备发送本地快照。
    public func syncNow() {
        let state = store.state()
        let records = store.export(scopes: state.scopes)
        var sent = 0
        for peer in discoveredPeers where isPaired(peer.deviceID) {
            let envelope = SyncEnvelope(
                kind: .snapshot,
                deviceID: identity.deviceID,
                deviceName: identity.deviceName,
                pairDigest: identity.digest,
                channel: peer.channel,
                scopes: Array(state.scopes).sorted { $0.rawValue < $1.rawValue },
                records: records
            )
            send(envelope, to: peer)
            sent += 1
        }
        store.updateState { $0.lastSyncAt = Date().timeIntervalSince1970 }
        if sent == 0 {
            publishOutcome("没有在线的已配对设备，本地数据未受影响", kind: .failure)
        } else {
            publishOutcome("已向 \(sent) 台设备发送 \(records.count) 条记录", kind: .success)
        }
        onChange?()
    }

    /// 剪贴板同步 / 隔空传送：都作为需接收端确认的 transferRequest。
    public func sendText(_ text: String, scope: SyncScope = .clipboard, note: String = "剪贴板同步") {
        guard !text.isEmpty else { return }
        let record = SyncRecord(id: "transfer_\(UUID().uuidString)", scope: scope,
                                content: text, deviceID: identity.deviceID)
        let peers = discoveredPeers.filter { isPaired($0.deviceID) }
        guard !peers.isEmpty else {
            publishOutcome("没有在线的已配对设备", kind: .failure)
            onChange?()
            return
        }
        for peer in peers {
            let envelope = SyncEnvelope(
                kind: .transferRequest,
                deviceID: identity.deviceID,
                deviceName: identity.deviceName,
                pairDigest: identity.digest,
                channel: peer.channel,
                scopes: [scope],
                records: [record],
                note: note
            )
            send(envelope, to: peer)
        }
        publishOutcome("已发送 \(note)，等待接收端确认", kind: .success)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferRequest, channel: .lan,
            peerName: peers.map(\.name).joined(separator: ","), scopeNames: [scope.displayName],
            recordCount: 1, confirmed: true, result: "本机主动发送"))
        onChange?()
    }

    /// 定向隔空传送：只发给一台在线且已配对的设备，不广播。
    /// 目标不在线 / 未配对时明确回报失败，绝不悄悄改成「发给所有人」。
    public func sendText(_ text: String, to deviceID: String, note: String = "隔空传送") {
        guard !text.isEmpty else { return }
        guard let peer = discoveredPeers.first(where: {
            $0.deviceID == deviceID && isPaired($0.deviceID)
        }) else {
            publishOutcome("目标设备不在线或未配对，未发送", kind: .failure)
            onChange?()
            return
        }
        let record = SyncRecord(id: "transfer_\(UUID().uuidString)", scope: .clipboard,
                                content: text, deviceID: identity.deviceID)
        let envelope = SyncEnvelope(
            kind: .transferRequest, deviceID: identity.deviceID, deviceName: identity.deviceName,
            pairDigest: identity.digest, channel: peer.channel, scopes: [.clipboard],
            records: [record], note: note)
        send(envelope, to: peer)
        publishOutcome("已向 \(peer.name) 发送 \(note)，等待接收端确认", kind: .success)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferRequest,
            channel: peer.channel, peerName: peer.name, scopeNames: [SyncScope.clipboard.displayName],
            recordCount: 1, confirmed: true, result: "本机定向发送"))
        onChange?()
    }

    // MARK: - 接收与确认

    private func receive(_ envelope: SyncEnvelope, deviceID: String, channel: SyncChannel) {
        guard envelope.isValid else {
            publishOutcome("丢弃校验失败的报文", kind: .failure)
            onChange?()
            return
        }
        guard envelope.protocolVersion == 1 else {
            publishOutcome("丢弃不兼容协议版本", kind: .failure)
            onChange?()
            return
        }
        lock.lock()
        lastReceivedFrom[deviceID] = channel
        lock.unlock()

        switch envelope.kind {
        case .pairRequest:
            handlePairRequest(envelope, channel: channel)
        case .pairAccept:
            handlePairAccept(envelope)
        case .pairReject:
            publishOutcome("\(envelope.deviceName) 拒绝了配对", kind: .warning)
            appendAudit(envelope, result: lastMessage, confirmed: false)
        case .snapshot, .delta:
            handleSnapshot(envelope, channel: channel)
        case .transferRequest:
            handleTransfer(envelope, channel: channel)
        case .transferAccept:
            publishOutcome("\(envelope.deviceName) 已接收内容", kind: .success)
            appendAudit(envelope, result: lastMessage, confirmed: true)
        case .transferReject:
            publishOutcome("\(envelope.deviceName) 拒绝了接收", kind: .warning)
            appendAudit(envelope, result: lastMessage, confirmed: false)
        case .hello, .ping, .ack:
            publishOutcome("收到 \(envelope.deviceName) 的 \(envelope.kind.rawValue)")
        }
        onChange?()
    }

    private func handlePairRequest(_ envelope: SyncEnvelope, channel: SyncChannel) {
        // note 是发起方输入的串码摘要。两条通道都真实校验：
        // ① 持久设备串码 DURN-XXXX-XXXX（旧协议，保持兼容）；
        // ② 隔空传送的 6 位临时连接码（5 分钟 TTL、成功后即作废）。
        // 临时码只在「摘要确实等于当前有效码」时才被消费，错误输入不会误伤正确码。
        let now = Date().timeIntervalSince1970
        let matchesPersistent = envelope.note == identity.digest
        let matchesTemporary = matchesPersistent ? false
            : airTransferCodes.consumeIfMatching(digest: envelope.note ?? "", at: now)
        guard matchesPersistent || matchesTemporary else {
            reply(.pairReject, to: envelope, channel: channel)
            publishOutcome("拒绝 \(envelope.deviceName) 的配对：串码不匹配或连接码已过期", kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        // 连接码本身就是双向授权凭证：发起方在 5 分钟内输入本机屏幕上的一次性码，
        // 等价于本机已经授权它连接。若仍要求本机二次确认，发起方会显示成功而本机
        // 停在「等待确认」，出现「只有一方提示连接成功」的单边状态。
        if matchesTemporary {
            commitPair(deviceID: envelope.deviceID, name: envelope.deviceName,
                       digest: envelope.pairDigest, envelope: envelope, channel: channel)
            return
        }
        let request = SyncPendingRequest(
            kind: "pair", deviceID: envelope.deviceID, deviceName: envelope.deviceName,
            detail: "对方已正确输入本机串码，是否信任这台设备？",
            preview: "", payload: [], digest: envelope.pairDigest
        )
        if store.state().requireReceiveConfirmation {
            pending = request
            onPendingRequest?(request)
            publishOutcome("收到 \(envelope.deviceName) 的配对请求，等待你确认")
        } else {
            commitPair(deviceID: envelope.deviceID, name: envelope.deviceName,
                       digest: envelope.pairDigest, envelope: envelope, channel: channel)
        }
    }

    private func handlePairAccept(_ envelope: SyncEnvelope) {
        store.updateState { state in
            if let index = state.pairedDevices.firstIndex(where: { $0.deviceID == envelope.deviceID }) {
                state.pairedDevices[index].pairDigest = envelope.pairDigest
                state.pairedDevices[index].trusted = true
                state.pairedDevices[index].lastSeen = Date().timeIntervalSince1970
            } else {
                state.pairedDevices.append(PairedDevice(
                    deviceID: envelope.deviceID, name: envelope.deviceName,
                    pairDigest: envelope.pairDigest, lastSeen: Date().timeIntervalSince1970,
                    trusted: true))
            }
        }
        publishOutcome("已与 \(envelope.deviceName) 完成配对", kind: .success)
        appendAudit(envelope, result: lastMessage, confirmed: true)
        postPairNotification(peer: envelope.deviceName, initiator: true)
    }

    private func handleSnapshot(_ envelope: SyncEnvelope, channel: SyncChannel) {
        guard isTrusted(envelope) else {
            publishOutcome("拒绝未配对设备的同步数据", kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        let state = store.state()
        let allowed = Set(envelope.scopes).intersection(state.scopes)
        let filtered = envelope.records.filter { allowed.contains($0.scope) }
        if state.requireReceiveConfirmation {
            pending = SyncPendingRequest(
                kind: "sync", deviceID: envelope.deviceID, deviceName: envelope.deviceName,
                detail: "收到 \(filtered.count) 条记录，是否合并到本地？冲突记录会保留两份。",
                preview: "", payload: filtered, digest: envelope.pairDigest)
            onPendingRequest?(pending!)
            publishOutcome("收到 \(envelope.deviceName) 的同步数据，等待你确认")
        } else {
            _ = applyRecords(filtered, peerName: envelope.deviceName, channel: channel, confirmed: false)
        }
    }

    private func handleTransfer(_ envelope: SyncEnvelope, channel: SyncChannel) {
        guard isTrusted(envelope) else {
            publishOutcome("拒绝未配对设备的传送内容", kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        let preview = envelope.records.first?.content.prefix(60).description ?? ""
        pending = SyncPendingRequest(
            kind: "transfer", deviceID: envelope.deviceID, deviceName: envelope.deviceName,
            detail: envelope.note ?? "隔空传送",
            preview: String(preview), payload: envelope.records, digest: envelope.pairDigest)
        onPendingRequest?(pending!)
        publishOutcome("收到 \(envelope.deviceName) 的内容，等待你确认接收")
    }

    /// UI 对用户确认 / 拒绝的回应。
    public func confirmPending(accept: Bool) {
        guard let request = pending else { return }
        pending = nil
        let channel: SyncChannel = {
            lock.lock(); defer { lock.unlock() }
            return lastReceivedFrom[request.deviceID] ?? .lan
        }()
        guard accept else {
            let kind: SyncMessageKind = request.kind == "pair" ? .pairReject : .transferReject
            let envelope = SyncEnvelope(kind: kind, deviceID: identity.deviceID,
                                        deviceName: identity.deviceName, pairDigest: identity.digest,
                                        channel: channel)
            sendToDevice(envelope, deviceID: request.deviceID)
            publishOutcome("已拒绝 \(request.deviceName) 的请求")
            onChange?()
            return
        }

        switch request.kind {
        case "pair":
            commitPair(deviceID: request.deviceID, name: request.deviceName,
                       digest: request.digest, envelope: nil, channel: channel)
        case "sync":
            _ = applyRecords(request.payload, peerName: request.deviceName, channel: channel, confirmed: true)
            publishOutcome("已合并 \(request.payload.count) 条记录", kind: .success)
        case "transfer":
            store.ingest(request.payload)
            let envelope = SyncEnvelope(kind: .transferAccept, deviceID: identity.deviceID,
                                        deviceName: identity.deviceName, pairDigest: identity.digest,
                                        channel: channel)
            sendToDevice(envelope, deviceID: request.deviceID)
            publishOutcome("已接收 \(request.deviceName) 的内容", kind: .success)
            // 实际写入剪贴板由设置窗口执行（DurnSync 不依赖 AppKit）。
            NotificationCenter.default.post(
                name: LocalSyncCoordinator.didAcceptTransferNotification,
                object: nil,
                userInfo: ["text": request.payload.first?.content ?? "", "from": request.deviceName])
        default:
            break
        }
        onChange?()
    }

    private func commitPair(deviceID: String, name: String, digest: String,
                            envelope: SyncEnvelope?, channel: SyncChannel) {
        let remoteDigest = envelope?.pairDigest ?? digest
        store.updateState { state in
            if let index = state.pairedDevices.firstIndex(where: { $0.deviceID == deviceID }) {
                state.pairedDevices[index].pairDigest = remoteDigest
                state.pairedDevices[index].trusted = true
                state.pairedDevices[index].lastSeen = Date().timeIntervalSince1970
            } else {
                state.pairedDevices.append(PairedDevice(
                    deviceID: deviceID, name: name, pairDigest: remoteDigest,
                    lastSeen: Date().timeIntervalSince1970, trusted: true))
            }
        }
        let reply = SyncEnvelope(kind: .pairAccept, deviceID: identity.deviceID,
                                 deviceName: identity.deviceName, pairDigest: identity.digest,
                                 channel: channel)
        sendToDevice(reply, deviceID: deviceID)
        publishOutcome("已与 \(name) 完成配对", kind: .success)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .pairAccept, channel: channel,
            peerName: name, scopeNames: [], recordCount: 0, confirmed: true,
            result: lastMessage))
        // 接收端同样要提示「已连接」，否则只有发起方能看到成功。
        postPairNotification(peer: name, initiator: false)
    }

    /// 配对成功在两侧各广播一次，UI 用它刷新连接提示。
    private func postPairNotification(peer: String, initiator: Bool) {
        NotificationCenter.default.post(
            name: LocalSyncCoordinator.didPairNotification, object: nil,
            userInfo: ["peer": peer, "initiator": initiator])
    }

    private func applyRecords(_ records: [SyncRecord], peerName: String,
                              channel: SyncChannel, confirmed: Bool) -> MergeResult {
        let result = store.apply(remote: records, peerName: peerName,
                                 channel: channel, confirmed: confirmed)
        store.updateState { $0.lastSyncAt = Date().timeIntervalSince1970 }
        publishOutcome("应用 \(result.appliedRemote) 条，冲突 \(result.conflicts.count) 条，两份均已保留",
             kind: result.conflicts.isEmpty ? .success : .warning)
        return result
    }

    // MARK: - 传输辅助

    private func isTrusted(_ envelope: SyncEnvelope) -> Bool {
        guard let device = store.state().pairedDevices.first(where: { $0.deviceID == envelope.deviceID }),
              device.trusted else { return false }
        // 空摘要只可能来自旧版本配对记录，必须重新配对，不放宽校验。
        return !device.pairDigest.isEmpty && device.pairDigest == envelope.pairDigest
    }

    private func reply(_ kind: SyncMessageKind, to envelope: SyncEnvelope, channel: SyncChannel) {
        let response = SyncEnvelope(kind: kind, deviceID: identity.deviceID,
                                    deviceName: identity.deviceName, pairDigest: identity.digest,
                                    channel: channel)
        sendToDevice(response, deviceID: envelope.deviceID)
    }

    private func send(_ envelope: SyncEnvelope, to peer: SyncPeer) {
        switch peer.channel {
        case .lan: lan.send(envelope, to: peer.endpoint)
        case .bluetooth: bluetooth.send(envelope, to: peer.endpoint)
        }
    }

    private func sendToDevice(_ envelope: SyncEnvelope, deviceID: String) {
        if let peer = discoveredPeers.first(where: { $0.deviceID == deviceID }) {
            send(envelope, to: peer)
            return
        }
        // 对方刚发来请求但 Bonjour 还没发现它：用真实入站地址回包，
        // 保证配对确认 / 同步回执不会单向丢失。
        lock.lock()
        let endpoint = lanReplyEndpoints[deviceID]
        lock.unlock()
        guard let endpoint else { return }
        let peer = SyncPeer(key: "lan|\(deviceID)", deviceID: deviceID,
                            name: envelope.deviceName, channel: .lan, endpoint: endpoint)
        send(envelope, to: peer)
    }

    private func appendAudit(_ envelope: SyncEnvelope, result: String, confirmed: Bool) {
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: envelope.kind, channel: envelope.channel,
            peerName: envelope.deviceName, scopeNames: envelope.scopes.map(\.displayName),
            recordCount: envelope.records.count, confirmed: confirmed, result: result))
    }

    // MARK: - Delegate

    public func lanTransport(_ transport: LANTransport, didReceive envelope: SyncEnvelope,
                             fromDeviceID deviceID: String, endpoint: String?) {
        if let endpoint, !endpoint.isEmpty {
            lock.lock(); lanReplyEndpoints[deviceID] = endpoint; lock.unlock()
        }
        receive(envelope, deviceID: deviceID, channel: .lan)
    }

    public func lanTransport(_ transport: LANTransport, didUpdatePeers peers: [SyncPeer]) {
        lock.lock(); lanPeers = peers; lock.unlock()
        onChange?()
    }

    public func bluetoothTransport(_ transport: BluetoothTransport, didReceive envelope: SyncEnvelope, fromDeviceID deviceID: String) {
        receive(envelope, deviceID: deviceID, channel: .bluetooth)
    }

    public func bluetoothTransport(_ transport: BluetoothTransport, didUpdatePeers peers: [SyncPeer]) {
        lock.lock(); bluetoothPeers = peers; lock.unlock()
        onChange?()
    }

    public static let didAcceptTransferNotification = Notification.Name("com.durn.sync.transferAccepted")
    /// 任一方向完成配对时广播；发起方与接收方都会收到，用于双侧提示。
    public static let didPairNotification = Notification.Name("com.durn.sync.didPair")
}
