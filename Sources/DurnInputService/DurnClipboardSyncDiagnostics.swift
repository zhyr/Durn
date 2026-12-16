import AppKit
import Foundation
import DurnSync

/// 剪贴板跨设备同步的多轮真实链路自检。
///
/// 目的：锁定「有时候有、有时候没有」的间歇性失败，而不是只看单次成功。
/// 证据口径：
/// - 发送端走真实剪贴板中心的 `recordExternalText / recordExternalImage`
///   （与用户「复制」时同一条路径），不是直接调传输层；
/// - 两个逻辑设备各自使用独立 identity / state / records / audit 文件；
/// - 传输走真实 Bonjour + TCP；Bonjour 本机不可用时用双方真实监听端口直连，
///   收发仍是生产 `LANTransport.send` / `acceptLoop`；
/// - 连续多轮（小文本 / 中等文本 / 大文本 / 超帧上限文本 / 图片 / 断网重连 /
///   接收端关闭自动同步），逐轮统计「尝试数 vs 真正到达数」。
public struct DurnClipboardSyncRound: Codable, Equatable {
    public var name: String
    public var attempted: Int
    public var delivered: Int
    public var bytes: Int
    public var elapsedMs: Int
}

public struct DurnClipboardSyncReport: Codable, Equatable {
    public var discoveryMode: String
    public var rounds: [DurnClipboardSyncRound]
    public var totalAttempted: Int
    public var totalDelivered: Int
    public var successRate: Double
    public var reconnectedQueuedDelivered: Int
    public var receiverAutoSyncOffVisible: Bool
    public var senderStatus: String
    public var pendingAfterRounds: Int
    public var senderLastMessage: String
    public var receiverLastMessage: String
    public var failures: [String]
    public var notes: [String]
    public var healthy: Bool
}

