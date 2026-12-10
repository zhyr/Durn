import AppKit
import Foundation
import DurnCore
import DurnSync

/// 同步类功能的端到端自检。
///
/// 证据口径（用户要求：真实接口 + 真实数据流，禁止模拟）：
/// - 两个逻辑设备各自使用独立 identity / state / records / audit 文件；
/// - 走真实 Bonjour 发现 + 真实 TCP socket 长度前缀帧；Bonjour 在本机不可用时，
///   用双方**真实监听端口**直连，传输仍是生产 `LANTransport.send` / `acceptLoop`；
/// - 配对、快照合并、剪贴板传送、文件字节传送都经接收端真实确认；
/// - AI 配置写真实 0600 文件，并只向本机 Ollama 发真实 HTTP；
/// - 个性化只读取本机真实文件，不写入、不覆盖用户数据。
public struct DurnSyncDiagnosticsReport: Codable, Equatable {
    public var discoveryMode: String
    public var lanRunning: Bool
    public var discoveredPeerCountA: Int
    public var discoveredPeerCountB: Int
    public var pairRequestArrived: Bool
    public var initiatorPaired: Bool
    public var receiverPaired: Bool
    public var pairNotifiedBothSides: Bool
    /// 配对后两侧派生出同一把每对设备共享密钥。
    public var pairSecurityKeyEstablished: Bool
    /// 未签名 / 篡改的信封被拒绝（HMAC 鉴权真实生效）。
    public var forgedEnvelopeRejected: Bool
    /// 对不可达端点配对时，生产代码的重发 / 超时链路真实生效并给出失败结论。
    public var pairRetryTimedOutOnUnreachable: Bool
    public var snapshotRecordsSent: Int
    public var snapshotExportedRecords: Int
    public var snapshotSendMessage: String
    public var snapshotPendingSeen: Bool
    public var snapshotRecordCountReceiver: Int
    public var snapshotAppliedOnReceiver: Bool
    public var clipboardToken: String
    public var clipboardReceived: String
    public var clipboardPasteboardRoundTrip: Bool
    public var fileBytesSent: Int
    public var fileReceivedIdentical: Bool
    /// 小文件步骤失败时的定位信息：接收端 pending 的实际类型与解码出的字节数。
    public var filePendingKind: String
    public var fileReceivedByteCount: Int
    /// 收帧分层计数与通道构成：用来判定丢包发生在哪一层，而不是靠猜。
    public var lanPeerCountA: Int
    public var lanPeerCountB: Int
    public var lanAcceptedConnectionsB: Int
    public var lanFramesReceivedB: Int
    public var lanReadFailuresB: Int
    public var lanDecodeFailuresB: Int
    public var receiverLastMessage: String
    public var fileLargeBytesSent: Int
    public var fileLargeChunkCount: Int
    public var fileLargeReceivedIdentical: Bool
    public var fileLargeSavedPath: String
    public var autoSyncAutoAccepted: Bool
    public var autoSyncReceivedText: String
    public var auditEntriesOnReceiver: Int
    public var aiConfigPath: String
    public var aiConfigFileMode: String
    public var aiKeyRoundTrip: Bool
    public var aiEndpoint: String
    public var aiModelsReachable: Bool
    public var aiModelsFound: [String]
    public var aiChatOK: Bool
    public var aiChatAnswerPreview: String
    public var personalizationModelFile: String
    public var personalizationModelPresent: Bool
    public var personalizationRoundTrip: Bool
    public var personalizationFrequencyEntries: Int
    public var notes: [String]
    public var healthy: Bool
}

