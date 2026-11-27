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

/// 设备串码：每台设备首次启动时本地生成、持久化，用于「同一网络里认出是哪台设备」。
///
/// 安全边界（明确写给用户）：
/// - 串码是**身份识别码**，不是加密密钥；网络里只传它的 FNV 摘要，明文串码不上线。
/// - 配对成功还必须经过接收端人工确认，串码正确不等于自动授权。
/// - 蓝牙通道由 MCSession 加密；局域网通道是明文 JSON，仅在可信网络使用。
public struct DeviceIdentity: Codable, Equatable {
    public var deviceID: String
    public var pairCode: String
    public var deviceName: String
    public var createdAt: Double

    public init(deviceID: String = UUID().uuidString,
                pairCode: String = DeviceCode.generate(),
                deviceName: String = Host.current().localizedName ?? "Mac",
                createdAt: Double = Date().timeIntervalSince1970) {
        self.deviceID = deviceID
        self.pairCode = pairCode
        self.deviceName = deviceName
        self.createdAt = createdAt
    }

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
        if let data = try? Data(contentsOf: url),
           let identity = try? JSONDecoder().decode(DeviceIdentity.self, from: data),
           DeviceCode.isValid(identity.pairCode) {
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
    }
}
