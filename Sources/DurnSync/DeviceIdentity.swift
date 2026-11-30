import Foundation

public enum SyncPaths {
    public static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/sync", isDirectory: true)
    }

    public static var identity: URL { root.appendingPathComponent("identity.json") }
    public static var state: URL { root.appendingPathComponent("state.json") }
    public static var records: URL { root.appendingPathComponent("records.json") }
    public static var audit: URL { root.appendingPathComponent("audit.jsonl") }
    /// 隔空传送的临时 6 位连接码（5 分钟 TTL），与持久设备串码分开存放。
    public static var airTransferCode: URL { root.appendingPathComponent("air-transfer-code.json") }

    public static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
}

/// 设备身份：deviceID 是稳定主键，配对时用它 + 每对设备独立的 security key 互相鉴权。
///
/// 安全边界（明确写给用户）：
/// - `deviceID` 回答「是哪台设备」，`pairCode` 只是给人念的连接凭据；
/// - 真正的信任凭证是配对时用 Curve25519 交换公钥派生出的每对共享密钥，
///   之后每个信封都带 HMAC-SHA256 签名，名称 / 串码都无法冒充；
/// - 蓝牙通道由 MCSession 加密；局域网通道是明文 JSON，仅在可信网络使用。
public struct DeviceIdentity: Codable, Equatable {
    public var deviceID: String
    public var pairCode: String
    public var deviceName: String
    /// 真实硬件标识（`hw.model`）。设备名可被用户改成任意文字，
    /// 型号才是「这台到底是 2021 还是 2022 款」的唯一稳定依据。
    public var hardwareModel: String
    public var createdAt: Double
    /// Curve25519 私钥（base64）。旧 identity.json 没有该字段，加载时补生成。
    public var securityPrivateKey: String?
    /// 与私钥对应的公钥（base64），配对时随请求 / 应答发送。
    public var securityPublicKey: String?

    public init(deviceID: String = UUID().uuidString,
                pairCode: String = DeviceCode.generate(),
                deviceName: String = Host.current().localizedName ?? "Mac",
                hardwareModel: String = DeviceModel.currentIdentifier(),
                createdAt: Double = Date().timeIntervalSince1970,
                securityKeyPair: PairSecurity.KeyPair = PairSecurity.generateKeyPair()) {
        self.deviceID = deviceID
        self.pairCode = pairCode
        self.deviceName = deviceName
        self.hardwareModel = hardwareModel
        self.createdAt = createdAt
        self.securityPrivateKey = securityKeyPair.privateKeyBase64
        self.securityPublicKey = securityKeyPair.publicKeyBase64
    }

    /// 旧版本 identity.json 没有 hardwareModel / 安全密钥：解码时回退或补生成，
    /// 避免升级后所有设备显示成同一个空型号，也避免旧配对失去鉴权能力。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        pairCode = try container.decode(String.self, forKey: .pairCode)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
            ?? Host.current().localizedName ?? "Mac"
        hardwareModel = try container.decodeIfPresent(String.self, forKey: .hardwareModel)
            ?? DeviceModel.currentIdentifier()
        createdAt = try container.decodeIfPresent(Double.self, forKey: .createdAt)
            ?? Date().timeIntervalSince1970
        let privateKey = try container.decodeIfPresent(String.self, forKey: .securityPrivateKey)
        securityPrivateKey = privateKey
        // 公钥必须由私钥推导，不能信任文件里的旧值；私钥缺失时留空，
        // 由 DeviceIdentityStore 在加载时补生成并落盘。
        securityPublicKey = privateKey.flatMap(PairSecurity.publicKeyBase64(privateKeyBase64:))
    }

    public var model: DeviceModel { DeviceModel.resolve(identifier: hardwareModel) }

    public var digest: String { DeviceCode.digest(pairCode) }
}

public enum DeviceCode {
    /// 去掉 0/1/I/O 等易混淆字符，方便口头 / 手输串码。
    private static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    public static func generate(seed: String = UUID().uuidString + ProcessInfo.processInfo.globallyUniqueString) -> String {
        var hash = SyncChecksum.fnv(Data(seed.utf8))
        var chars: [Character] = []
        for _ in 0..<8 {
            chars.append(alphabet[Int(hash % UInt64(alphabet.count))])
            hash = (hash / UInt64(alphabet.count)) ^ (hash &<< 13) ^ 0x9e3779b97f4a7c15
        }
        let body = String(chars)
        let first = String(body.prefix(4))
        let second = String(body.dropFirst(4))
        return "DURN-\(first)-\(second)"
    }

    public static func normalize(_ raw: String) -> String {
        raw.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    public static func digest(_ raw: String) -> String {
        String(format: "%016llx", SyncChecksum.fnv(Data(normalize(raw).utf8)))
    }

    public static func isValid(_ raw: String) -> Bool {
        let normalized = normalize(raw)
        guard normalized.hasPrefix("DURN"), normalized.count == 12 else { return false }
        return true
    }
}

public final class DeviceIdentityStore {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL = SyncPaths.identity) {
        self.url = url
    }

    public func load() -> DeviceIdentity {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    /// 调用方已持锁。拆出来是为了 regenerate 能在同一次临界区内读取并改写，
    /// 避免「先 load 再 save」之间被另一个线程插入写入。
    private func loadLocked() -> DeviceIdentity {
        SyncPaths.ensureDirectory()
        if var identity = (try? Data(contentsOf: url)).flatMap({
            try? JSONDecoder().decode(DeviceIdentity.self, from: $0)
        }), DeviceCode.isValid(identity.pairCode) {
            // 旧身份文件没有安全密钥：补生成并立刻落盘，保证之后每次配对都能鉴权。
            if identity.securityPrivateKey == nil || identity.securityPublicKey == nil {
                let pair = PairSecurity.generateKeyPair()
                identity.securityPrivateKey = pair.privateKeyBase64
                identity.securityPublicKey = pair.publicKeyBase64
                save(identity)
            }
            return identity
        }
        let identity = DeviceIdentity()
        save(identity)
        return identity
    }

    /// 重置串码会让所有旧配对立即失效（旧设备的摘要不再匹配）。
    /// 设备 ID 必须保持不变：它标记本地记录与审计日志的来源，若随之改变，
    /// 对端会把本机当成全新设备，历史同步记录也会失去归属。
    @discardableResult
    public func regenerate() -> DeviceIdentity {
        lock.lock()
        defer { lock.unlock() }
        var identity = loadLocked()
        identity.pairCode = DeviceCode.generate()
        save(identity)
        return identity
    }

    private func save(_ identity: DeviceIdentity) {
        guard let data = try? JSONEncoder().encode(identity) else { return }
        try? data.write(to: url, options: .atomic)
        // 私钥只允许当前用户读取；身份文件与 AI 密钥同样按 0600 收紧。
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: url.path)
    }
}