public enum DurnClipboardSyncDiagnostics {
    private static func makeDevice(at root: URL) -> (LocalSyncCoordinator, SyncStore) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let identityStore = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
        let store = SyncStore(root: root.appendingPathComponent("sync"))
        let codes = DurnAirTransferCodeStore(url: root.appendingPathComponent("air-code.json"))
        store.updateState { state in
            state.enabled = true
            state.lanEnabled = true
            state.bluetoothEnabled = false
            state.autoSync = true
            state.clipboardHistoryAutoSync = true
            state.requireReceiveConfirmation = false
            state.scopes = [.clipboard, .dictionary]
        }
        return (LocalSyncCoordinator(identityStore: identityStore, store: store,
                                     airTransferCodes: codes), store)
    }

    /// 构造一张真实 PNG（手写 zlib stored 块 + CRC32/Adler32）。
    /// 不能用 NSBitmapImageRep/ImageIO：无界面节点里图片编解码会直接异常退出（SIGBUS）。
    private static func makePNG(width: Int, height: Int, seed: Int) -> Data {
        var raw = Data(capacity: height * (1 + width * 4))
        for y in 0..<height {
            raw.append(0) // 每行滤波器：None
            for x in 0..<width {
                raw.append(UInt8((x &* 7 &+ y &* 13 &+ seed) % 251))
                raw.append(UInt8((x &* 3 &+ y &* 5 &+ seed) % 241))
                raw.append(UInt8((x &+ y &* 2 &+ seed) % 239))
                raw.append(255)
            }
        }
        // zlib 容器 + deflate stored 块（不压缩，保证字节可控且完全可解码）。
        var idat = Data([0x78, 0x01])
        var offset = 0
        while offset < raw.count {
            let size = min(65535, raw.count - offset)
            let isLast = offset + size >= raw.count
            idat.append(isLast ? 1 : 0)
            let length = UInt16(size)
            idat.append(UInt8(size & 0xFF))
            idat.append(UInt8((size >> 8) & 0xFF))
            idat.append(UInt8(~length & 0xFF))
            idat.append(UInt8((~length >> 8) & 0xFF))
            idat.append(raw.subdata(in: offset..<(offset + size)))
            offset += size
        }
        var adlerA: UInt32 = 1
        var adlerB: UInt32 = 0
        for byte in raw {
            adlerA = (adlerA + UInt32(byte)) % 65521
            adlerB = (adlerB + adlerA) % 65521
        }
        let adler = (adlerB << 16) | adlerA
        idat.append(UInt8((adler >> 24) & 0xFF))
        idat.append(UInt8((adler >> 16) & 0xFF))
        idat.append(UInt8((adler >> 8) & 0xFF))
        idat.append(UInt8(adler & 0xFF))

        var ihdr = Data()
        for value in [UInt32(width), UInt32(height)] {
            ihdr.append(UInt8((value >> 24) & 0xFF))
            ihdr.append(UInt8((value >> 16) & 0xFF))
            ihdr.append(UInt8((value >> 8) & 0xFF))
            ihdr.append(UInt8(value & 0xFF))
        }
        ihdr.append(contentsOf: [8, 6, 0, 0, 0]) // 8bit RGBA

        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(pngChunk("IHDR", ihdr))
        png.append(pngChunk("IDAT", idat))
        png.append(pngChunk("IEND", Data()))
        return png
    }

    private static func pngChunk(_ type: String, _ payload: Data) -> Data {
        var chunk = Data()
        let length = UInt32(payload.count)
        chunk.append(UInt8((length >> 24) & 0xFF))
        chunk.append(UInt8((length >> 16) & 0xFF))
        chunk.append(UInt8((length >> 8) & 0xFF))
        chunk.append(UInt8(length & 0xFF))
        chunk.append(contentsOf: Array(type.utf8))
        chunk.append(payload)
        var crc: UInt32 = 0xFFFFFFFF
        for byte in Array(type.utf8) + Array(payload) {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        crc ^= 0xFFFFFFFF
        chunk.append(UInt8((crc >> 24) & 0xFF))
        chunk.append(UInt8((crc >> 16) & 0xFF))
        chunk.append(UInt8((crc >> 8) & 0xFF))
        chunk.append(UInt8(crc & 0xFF))
        return chunk
    }

    @MainActor
    public static func probe() async -> DurnClipboardSyncReport {
        var notes: [String] = []
        var failures: [String] = []
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-clip-sync-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let senderRoot = root.appendingPathComponent("sender")
        let (sender, storeA) = makeDevice(at: senderRoot)
        let (receiver, storeB) = makeDevice(at: root.appendingPathComponent("receiver"))
        storeB.updateState { $0.clipboardHistoryAutoSync = true }
        sender.start()
        receiver.start()
        defer {
            sender.stop()
            receiver.stop()
        }

        // ① 真实发现：优先 Bonjour，失败则用双方真实监听端口注入 peer（传输仍是生产 socket）。
        func sees(_ device: LocalSyncCoordinator, _ id: String) -> Bool {
            device.discoveredPeers.contains { $0.deviceID == id }
        }
        var discovery = false
        for _ in 0..<100 {
            if sees(sender, receiver.deviceID), sees(receiver, sender.deviceID) {
                discovery = true
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        var discoveryMode = "bonjour"
        if !discovery {
            let portA = sender.lanListenPortForDiagnostics
            let portB = receiver.lanListenPortForDiagnostics
            guard portA > 0, portB > 0 else {
                return DurnClipboardSyncReport(
                    discoveryMode: "none", rounds: [], totalAttempted: 0, totalDelivered: 0,
                    successRate: 0, reconnectedQueuedDelivered: 0,
                    receiverAutoSyncOffVisible: false,
                    senderStatus: sender.clipboardSyncStatus().summary,
                    pendingAfterRounds: sender.pendingClipboardEntriesForDiagnostics().count,
                    senderLastMessage: sender.lastMessage,
                    receiverLastMessage: receiver.lastMessage,
                    failures: ["两端都没有真实监听端口"], notes: notes, healthy: false)
            }
            sender.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(receiver.deviceID)", deviceID: receiver.deviceID,
                name: receiver.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portB)"))
            receiver.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(sender.deviceID)", deviceID: sender.deviceID,
                name: sender.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portA)"))
            discoveryMode = "direct-port"
            notes.append("Bonjour 10 秒内未完成互相发现，改用真实监听端口直连；TCP 收发仍为生产路径。")
        }

        // ② 真实配对（接收端自动确认，等价用户在设置页点「信任」）。
        receiver.onPendingRequest = { request in
            receiver.confirmPending(accept: true)
            _ = request
        }
        if let peer = sender.discoveredPeers.first(where: { $0.deviceID == receiver.deviceID }) {
            sender.pair(peerKey: peer.key, code: receiver.deviceCode)
        }
        for _ in 0..<100 {
            if sender.isPaired(receiver.deviceID), receiver.isPaired(sender.deviceID) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard sender.isPaired(receiver.deviceID), receiver.isPaired(sender.deviceID) else {
            return DurnClipboardSyncReport(
                discoveryMode: discoveryMode, rounds: [], totalAttempted: 0, totalDelivered: 0,
                successRate: 0, reconnectedQueuedDelivered: 0,
                receiverAutoSyncOffVisible: false,
                senderStatus: sender.clipboardSyncStatus().summary,
                pendingAfterRounds: sender.pendingClipboardEntriesForDiagnostics().count,
                senderLastMessage: sender.lastMessage,
                receiverLastMessage: receiver.lastMessage,
                failures: ["两端没有完成配对：\(sender.lastMessage) / \(receiver.lastMessage)"],
                notes: notes, healthy: false)
        }

        // ③ 接收端真实到达观测：文本与图片都从生产通知里取。
        var deliveredTexts = Set<String>()
        var deliveredImageBytes: [Int] = []
        let observer = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification, object: nil, queue: .main
        ) { note in
            let info = note.userInfo ?? [:]
            if let text = info["text"] as? String, !text.isEmpty {
                deliveredTexts.insert(text)
            }
            if let data = info["imagePNG"] as? Data {
                deliveredImageBytes.append(data.count)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 发送端用真实剪贴板中心：recordExternalText / recordExternalImage 就是「用户复制」入口。
        let clipboard = DurnClipboardHistoryCenter(
            root: root.appendingPathComponent("clipboard"), syncCoordinator: sender)

        var rounds: [DurnClipboardSyncRound] = []

        func runTextRound(_ name: String, tokens: [String], timeout: TimeInterval) async
            -> DurnClipboardSyncRound {
            let started = Date()
            let before = deliveredTexts.count
            for token in tokens { clipboard.recordExternalText(token, source: "诊断") }
            let deadline = started.addingTimeInterval(timeout)
            while Date() < deadline, deliveredTexts.count - before < tokens.count {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let got = tokens.filter { deliveredTexts.contains($0) }.count
            if got < tokens.count {
                failures.append("\(name)：尝试 \(tokens.count) 条，仅到达 \(got) 条；发送端状态「\(sender.lastMessage)」")
            }
            return DurnClipboardSyncRound(
                name: name, attempted: tokens.count, delivered: got,
                bytes: tokens.reduce(0) { $0 + $1.utf8.count },
                elapsedMs: Int(Date().timeIntervalSince(started) * 1000))
        }

        // ④ 小文本：连续 8 次不同内容（验证重复触发不丢）。
        let small = (0..<8).map { "durn-clip-small-\($0)-\(UUID().uuidString.prefix(6))" }
        rounds.append(await runTextRound("small-text", tokens: small, timeout: 8))

        // ⑤ 中等文本：100KB × 2。
        let medium = (0..<2).map { index -> String in
            let head = "durn-clip-medium-\(index)-\(UUID().uuidString.prefix(6))-"
            return head + String(repeating: "启椟同步", count: 100 * 1024 / 12)
        }
        rounds.append(await runTextRound("medium-text-100kb", tokens: medium, timeout: 15))

        // ⑥ 大文本：3MB × 1（低于单帧 8MB 上限）。
        let large = [String](arrayLiteral:
            "durn-clip-large-\(UUID().uuidString.prefix(6))-"
                + String(repeating: "大文本同步", count: 3 * 1024 * 1024 / 15))
        rounds.append(await runTextRound("large-text-3mb", tokens: large, timeout: 25))

        // ⑦ 超过单帧上限的文本：9MB × 1（旧实现会被接收端 8MB 帧上限拒绝且不报错）。
        let huge = [String](arrayLiteral:
            "durn-clip-huge-\(UUID().uuidString.prefix(6))-"
                + String(repeating: "超帧文本", count: 9 * 1024 * 1024 / 12))
        rounds.append(await runTextRound("huge-text-9mb", tokens: huge, timeout: 40))

        // ⑧ 图片：3 张 256×256 PNG（旧实现完全不参与自动同步）。
        // 三张内容不同：队列会把「同设备 + 同内容仍在投递中」的重复复制合并成一条。
        let pngs = (0..<3).map { makePNG(width: 256, height: 256, seed: 7 + $0 * 37) }
        do {
            let started = Date()
            let before = deliveredImageBytes.count
            for png in pngs {
                clipboard.recordExternalImage(png, width: 256, height: 256, source: "诊断")
            }
            let deadline = started.addingTimeInterval(25)
            while Date() < deadline, deliveredImageBytes.count - before < pngs.count {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let got = deliveredImageBytes.count - before
            let expected = Set(pngs.map(\.count))
            let identical = Set(deliveredImageBytes.suffix(got)).isSubset(of: expected)
            if got < pngs.count || !identical {
                failures.append("image-256px：尝试 \(pngs.count) 张，到达 \(got) 张，字节一致=\(identical)")
            }
            rounds.append(DurnClipboardSyncRound(
                name: "image-256px", attempted: pngs.count, delivered: got,
                bytes: pngs.reduce(0) { $0 + $1.count },
                elapsedMs: Int(Date().timeIntervalSince(started) * 1000)))
        }

        // ⑨ 断网重连：接收端真正停止监听，期间复制 3 条；重启后必须补发全部。
        let offlineTokens = (0..<3).map { "durn-clip-offline-\($0)-\(UUID().uuidString.prefix(6))" }
        receiver.stop()
        try? await Task.sleep(nanoseconds: 300_000_000)
        for token in offlineTokens { clipboard.recordExternalText(token, source: "诊断") }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        let deliveredWhileOffline = offlineTokens.filter { deliveredTexts.contains($0) }.count
        let reconnectStarted = Date()
        receiver.start()
        if discoveryMode == "direct-port" {
            // 生产路径下由 Bonjour 重新解析端点；直连模式下等价地更新为真实监听端口。
            let portA = sender.lanListenPortForDiagnostics
            let portB = receiver.lanListenPortForDiagnostics
            receiver.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(sender.deviceID)", deviceID: sender.deviceID,
                name: sender.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portA)"))
            sender.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(receiver.deviceID)", deviceID: receiver.deviceID,
                name: receiver.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portB)"))
        }
        let reconnectDeadline = Date().addingTimeInterval(40)
        while Date() < reconnectDeadline,
              offlineTokens.contains(where: { !deliveredTexts.contains($0) }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let reconnected = offlineTokens.filter { deliveredTexts.contains($0) }.count
        if deliveredWhileOffline > 0 {
            failures.append("断网期间竟有 \(deliveredWhileOffline) 条被记为到达，测量不可信")
        }
        if reconnected < offlineTokens.count {
            failures.append("断网重连：离线期间复制 \(offlineTokens.count) 条，重连后仅补发 \(reconnected) 条")
        }
        rounds.append(DurnClipboardSyncRound(
            name: "offline-reconnect", attempted: offlineTokens.count, delivered: reconnected,
            bytes: offlineTokens.reduce(0) { $0 + $1.utf8.count },
            elapsedMs: Int(Date().timeIntervalSince(reconnectStarted) * 1000)))

        // ⑩ 接收端关闭自动同步：发送端必须拿到明确失败原因，而不是显示「已同步」。
        storeB.updateState { $0.clipboardHistoryAutoSync = false }
        let disabledToken = "durn-clip-disabled-\(UUID().uuidString.prefix(6))"
        clipboard.recordExternalText(disabledToken, source: "诊断")
        let disabledDeadline = Date().addingTimeInterval(20)
        while Date() < disabledDeadline {
            let visible = sender.lastMessage.contains("未开启")
                || sender.lastMessage.contains("失败")
                || sender.lastMessage.contains("未送达")
            if visible { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let autoSyncOffVisible = sender.lastMessage.contains("未开启")
            || sender.lastMessage.contains("失败")
            || sender.lastMessage.contains("未送达")
        let statusAfterDisabled = sender.clipboardSyncStatus()
        if !statusAfterDisabled.lastError.isEmpty && !autoSyncOffVisible {
            failures.append("发送端记录了失败原因但状态文本没暴露：\(statusAfterDisabled.lastError)")
        }
        // 队列收尾：除「接收端关闭自动同步」那一条被明确判失败外，不应再有待发/等回执条目；
        // 残留说明回执对不上或重试形同虚设。
        let leftover = sender.pendingClipboardEntriesForDiagnostics()
            .filter { $0.state == .pending || $0.state == .awaitingAck }
        if !leftover.isEmpty {
            failures.append("收尾仍有 \(leftover.count) 条未确认投递（最近原因：\(leftover.first?.lastError ?? "无")）")
        }
        if deliveredTexts.contains(disabledToken) {
            failures.append("接收端已关闭剪贴板自动同步，内容却仍然写入了剪贴板")
        }
        if !autoSyncOffVisible {
            failures.append("接收端关闭自动同步后，发送端状态仍是「\(sender.lastMessage)」，失败被静默吞掉")
        }
        storeB.updateState { $0.clipboardHistoryAutoSync = true }

        // ⑪ 进程重启后自愈：输入法进程重启（版本更新 / 系统重启）后，只要用户开启过同步，
        // 新进程必须自己把通道拉起来并补发重启前积压的剪贴板内容——这是 0.1.29 反馈里
        // 「刚开始正常、后来说不行就不行」的直接场景。
        let restartStarted = Date()
        receiver.stop()
        try? await Task.sleep(nanoseconds: 300_000_000)
        let restartToken = "durn-clip-restart-\(UUID().uuidString.prefix(6))"
        clipboard.recordExternalText(restartToken, source: "诊断")
        try? await Task.sleep(nanoseconds: 800_000_000)
        sender.stop()  // 模拟进程退出：内存状态全部丢失，只剩落盘的 outbox
        // 用同一份存储新建协调器：等价于进程重启后重新读取 identity / state / outbox。
        let restarted = LocalSyncCoordinator(
            identityStore: DeviceIdentityStore(url: senderRoot.appendingPathComponent("identity.json")),
            store: storeA,
            airTransferCodes: DurnAirTransferCodeStore(
                url: senderRoot.appendingPathComponent("air-code.json")))
        let autoStarted = DurnSyncRuntime.startIfEnabled(restarted)
        if !autoStarted {
            failures.append("重启后 startIfEnabled 没有把同步通道拉起来（用户明确开启过同步）")
        }
        if restarted.lanListenPortForDiagnostics <= 0 {
            failures.append("重启后没有真实 TCP 监听端口，接收方向必然失效")
        }
        receiver.start()
        if discoveryMode == "direct-port" {
            let portA = restarted.lanListenPortForDiagnostics
            let portB = receiver.lanListenPortForDiagnostics
            restarted.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(receiver.deviceID)", deviceID: receiver.deviceID,
                name: receiver.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portB)"))
            receiver.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(restarted.deviceID)", deviceID: restarted.deviceID,
                name: restarted.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portA)"))
        }
        let restartDeadline = Date().addingTimeInterval(40)
        while Date() < restartDeadline, !deliveredTexts.contains(restartToken) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let restartDelivered = deliveredTexts.contains(restartToken) ? 1 : 0
        if restartDelivered == 0 {
            failures.append("进程重启后，重启前积压的剪贴板内容没有补发")
        }
        rounds.append(DurnClipboardSyncRound(
            name: "restart-recovery", attempted: 1, delivered: restartDelivered,
            bytes: restartToken.utf8.count,
            elapsedMs: Int(Date().timeIntervalSince(restartStarted) * 1000)))
        // ⑫ 监听 socket 静默失效后自愈：睡眠唤醒 / 网络切换的典型现场。
        // 现场证据：进程还活着、audit 仍在写，但 lsof 里监听 socket 已经是 (CLOSED)。
        restarted.simulateListenerDeathForDiagnostics()
        let healStarted = Date()
        let healDeadline = Date().addingTimeInterval(25)
        while Date() < healDeadline, restarted.lanListenPortForDiagnostics <= 0 {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        let healed = restarted.lanListenPortForDiagnostics > 0
        if !healed {
            failures.append("监听 socket 失效后没有自愈，接收方向会永久失效")
        } else if discoveryMode == "direct-port" {
            let portA = restarted.lanListenPortForDiagnostics
            let portB = receiver.lanListenPortForDiagnostics
            receiver.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(restarted.deviceID)", deviceID: restarted.deviceID,
                name: restarted.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portA)"))
            restarted.injectPeerForDiagnostics(SyncPeer(
                key: "lan|\(receiver.deviceID)", deviceID: receiver.deviceID,
                name: receiver.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portB)"))
        }
        let healToken = "durn-clip-heal-\(UUID().uuidString.prefix(6))"
        restarted.sendText(healToken, note: LocalSyncCoordinator.clipboardAutoSyncNote)
        let healDeliverDeadline = Date().addingTimeInterval(15)
        while Date() < healDeliverDeadline, !deliveredTexts.contains(healToken) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let healDelivered = deliveredTexts.contains(healToken) ? 1 : 0
        if healDelivered == 0 {
            failures.append("监听自愈后仍无法投递，通道没有真正恢复")
        }
        rounds.append(DurnClipboardSyncRound(
            name: "listener-self-heal", attempted: 1, delivered: healDelivered,
            bytes: healToken.utf8.count,
            elapsedMs: Int(Date().timeIntervalSince(healStarted) * 1000)))
        restarted.stop()

        let attempted = rounds.reduce(0) { $0 + $1.attempted }
        let delivered = rounds.reduce(0) { $0 + $1.delivered }
        let rate = attempted == 0 ? 0 : Double(delivered) / Double(attempted)
        let report = DurnClipboardSyncReport(
            discoveryMode: discoveryMode,
            rounds: rounds,
            totalAttempted: attempted,
            totalDelivered: delivered,
            successRate: (rate * 1000).rounded() / 1000,
            reconnectedQueuedDelivered: reconnected,
            receiverAutoSyncOffVisible: autoSyncOffVisible,
            senderStatus: statusAfterDisabled.summary,
            pendingAfterRounds: leftover.count,
            senderLastMessage: sender.lastMessage,
            receiverLastMessage: receiver.lastMessage,
            failures: failures,
            notes: notes,
            healthy: failures.isEmpty && rate >= 0.999)
        return report
    }
}