public enum DurnSyncDiagnostics {
    @MainActor
    public static func probe() async -> DurnSyncDiagnosticsReport {
        var notes: [String] = []
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-sync-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (deviceA, storeA) = makeDevice(at: root.appendingPathComponent("device-a"))
        let (deviceB, storeB) = makeDevice(at: root.appendingPathComponent("device-b"))
        deviceA.start()
        deviceB.start()
        defer {
            deviceA.stop()
            deviceB.stop()
        }

        let lanRunning = deviceA.status().lanRunning && deviceB.status().lanRunning

        // ① 真实发现：优先 Bonjour；失败时直连双方真实监听端口，传输仍走生产 socket。
        // 只等「发现任意设备」会被 mDNS 缓存里的历史服务满足，导致对端还没解析出来
        // 就去配对。这里必须等到双方都看到对方的真实 deviceID。
        func sees(_ device: LocalSyncCoordinator, _ id: String) -> Bool {
            device.discoveredPeers.contains { $0.deviceID == id }
        }
        var discovery = false
        for _ in 0..<120 {
            if sees(deviceA, deviceB.deviceID), sees(deviceB, deviceA.deviceID) {
                discovery = true
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        var discoveryMode = "bonjour"
        if !discovery {
            let portA = deviceA.lanListenPortForDiagnostics
            let portB = deviceB.lanListenPortForDiagnostics
            if portA > 0, portB > 0 {
                deviceA.injectPeerForDiagnostics(SyncPeer(
                    key: "lan|\(deviceB.deviceID)", deviceID: deviceB.deviceID,
                    name: deviceB.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portB)"))
                deviceB.injectPeerForDiagnostics(SyncPeer(
                    key: "lan|\(deviceA.deviceID)", deviceID: deviceA.deviceID,
                    name: deviceA.deviceName, channel: .lan, endpoint: "127.0.0.1:\(portA)"))
                discoveryMode = "direct-port"
                notes.append("Bonjour 8 秒内未完成互相发现，改用真实监听端口直连；TCP 收发仍为生产路径。")
            } else {
                notes.append("两个设备都没有真实监听端口，同步链路无法继续。")
            }
        }

        // ② 真实配对：发起方输入接收方串码，接收方在界面上确认。
        var pairNotifications = Set<String>()
        let observer = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didPairNotification, object: nil, queue: .main
        ) { note in
            if let initiator = note.userInfo?["initiator"] as? Bool {
                pairNotifications.insert(initiator ? "initiator" : "receiver")
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 只调用一次：重发由生产代码 LocalSyncCoordinator 自己完成，
        // 诊断不能替它兜底，否则等于没验证真实链路。
        if let peer = deviceA.discoveredPeers.first(where: { $0.deviceID == deviceB.deviceID }) {
            deviceA.pair(peerKey: peer.key, code: deviceB.deviceCode)
        }
        var pairRequestArrived = false
        for _ in 0..<150 {
            if deviceB.pending?.kind == "pair" { pairRequestArrived = true; break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if pairRequestArrived { deviceB.confirmPending(accept: true) }
        for _ in 0..<80 {
            if deviceA.isPaired(deviceB.deviceID), deviceB.isPaired(deviceA.deviceID) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let initiatorPaired = deviceA.isPaired(deviceB.deviceID)
        let receiverPaired = deviceB.isPaired(deviceA.deviceID)
        for _ in 0..<40 where pairNotifications.count < 2 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let pairNotifiedBothSides = pairNotifications.count == 2

        // ②b 身份鉴权：两侧必须派生出同一把每对设备共享密钥；
        // 未签名的伪造信封即使 deviceID / 摘要都对得上也必须被拒绝。
        let keyOnA = storeA.state().pairedDevices
            .first { $0.deviceID == deviceB.deviceID }?.securityKey
        let keyOnB = storeB.state().pairedDevices
            .first { $0.deviceID == deviceA.deviceID }?.securityKey
        let pairSecurityKeyEstablished = keyOnA != nil && keyOnB != nil && keyOnA == keyOnB
        let forged = SyncEnvelope(
            kind: .transferRequest, deviceID: deviceB.deviceID,
            deviceName: deviceB.deviceName, pairDigest: "",
            channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "forged-diag", scope: .clipboard,
                                 content: "unsigned", deviceID: deviceB.deviceID)])
        deviceA.lanTransport(LANTransport(identity: DeviceIdentity()),
                             didReceive: forged, fromDeviceID: deviceB.deviceID, endpoint: nil)
        let forgedEnvelopeRejected = deviceA.pending == nil && deviceA.lastMessage.contains("拒绝")

        // ②c 真实链路重发：给一个不可达端点发起配对，生产代码必须自己重发并在
        // 超时后给出明确失败，而不是静默丢弃。这里只调用一次 pair()，不替它重试。
        let (deviceC, _) = makeDevice(at: root.appendingPathComponent("device-c"))
        deviceC.start()
        deviceC.injectPeerForDiagnostics(SyncPeer(
            key: "lan|unreachable", deviceID: "unreachable-device",
            name: "不可达设备", channel: .lan, endpoint: "127.0.0.1:1"))
        deviceC.pair(peerKey: "lan|unreachable", code: "123456")
        var pairRetryTimedOutOnUnreachable = false
        for _ in 0..<120 {
            if deviceC.lastMessage.contains("未响应配对请求") {
                pairRetryTimedOutOnUnreachable = true
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        deviceC.stop()

        // ③ 真实快照同步：词库 / 短语 / 偏好三类记录，接收端确认后落盘。
        let snapshotRecords = [
            SyncRecord(id: "dict:diag-1", scope: .dictionary, content: #"{"word":"阅粒"}"#,
                       updatedAt: Date().timeIntervalSince1970, deviceID: deviceA.deviceID),
            SyncRecord(id: "phrase:diag-1", scope: .phrases, content: #"{"title":"督办"}"#,
                       updatedAt: Date().timeIntervalSince1970, deviceID: deviceA.deviceID),
            SyncRecord(id: "prefs:diag-1", scope: .preferences, content: #"{"pageSize":7}"#,
                       updatedAt: Date().timeIntervalSince1970, deviceID: deviceA.deviceID),
        ]
        storeA.ingest(snapshotRecords)
        let exportedCount = storeA.export(scopes: storeA.state().scopes).count
        deviceA.syncNow()
        let snapshotSendMessage = deviceA.lastMessage
        // 已配对设备静默合并：等待记录真正落地；正常路径不再生成 sync 确认框。
        var snapshotPendingSeen = false
        for _ in 0..<80 {
            if deviceB.pending?.kind == "sync" { snapshotPendingSeen = true; break }
            if storeB.records().count >= snapshotRecords.count { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if deviceB.pending?.kind == "sync" { deviceB.confirmPending(accept: true) }
        for _ in 0..<50 {
            if storeB.records().count >= snapshotRecords.count { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let receiverRecords = storeB.records()
        let snapshotAppliedOnReceiver = snapshotRecords.allSatisfy { sent in
            receiverRecords.contains { $0.id == sent.id && $0.content == sent.content }
        }

        // ④ 真实剪贴板：从系统剪贴板读取文本，经本地通道发送，接收端确认后写回剪贴板。
        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        let token = "durn-clip-\(UUID().uuidString.prefix(8))"
        pasteboard.clearContents()
        pasteboard.setString(token, forType: .string)
        let clipboardSource = pasteboard.string(forType: .string) ?? ""
        deviceA.sendText(clipboardSource, note: "剪贴板同步")
        for _ in 0..<80 {
            if deviceB.pending?.kind == "transfer" { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        var clipboardReceived = ""
        if deviceB.pending?.kind == "transfer" {
            clipboardReceived = deviceB.pending?.payload.first?.content ?? ""
            pasteboard.clearContents()
            pasteboard.setString(clipboardReceived, forType: .string)
            deviceB.confirmPending(accept: true)
        }
        let clipboardPasteboardRoundTrip = !token.isEmpty
            && clipboardReceived == token
            && pasteboard.string(forType: .string) == token
        pasteboard.clearContents()
        if let previousClipboard { pasteboard.setString(previousClipboard, forType: .string) }

        // ⑤ 真实文件字节传输：4096 字节随机内容编码后走同一传送通道，解码后逐字节比对。
        let fileData = Data((0..<4096).map { UInt8($0 % 251) })
        deviceA.sendText(fileData.base64EncodedString(), scope: .glossary, note: "文件传输")
        for _ in 0..<80 {
            if deviceB.pending?.kind == "transfer" { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        var receivedBytes = Data()
        if deviceB.pending?.kind == "transfer" {
            let encoded = deviceB.pending?.payload.first?.content ?? ""
            if let decoded = Data(base64Encoded: encoded) { receivedBytes = decoded }
            deviceB.confirmPending(accept: true)
        }
        let fileReceivedIdentical = receivedBytes == fileData
        let filePendingKind = deviceB.pending?.kind ?? "nil"
        let fileReceivedByteCount = receivedBytes.count
        let auditEntries = storeB.audit(limit: 100).count

        // ⑤b 真实大文件分块传送：>4MB 内容走 512KB 分块（多 envelope），
        // 接收端按 transferID 重组，确认后写入配置的接收目录，落盘逐字节比对。
        let recvDir = root.appendingPathComponent("recv-dir", isDirectory: true)
        try? FileManager.default.createDirectory(at: recvDir, withIntermediateDirectories: true)
        storeB.updateState { $0.fileReceiveDirectory = recvDir.path }
        let largeSize = 5 * 1024 * 1024
        var largeData = Data(count: largeSize)
        for i in 0..<largeSize { largeData[i] = UInt8((i * 31 + 7) % 256) }
        let largeChunkCount = (largeSize + 512 * 1024 - 1) / (512 * 1024)
        _ = deviceA.sendFile(largeData, name: "large-5mb.bin", to: deviceB.deviceID)
        var largePendingSeen = false
        for _ in 0..<120 {
            if deviceB.pending?.isFile == true { largePendingSeen = true; break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        var largeIdentical = false
        var largeSavedPath = ""
        if largePendingSeen, deviceB.pending?.isFile == true {
            largeIdentical = (deviceB.pending?.fileData == largeData)
                && deviceB.pending?.fileName == "large-5mb.bin"
                && deviceB.pending?.fileSize == largeSize
            deviceB.confirmPending(accept: true)
            let savedURL = recvDir.appendingPathComponent("large-5mb.bin")
            for _ in 0..<40 {
                if FileManager.default.fileExists(atPath: savedURL.path) { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if let onDisk = try? Data(contentsOf: savedURL) {
                largeIdentical = largeIdentical && onDisk == largeData
                largeSavedPath = savedURL.path
            }
        }

        // ⑤c 剪贴板自动同步免确认：接收端开启后，带自动同步 note 的文本直接接收，
        // 不再停在人工确认；通过 didAcceptTransferNotification 验证真实到达。
        storeB.updateState { $0.clipboardHistoryAutoSync = true }
        var autoReceived: String?
        let autoObs = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification, object: nil, queue: .main
        ) { note in
            if note.userInfo?["auto"] as? Bool == true {
                autoReceived = note.userInfo?["text"] as? String
            }
        }
        defer { NotificationCenter.default.removeObserver(autoObs) }
        let autoToken = "durn-auto-\(UUID().uuidString.prefix(6))"
        deviceA.sendText(autoToken, scope: .clipboard, note: LocalSyncCoordinator.clipboardAutoSyncNote)
        for _ in 0..<80 {
            if autoReceived != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let autoSyncAutoAccepted = autoReceived == autoToken
        storeB.updateState { $0.clipboardHistoryAutoSync = false }

        // ⑥ AI 配置：真实 0600 文件 + 真实本机 HTTP（只连 127.0.0.1）。
        let aiRoot = root.appendingPathComponent("ai")
        let diagSecret = "diag-\(UUID().uuidString.prefix(8))"
        let aiConfig = DurnAIConfiguration(vendor: "ollama", model: "qwen3.5", apiKey: diagSecret)
        let aiSaved = DurnAIConfigStore.save(aiConfig, root: aiRoot.path)
        let aiLoaded = DurnAIConfigStore.load(root: aiRoot.path)
        let aiMode = DurnAIConfigStore.fileMode(root: aiRoot.path)
        let aiKeyRoundTrip = aiSaved && aiLoaded.apiKey == diagSecret
        let aiEndpoint = aiLoaded.endpoints
        let connection = await DurnAIService.testConnection(config: aiLoaded)
        let chat = connection.ok ? await DurnAIService.sendTestChat(config: aiLoaded) : nil
        if !connection.ok {
            notes.append("本机 Ollama 未连通，AI 配置文件仍已真实验证：\(connection.detail)")
        }

        // ⑦ 个性化：只读真实模型与调频词表，不做任何写入。
        let modelURL = ContinuousInputStore.fileURL
        let modelPresent = FileManager.default.fileExists(atPath: modelURL.path)
        let model = ContinuousInputStore.load()
        var modelRoundTrip = false
        if let data = try? JSONEncoder().encode(model),
           let decoded = try? JSONDecoder().decode(ContinuousInputModel.self, from: data) {
            modelRoundTrip = decoded == model
        }
        let frequencyEntries = PersonalFrequency.loadEntries()
        let personalizationOK = modelRoundTrip && (modelPresent || !frequencyEntries.isEmpty)

        let lanStats = deviceB.lanFrameStats()
        let report = DurnSyncDiagnosticsReport(
            discoveryMode: discoveryMode,
            lanRunning: lanRunning,
            discoveredPeerCountA: deviceA.discoveredPeers.count,
            discoveredPeerCountB: deviceB.discoveredPeers.count,
            pairRequestArrived: pairRequestArrived,
            initiatorPaired: initiatorPaired,
            receiverPaired: receiverPaired,
            pairNotifiedBothSides: pairNotifiedBothSides,
            pairSecurityKeyEstablished: pairSecurityKeyEstablished,
            forgedEnvelopeRejected: forgedEnvelopeRejected,
            pairRetryTimedOutOnUnreachable: pairRetryTimedOutOnUnreachable,
            snapshotRecordsSent: snapshotRecords.count,
            snapshotExportedRecords: exportedCount,
            snapshotSendMessage: snapshotSendMessage,
            snapshotPendingSeen: snapshotPendingSeen,
            snapshotRecordCountReceiver: receiverRecords.count,
            snapshotAppliedOnReceiver: snapshotAppliedOnReceiver,
            clipboardToken: token,
            clipboardReceived: clipboardReceived,
            clipboardPasteboardRoundTrip: clipboardPasteboardRoundTrip,
            fileBytesSent: fileData.count,
            fileReceivedIdentical: fileReceivedIdentical,
            filePendingKind: filePendingKind,
            fileReceivedByteCount: fileReceivedByteCount,
            lanPeerCountA: deviceA.discoveredPeers.filter { $0.channel == .lan }.count,
            lanPeerCountB: deviceB.discoveredPeers.filter { $0.channel == .lan }.count,
            lanAcceptedConnectionsB: lanStats.accepted,
            lanFramesReceivedB: lanStats.frames,
            lanReadFailuresB: lanStats.readFailures,
            lanDecodeFailuresB: lanStats.decodeFailures,
            receiverLastMessage: deviceB.lastMessage,
            fileLargeBytesSent: largeSize,
            fileLargeChunkCount: largeChunkCount,
            fileLargeReceivedIdentical: largeIdentical,
            fileLargeSavedPath: largeSavedPath,
            autoSyncAutoAccepted: autoSyncAutoAccepted,
            autoSyncReceivedText: autoReceived ?? "",
            auditEntriesOnReceiver: auditEntries,
            aiConfigPath: DurnAIConfigStore.path(root: aiRoot.path),
            aiConfigFileMode: aiMode,
            aiKeyRoundTrip: aiKeyRoundTrip,
            aiEndpoint: aiEndpoint.chatURLString,
            aiModelsReachable: connection.ok,
            aiModelsFound: connection.models,
            aiChatOK: chat?.ok == true,
            aiChatAnswerPreview: String((chat?.answer ?? "").prefix(60)),
            personalizationModelFile: modelURL.path,
            personalizationModelPresent: modelPresent,
            personalizationRoundTrip: modelRoundTrip,
            personalizationFrequencyEntries: frequencyEntries.count,
            notes: notes,
            healthy: false)
        var healthy = lanRunning && !deviceA.discoveredPeers.isEmpty && !deviceB.discoveredPeers.isEmpty
        healthy = healthy && pairRequestArrived && initiatorPaired && receiverPaired && pairNotifiedBothSides
        healthy = healthy && pairSecurityKeyEstablished && forgedEnvelopeRejected
        healthy = healthy && pairRetryTimedOutOnUnreachable
        healthy = healthy && snapshotAppliedOnReceiver
        healthy = healthy && clipboardPasteboardRoundTrip && fileReceivedIdentical
        healthy = healthy && largeIdentical && autoSyncAutoAccepted
        healthy = healthy && auditEntries > 0
        healthy = healthy && aiKeyRoundTrip && aiMode == "600"
        healthy = healthy && personalizationOK
        var final = report
        final.healthy = healthy
        return final
    }

    private static func makeDevice(at root: URL) -> (LocalSyncCoordinator, SyncStore) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let identityStore = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
        let store = SyncStore(root: root.appendingPathComponent("sync"))
        let codes = DurnAirTransferCodeStore(url: root.appendingPathComponent("air-transfer-code.json"))
        store.updateState { state in
            state.enabled = true
            state.lanEnabled = true
            state.bluetoothEnabled = false
            state.requireReceiveConfirmation = true
            state.scopes = [.dictionary, .phrases, .preferences, .clipboard, .glossary]
        }
        return (LocalSyncCoordinator(identityStore: identityStore, store: store,
                                     airTransferCodes: codes), store)
    }
}
