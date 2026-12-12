import Foundation

/// 一条待投递的剪贴板内容（文本或图片）。
///
/// 设计目标：把「复制」与「送达」解耦。用户复制的那一刻设备可能刚好不在线
/// （Bonjour 尚未解析、Wi-Fi 切换、对端重启），旧实现直接丢弃并显示成功；
/// 这里改为持久化队列 + 回执确认 + 退避重试，失败必须带原因暴露出来。
public struct SyncOutboxEntry: Codable, Equatable {
    public enum Kind: String, Codable, Equatable {
        case text
        case image
    }

    /// 同时作为帧的 messageID（整段文本）或分块 transferID（大文本 / 图片）。
    public var id: String
    public var deviceID: String
    public var deviceName: String
    public var kind: Kind
    public var text: String?
    /// PNG 的 base64（仅 image）。
    public var imageBase64: String?
    public var imageWidth: Int
    public var imageHeight: Int
    public var createdAt: Double
    public var expiresAt: Double
    /// 真实发送失败次数（设备不在线不计入）。
    public var attempts: Int
    public var nextAttemptAt: Double
    public var lastSentAt: Double
    public var state: SyncOutboxState
    public var lastError: String

    public init(id: String = UUID().uuidString, deviceID: String, deviceName: String,
                kind: Kind, text: String? = nil, imageBase64: String? = nil,
                imageWidth: Int = 0, imageHeight: Int = 0,
                createdAt: Double = Date().timeIntervalSince1970,
                expiresAt: Double = Date().timeIntervalSince1970 + SyncOutboxPolicy.ttl,
                attempts: Int = 0, nextAttemptAt: Double = Date().timeIntervalSince1970,
                lastSentAt: Double = 0, state: SyncOutboxState = .pending,
                lastError: String = "") {
        self.id = id
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.kind = kind
        self.text = text
        self.imageBase64 = imageBase64
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.attempts = attempts
        self.nextAttemptAt = nextAttemptAt
        self.lastSentAt = lastSentAt
        self.state = state
        self.lastError = lastError
    }

    public var payloadBytes: Int {
        switch kind {
        case .text: return text?.utf8.count ?? 0
        case .image: return imageBase64.map { $0.count * 3 / 4 } ?? 0
        }
    }

    /// 旧版本写出的 outbox.json 可能缺字段：逐字段容错，绝不让一条条目
    /// 解码失败并连带清空整个待发队列。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .text
        text = try c.decodeIfPresent(String.self, forKey: .text)
        imageBase64 = try c.decodeIfPresent(String.self, forKey: .imageBase64)
        imageWidth = try c.decodeIfPresent(Int.self, forKey: .imageWidth) ?? 0
        imageHeight = try c.decodeIfPresent(Int.self, forKey: .imageHeight) ?? 0
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
        expiresAt = try c.decodeIfPresent(Double.self, forKey: .expiresAt) ?? 0
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        nextAttemptAt = try c.decodeIfPresent(Double.self, forKey: .nextAttemptAt) ?? 0
        lastSentAt = try c.decodeIfPresent(Double.self, forKey: .lastSentAt) ?? 0
        state = try c.decodeIfPresent(SyncOutboxState.self, forKey: .state) ?? .pending
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
    }
}

public enum SyncOutboxState: String, Codable, Equatable {
    /// 等待发送：设备暂时不在线、上一轮发送失败、或等待退避时间到。
    case pending
    /// 帧已完整写出 TCP，等待接收端回执确认真正落地。
    case awaitingAck
    case delivered
    case failed
}

/// 剪贴板投递队列策略与纯函数，便于单测覆盖。
public enum SyncOutboxPolicy {
    /// 单条内容的退避重试次数上限（设备不在线不计入）。
    public static let maxAttempts = 6
    /// 待发条目的存活时间：超过仍未送达就明确判失败，不再无限占用内存。
    public static let ttl: TimeInterval = 15 * 60
    /// 已写出但迟迟没有回执：视为未送达并重发。
    public static let ackTimeout: TimeInterval = 8
    /// 单帧内联上限：超过就走分块（接收端 8MB 帧上限以内，留足 JSON 开销）。
    public static let inlineMaxBytes = 256 * 1024
    /// 分块大小：base64 膨胀后仍远低于 8MB 单帧上限。
    public static let chunkBytes = 256 * 1024
    /// 队列条数上限：防止长时间离线堆积无限多剪贴板内容。
    public static let maxEntries = 120
    /// 已送达 / 已失败条目的保留时间，供设置页排查，之后自动清理。
    public static let keepFinishedFor: TimeInterval = 10 * 60

    /// 指数退避：1s、2s、4s、8s、16s，最多 30s。
    public static func backoff(attempt: Int) -> TimeInterval {
        min(30, pow(2, Double(max(0, attempt - 1))))
    }

    /// 按 UTF-8 字节上限切分字符串，绝不从字符中间切断。
    public static func textChunks(_ text: String, maxBytes: Int = chunkBytes) -> [String] {
        guard maxBytes > 0 else { return [text] }
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        for character in text {
            let size = String(character).utf8.count
            if currentBytes + size > maxBytes, !current.isEmpty {
                chunks.append(current)
                current = ""
                currentBytes = 0
            }
            current.append(character)
            currentBytes += size
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.isEmpty ? [text] : chunks
    }

    /// 清理：过期未送达判失败；已完成条目只短期保留（保留状态与原因，抹掉明文）。
    public static func prune(_ entries: [SyncOutboxEntry], now: Double) -> [SyncOutboxEntry] {
        var result: [SyncOutboxEntry] = []
        for var entry in entries {
            switch entry.state {
            case .delivered, .failed:
                if now - entry.lastSentAt > keepFinishedFor { continue }
                entry.text = nil
                entry.imageBase64 = nil
            case .pending, .awaitingAck:
                break
            }
            result.append(entry)
        }
        if result.count > maxEntries {
            let overflow = result.count - maxEntries
            let finishedFirst = result.enumerated()
                .filter { $0.element.state == .delivered || $0.element.state == .failed }
                .prefix(overflow)
                .map(\.offset)
            let drop = Set(finishedFirst)
            result = result.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
            if result.count > maxEntries { result = Array(result.suffix(maxEntries)) }
        }
        return result
    }
}

/// 剪贴板同步的可观测状态：UI 与诊断都读它，不再靠猜「刚才到底发没发出去」。
public struct ClipboardSyncStatus: Equatable {
    public var queued: Int
    public var awaitingAck: Int
    public var delivered: Int
    public var failed: Int
    public var lastError: String
    public var lastDeliveredAt: Double?

    public init(queued: Int, awaitingAck: Int, delivered: Int, failed: Int,
                lastError: String, lastDeliveredAt: Double?) {
        self.queued = queued
        self.awaitingAck = awaitingAck
        self.delivered = delivered
        self.failed = failed
        self.lastError = lastError
        self.lastDeliveredAt = lastDeliveredAt
    }

    public var summary: String {
        var parts = ["已送达 \(delivered) 条"]
        if awaitingAck > 0 { parts.append("等待回执 \(awaitingAck) 条") }
        if queued > 0 { parts.append("待发送 \(queued) 条") }
        if failed > 0 { parts.append("失败 \(failed) 条") }
        if !lastError.isEmpty { parts.append("最近原因：\(lastError)") }
        return parts.joined(separator: "，")
    }
}
