import Foundation

/// 隔空传送的临时连接码（K-031）。
///
/// 与持久设备串码 `DURN-XXXX-XXXX` 是两条互不干扰的通道：
/// - 持久串码：设备身份，永不过期，明文不上线，只传 `DeviceCode.digest`。
/// - 临时连接码：6 位数字、5 分钟有效、成功配对一次即作废，只保存在本机
///   `~/Library/Application Support/Durn/sync/air-transfer-code.json`。
///
/// 安全边界（如实写给用户）：
/// - 连接码是「确认对方拿到本机显示的码」的凭据，**不是加密密钥**；
/// - 网络里只传 `DeviceCode.digest(code)`，明文连接码永不上线；
/// - 配对成功仍需接收端人工确认，码正确不等于自动授权；
/// - 随机数用 Swift `SystemRandomNumberGenerator`（Apple 平台由 arc4random 提供），
///   足以支撑 6 位 / 5 分钟的短时口令，不宣称密码学密钥强度。
public struct DurnAirTransferCode: Codable, Equatable {
    public var code: String
    public var deviceID: String
    public var deviceName: String
    public var issuedAt: Double
    public var expiresAt: Double
    public var consumedAt: Double?

    public init(code: String, deviceID: String, deviceName: String,
                issuedAt: Double, expiresAt: Double, consumedAt: Double? = nil) {
        self.code = code
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.consumedAt = consumedAt
    }

    public var isSixDigits: Bool {
        code.count == 6 && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public func isActive(at now: Double) -> Bool {
        consumedAt == nil && isSixDigits && now >= issuedAt && now < expiresAt
    }

    /// 剩余有效秒数（向上取整）；过期 / 已消费返回 0。
    public func remainingSeconds(at now: Double) -> Int {
        guard isActive(at: now) else { return 0 }
        return max(0, Int(ceil(expiresAt - now)))
    }

    public var digest: String { DeviceCode.digest(code) }
}

public enum DurnAirTransferCodePolicy {
    /// 参考图口径：匹配码 5 分钟内有效。
    public static let ttlSeconds: Double = 300
    public static let digitCount = 6

    /// 只保留 ASCII 数字；全角数字 / 空格 / 连字符都不算合法输入。
    public static func normalize(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 }.map { Character($0) })
    }

    /// 用户手输校验：必须是恰好 6 位数字，且没有夹杂其它字符。
    /// 「779 512」这种带空格的展示形态允许，但粘贴进输入框的其它字符不允许。
    public static func isValidInput(_ raw: String) -> Bool {
        let normalized = normalize(raw)
        return normalized.count == digitCount
            && raw.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 0x30 && scalar.value <= 0x39)
                    || scalar.value == 0x2D
                    || CharacterSet.whitespacesAndNewlines.contains(scalar)
            }
    }

    public static func generate<R: RandomNumberGenerator>(using generator: inout R) -> String {
        let value = Int.random(in: 0..<1_000_000, using: &generator)
        return String(format: "%06d", value)
    }

    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }
}

/// 连接码的本机持久化真源。所有读写都在本机，不联网、不随同步上传。
public struct DurnAirTransferCodeStore {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL = SyncPaths.airTransferCode) {
        self.url = url
    }

    public var fileURL: URL { url }

    public func load() -> DurnAirTransferCode? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    private func loadLocked() -> DurnAirTransferCode? {
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(DurnAirTransferCode.self, from: data) else {
            return nil
        }
        return value.isSixDigits ? value : nil
    }

    /// 生成新码会立刻让旧码失效（旧摘要不再匹配）。
    @discardableResult
    public func issue(deviceID: String, deviceName: String,
                      now: Double = Date().timeIntervalSince1970) -> DurnAirTransferCode {
        lock.lock()
        defer { lock.unlock() }
        let value = DurnAirTransferCode(
            code: DurnAirTransferCodePolicy.generate(),
            deviceID: deviceID, deviceName: deviceName,
            issuedAt: now, expiresAt: now + DurnAirTransferCodePolicy.ttlSeconds)
        saveLocked(value)
        return value
    }

    public func active(at now: Double = Date().timeIntervalSince1970) -> DurnAirTransferCode? {
        guard let value = load(), value.isActive(at: now) else { return nil }
        return value
    }

    public func activeDigest(at now: Double = Date().timeIntervalSince1970) -> String? {
        active(at: now)?.digest
    }

    /// 接收端校验：只有「摘要等于当前有效码」才消费并返回 true。
    /// 不匹配时绝不动文件，避免一次错误输入就把正确码作废。
    @discardableResult
    public func consumeIfMatching(digest: String, at now: Double = Date().timeIntervalSince1970) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var value = loadLocked(),
              value.isActive(at: now),
              value.digest == digest else { return false }
        value.consumedAt = now
        saveLocked(value)
        return true
    }

    /// 主动作废：重新生成 / 关闭窗口 / 用户点「作废」时调用。
    public func invalidate(at now: Double = Date().timeIntervalSince1970) {
        lock.lock()
        defer { lock.unlock() }
        guard var value = loadLocked(), value.consumedAt == nil else { return }
        value.consumedAt = now
        saveLocked(value)
    }

    private func saveLocked(_ value: DurnAirTransferCode) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
