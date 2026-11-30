import Foundation
import MultipeerConnectivity

public protocol BluetoothTransportDelegate: AnyObject {
    func bluetoothTransport(_ transport: BluetoothTransport, didReceive envelope: SyncEnvelope, fromDeviceID deviceID: String)
    func bluetoothTransport(_ transport: BluetoothTransport, didUpdatePeers peers: [SyncPeer])
}

/// 蓝牙 / Wi-Fi 直连通道：MultipeerConnectivity 会自动在蓝牙与点对点 Wi-Fi 间选择。
/// MCSession 使用 .required 加密；串码配对与接收端确认仍由上层 coordinator 负责，
/// 建立 MCSession 只代表「有一条加密链路」，不代表授权同步。
public final class BluetoothTransport: NSObject, MCSessionDelegate,
                                       MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    public weak var delegate: BluetoothTransportDelegate?

    private let serviceType = "durn-sync"
    private let identity: DeviceIdentity
    private let localPeerID: MCPeerID
    private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private let lock = NSLock()
    private var peersByKey: [String: SyncPeer] = [:]
    private var peerByName: [String: MCPeerID] = [:]

    public init(identity: DeviceIdentity) {
        self.identity = identity
        self.localPeerID = MCPeerID(displayName: "Durn-" + identity.deviceID.prefix(8))
        self.session = MCSession(peer: localPeerID, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    public var isRunning: Bool { advertiser != nil }

    public var peers: [SyncPeer] {
        lock.lock(); defer { lock.unlock() }
        return Array(peersByKey.values).sorted { $0.name < $1.name }
    }

    public func start() {
        guard advertiser == nil else { return }
        let ad = MCNearbyServiceAdvertiser(
            peer: localPeerID,
            discoveryInfo: ["id": identity.deviceID, "n": identity.deviceName,
                            "m": identity.hardwareModel, "d": identity.digest],
            serviceType: serviceType
        )
        ad.delegate = self
        ad.startAdvertisingPeer()
        advertiser = ad

        let br = MCNearbyServiceBrowser(peer: localPeerID, serviceType: serviceType)
        br.delegate = self
        br.startBrowsingForPeers()
        browser = br
    }

    public func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session.disconnect()
        advertiser = nil
        browser = nil
        lock.lock()
        peersByKey.removeAll()
        peerByName.removeAll()
        lock.unlock()
        delegate?.bluetoothTransport(self, didUpdatePeers: [])
    }

    /// endpoint 为对端 MCPeerID.displayName。
    /// 返回 false 表示**这次没有真正写出去**（会话未连接 / 编码失败），
    /// 调用方必须据此走失败分支或改走局域网，不能把丢弃当成送达。
    @discardableResult
    public func send(_ envelope: SyncEnvelope, to endpoint: String) -> Bool {
        guard let data = try? JSONEncoder().encode(envelope) else { return false }
        lock.lock()
        let target = peerByName[endpoint]
        lock.unlock()
        guard let peer = target, session.connectedPeers.contains(peer) else { return false }
        do {
            try session.send(data, toPeers: [peer], with: .reliable)
            return true
        } catch {
            appendStatus("发送失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 该设备是否已建立可写的多点连接（蓝牙通道只有连上才可用）。
    public func isConnected(deviceID: String) -> Bool {
        lock.lock()
        let peerIDs = peersByKey.values
            .filter { $0.deviceID == deviceID }
            .compactMap { peerByName[$0.endpoint] }
        lock.unlock()
        return peerIDs.contains { session.connectedPeers.contains($0) }
    }

    // MARK: - Browser / Advertiser

    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                        withDiscoveryInfo info: [String: String]?) {
        guard peerID.displayName != localPeerID.displayName else { return }
        let deviceID = info?["id"] ?? peerID.displayName
        let name = info?["n"] ?? peerID.displayName
        let model = (info?["m"]).flatMap { $0.isEmpty ? nil : DeviceModel.resolve(identifier: $0) }
        let digest = info?["d"]
        let peer = SyncPeer(key: "bt|\(deviceID)", deviceID: deviceID, name: name,
                            channel: .bluetooth, endpoint: peerID.displayName, model: model,
                            pairDigest: (digest?.isEmpty ?? true) ? nil : digest)
        lock.lock()
        peerByName[peerID.displayName] = peerID
        peersByKey[peer.key] = peer
        let snapshot = Array(peersByKey.values)
        lock.unlock()
        delegate?.bluetoothTransport(self, didUpdatePeers: snapshot)

        // 双方同时邀请会互相冲突：固定由 deviceID 字典序较小的一方发起。
        if identity.deviceID < deviceID {
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 20)
        }
    }

    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        lock.lock()
        peerByName.removeValue(forKey: peerID.displayName)
        peersByKey = peersByKey.filter { $0.value.endpoint != peerID.displayName }
        let snapshot = Array(peersByKey.values)
        lock.unlock()
        delegate?.bluetoothTransport(self, didUpdatePeers: snapshot)
    }

    public func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        appendStatus("浏览失败：\(error.localizedDescription)")
    }

    public func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                           didReceiveInvitationFromPeer peerID: MCPeerID,
                           withContext context: Data?,
                           invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        // 仅建立加密链路；任何数据写入仍需上层串码校验 + 接收端确认。
        invitationHandler(true, session)
    }

    public func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        appendStatus("广播失败：\(error.localizedDescription)")
    }

    // MARK: - MCSessionDelegate

    public func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        // 连接状态变化不改变「已发现设备」，配对状态由 coordinator 维护。
    }

    public func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let envelope = try? JSONDecoder().decode(SyncEnvelope.self, from: data) else { return }
        delegate?.bluetoothTransport(self, didReceive: envelope, fromDeviceID: envelope.deviceID)
    }

    public func session(_ session: MCSession, didReceive stream: InputStream,
                        withName streamName: String, fromPeer peerID: MCPeerID) {}

    public func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                        fromPeer peerID: MCPeerID, with progress: Progress) {}

    public func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                        fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    private func appendStatus(_ text: String) {
        // 状态文本由 UI 从 coordinator 读取，这里避免静默吞掉错误。
        FileHandle.standardError.write("[durn-sync] \(text)\n".data(using: .utf8) ?? Data())
    }
}
