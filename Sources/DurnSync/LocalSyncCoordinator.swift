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
    /// 对方硬件型号，用于确认后写入配对记录，区分同名设备。
    public var model: String? = nil
    /// 配对请求里对方的 Curve25519 公钥：确认后据此派生共享密钥。
    public var remotePublicKey: String? = nil
    /// 文件传送时为 true：payload 不代表文本，文件内容由 fileName/fileData 携带。
    public var isFile: Bool = false
    public var fileName: String? = nil
    public var fileSize: Int = 0
    /// 收齐全部分块后重组得到的完整文件数据（仅 isFile 时有值）。
    public var fileData: Data? = nil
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

/// 一台已发现设备相对本机的配对状态。
/// UI 直接展示这个值，不再用「设备 ID 是否在配对表里」这一条脆弱判定。
public enum DurnPairStatus: String, Codable, Equatable {
    /// 已配对且已信任，可以同步 / 传送。
    case paired
    /// 已有配对记录但尚未确认，或本机刚发出配对请求。
    case awaitingConfirmation
    /// 没有任何配对关系。
    case unpaired

    public var displayName: String {
        switch self {
        case .paired: return "已配对"
        case .awaitingConfirmation: return "等待确认"
        case .unpaired: return "未配对"
        }
    }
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

// MARK: - 文件传送分块元数据

/// 放在 transferRequest 信封的 note 字段里（JSON）。文本传送的 note 是纯字符串，
/// 文件传送的 note 可解析为该结构，以此区分，无需新增 message kind，
/// 继续复用既有信任校验 + 接收确认链路。checksum 覆盖 note，分块完整性受保护。
private struct FileTransferMeta: Codable {
    let type: String       // "file" | "clipText" | "clipImage"
    let name: String
    let size: Int          // 完整文件 / 文本 / 图片字节数
    let transferID: String
    let index: Int         // 当前分块序号（0-based）
    let count: Int         // 总块数
    /// 仅图片分块携带：接收端据此生成占位文本（不解码图片）。
    var width: Int? = nil
    var height: Int? = nil
}

private enum FileWriteResult {
    case success(String)
    case failure(String)
}

/// 本地跨设备同步编排器。
///
/// 设计约束（来自 PRD 8.2 / 13.1 / Phase 4）：
/// - 只在用户主动打开「设备与同步」设置页时启动，输入进程不持有它，
///   任何网络行为都不在输入事件的同步关键路径上；
/// - 串码明文永不上线；配对时交换 Curve25519 公钥派生每对设备独立密钥，
///   之后所有信封带 HMAC-SHA256，名称 / 串码摘要都不构成信任依据；
/// - 配对请求会真实重发（3 秒超时 × 最多 3 次），首包丢失不会让接收端收不到；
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
    /// 已触发过自动同步的连接（deviceID|endpoint），重连/换端点后才再次触发。
    private var autoSyncedConnections: Set<String> = []

    // MARK: - 剪贴板待投递队列
    //
    // 「复制」与「送达」必须解耦：复制那一刻设备可能刚好不在线（Bonjour 尚未解析、
    // Wi-Fi 切换、对端重启被临时移除），旧实现直接丢弃并显示成功，用户看到的就是
    // 「有时候有、有时候没有」。这里用持久化队列 + 回执确认 + 退避重试兜住，
    // 失败必须带明确原因暴露出来，绝不静默丢。

    /// 内存中的权威队列；每次变更都原子写回 outbox.json，进程重启后仍可补发。
    private var outbox: [SyncOutboxEntry] = []
    private let outboxLock = NSLock()
    private var outboxTimer: Timer?
    /// 已连接设备的周期性增量补偿：发送失败 / 新产生的变更都会在下一轮自动补上。
    /// 旧实现只在「新连接出现」时同步一次，失败后同一条连接永不重试。
    private var autoSyncTimer: Timer?
    private var clipboardDeliveredCount = 0
    private var lastClipboardDeliveredAt: Double?
    private var lastClipboardError = ""
    /// 上一次主动重启 Bonjour 浏览的时间：发现不到对端时最多每分钟踢一次。
    private var lastDiscoveryKickAt: Double = 0
    /// 待补发的回执（对端刚重启、Bonjour 尚未解析出端点时先存着）。
    private var queuedReceipts: [QueuedReceipt] = []

    /// 单帧（信封 JSON）上限 8MB，base64 膨胀 4/3，再叠加 JSON 开销；
    /// 取 512KB 原始数据一块，base64 ≈ 683KB，远低于帧上限且对蓝牙 MCSession 稳定。
    private static let fileChunkBytes = 512 * 1024
    /// 超过 10 分钟没收齐的分块聚合丢弃，避免发送方中途掉线后内存泄漏。
    private static let inboundStaleSeconds: Double = 600
    private struct InboundFile {
        var name: String
        var size: Int
        var count: Int
        var chunks: [Int: Data]
        var deviceID: String
        var deviceName: String
        var pairDigest: String
        var firstSeen: Double
    }
    private var inboundFiles: [String: InboundFile] = [:]
    /// 分块剪贴板（大文本 / 图片）重组缓冲：按 transferID 聚合，收齐后一次性落地。
    private struct InboundClipboard {
        var type: String          // clipText | clipImage
        var count: Int
        var chunks: [Int: Data]
        var deviceID: String
        var deviceName: String
        var channel: SyncChannel
        var firstSeen: Double
        var width: Int
        var height: Int
    }
    private var inboundClipboards: [String: InboundClipboard] = [:]
    private let inboundLock = NSLock()

