import Foundation
import CryptoKit

// MARK: - 同步范围与通道

public enum SyncScope: String, Codable, CaseIterable, Equatable {
    case dictionary
    case phrases
    case prompts
    case preferences
    case clipboard
    case glossary
    case recorder

    public var displayName: String {
        switch self {
        case .dictionary: return "个人词库"
        case .phrases: return "常用语与短语"
        case .prompts: return "AI 提示词"
        case .preferences: return "偏好设置"
        case .clipboard: return "剪贴板条目"
        case .glossary: return "中英对照词表"
        case .recorder: return "录音笔记"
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

/// 记录级增量同步：内容指纹只在本机计算，不上线传输。
/// 内容、更新时间或删除标记任一变化，指纹都会变化。
extension SyncRecord {
    public var fingerprint: String {
        var text = id
        text += "\u{1}" + scope.rawValue
        text += "\u{1}" + String(updatedAt)
        text += "\u{1}" + (deleted ? "1" : "0")
        text += "\u{1}" + content
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// 一次同步的发送计划：完整记录列表 + 按上限切好的分页。
public struct SyncDeltaPlan: Equatable {
    public let records: [SyncRecord]
    public let pages: [[SyncRecord]]
    public let isFull: Bool
    public var isEmpty: Bool { records.isEmpty }
}

public enum SyncDeltaPlanner {
    /// 单页记录上限，避免一次推送几万条把手机或桌面卡死。
    public static let maxRecordsPerPage = 200

    /// 游标为空时发送全量；之后只发送指纹变化的记录（含 deleted=true 的墓碑）。
    public static func plan(
        local: [SyncRecord],
        cursor: [String: String],
        maxPerPage: Int = maxRecordsPerPage
    ) -> SyncDeltaPlan {
        let isFull = cursor.isEmpty
        let selected = isFull ? local : local.filter { cursor[$0.id] != $0.fingerprint }
        let size = max(1, maxPerPage)
        var pages: [[SyncRecord]] = []
        var index = 0
        while index < selected.count {
            let end = min(index + size, selected.count)
            pages.append(Array(selected[index..<end]))
            index = end
        }
        return SyncDeltaPlan(records: selected, pages: pages, isFull: isFull)
    }

    public static func advance(cursor: inout [String: String], records: [SyncRecord]) {
        for record in records { cursor[record.id] = record.fingerprint }
    }
}

/// 所有跨设备消息的统一信封。
/// checksum 是 FNV-1a 完整性校验（检测损坏 / 拼接错误），**不是加密**；
/// 已配对设备之间还会带 `auth`：用配对派生的共享密钥计算的 HMAC-SHA256，
/// 名称 / 串码摘要都无法代替它。蓝牙通道由 MCSession 提供传输加密。
public struct SyncEnvelope: Codable, Equatable {
    public var protocolVersion: Int
    public var messageID: String
    public var kind: SyncMessageKind
    public var deviceID: String
    public var deviceName: String
    /// 对端真实硬件标识（`hw.model`）。可选：旧版本对端不发该字段。
    public var deviceModel: String?
    /// 对方输入本机串码后计算出的摘要；明文串码永不上线传输。
    public var pairDigest: String
    public var channel: SyncChannel
    public var scopes: [SyncScope]
    public var records: [SyncRecord]
    public var note: String?
    public var timestamp: Double
    public var checksum: UInt64
    /// 发送方的 Curve25519 公钥；仅配对请求 / 应答需要，用于派生共享密钥。
    public var senderPublicKey: String?
    /// HMAC-SHA256 签名；未配对的协议帧（pairRequest / pairAccept）为空。
    public var auth: String?

    public init(
        kind: SyncMessageKind,
        deviceID: String,
        deviceName: String,
        deviceModel: String? = nil,
        pairDigest: String = "",
        channel: SyncChannel = .lan,
        scopes: [SyncScope] = [],
        records: [SyncRecord] = [],
        note: String? = nil,
        senderPublicKey: String? = nil,
        auth: String? = nil
    ) {
        self.protocolVersion = 1
        self.messageID = UUID().uuidString
        self.kind = kind
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.pairDigest = pairDigest
        self.channel = channel
        self.scopes = scopes
        self.records = records
        self.note = note
        self.timestamp = Date().timeIntervalSince1970
        self.checksum = SyncChecksum.compute(kind: kind, deviceID: deviceID, records: records, scopes: scopes, note: note, timestamp: timestamp)
        self.senderPublicKey = senderPublicKey
        self.auth = auth
    }

    /// 宽容解码：`scopes` 里若出现本端不认识的 scope（对端是更高版本、
    /// 新增了 scope，例如未来的 futureScope），静默过滤而非抛异常导致整包丢弃。
    /// 其余字段保持与合成编码一致，确保线格式与往返不变。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        messageID = try c.decode(String.self, forKey: .messageID)
        kind = try c.decode(SyncMessageKind.self, forKey: .kind)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        deviceModel = try c.decodeIfPresent(String.self, forKey: .deviceModel)
        pairDigest = try c.decode(String.self, forKey: .pairDigest)
        channel = try c.decode(SyncChannel.self, forKey: .channel)
        let scopeStrings = try c.decodeIfPresent([String].self, forKey: .scopes) ?? []
        scopes = scopeStrings.compactMap { SyncScope(rawValue: $0) }
        records = try c.decode([SyncRecord].self, forKey: .records)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        timestamp = try c.decode(Double.self, forKey: .timestamp)
        checksum = try c.decode(UInt64.self, forKey: .checksum)
        senderPublicKey = try c.decodeIfPresent(String.self, forKey: .senderPublicKey)
        auth = try c.decodeIfPresent(String.self, forKey: .auth)
    }

    /// 对端型号显示名；旧版本或字段缺失时返回 nil，绝不编造。
    public var remoteModelDisplay: String? {
        guard let deviceModel, !deviceModel.isEmpty else { return nil }
        return DeviceModel.resolve(identifier: deviceModel).displayName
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
    /// 配对时记录的硬件型号；旧配对数据没有该字段。
    public var model: String?
    /// 配对时派生的每对设备共享密钥（base64）。旧配对记录为空，
    /// 必须在 isTrusted 处被拒绝并提示重新配对，不能退回弱摘要校验。
    public var securityKey: String?

    public init(deviceID: String, name: String, pairDigest: String,
                lastSeen: Double, trusted: Bool, model: String? = nil,
                securityKey: String? = nil) {
        self.deviceID = deviceID
        self.name = name
        self.pairDigest = pairDigest
        self.lastSeen = lastSeen
        self.trusted = trusted
        self.model = model
        self.securityKey = securityKey
    }

    /// 旧版配对记录可能缺少 model / securityKey / trusted 等字段。
    /// 这里逐字段容错：任何缺失都按安全默认值迁移，绝不让一条旧记录
    /// 解码失败并连带把整份 pairedDevices 丢掉（界面就会显示「未配对」）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pairDigest = try c.decodeIfPresent(String.self, forKey: .pairDigest) ?? ""
        lastSeen = try c.decodeIfPresent(Double.self, forKey: .lastSeen) ?? 0
        trusted = try c.decodeIfPresent(Bool.self, forKey: .trusted) ?? false
        model = try c.decodeIfPresent(String.self, forKey: .model)
        securityKey = try c.decodeIfPresent(String.self, forKey: .securityKey)
    }

    public var modelDisplay: String? {
        guard let model, !model.isEmpty else { return nil }
        return DeviceModel.resolve(identifier: model).displayName
    }

    /// 设备短标识：同名 Mac（「MacBook Pro」）在列表里靠它区分，绝不靠名称判断身份。
    public var shortID: String { String(deviceID.prefix(8)).uppercased() }

    /// 列表展示名：名称 + 真实型号 + 设备短 ID。
    public var displayName: String {
        var parts = [name]
        if let modelDisplay { parts.append(modelDisplay) }
        parts.append("ID \(shortID)")
        return parts.joined(separator: " · ")
    }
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
    /// 自动同步默认开启：已配对设备连接后静默交换增量，用户可整体关闭。
    public var autoSync: Bool
    /// 仅用于可选的配对二次授权；语料同步与剪贴板历史不再逐次确认。
    public var requireReceiveConfirmation: Bool
    public var scopes: Set<SyncScope>
    public var pairedDevices: [PairedDevice]
    public var lastSyncAt: Double?
    /// 剪贴板历史自动同步：本机复制的文本自动发给在线已配对设备；
    /// 接收端同样开启时无需逐条确认，直接写入剪贴板与历史（默认关闭）。
    public var clipboardHistoryAutoSync: Bool
    /// 接收文件的保存目录；为 nil 时写入系统下载目录 ~/Downloads。
    public var fileReceiveDirectory: String?
    /// 每台已配对设备的增量同步游标：deviceID → (recordID → 内容指纹)。
    public var syncCursors: [String: [String: String]]

    public init(
        enabled: Bool = false,
        lanEnabled: Bool = true,
        bluetoothEnabled: Bool = true,
        autoSync: Bool = true,
        requireReceiveConfirmation: Bool = false,
        scopes: Set<SyncScope> = [.dictionary, .phrases, .prompts, .preferences, .recorder],
        pairedDevices: [PairedDevice] = [],
        lastSyncAt: Double? = nil,
        clipboardHistoryAutoSync: Bool = false,
        fileReceiveDirectory: String? = nil,
        syncCursors: [String: [String: String]] = [:]
    ) {
        self.enabled = enabled
        self.lanEnabled = lanEnabled
        self.bluetoothEnabled = bluetoothEnabled
        self.autoSync = autoSync
        self.requireReceiveConfirmation = requireReceiveConfirmation
        self.scopes = scopes
        self.pairedDevices = pairedDevices
        self.lastSyncAt = lastSyncAt
        self.clipboardHistoryAutoSync = clipboardHistoryAutoSync
        self.fileReceiveDirectory = fileReceiveDirectory
        self.syncCursors = syncCursors
    }

    /// 旧版 sync-state.json 没有这两个字段：缺失时按默认值迁移，绝不崩溃。
    /// 所有字段都用 decodeIfPresent + 默认值：旧版本写出的任一缺失字段
    /// 都不能让整份状态解码失败——那会把已配对设备一起清空。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        lanEnabled = try c.decodeIfPresent(Bool.self, forKey: .lanEnabled) ?? true
        bluetoothEnabled = try c.decodeIfPresent(Bool.self, forKey: .bluetoothEnabled) ?? true
        autoSync = try c.decodeIfPresent(Bool.self, forKey: .autoSync) ?? true
        requireReceiveConfirmation = try c.decodeIfPresent(Bool.self, forKey: .requireReceiveConfirmation) ?? false
        scopes = try c.decodeIfPresent(Set<SyncScope>.self, forKey: .scopes) ?? [.dictionary, .phrases, .prompts, .preferences, .recorder]
        pairedDevices = try c.decodeIfPresent([PairedDevice].self, forKey: .pairedDevices) ?? []
        lastSyncAt = try c.decodeIfPresent(Double.self, forKey: .lastSyncAt)
        clipboardHistoryAutoSync = try c.decodeIfPresent(Bool.self, forKey: .clipboardHistoryAutoSync) ?? false
        fileReceiveDirectory = try c.decodeIfPresent(String.self, forKey: .fileReceiveDirectory)
        syncCursors = try c.decodeIfPresent([String: [String: String]].self, forKey: .syncCursors) ?? [:]
    }

    public static let `default` = SyncState()
}
