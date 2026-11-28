import Foundation

// MARK: - 同步范围与通道

public enum SyncScope: String, Codable, CaseIterable, Equatable {
    case dictionary
    case phrases
    case prompts
    case preferences
    case clipboard
    case glossary

    public var displayName: String {
        switch self {
        case .dictionary: return "个人词库"
        case .phrases: return "常用语与短语"
        case .prompts: return "AI 提示词"
        case .preferences: return "偏好设置"
        case .clipboard: return "剪贴板条目"
        case .glossary: return "中英对照词表"
        }
    }
}

public enum SyncChannel: String, Codable, CaseIterable, Equatable {
    case lan
    case bluetooth

    public var displayName: String {
        self == .lan ? "同一局域网 · Bonjour + TCP" : "蓝牙 / 点对点 · Multipeer"
    }
}

public enum SyncMessageKind: String, Codable, Equatable {
    case hello
    case pairRequest
    case pairAccept
    case pairReject
    case snapshot
    case delta
    case ack
    case transferRequest
    case transferAccept
    case transferReject
    case ping
}

// MARK: - 记录与信封

/// 与具体 SQLite 表解耦的通用同步记录。content 为该条记录的 JSON 文本，
/// 由桥接层负责序列化 / 反序列化，同步层只负责版本、冲突与传输。
public struct SyncRecord: Codable, Equatable {
    public var id: String
    public var scope: SyncScope
    public var content: String
    public var updatedAt: Double
    public var deviceID: String
    public var deleted: Bool

    public init(
        id: String,
        scope: SyncScope,
        content: String,
        updatedAt: Double = Date().timeIntervalSince1970,
        deviceID: String,
        deleted: Bool = false
    ) {
        self.id = id
        self.scope = scope
        self.content = content
        self.updatedAt = updatedAt
        self.deviceID = deviceID
        self.deleted = deleted
    }
}

/// 所有跨设备消息的统一信封。
/// checksum 是 FNV-1a 完整性校验（检测损坏 / 拼接错误），**不是加密**；
/// 蓝牙通道由 MCSession 提供传输加密，局域网通道为可信网络内的明文 JSON。
public struct SyncEnvelope: Codable, Equatable {
    public var protocolVersion: Int
    public var messageID: String
    public var kind: SyncMessageKind
    public var deviceID: String
    public var deviceName: String
    /// 对方输入本机串码后计算出的摘要；明文串码永不上线传输。
    public var pairDigest: String
    public var channel: SyncChannel
    public var scopes: [SyncScope]
    public var records: [SyncRecord]
    public var note: String?
    public var timestamp: Double
    public var checksum: UInt64

    public init(
        kind: SyncMessageKind,
        deviceID: String,
        deviceName: String,
        pairDigest: String = "",
        channel: SyncChannel = .lan,
        scopes: [SyncScope] = [],
        records: [SyncRecord] = [],
        note: String? = nil
    ) {
        self.protocolVersion = 1
        self.messageID = UUID().uuidString
        self.kind = kind
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.pairDigest = pairDigest
        self.channel = channel
        self.scopes = scopes
        self.records = records
        self.note = note
        self.timestamp = Date().timeIntervalSince1970
        self.checksum = SyncChecksum.compute(kind: kind, deviceID: deviceID, records: records, scopes: scopes, note: note, timestamp: timestamp)
    }

    public var isValid: Bool {
        SyncChecksum.compute(kind: kind, deviceID: deviceID, records: records,
                             scopes: scopes, note: note, timestamp: timestamp) == checksum
    }
}

public enum SyncChecksum {
    /// FNV-1a 64 位，仅用于完整性校验。
    public static func fnv(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    public static func compute(
        kind: SyncMessageKind,
        deviceID: String,
        records: [SyncRecord],
        scopes: [SyncScope],
        note: String?,
        timestamp: Double
    ) -> UInt64 {
        var seed = "\(kind.rawValue)|\(deviceID)|\(timestamp)|\(scopes.map(\.rawValue).joined(separator: ","))|\(note ?? "")"
        for record in records {
            seed += "|\(record.id):\(record.updatedAt):\(SyncChecksum.fnv(Data(record.content.utf8)))"
        }
        return fnv(Data(seed.utf8))
    }
}

// MARK: - 设备与状态

public struct PairedDevice: Codable, Equatable {
    public var deviceID: String
    public var name: String
    public var pairDigest: String
    public var lastSeen: Double
    public var trusted: Bool
}

public struct SyncAuditEntry: Codable, Equatable {
    public var timestamp: Double
    public var kind: SyncMessageKind
    public var channel: SyncChannel
    public var peerName: String
    public var scopeNames: [String]
    public var recordCount: Int
    public var confirmed: Bool
    public var result: String
}

public struct SyncState: Codable, Equatable {
    /// 总开关。设计文档 14.1：云同步默认关闭；本地同步同样默认关闭。
    public var enabled: Bool
    public var lanEnabled: Bool
    public var bluetoothEnabled: Bool
    /// 自动同步默认关闭，只有用户显式打开才在发现已配对设备时自动交换。
    public var autoSync: Bool
    /// 设备间传送 / 同步写入必须经过接收端确认（设计文档 Phase 4 验收）。
    public var requireReceiveConfirmation: Bool
    public var scopes: Set<SyncScope>
    public var pairedDevices: [PairedDevice]
    public var lastSyncAt: Double?

    public init(
        enabled: Bool = false,
        lanEnabled: Bool = true,
        bluetoothEnabled: Bool = true,
        autoSync: Bool = false,
        requireReceiveConfirmation: Bool = true,
        scopes: Set<SyncScope> = [.dictionary, .phrases, .prompts, .preferences],
        pairedDevices: [PairedDevice] = [],
        lastSyncAt: Double? = nil
    ) {
        self.enabled = enabled
        self.lanEnabled = lanEnabled
        self.bluetoothEnabled = bluetoothEnabled
        self.autoSync = autoSync
        self.requireReceiveConfirmation = requireReceiveConfirmation
        self.scopes = scopes
        self.pairedDevices = pairedDevices
        self.lastSyncAt = lastSyncAt
    }

    public static let `default` = SyncState()
}