    /// UI 回调：发现设备、状态变化、收到需要人工确认的请求。
    public var onChange: (() -> Void)?
    public var onPendingRequest: ((SyncPendingRequest) -> Void)?
    /// 同步记录落地到 records.json 后回调（如录音笔记等需要物化到各自存储的 scope）。
    public var onRecordsApplied: (([SyncRecord]) -> Void)?
    public private(set) var pending: SyncPendingRequest?
    public private(set) var lastOutcome = SyncOutcome(kind: .info, message: "尚未启动同步")
    /// 结果版本号：每发布一次结果 +1，UI 据此识别「是否是新事件」，
    /// 同一条失败文案重复刷新时不会重复弹提示。
    public private(set) var outcomeRevision = 0
    /// 用户是否主动停止。用于区分「用户关掉」与「通道意外断开」。
    public private(set) var stoppedByUser = false
    /// 协调器是否已被主动启动过（用于区分「用户没启用」与「通道掉线需要自愈」）。
    private var active = false
    public var lastMessage: String { lastOutcome.message }
    /// 本机发起、等待应答的设备 ID：只接受自己主动配对过的 pairAccept，
    /// 避免任意设备单方面把本机加入它的信任列表。
    private var expectedPairAccepts = Set<String>()
    /// 配对请求的真实重发状态。局域网首包可能丢（Bonjour 端点刚解析、
    /// Wi-Fi 切换、对端监听尚未就绪），只发一次会让接收端完全收不到请求。
    private struct PairAttemptState {
        var deviceID: String
        var peer: SyncPeer
        var code: String
        var sends: Int
        var generation: Int
    }
    private var pairAttempt: PairAttemptState?
    private var pairGeneration = 0
    private var pairRetryTimer: DispatchWorkItem?
    /// stopPairRetransmission() 结束后仍需要知道该清哪个设备，
    /// 避免「先清集合再校验」导致合法的 pairAccept 被误判为未请求。
    private var lastStoppedPairDeviceID: String?
    /// 单次等待应答的时间；超时后重发，最多 3 次。
    private static let pairResponseTimeout: TimeInterval = 3.0
    private static let pairMaxSends = 3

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
        // 上次进程退出前没送达的剪贴板内容：继续尝试补发，而不是当成没发生过。
        outbox = store.outbox()
    }

    public var deviceCode: String { identity.pairCode }
    public var deviceName: String { identity.deviceName }
    public var deviceModel: DeviceModel { identity.model }
    public var deviceID: String { identity.deviceID }
    public var syncStore: SyncStore { store }
    public var airTransferCodeStore: DurnAirTransferCodeStore { airTransferCodes }

    /// 仅诊断使用：真实监听的 TCP 端口。Bonjour 解析失败时用直连端口建立 peer，
    /// 报文仍走生产 send / accept 与长度前缀帧，不伪造任何传输结果。
    public var lanListenPortForDiagnostics: Int { lan.boundPort }

    /// 仅诊断使用：模拟监听 socket 静默失效，验证上层 15 秒体检能自愈重建。
    public func simulateListenerDeathForDiagnostics() {
        lan.simulateListenerDeathForDiagnostics()
    }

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
            active = false
            publishOutcome("同步未启用，默认关闭")
            onChange?()
            return
        }
        active = true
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
        startClipboardOutbox()
        startAutoSyncLoop()
        flushClipboardOutbox()
        onChange?()
    }

    public func restart() {
        lan.stop()
        bluetooth.stop()
        start()
    }

    public func stop() {
        stoppedByUser = true
        active = false
        clearPairAttempt()
        stopClipboardOutbox()
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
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
        return merged.values.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            if $0.channel != $1.channel { return $0.channel.rawValue < $1.channel.rawValue }
            return $0.key < $1.key
        }
    }

    /// 同一台设备可能同时存在局域网与蓝牙两条发现记录（key 不同、deviceID 相同）。
    /// 目标选择必须**确定性**：局域网优先（每条消息真实建连、送达可验证），
    /// 只有局域网不可用、且蓝牙确实已连接时才退回蓝牙。
    /// 之前用 `first(where: deviceID)` 会在筛掉重复项的字典序里随机挑中未连接的蓝牙，
    /// 消息被静默丢弃 —— 这正是「每轮门禁随机丢一个环节」的根因。
    public func primaryPeer(for deviceID: String) -> SyncPeer? {
        let candidates = discoveredPeers.filter { $0.deviceID == deviceID }
        if let lan = candidates.first(where: { $0.channel == .lan }) { return lan }
        return candidates.first {
            $0.channel == .bluetooth && bluetooth.isConnected(deviceID: $0.deviceID)
        }
    }

    public func isPaired(_ deviceID: String) -> Bool {
        store.state().pairedDevices.contains { $0.deviceID == deviceID && $0.trusted }
    }

    /// 配对状态必须由「配对记录 + 当前配对尝试」共同判定，不能只看设备 ID：
    /// 设备重装 / 改名后 deviceID 可能变化，但对方广播的串码摘要不变；
    /// 只看 ID 会让已配对设备永远显示「未配对」。
    public func pairStatus(for peer: SyncPeer) -> DurnPairStatus {
        let devices = store.state().pairedDevices
        if devices.contains(where: { $0.trusted && Self.device($0, matches: peer) }) {
            return .paired
        }
        if devices.contains(where: { Self.device($0, matches: peer) }) {
            return .awaitingConfirmation
        }
        if pairAttempt?.deviceID == peer.deviceID { return .awaitingConfirmation }
        return .unpaired
    }

    private static func device(_ device: PairedDevice, matches peer: SyncPeer) -> Bool {
        if !device.deviceID.isEmpty, device.deviceID == peer.deviceID { return true }
        if let digest = peer.pairDigest, !digest.isEmpty, device.pairDigest == digest {
            return true
        }
        return false
    }

    /// 收帧分层计数：用于自检定位「没连上 / 读帧失败 / 解析失败 / 收到但被业务拒绝」。
    public func lanFrameStats() -> (accepted: Int, frames: Int, readFailures: Int, decodeFailures: Int) {
        lan.frameStats()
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
    /// 请求会真实重发：3 秒内没收到应答就重试（最多 3 次），发送失败立即提前重试。
    public func pair(peerKey: String, code: String) {
        guard let found = discoveredPeers.first(where: { $0.key == peerKey }) else {
            publishOutcome("设备不在线", kind: .failure)
            onChange?()
            return
        }
        // 以设备为准选通道：同一台设备可能同时被局域网和蓝牙发现，
        // 不能沿用列表点击到的那一条（可能正是未连接的蓝牙记录）。
        let peer: SyncPeer
        if let primary = primaryPeer(for: found.deviceID) {
            peer = primary
        } else {
            publishOutcome("「\(found.name)」的蓝牙尚未连接，局域网也不可达，无法发起配对", kind: .failure)
            onChange?()
            return
        }
        pairGeneration += 1
        expectedPairAccepts.insert(peer.deviceID)
        let state = PairAttemptState(deviceID: peer.deviceID, peer: peer, code: code,
                                     sends: 0, generation: pairGeneration)
        pairAttempt = state
        transmitPairRequest(state)
        publishOutcome("已向 \(peer.name) 发送配对请求，等待对方确认")
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .pairRequest, channel: peer.channel,
            peerName: peer.name, scopeNames: [], recordCount: 0, confirmed: true,
            result: "本机发起，串码摘要校验由接收端完成"))
        onChange?()
    }

    /// 真正发出一次 pairRequest，并挂上应答超时。
    private func transmitPairRequest(_ state: PairAttemptState) {
        var current = state
        current.sends += 1
        pairAttempt = current
        let envelope = SyncEnvelope(
            kind: .pairRequest,
            deviceID: identity.deviceID,
            deviceName: identity.deviceName,
            deviceModel: identity.hardwareModel,
            pairDigest: identity.digest,
            channel: current.peer.channel,
            note: DeviceCode.digest(current.code),
            senderPublicKey: identity.securityPublicKey
        )
        send(envelope, to: current.peer) { [weak self] delivered in
            guard let self else { return }
            DispatchQueue.main.async {
                // 迟到回调属于旧的一次发送：次数或代际不符一律丢弃。
                guard self.pairAttempt?.generation == current.generation,
                      self.pairAttempt?.sends == current.sends else { return }
                guard !delivered else { return }
                // TCP 都没连上/没写完整：1 秒后立刻重发，不必等满 3 秒。
                self.schedulePairRetry(after: 1.0, generation: current.generation)
            }
        }
        schedulePairRetry(after: Self.pairResponseTimeout, generation: current.generation)
    }

    private func schedulePairRetry(after delay: TimeInterval, generation: Int) {
        pairRetryTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.retryPairIfNeeded(generation: generation)
        }
        pairRetryTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func retryPairIfNeeded(generation: Int) {
        guard var state = pairAttempt, state.generation == generation else { return }
        guard expectedPairAccepts.contains(state.deviceID) else {
            clearPairAttempt()
            return
        }
        if state.sends >= Self.pairMaxSends {
            clearPairAttempt()
            publishOutcome("「\(state.peer.name)」未响应配对请求：请确认两端在同一网络、已开启局域网同步，或改用蓝牙",
                           kind: .failure)
            onChange?()
            return
        }
        // Bonjour 可能已经刷新出更准确的地址，重发时优先用最新端点。
        if let fresh = primaryPeer(for: state.deviceID) {
            state.peer = fresh
        }
        transmitPairRequest(state)
        publishOutcome("配对请求未获应答，正在重试（第 \(state.sends + 1)/\(Self.pairMaxSends) 次）")
        onChange?()
    }

    /// 结束等待：取消定时器、收回「等待应答」标记。
    private func clearPairAttempt() {
        stopPairRetransmission()
        if let deviceID = pairAttempt?.deviceID ?? lastStoppedPairDeviceID {
            expectedPairAccepts.remove(deviceID)
        }
        lastStoppedPairDeviceID = nil
    }

    /// 只停止定时器与当前尝试，不动「等待应答」集合（应答处理里要自己判断）。
    private func stopPairRetransmission() {
        pairRetryTimer?.cancel()
        pairRetryTimer = nil
        lastStoppedPairDeviceID = pairAttempt?.deviceID
        pairAttempt = nil
    }

    /// 按记录级增量向所有已配对且在线的设备发送变更（首次发送全量）。
    /// 已配对即互相信任，接收端静默合并，不再逐次确认。
    /// - Parameter notify: 自动同步传 false，只更新状态文本，不弹一次性通知。
    /// - Parameter quiet: 周期性补偿轮传 true，没有可发送内容时不改写状态文本，
    ///   避免每 15 秒把「没有变更」刷成新事件。
    public func syncNow(notify: Bool = true, quiet: Bool = false) {
        let state = store.state()
        // 按设备去重：同一台设备可能同时有局域网 + 蓝牙两条记录，
        // 每条记录各发一份会造成重复快照和「发了但没送达」的假象。
        let targets = Set(discoveredPeers.map(\.deviceID))
            .compactMap { primaryPeer(for: $0) }
            .filter { isPaired($0.deviceID) }
        // 含 deleted=true 的墓碑：删除必须同步出去，不能只同步新增/修改。
        let localRecords = store.records().filter { state.scopes.contains($0.scope) }
        let scopesSorted = Array(state.scopes).sorted { $0.rawValue < $1.rawValue }
        let startedAt = Date()
        var sentDevices = 0
        var sentRecords = 0
        var allIncremental = true
        for peer in targets {
            let cursor = state.syncCursors[peer.deviceID] ?? [:]
            // 对端自己产生的记录不回传，避免同步回声与重复流量。
            let records = localRecords.filter { $0.deviceID != peer.deviceID }
            let plan = SyncDeltaPlanner.plan(local: records, cursor: cursor)
            guard !plan.records.isEmpty else { continue }
            for page in plan.pages {
                let envelope = SyncEnvelope(
                    kind: plan.isFull ? .snapshot : .delta,
                    deviceID: identity.deviceID,
                    deviceName: identity.deviceName,
                    deviceModel: identity.hardwareModel,
                    pairDigest: identity.digest,
                    channel: peer.channel,
                    scopes: scopesSorted,
                    records: page
                )
                // 只有真正交付的页才推进游标，失败页下次会重发。
                send(envelope, to: peer) { [weak self] delivered in
                    guard delivered, let self else { return }
                    self.store.updateState { current in
                        var next = current.syncCursors[peer.deviceID] ?? [:]
                        SyncDeltaPlanner.advance(cursor: &next, records: page)
                        current.syncCursors[peer.deviceID] = next
                    }
                }
            }
            sentDevices += 1
            sentRecords += plan.records.count
            if plan.isFull { allIncremental = false }
        }
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        store.updateState { $0.lastSyncAt = Date().timeIntervalSince1970 }
        if targets.isEmpty {
            if !quiet {
                publishOutcome("没有在线的已配对设备，本地数据未受影响", kind: .failure)
            }
        } else if sentDevices == 0 {
            if !quiet {
                publishOutcome("没有变更，未发送（增量 0 条）", kind: .info)
            }
        } else {
            let mode = allIncremental ? "增量" : "全量"
            publishOutcome("已向 \(sentDevices) 台设备发送 \(sentRecords) 条\(mode)记录",
                           kind: notify ? .success : .info)
            store.appendAudit(SyncAuditEntry(
                timestamp: Date().timeIntervalSince1970,
                kind: allIncremental ? .delta : .snapshot,
                channel: .lan,
                peerName: targets.map(\.name).joined(separator: ","),
                scopeNames: scopesSorted.map(\.displayName),
                recordCount: sentRecords,
                confirmed: true,
                result: "\(mode)同步 \(sentRecords) 条，耗时 \(elapsedMs)ms"
            ))
        }
        onChange?()
    }

    /// 剪贴板同步 / 隔空传送：都作为需接收端确认的 transferRequest。
    /// 剪贴板历史自动同步走静默路径，不弹一次性通知、不打断当前输入。
    public func sendText(_ text: String, scope: SyncScope = .clipboard, note: String = "剪贴板同步") {
        guard !text.isEmpty else { return }
        // 剪贴板历史自动同步走「持久化队列 + 回执确认」路径：复制那一刻对端可能不在线，
        // 不能直接丢弃，也不能在没送达时假装成功。
        if note == Self.clipboardAutoSyncNote {
            enqueueClipboard(text: text, image: nil)
            return
        }
        let record = SyncRecord(id: "transfer_\(UUID().uuidString)", scope: scope,
                                content: text, deviceID: identity.deviceID)
        let peers = Set(discoveredPeers.map(\.deviceID))
            .compactMap { primaryPeer(for: $0) }
            .filter { isPaired($0.deviceID) }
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
                deviceModel: identity.hardwareModel,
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
            deviceModel: identity.hardwareModel,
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

    /// 剪贴板自动同步的固定 note：接收端据此与手工传送区分，双方都开启时免确认。
    public static let clipboardAutoSyncNote = "剪贴板自动同步"

    // MARK: - 剪贴板待投递队列

    /// 图片剪贴板同步：与文本共用持久化队列，按 256KB 分块发送，
    /// 接收端收齐后写系统剪贴板 + 历史，并回执确认。
    public func sendClipboardImage(_ png: Data, width: Int, height: Int) {
        guard !png.isEmpty else { return }
        enqueueClipboard(text: nil, image: (png, width, height))
    }

    /// 当前剪贴板同步状态：待发 / 等回执 / 已送达 / 失败 + 最近失败原因。
    ///
    /// `failed` 是**当前**积压条数（已完成条目清理后归零），不是累计失败次数：
    /// 累计值只会一路变大，状态栏会永远显示「失败 137 条」，看不出现在到底还坏不坏。
    public func clipboardSyncStatus() -> ClipboardSyncStatus {
        let entries = outboxSnapshot()
        let queued = entries.filter { $0.state == .pending }.count
        let awaiting = entries.filter { $0.state == .awaitingAck }.count
        let failedEntries = entries.filter { $0.state == .failed }
        let recentError = failedEntries.max(by: { $0.lastSentAt < $1.lastSentAt })?.lastError
            ?? lastClipboardError
        return ClipboardSyncStatus(
            queued: queued,
            awaitingAck: awaiting,
            delivered: clipboardDeliveredCount,
            failed: failedEntries.count,
            lastError: recentError,
            lastDeliveredAt: lastClipboardDeliveredAt)
    }

    /// 诊断用：未完成条目快照（不含明文内容以外的任何信息）。
    public func pendingClipboardEntriesForDiagnostics() -> [SyncOutboxEntry] {
        outboxSnapshot()
    }

    /// 立即推进一次队列（重连后、自检、单测都靠它拿到确定性时序）。
    public func flushClipboardOutboxNow() {
        flushClipboardOutbox()
    }

    private func outboxSnapshot() -> [SyncOutboxEntry] {
        outboxLock.lock(); defer { outboxLock.unlock() }
        return outbox
    }

    private func mutateOutbox(_ mutate: (inout [SyncOutboxEntry]) -> Void) {
        outboxLock.lock()
        var entries = outbox
        mutate(&entries)
        outbox = entries
        outboxLock.unlock()
        store.saveOutbox(entries)
    }

    private func persistOutbox(_ entries: [SyncOutboxEntry]) {
        outboxLock.lock()
        outbox = entries
        outboxLock.unlock()
        store.saveOutbox(entries)
    }

    private func startClipboardOutbox() {
        guard outboxTimer == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.outboxTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.flushClipboardOutbox()
                self?.flushQueuedReceipts()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.outboxTimer = timer
        }
    }

    private func stopClipboardOutbox() {
        outboxTimer?.invalidate()
        outboxTimer = nil
    }

    /// 入队：对每一台已信任的配对设备各存一条。
    /// - 在线设备立即尝试发送；离线设备保留到重连（15 分钟内），重连后自动补发。
    private func enqueueClipboard(text: String?, image: (Data, Int, Int)?) {
        // 用户点过「停止同步」后不再入队：否则监听还在、队列一直涨，
        // 每次复制都记一条注定失败的记录。
        guard store.state().enabled else { return }
        let devices = store.state().pairedDevices
            .filter { $0.trusted && !($0.securityKey ?? "").isEmpty }
        guard !devices.isEmpty else {
            publishOutcome("没有已配对设备，剪贴板内容未发送", kind: .info)
            onChange?()
            return
        }
        let now = Date().timeIntervalSince1970
        let snapshot = outboxSnapshot()
        var added: [SyncOutboxEntry] = []
        for device in devices {
            let entry: SyncOutboxEntry
            if let image {
                entry = SyncOutboxEntry(
                    deviceID: device.deviceID, deviceName: device.name, kind: .image,
                    imageBase64: image.0.base64EncodedString(),
                    imageWidth: image.1, imageHeight: image.2,
                    createdAt: now, expiresAt: now + SyncOutboxPolicy.ttl,
                    nextAttemptAt: now)
            } else {
                entry = SyncOutboxEntry(
                    deviceID: device.deviceID, deviceName: device.name, kind: .text,
                    text: text, createdAt: now, expiresAt: now + SyncOutboxPolicy.ttl,
                    nextAttemptAt: now)
            }
            // 同一设备 + 同一内容仍在队列里时不重复入队（连续两次复制同一段文本）。
            let duplicate = snapshot.contains {
                $0.deviceID == device.deviceID && $0.kind == entry.kind
                    && ($0.state == .pending || $0.state == .awaitingAck)
                    && $0.text == entry.text && $0.imageBase64 == entry.imageBase64
            }
            if !duplicate { added.append(entry) }
        }
        if !added.isEmpty {
            mutateOutbox { entries in
                entries.append(contentsOf: added)
                entries = SyncOutboxPolicy.prune(entries, now: now)
            }
        }
        flushClipboardOutbox()
        // 连续复制不再逐条弹「剪贴板发送失败」：队列积压与最近原因只进状态栏
        // （`clipboardSyncStatus`）与审计，设备离线 / 内容过期都不产生可见通知。
        let status = clipboardSyncStatus()
        if status.queued + status.awaitingAck > 0 {
            publishOutcome("剪贴板已加入发送队列（\(status.summary)）", kind: .info)
        }
        onChange?()
    }

    /// 推进队列：过期判失败、到点重发、等回执超时重发。
    ///
    /// 已完成条目到期必须在这里清掉：一旦队列里只剩失败/已送达条目，下面的
    /// 早退会让清理永不发生，outbox.json 会无限堆积过期剪贴板内容（旧实现即如此）。
    private func flushClipboardOutbox() {
        let snapshot = outboxSnapshot()
        let now = Date().timeIntervalSince1970
        let staleFinished = snapshot.contains {
            ($0.state == .delivered || $0.state == .failed)
                && now - $0.lastSentAt > SyncOutboxPolicy.keepFinishedFor
        }
        if staleFinished { persistOutbox(SyncOutboxPolicy.prune(snapshot, now: now)) }
        guard snapshot.contains(where: { $0.state == .pending || $0.state == .awaitingAck }) else {
            return
        }
        var entries = snapshot
        var toSend: [SyncOutboxEntry] = []
        var finished: [SyncOutboxEntry] = []
        for index in entries.indices {
            switch entries[index].state {
            case .delivered, .failed:
                continue
            case .pending:
                if now >= entries[index].expiresAt {
                    entries[index].state = .failed
                    entries[index].lastSentAt = now
                    let reason = entries[index].lastError.isEmpty ? "设备始终不在线" : entries[index].lastError
                    entries[index].lastError =
                        "超过 \(Int(SyncOutboxPolicy.ttl / 60)) 分钟未送达：\(reason)"
                    finished.append(entries[index])
                    continue
                }
                guard now >= entries[index].nextAttemptAt else { continue }
                if primaryPeer(for: entries[index].deviceID) == nil {
                    // 长期发现不到任何对端时，主动重启一次 Bonjour 浏览（睡眠唤醒 /
                    // 网络切换后 mDNS 可能静默失效），而不是无限等待。
                    if now - lastDiscoveryKickAt > 60 {
                        lastDiscoveryKickAt = now
                        lan.restartBrowsing()
                    }
                    let found = discoveredPeers.count
                    let reason = found == 0
                        ? "未发现任何已配对设备在线，等待重连后补发"
                        : "已发现 \(found) 台设备，但不是 \(entries[index].deviceName)"
                    if entries[index].lastError != reason {
                        entries[index].lastError = reason
                        entries[index].nextAttemptAt = now + 2
                    }
                    continue
                }
                toSend.append(entries[index])
            case .awaitingAck:
                guard now - entries[index].lastSentAt >= SyncOutboxPolicy.ackTimeout else { continue }
                entries[index].attempts += 1
                entries[index].lastError = "对端未回执（第 \(entries[index].attempts) 次）"
                if entries[index].attempts >= SyncOutboxPolicy.maxAttempts {
                    entries[index].state = .failed
                    entries[index].lastSentAt = now
                    finished.append(entries[index])
                } else {
                    entries[index].state = .pending
                    entries[index].nextAttemptAt =
                        now + SyncOutboxPolicy.backoff(attempt: entries[index].attempts)
                }
            }
        }
        // 只有真的变了才落盘：否则等待回执期间每秒都会把整条队列（可能含大文本）重写一遍。
        let pruned = SyncOutboxPolicy.prune(entries, now: now)
        if pruned != snapshot { persistOutbox(pruned) }
        for entry in finished { reportOutboxFailure(entry) }
        for entry in toSend { transmitOutboxEntry(entry) }
    }

    private func transmitOutboxEntry(_ entry: SyncOutboxEntry) {
        guard let peer = primaryPeer(for: entry.deviceID) else { return }
        let frames = buildOutboxFrames(entry, channel: peer.channel)
        guard !frames.isEmpty else {
            failOutboxEntry(id: entry.id, reason: "内容无法编码")
            return
        }
        // 先认领再发送：本轮已经把帧写出去了，不能让 1 秒后的队列 tick 再发一遍，
        // 否则断网时会被同一秒的重复发送迅速耗尽重试次数。
        claimOutboxForSend(id: entry.id)
        var remaining = frames.count
        var failed = false
        for frame in frames {
            send(frame, to: peer) { [weak self] delivered in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !delivered { failed = true }
                    remaining -= 1
                    guard remaining == 0 else { return }
                    if failed {
                        self.recordSendFailure(id: entry.id, reason: "网络发送失败")
                    } else {
                        self.markAwaitingAck(id: entry.id)
                    }
                }
            }
        }
    }

    private func buildOutboxFrames(_ entry: SyncOutboxEntry, channel: SyncChannel) -> [SyncEnvelope] {
        switch entry.kind {
        case .text:
            let text = entry.text ?? ""
            guard !text.isEmpty else { return [] }
            // 小文本保持旧协议（单帧 + 固定 note），旧版本对端仍能直接识别。
            if text.utf8.count <= SyncOutboxPolicy.inlineMaxBytes {
                let record = SyncRecord(id: "transfer_\(entry.id)", scope: .clipboard,
                                        content: text, deviceID: identity.deviceID)
                var envelope = SyncEnvelope(kind: .transferRequest, deviceID: identity.deviceID,
                                            deviceName: identity.deviceName,
                                            deviceModel: identity.hardwareModel,
                                            pairDigest: identity.digest, channel: channel,
                                            scopes: [.clipboard], records: [record],
                                            note: Self.clipboardAutoSyncNote)
                // 帧 ID 必须等于投递 ID：接收端的 `ack:<id>` 靠它精确对应回队列条目。
                envelope.messageID = entry.id
                return [envelope]
            }
            let chunks = SyncOutboxPolicy.textChunks(text)
            return chunks.enumerated().map { index, chunk in
                let meta = FileTransferMeta(type: "clipText", name: "", size: text.utf8.count,
                                            transferID: entry.id, index: index,
                                            count: chunks.count)
                return clipEnvelope(entry, content: chunk, meta: meta,
                                    index: index, channel: channel)
            }
        case .image:
            guard let data = Data(base64Encoded: entry.imageBase64 ?? ""), !data.isEmpty else {
                return []
            }
            var pieces: [Data] = []
            var offset = 0
            while offset < data.count {
                let end = min(offset + SyncOutboxPolicy.chunkBytes, data.count)
                pieces.append(data.subdata(in: offset..<end))
                offset = end
            }
            return pieces.enumerated().map { index, piece in
                let meta = FileTransferMeta(type: "clipImage", name: "", size: data.count,
                                            transferID: entry.id, index: index,
                                            count: pieces.count,
                                            width: entry.imageWidth, height: entry.imageHeight)
                return clipEnvelope(entry, content: piece.base64EncodedString(), meta: meta,
                                    index: index, channel: channel)
            }
        }
    }

    private func clipEnvelope(_ entry: SyncOutboxEntry, content: String, meta: FileTransferMeta,
                              index: Int, channel: SyncChannel) -> SyncEnvelope {
        let note = (try? JSONEncoder().encode(meta))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let record = SyncRecord(id: "transfer_\(entry.id)_\(index)", scope: .clipboard,
                                content: content, deviceID: identity.deviceID)
        return SyncEnvelope(kind: .transferRequest, deviceID: identity.deviceID,
                            deviceName: identity.deviceName, deviceModel: identity.hardwareModel,
                            pairDigest: identity.digest, channel: channel,
                            scopes: [.clipboard], records: [record], note: note)
    }

    /// 发送前认领：同一轮只能有一个在途发送，失败由 completion 回填。
    private func claimOutboxForSend(id: String) {
        let now = Date().timeIntervalSince1970
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state == .pending else { return }
            entries[index].state = .awaitingAck
            entries[index].lastSentAt = now
            entries[index].lastError = ""
        }
    }

    private func markAwaitingAck(id: String) {        let now = Date().timeIntervalSince1970
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state == .pending else { return }
            entries[index].state = .awaitingAck
            entries[index].lastSentAt = now
            entries[index].lastError = ""
        }
    }

    private func recordSendFailure(id: String, reason: String) {
        let now = Date().timeIntervalSince1970
        var exhausted: SyncOutboxEntry?
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state == .pending || entries[index].state == .awaitingAck else { return }
            entries[index].attempts += 1
            entries[index].lastSentAt = now
            entries[index].lastError = "\(reason)（第 \(entries[index].attempts) 次尝试）"
            if entries[index].attempts >= SyncOutboxPolicy.maxAttempts {
                entries[index].state = .failed
                exhausted = entries[index]
            } else {
                entries[index].state = .pending
                entries[index].nextAttemptAt =
                    now + SyncOutboxPolicy.backoff(attempt: entries[index].attempts)
            }
        }
        if let exhausted { reportOutboxFailure(exhausted) }
    }

    private func failOutboxEntry(id: String, reason: String) {
        var failedEntry: SyncOutboxEntry?
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state != .delivered, entries[index].state != .failed else { return }
            entries[index].state = .failed
            entries[index].lastError = reason
            entries[index].lastSentAt = Date().timeIntervalSince1970
            failedEntry = entries[index]
        }
        if let failedEntry { reportOutboxFailure(failedEntry) }
    }

    private func acknowledgeOutbox(id: String, deviceName: String) {
        var deliveredEntry: SyncOutboxEntry?
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state == .pending || entries[index].state == .awaitingAck else { return }
            entries[index].state = .delivered
            entries[index].lastSentAt = Date().timeIntervalSince1970
            entries[index].lastError = ""
            deliveredEntry = entries[index]
        }
        guard let deliveredEntry else { return }
        clipboardDeliveredCount += 1
        lastClipboardDeliveredAt = Date().timeIntervalSince1970
        lastClipboardError = ""
        publishOutcome("剪贴板已送达 \(deliveredEntry.deviceName)", kind: .info)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferAccept, channel: .lan,
            peerName: deviceName, scopeNames: [SyncScope.clipboard.displayName],
            recordCount: 1, confirmed: true,
            result: "接收端已回执，\(deliveredEntry.kind == .image ? "图片" : "文本")送达"))
        onChange?()
    }

    private func rejectOutbox(id: String, deviceName: String, reason: String) {
        var rejected: SyncOutboxEntry?
        mutateOutbox { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state != .delivered, entries[index].state != .failed else { return }
            entries[index].state = .failed
            entries[index].lastError = reason
            entries[index].lastSentAt = Date().timeIntervalSince1970
            rejected = entries[index]
        }
        if let rejected { reportOutboxFailure(rejected) }
    }

    /// 失败必须可见：写进状态栏（`clipboardSyncStatus`）与审计，但绝不弹桌面提示。
    /// 设备离线 / 内容过期是剪贴板自动同步的常态，逐条弹「同步失败」会打断正在进行的输入；
    /// 自动同步与手动发送的结果一律只在「设备与同步」页展示。
    private func reportOutboxFailure(_ entry: SyncOutboxEntry) {
        lastClipboardError = entry.lastError
        let message = "\(entry.deviceName) 的剪贴板内容未送达：\(entry.lastError)"
        publishOutcome(message, kind: .failure)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferRequest, channel: .lan,
            peerName: entry.deviceName, scopeNames: [SyncScope.clipboard.displayName],
            recordCount: 1, confirmed: false, result: message))
        NotificationCenter.default.post(
            name: LocalSyncCoordinator.didClipboardSyncFailNotification, object: nil,
            userInfo: ["deviceName": entry.deviceName, "reason": entry.lastError])
        onChange?()
    }

    /// 回执 note 约定：`ack:<投递ID>` / `reject:<投递ID>:<原因>`。
    private static func receiptID(from note: String?, prefix: String) -> String? {
        guard let note, note.hasPrefix(prefix) else { return nil }
        let rest = note.dropFirst(prefix.count)
        let id = rest.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        return id.isEmpty ? nil : id
    }

    private static func receiptReason(from note: String?) -> String {
        guard let note else { return "对端拒绝接收" }
        let parts = note.split(separator: ":", maxSplits: 2).map(String.init)
        return parts.count >= 3 && !parts[2].isEmpty ? parts[2] : "对端拒绝接收"
    }

    /// 文件隔空传送：按 512KB 分块 base64 后逐块发 transferRequest，
    /// 元数据（文件名 / 总大小 / 分块序号 / transferID）放信封 note。
    /// 目标不在线 / 未配对时明确失败，绝不静默丢弃。
    @discardableResult
    public func sendFile(_ data: Data, name: String, to deviceID: String) -> Bool {
        guard !data.isEmpty, !name.isEmpty else { return false }
        guard let peer = primaryPeer(for: deviceID), isPaired(peer.deviceID) else {
            publishOutcome("目标设备不在线或未配对，文件未发送", kind: .failure)
            onChange?()
            return false
        }
        let transferID = UUID().uuidString
        let chunkSize = Self.fileChunkBytes
        let count = max(1, (data.count + chunkSize - 1) / chunkSize)
        for i in 0..<count {
            let start = i * chunkSize
            let end = min(start + chunkSize, data.count)
            let chunk = data.subdata(in: start..<end)
            let record = SyncRecord(id: "file_\(transferID)_\(i)", scope: .clipboard,
                                    content: chunk.base64EncodedString(), deviceID: identity.deviceID)
            let meta = FileTransferMeta(type: "file", name: name, size: data.count,
                                        transferID: transferID, index: i, count: count)
            let note = (try? JSONEncoder().encode(meta))
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let envelope = SyncEnvelope(
                kind: .transferRequest, deviceID: identity.deviceID,
                deviceName: identity.deviceName, deviceModel: identity.hardwareModel,
                pairDigest: identity.digest, channel: peer.channel, scopes: [.clipboard],
                records: [record], note: note)
            send(envelope, to: peer)
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        publishOutcome("已向 \(peer.name) 发送文件 \(name)（\(sizeText)，\(count) 块），等待接收端确认",
                       kind: .success)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferRequest,
            channel: peer.channel, peerName: peer.name, scopeNames: [SyncScope.clipboard.displayName],
            recordCount: count, confirmed: true, result: "本机发送文件 \(name)"))
        onChange?()
        return true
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
            if pairAttempt?.deviceID == envelope.deviceID { clearPairAttempt() }
            publishOutcome("\(envelope.deviceName) 拒绝了配对", kind: .warning)
            appendAudit(envelope, result: lastMessage, confirmed: false)
        case .snapshot, .delta:
            handleSnapshot(envelope, channel: channel)
        case .transferRequest:
            handleTransfer(envelope, channel: channel)
        case .transferAccept:
            guard isTrusted(envelope) else {
                publishOutcome("拒绝伪造的接收回执：\(envelope.deviceName)", kind: .failure)
                appendAudit(envelope, result: lastMessage, confirmed: false)
                onChange?()
                return
            }
            // 回执带投递 ID：据此把队列条目标记为真正送达，而不是「写出帧就算成功」。
            if let id = Self.receiptID(from: envelope.note, prefix: "ack:") {
                acknowledgeOutbox(id: id, deviceName: envelope.deviceName)
            } else {
                publishOutcome("\(envelope.deviceName) 已接收内容", kind: .success)
            }
            appendAudit(envelope, result: lastMessage, confirmed: true)
        case .transferReject:
            guard isTrusted(envelope) else {
                publishOutcome("拒绝伪造的拒收回执：\(envelope.deviceName)", kind: .failure)
                appendAudit(envelope, result: lastMessage, confirmed: false)
                onChange?()
                return
            }
            if let id = Self.receiptID(from: envelope.note, prefix: "reject:") {
                rejectOutbox(id: id, deviceName: envelope.deviceName,
                             reason: Self.receiptReason(from: envelope.note))
            } else {
                publishOutcome("\(envelope.deviceName) 拒绝了接收", kind: .warning)
            }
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
        // 已配对设备的重复配对请求（发送端首包重发、或刚用一次性连接码配对成功的
        // 重发包）：幂等回 accept，不再校验一次性码、不再生成本地 pending。
        // 否则迟到的重发会被判「连接码已过期」，还会把刚清空的确认框重新弹出来，
        // 打断紧接着的剪贴板 / 文件传送。
        if let existing = store.state().pairedDevices.first(where: { $0.deviceID == envelope.deviceID }),
           existing.trusted,
           !(existing.securityKey ?? "").isEmpty {
            let accept = SyncEnvelope(kind: .pairAccept, deviceID: identity.deviceID,
                                      deviceName: identity.deviceName,
                                      deviceModel: identity.hardwareModel,
                                      pairDigest: identity.digest,
                                      channel: channel,
                                      senderPublicKey: identity.securityPublicKey)
            sendToDevice(accept, deviceID: envelope.deviceID)
            publishOutcome("\(envelope.deviceName) 已配对，重复请求已幂等确认")
            appendAudit(envelope, result: lastMessage, confirmed: true)
            return
        }
        let matchesPersistent = envelope.note == identity.digest
        let matchesTemporary = matchesPersistent ? false
            : airTransferCodes.consumeIfMatching(digest: envelope.note ?? "", at: now)
        guard matchesPersistent || matchesTemporary else {
            reply(.pairReject, to: envelope, channel: channel)
            publishOutcome("拒绝 \(envelope.deviceName) 的配对：串码不匹配或连接码已过期", kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        // 串码只证明「对方知道连接凭据」，还必须拿到对方公钥才能派生每对独立密钥。
        // 缺公钥的旧协议帧无法建立真正的鉴权关系，直接拒绝并提示升级。
        guard let remotePublicKey = envelope.senderPublicKey,
              PairSecurity.publicKeyBase64(privateKeyBase64: remotePublicKey) != nil else {
            reply(.pairReject, to: envelope, channel: channel)
            publishOutcome("拒绝 \(envelope.deviceName) 的配对：对方未提供安全公钥，请升级后重试",
                           kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        // 连接码本身就是双向授权凭证：发起方在 5 分钟内输入本机屏幕上的一次性码，
        // 等价于本机已经授权它连接。若仍要求本机二次确认，发起方会显示成功而本机
        // 停在「等待确认」，出现「只有一方提示连接成功」的单边状态。
        if matchesTemporary {
            commitPair(deviceID: envelope.deviceID, name: envelope.deviceName,
                       digest: envelope.pairDigest, model: envelope.deviceModel,
                       envelope: envelope, channel: channel, remotePublicKey: remotePublicKey)
            return
        }
        let request = SyncPendingRequest(
            kind: "pair", deviceID: envelope.deviceID, deviceName: envelope.deviceName,
            detail: "对方已正确输入本机串码，是否信任这台设备？",
            preview: "", payload: [], digest: envelope.pairDigest,
            model: envelope.deviceModel, remotePublicKey: remotePublicKey
        )
        if store.state().requireReceiveConfirmation {
            pending = request
            onPendingRequest?(request)
            publishOutcome("收到 \(envelope.deviceName) 的配对请求，等待你确认")
        } else {
            commitPair(deviceID: envelope.deviceID, name: envelope.deviceName,
                       digest: envelope.pairDigest, model: envelope.deviceModel,
                       envelope: envelope, channel: channel, remotePublicKey: remotePublicKey)
        }
    }

    private func handlePairAccept(_ envelope: SyncEnvelope) {
        // 收到应答（无论能否接受）都结束重发，但「是否本机请求过」必须由
        // 下面的 expectedPairAccepts.remove 单独判断，不能被清理动作先抹掉。
        if pairAttempt?.deviceID == envelope.deviceID { stopPairRetransmission() }
        // 只接受本机主动发起过的配对应答：任意设备不能单方面把本机拉进信任列表。
        guard expectedPairAccepts.remove(envelope.deviceID) != nil else {
            lastStoppedPairDeviceID = nil
            publishOutcome("忽略未请求的配对应答：\(envelope.deviceName)", kind: .warning)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        lastStoppedPairDeviceID = nil
        guard let securityKey = deriveSecurityKey(peerDeviceID: envelope.deviceID,
                                                  peerPublicKey: envelope.senderPublicKey) else {
            publishOutcome("配对应答缺少安全公钥，未能建立鉴权：\(envelope.deviceName)",
                           kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        store.updateState { state in
            if let index = state.pairedDevices.firstIndex(where: { $0.deviceID == envelope.deviceID }) {
                state.pairedDevices[index].pairDigest = envelope.pairDigest
                state.pairedDevices[index].trusted = true
                state.pairedDevices[index].lastSeen = Date().timeIntervalSince1970
                state.pairedDevices[index].securityKey = securityKey
                if let model = envelope.deviceModel, !model.isEmpty {
                    state.pairedDevices[index].model = model
                }
            } else {
                state.pairedDevices.append(PairedDevice(
                    deviceID: envelope.deviceID, name: envelope.deviceName,
                    pairDigest: envelope.pairDigest, lastSeen: Date().timeIntervalSince1970,
                    trusted: true, model: envelope.deviceModel, securityKey: securityKey))
            }
        }
        publishOutcome("已与 \(envelope.deviceName) 完成配对（已建立安全密钥）", kind: .success)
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
        // 已配对即互相信任：快照 / 增量都静默合并，不再逐次弹确认。
        _ = applyRecords(filtered, peerName: envelope.deviceName,
                         channel: channel, confirmed: false, silent: true)
    }

    private func handleTransfer(_ envelope: SyncEnvelope, channel: SyncChannel) {
        guard isTrusted(envelope) else {
            publishOutcome("拒绝未配对设备的传送内容", kind: .failure)
            appendAudit(envelope, result: lastMessage, confirmed: false)
            return
        }
        // 分块元数据 JSON：文件走落盘流程，大文本 / 图片走剪贴板静默流程。
        if let meta = parseTransferMeta(envelope.note) {
            if meta.type == "file" {
                handleFileChunk(envelope, meta: meta)
            } else {
                handleClipboardChunk(envelope, meta: meta)
            }
            return
        }
        // 剪贴板历史自动同步：静默写入，不弹确认、不弹提示；
        // 接收端关闭时必须明确回执拒绝，让发送端能看到原因，而不是石沉大海。
        if envelope.note == Self.clipboardAutoSyncNote {
            guard store.state().clipboardHistoryAutoSync else {
                emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: channel,
                            note: "reject:\(envelope.messageID):对端未开启剪贴板历史同步")
                publishOutcome("已关闭剪贴板历史同步，拒绝 \(envelope.deviceName) 的内容",
                               kind: .info)
                appendAudit(envelope, result: lastMessage, confirmed: false)
                onChange?()
                return
            }
            if let text = envelope.records.first?.content, !text.isEmpty {
                applyAutoReceivedClipboard(text: text, from: envelope.deviceName,
                                           deviceID: envelope.deviceID, channel: channel,
                                           ackID: envelope.messageID)
            } else {
                emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: channel,
                            note: "reject:\(envelope.messageID):内容为空")
            }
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

    /// 自动同步的剪贴板文本：接收端已显式开启，视为已授权，直接接收并回执。
    /// 记录按**来源设备**归属，避免回流到对端时被判成本机新数据。
    private func applyAutoReceivedClipboard(text: String, from deviceName: String,
                                            deviceID: String, channel: SyncChannel,
                                            ackID: String?) {
        store.ingest([SyncRecord(id: "transfer_\(UUID().uuidString)", scope: .clipboard,
                                 content: text, deviceID: deviceID)])
        // 对端可能在 Bonjour 发现列表里，也可能刚连入还没被发现：sendToDevice 两种都覆盖。
        emitReceipt(.transferAccept, deviceID: deviceID, channel: channel,
                    note: ackID.map { "ack:\($0)" })
        // 实际写剪贴板 + 历史由 AppKit 侧观察者执行（DurnSync 不依赖 AppKit）。
        NotificationCenter.default.post(
            name: LocalSyncCoordinator.didAcceptTransferNotification, object: nil,
            userInfo: ["text": text, "from": deviceName, "auto": true])
        // 静默接收：只更新状态文本，不弹一次性通知。
        publishOutcome("已静默接收 \(deviceName) 的剪贴板历史", kind: .info)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .transferAccept,
            channel: channel, peerName: deviceName,
            scopeNames: [SyncScope.clipboard.displayName],
            recordCount: 1, confirmed: true, result: "自动接收剪贴板"))
        onChange?()
    }

    /// 统一回执：note 里带投递 ID，发送端据此把「写出帧」升级为「真正送达」。
    ///
    /// 对端刚重启 / 刚连入时，Bonjour 可能还没解析出它的监听端口，此时不能把回执
    /// 直接丢掉——否则发送端一直收不到 ack，内容明明已经落地却会被判成「未送达」。
    /// 发不出去的回执先入内存队列，等发现到对端或下一轮 tick 再补发。
    private func emitReceipt(_ kind: SyncMessageKind, deviceID: String,
                             channel: SyncChannel, note: String?) {
        let receipt = SyncEnvelope(kind: kind, deviceID: identity.deviceID,
                                   deviceName: identity.deviceName,
                                   deviceModel: identity.hardwareModel,
                                   pairDigest: identity.digest, channel: channel, note: note)
        guard let peer = primaryPeer(for: deviceID) else {
            queueReceipt(receipt, deviceID: deviceID, attempts: 0)
            return
        }
        send(receipt, to: peer) { [weak self] delivered in
            guard !delivered else { return }
            self?.queueReceipt(receipt, deviceID: deviceID, attempts: 1)
        }
    }

    private struct QueuedReceipt {
        var envelope: SyncEnvelope
        var deviceID: String
        var createdAt: Double
        var attempts: Int
    }

    private func queueReceipt(_ receipt: SyncEnvelope, deviceID: String, attempts: Int) {
        let work = { [weak self] in
            guard let self else { return }
            guard !self.queuedReceipts.contains(where: {
                $0.envelope.messageID == receipt.messageID
            }) else { return }
            self.queuedReceipts.append(QueuedReceipt(
                envelope: receipt, deviceID: deviceID,
                createdAt: Date().timeIntervalSince1970, attempts: attempts))
            if self.queuedReceipts.count > 30 {
                self.queuedReceipts.removeFirst(self.queuedReceipts.count - 30)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// 补发积压回执：最多重试 6 次、60 秒内有效。
    private func flushQueuedReceipts() {
        guard !queuedReceipts.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        var keep: [QueuedReceipt] = []
        for item in queuedReceipts {
            guard now - item.createdAt < 60, item.attempts < 6 else { continue }
            guard let peer = primaryPeer(for: item.deviceID) else {
                keep.append(item)
                continue
            }
            // 已派出：成功即结束；失败由 completion 带着 attempts+1 重新入队。
            send(item.envelope, to: peer) { [weak self] delivered in
                guard !delivered else { return }
                self?.queueReceipt(item.envelope, deviceID: item.deviceID,
                                   attempts: item.attempts + 1)
            }
        }
        queuedReceipts = keep
    }

    /// 分块剪贴板（大文本 / 图片）：按 transferID 聚合，收齐后一次性落地并回执。
    private func handleClipboardChunk(_ envelope: SyncEnvelope, meta: FileTransferMeta) {
        guard meta.type == "clipText" || meta.type == "clipImage" else {
            emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "reject:\(meta.transferID):不支持的传送类型")
            return
        }
        guard store.state().clipboardHistoryAutoSync else {
            emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "reject:\(meta.transferID):对端未开启剪贴板历史同步")
            publishOutcome("已关闭剪贴板历史同步，拒绝 \(envelope.deviceName) 的内容", kind: .info)
            onChange?()
            return
        }
        guard let content = envelope.records.first?.content, !content.isEmpty else {
            emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "reject:\(meta.transferID):内容为空")
            return
        }
        let chunk: Data?
        if meta.type == "clipImage" {
            chunk = Data(base64Encoded: content)
        } else {
            chunk = content.data(using: .utf8)
        }
        guard let chunk else {
            emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "reject:\(meta.transferID):分块解码失败")
            publishOutcome("收到 \(envelope.deviceName) 的剪贴板分块但解码失败", kind: .failure)
            onChange?()
            return
        }
        let now = Date().timeIntervalSince1970
        inboundLock.lock()
        inboundClipboards = inboundClipboards.filter { now - $0.value.firstSeen < Self.inboundStaleSeconds }
        var assembly = inboundClipboards[meta.transferID] ?? InboundClipboard(
            type: meta.type, count: meta.count, chunks: [:], deviceID: envelope.deviceID,
            deviceName: envelope.deviceName, channel: envelope.channel, firstSeen: now,
            width: meta.width ?? 0, height: meta.height ?? 0)
        assembly.count = max(assembly.count, meta.count)
        assembly.chunks[meta.index] = chunk
        let complete = assembly.chunks.count >= assembly.count
        let receivedCount = assembly.chunks.count
        if complete { inboundClipboards.removeValue(forKey: meta.transferID) }
        else { inboundClipboards[meta.transferID] = assembly }
        inboundLock.unlock()

        guard complete else {
            publishOutcome("正在接收 \(envelope.deviceName) 的剪贴板内容（\(receivedCount)/\(assembly.count)）")
            onChange?()
            return
        }
        var data = Data()
        data.reserveCapacity(meta.size)
        for index in 0..<assembly.count {
            guard let piece = assembly.chunks[index] else {
                emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                            note: "reject:\(meta.transferID):分块缺失")
                publishOutcome("剪贴板分块缺失，接收失败", kind: .failure)
                onChange?()
                return
            }
            data.append(piece)
        }
        if assembly.type == "clipImage" {
            NotificationCenter.default.post(
                name: LocalSyncCoordinator.didAcceptTransferNotification, object: nil,
                userInfo: ["imagePNG": data, "width": assembly.width, "height": assembly.height,
                           "from": envelope.deviceName, "auto": true])
            emitReceipt(.transferAccept, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "ack:\(meta.transferID)")
            publishOutcome("已静默接收 \(envelope.deviceName) 的剪贴板图片", kind: .info)
            store.appendAudit(SyncAuditEntry(
                timestamp: Date().timeIntervalSince1970, kind: .transferAccept,
                channel: envelope.channel, peerName: envelope.deviceName,
                scopeNames: [SyncScope.clipboard.displayName],
                recordCount: 1, confirmed: true, result: "自动接收剪贴板图片 \(data.count) 字节"))
            onChange?()
            return
        }
        guard let text = String(data: data, encoding: .utf8) else {
            emitReceipt(.transferReject, deviceID: envelope.deviceID, channel: envelope.channel,
                        note: "reject:\(meta.transferID):文本编码无效")
            publishOutcome("剪贴板文本编码无效，接收失败", kind: .failure)
            onChange?()
            return
        }
        applyAutoReceivedClipboard(text: text, from: envelope.deviceName,
                                   deviceID: envelope.deviceID, channel: envelope.channel,
                                   ackID: meta.transferID)
    }

    private func parseTransferMeta(_ note: String?) -> FileTransferMeta? {
        guard let note, let data = note.data(using: .utf8) else { return nil }
        guard let meta = try? JSONDecoder().decode(FileTransferMeta.self, from: data) else { return nil }
        return ["file", "clipText", "clipImage"].contains(meta.type) ? meta : nil
    }

    private func handleFileChunk(_ envelope: SyncEnvelope, meta: FileTransferMeta) {
        guard let b64 = envelope.records.first?.content,
              let chunk = Data(base64Encoded: b64) else {
            publishOutcome("收到 \(envelope.deviceName) 的文件分块但解码失败", kind: .failure)
            onChange?()
            return
        }
        let now = Date().timeIntervalSince1970
        inboundLock.lock()
        inboundFiles = inboundFiles.filter { now - $0.value.firstSeen < Self.inboundStaleSeconds }
        var assembly = inboundFiles[meta.transferID] ?? InboundFile(
            name: meta.name, size: meta.size, count: meta.count, chunks: [:],
            deviceID: envelope.deviceID, deviceName: envelope.deviceName,
            pairDigest: envelope.pairDigest, firstSeen: now)
        assembly.name = meta.name
        assembly.size = meta.size
        assembly.count = meta.count
        assembly.chunks[meta.index] = chunk
        let complete = assembly.chunks.count >= assembly.count
        let receivedCount = assembly.chunks.count
        if complete { inboundFiles.removeValue(forKey: meta.transferID) }
        else { inboundFiles[meta.transferID] = assembly }
        inboundLock.unlock()

        guard complete else {
            publishOutcome("正在接收 \(envelope.deviceName) 的文件 \(meta.name)（\(receivedCount)/\(assembly.count)）")
            onChange?()
            return
        }
        // 按序号重组，缺失或大小不符都判失败，绝不落盘损坏文件。
        var data = Data()
        data.reserveCapacity(assembly.size)
        for i in 0..<assembly.count {
            guard let piece = assembly.chunks[i] else {
                publishOutcome("文件 \(assembly.name) 分块缺失，接收失败", kind: .failure)
                onChange?()
                return
            }
            data.append(piece)
        }
        guard data.count == assembly.size else {
            publishOutcome("文件 \(assembly.name) 大小不匹配（期望 \(assembly.size)，实际 \(data.count)），接收失败",
                           kind: .failure)
            onChange?()
            return
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        let request = SyncPendingRequest(
            kind: "transfer", deviceID: assembly.deviceID, deviceName: assembly.deviceName,
            detail: "文件 \(assembly.name) · \(sizeText)", preview: assembly.name, payload: [],
            digest: assembly.pairDigest, isFile: true, fileName: assembly.name,
            fileSize: data.count, fileData: data)
        pending = request
        onPendingRequest?(request)
        publishOutcome("已收齐 \(assembly.deviceName) 的文件 \(assembly.name)（\(sizeText)），等待你确认保存",
                       kind: .info)
        onChange?()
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
                                        deviceName: identity.deviceName,
                                        deviceModel: identity.hardwareModel,
                                        pairDigest: identity.digest,
                                        channel: channel)
            sendToDevice(envelope, deviceID: request.deviceID)
            publishOutcome("已拒绝 \(request.deviceName) 的请求")
            onChange?()
            return
        }

        switch request.kind {
        case "pair":
            commitPair(deviceID: request.deviceID, name: request.deviceName,
                       digest: request.digest, model: request.model,
                       envelope: nil, channel: channel,
                       remotePublicKey: request.remotePublicKey)
        case "sync":
            _ = applyRecords(request.payload, peerName: request.deviceName, channel: channel, confirmed: true)
            publishOutcome("已合并 \(request.payload.count) 条记录", kind: .success)
        case "transfer":
            if request.isFile, let data = request.fileData, let name = request.fileName {
                let result = writeReceivedFile(data: data, name: name)
                let accept = SyncEnvelope(kind: .transferAccept, deviceID: identity.deviceID,
                                          deviceName: identity.deviceName,
                                          deviceModel: identity.hardwareModel,
                                          pairDigest: identity.digest, channel: channel)
                sendToDevice(accept, deviceID: request.deviceID)
                switch result {
                case .success(let path):
                    publishOutcome("已保存文件到 \(path)", kind: .success)
                    NotificationCenter.default.post(
                        name: LocalSyncCoordinator.didAcceptTransferNotification, object: nil,
                        userInfo: ["isFile": true, "fileName": name, "path": path,
                                   "from": request.deviceName])
                case .failure(let error):
                    publishOutcome("文件 \(name) 保存失败：\(error)", kind: .failure)
                    NotificationCenter.default.post(
                        name: LocalSyncCoordinator.didAcceptTransferNotification, object: nil,
                        userInfo: ["isFile": true, "fileName": name, "error": error,
                                   "from": request.deviceName])
                }
            } else {
                store.ingest(request.payload)
                let envelope = SyncEnvelope(kind: .transferAccept, deviceID: identity.deviceID,
                                            deviceName: identity.deviceName,
                                            deviceModel: identity.hardwareModel,
                                            pairDigest: identity.digest,
                                            channel: channel)
                sendToDevice(envelope, deviceID: request.deviceID)
                publishOutcome("已接收 \(request.deviceName) 的内容", kind: .success)
                // 实际写入剪贴板由 AppKit 侧观察者执行（DurnSync 不依赖 AppKit）。
                NotificationCenter.default.post(
                    name: LocalSyncCoordinator.didAcceptTransferNotification,
                    object: nil,
                    userInfo: ["text": request.payload.first?.content ?? "", "from": request.deviceName])
            }
        default:
            break
        }
        onChange?()
    }

    private func commitPair(deviceID: String, name: String, digest: String,
                            model: String? = nil,
                            envelope: SyncEnvelope?, channel: SyncChannel,
                            remotePublicKey: String?) {
        let remoteDigest = envelope?.pairDigest ?? digest
        let remoteModel = model ?? envelope?.deviceModel
        let peerKey = envelope?.senderPublicKey ?? remotePublicKey
        guard let securityKey = deriveSecurityKey(peerDeviceID: deviceID,
                                                  peerPublicKey: peerKey) else {
            publishOutcome("无法与 \(name) 建立安全密钥：对方未提供公钥或密钥无效，请右键重新配对",
                           kind: .failure)
            appendAudit(envelope ?? SyncEnvelope(kind: .pairRequest, deviceID: deviceID,
                                                 deviceName: name, pairDigest: digest,
                                                 channel: channel),
                        result: lastMessage, confirmed: false)
            return
        }
        store.updateState { state in
            if let index = state.pairedDevices.firstIndex(where: { $0.deviceID == deviceID }) {
                state.pairedDevices[index].pairDigest = remoteDigest
                state.pairedDevices[index].trusted = true
                state.pairedDevices[index].lastSeen = Date().timeIntervalSince1970
                state.pairedDevices[index].securityKey = securityKey
                if let remoteModel { state.pairedDevices[index].model = remoteModel }
            } else {
                state.pairedDevices.append(PairedDevice(
                    deviceID: deviceID, name: name, pairDigest: remoteDigest,
                    lastSeen: Date().timeIntervalSince1970, trusted: true,
                    model: remoteModel, securityKey: securityKey))
            }
        }
        let reply = SyncEnvelope(kind: .pairAccept, deviceID: identity.deviceID,
                                 deviceName: identity.deviceName,
                                 deviceModel: identity.hardwareModel,
                                 pairDigest: identity.digest,
                                 channel: channel,
                                 senderPublicKey: identity.securityPublicKey)
        sendToDevice(reply, deviceID: deviceID)
        publishOutcome("已与 \(name) 完成配对（已建立安全密钥）", kind: .success)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .pairAccept, channel: channel,
            peerName: name, scopeNames: [], recordCount: 0, confirmed: true,
            result: lastMessage))
        // 接收端同样要提示「已连接」，否则只有发起方能看到成功。
        postPairNotification(peer: name, initiator: false)
    }

    /// 用本机私钥 + 对端公钥派生每对设备独立的共享密钥。
    private func deriveSecurityKey(peerDeviceID: String, peerPublicKey: String?) -> String? {
        guard let privateKey = identity.securityPrivateKey,
              let peerPublicKey, !peerPublicKey.isEmpty else { return nil }
        return PairSecurity.sharedKey(privateKeyBase64: privateKey,
                                      peerPublicKeyBase64: peerPublicKey,
                                      localDeviceID: identity.deviceID,
                                      peerDeviceID: peerDeviceID)
    }

    /// 配对成功在两侧各广播一次，UI 用它刷新连接提示。
    private func postPairNotification(peer: String, initiator: Bool) {
        NotificationCenter.default.post(
            name: LocalSyncCoordinator.didPairNotification, object: nil,
            userInfo: ["peer": peer, "initiator": initiator])
    }

    private func applyRecords(_ records: [SyncRecord], peerName: String,
                              channel: SyncChannel, confirmed: Bool,
                              silent: Bool = false) -> MergeResult {
        let result = store.apply(remote: records, peerName: peerName,
                                 channel: channel, confirmed: confirmed)
        store.updateState { $0.lastSyncAt = Date().timeIntervalSince1970 }
        // 通知需要物化到各自存储的 scope（如 .recorder → DurnRecorderStore）。
        onRecordsApplied?(records)
        let message = "应用 \(result.appliedRemote) 条，冲突 \(result.conflicts.count) 条，两份均已保留"
        // 已配对设备的自动同步不弹一次性通知，只更新状态文本。
        if silent {
            publishOutcome(message, kind: .info)
        } else {
            publishOutcome(message, kind: result.conflicts.isEmpty ? .success : .warning)
        }
        return result
    }

    // MARK: - 传输辅助

    private func isTrusted(_ envelope: SyncEnvelope) -> Bool {
        guard let device = store.state().pairedDevices.first(where: { $0.deviceID == envelope.deviceID }),
              device.trusted,
              let securityKey = device.securityKey, !securityKey.isEmpty else {
            return false
        }
        // 唯一信任依据：配对时派生的每对共享密钥 + 信封 HMAC。
        // pairDigest / 设备名都不再参与判定，旧配对（无密钥）必须重新配对。
        return PairSecurity.verify(envelope, securityKey: securityKey)
    }

    private func reply(_ kind: SyncMessageKind, to envelope: SyncEnvelope, channel: SyncChannel) {
        let response = SyncEnvelope(kind: kind, deviceID: identity.deviceID,
                                    deviceName: identity.deviceName,
                                    deviceModel: identity.hardwareModel,
                                    pairDigest: identity.digest,
                                    channel: channel,
                                    senderPublicKey: identity.securityPublicKey)
        sendToDevice(response, deviceID: envelope.deviceID)
    }

    /// 允许在「对端根本没收到」时自动补发一次的信封类型。
    /// 这些都是幂等的：重复到达只会被合并 / 覆盖，不会产生重复副作用。
    /// transferAccept 会触发发送端入库，pairReject 会改变对方状态，不自动补发。
    private static let retryableKinds: Set<SyncMessageKind> = [
        .pairRequest, .pairAccept, .snapshot, .delta, .transferRequest
    ]

    private func send(_ envelope: SyncEnvelope, to peer: SyncPeer,
                      completion: ((Bool) -> Void)? = nil) {
        sendWithRetry(envelope, to: peer,
                      retriesLeft: Self.retryableKinds.contains(envelope.kind) ? 1 : 0,
                      completion: completion)
    }

    /// 真实发送 + 失败补发：LAN 传输层已做一次快速重试，这里再在 1 秒后补一次，
    /// 并用最新发现的端点（Bonjour 可能刚刷新出正确地址）。
    private func sendWithRetry(_ envelope: SyncEnvelope, to peer: SyncPeer,
                               retriesLeft: Int, completion: ((Bool) -> Void)?) {
        let signed = signIfPaired(envelope, for: peer.deviceID)
        let onResult: (Bool) -> Void = { [weak self] delivered in
            guard let self else { return }
            guard !delivered, retriesLeft > 0 else {
                completion?(delivered)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                // 重试时重新选通道：蓝牙没连上就退回局域网。
                let target = self.primaryPeer(for: peer.deviceID) ?? peer
                self.sendWithRetry(envelope, to: target, retriesLeft: retriesLeft - 1,
                                   completion: completion)
            }
        }
        switch peer.channel {
        case .lan:
            lan.send(signed, to: peer.endpoint, completion: onResult)
        case .bluetooth:
            onResult(bluetooth.send(signed, to: peer.endpoint))
        }
    }

    /// 已配对设备之间的每个信封都带 HMAC；配对握手阶段（pairRequest /
    /// pairAccept / pairReject）还没有共享密钥，只携带公钥，不签名。
    private func signIfPaired(_ envelope: SyncEnvelope, for deviceID: String) -> SyncEnvelope {
        switch envelope.kind {
        case .pairRequest, .pairAccept, .pairReject:
            return envelope
        default:
            break
        }
        guard let key = store.state().pairedDevices
            .first(where: { $0.deviceID == deviceID })?.securityKey, !key.isEmpty else {
            return envelope
        }
        return PairSecurity.authenticate(envelope, securityKey: key)
    }

    private func sendToDevice(_ envelope: SyncEnvelope, deviceID: String) {
        if let peer = primaryPeer(for: deviceID) {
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

    // MARK: - 接收文件落盘

    /// 用户未配置目录时的默认落点：系统下载目录；取不到时退回 home。
    public static func defaultDownloadsDirectory() -> String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory()
    }

    /// 设置页展示当前生效的接收目录（nil → 下载目录）。
    public func resolvedFileReceiveDirectory() -> String {
        store.state().fileReceiveDirectory ?? Self.defaultDownloadsDirectory()
    }

    private func writeReceivedFile(data: Data, name: String) -> FileWriteResult {
        let dirPath = resolvedFileReceiveDirectory()
        let dirURL = URL(fileURLWithPath: dirPath)
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            return .failure("无法创建目录 \(dirPath)：\(error.localizedDescription)")
        }
        let target = uniqueFileURL(in: dirURL, name: name)
        do {
            try data.write(to: target, options: .atomic)
            return .success(target.path)
        } catch {
            return .failure("\(error.localizedDescription)")
        }
    }

    /// 重名避让：report.pdf → report 1.pdf → report 2.pdf，绝不覆盖已有文件。
    private func uniqueFileURL(in dir: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = dir.appendingPathComponent(name)
        var i = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            candidate = dir.appendingPathComponent(newName)
            i += 1
        }
        return candidate
    }

    // MARK: - Delegate

    public func lanTransport(_ transport: LANTransport, didReceive envelope: SyncEnvelope,
                             fromDeviceID deviceID: String, endpoint: String?) {
        if let endpoint, !endpoint.isEmpty {
            lock.lock(); lanReplyEndpoints[deviceID] = endpoint; lock.unlock()
        }
        receive(envelope, deviceID: deviceID, channel: .lan)
    }

    /// 已配对设备出现新连接时静默同步一次；同一连接不重复触发。
    private func autoSyncNewConnectionsIfNeeded() {        let state = store.state()
        guard state.enabled, state.autoSync else { return }
        let online = discoveredPeers.filter { isPaired($0.deviceID) }
        let keys = Set(online.map { "\($0.deviceID)|\($0.endpoint)" })
        lock.lock()
        let fresh = keys.subtracting(autoSyncedConnections)
        autoSyncedConnections = keys
        lock.unlock()
        guard !fresh.isEmpty else { return }
        syncNow(notify: false)
    }

    /// 周期性增量补偿：游标只在真正交付后推进，所以失败页会在下一轮自动重发。
    /// 旧实现只在「发现新连接」时触发一次同步，失败后同一条连接再无重试入口。
    private func startAutoSyncLoop() {
        guard autoSyncTimer == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.autoSyncTimer == nil else { return }
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                self?.autoSyncTick()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.autoSyncTimer = timer
        }
    }

    private func autoSyncTick() {
        let state = store.state()
        guard state.enabled else { return }
        // 通道体检不依赖「自动同步」开关：只开着手动同步同样需要通道是活的。
        ensureTransportHealth()
        guard state.autoSync else { return }
        guard discoveredPeers.contains(where: { isPaired($0.deviceID) }) else { return }
        syncNow(notify: false, quiet: true)
        flushClipboardOutbox()
    }

    /// 通道自愈：睡眠唤醒 / 网络切换后监听 socket 可能已失效但进程毫无察觉，
    /// 表现为「同步一直开着却永远收不到、也发现不到对端」。每 15 秒体检一次。
    private func ensureTransportHealth() {
        guard active else { return }
        let state = store.state()
        guard state.enabled else { return }
        if state.lanEnabled {
            if !lan.isRunning {
                lan.start()
                if lan.isRunning {
                    reportTransportRecovery("局域网通道掉线，已自动重启",
                                            recovered: lan.isListeningHealthy)
                }
            } else if !lan.isListeningHealthy {
                // 关键：先彻底关闭再重启，保证 Bonjour 重新发布、accept 线程重新绑定。
                lan.stop()
                lan.start()
                reportTransportRecovery("局域网监听已失效，已自动重建",
                                        recovered: lan.isRunning && lan.isListeningHealthy)
            }
        }
        if state.bluetoothEnabled, !bluetooth.isRunning {
            bluetooth.start()
        }
    }

    private func reportTransportRecovery(_ reason: String, recovered: Bool) {
        let message = Self.recoveryOutcome(reason: reason, recovered: recovered)
        publishOutcome(message, kind: recovered ? .info : .failure)
        store.appendAudit(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970, kind: .snapshot, channel: .lan,
            peerName: "", scopeNames: [], recordCount: 0, confirmed: false, result: message))
        NotificationCenter.default.post(
            name: LocalSyncCoordinator.didRecoverTransportNotification, object: nil,
            userInfo: ["reason": reason, "recovered": recovered])
        onChange?()
    }

    /// 通道自愈的文案与级别：成功只是一次后台状态变化，留在设置页状态栏与审计里，
    /// 不做周期性弹窗；只有重建后仍然不可用才值得打断用户。
    public static func recoveryOutcome(reason: String, recovered: Bool) -> String {
        recovered ? reason : "\(reason)，但通道仍不可用"
    }

    public func lanTransport(_ transport: LANTransport, didUpdatePeers peers: [SyncPeer]) {
        lock.lock(); lanPeers = peers; lock.unlock()
        onChange?()
        autoSyncNewConnectionsIfNeeded()
        // 对端重新上线：立即补发断网期间积压的剪贴板内容，不等下一轮定时器。
        flushClipboardOutbox()
        flushQueuedReceipts()
    }

    public func bluetoothTransport(_ transport: BluetoothTransport, didReceive envelope: SyncEnvelope, fromDeviceID deviceID: String) {
        receive(envelope, deviceID: deviceID, channel: .bluetooth)
    }

    public func bluetoothTransport(_ transport: BluetoothTransport, didUpdatePeers peers: [SyncPeer]) {
        lock.lock(); bluetoothPeers = peers; lock.unlock()
        onChange?()
        autoSyncNewConnectionsIfNeeded()
        flushClipboardOutbox()
        flushQueuedReceipts()
    }

    public static let didAcceptTransferNotification = Notification.Name("com.durn.sync.transferAccepted")
    /// 剪贴板内容最终未送达（重试耗尽 / 对端拒绝 / 超时）：UI 可据此给出明确说明。
    public static let didClipboardSyncFailNotification = Notification.Name("com.durn.sync.clipboardFailed")
    /// 通道掉线后自动重建：UI 可据此提示「已在后台恢复连接」。
    public static let didRecoverTransportNotification = Notification.Name("com.durn.sync.transportRecovered")
    /// 任一方向完成配对时广播；发起方与接收方都会收到，用于双侧提示。
    public static let didPairNotification = Notification.Name("com.durn.sync.didPair")
}
