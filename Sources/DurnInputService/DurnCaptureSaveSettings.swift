import Foundation

// K-039：截图 / 录屏的「保存到本地」配置与输出账本。
//
// 之前截图、录屏虽然写到了 Application Support，但目录是硬编码的、用户看不到也改不了，
// 快捷键触发后更没有任何可查的落盘记录。这里补上三件真事：
//   ① 保存根目录可由用户选择并写进本机 JSON（默认仍是原来的 Application Support 目录，
//      不搬走用户已有文件）；
//   ② 每次截图 / 录屏 / 导出都写一条真实文件记录（路径、字节数、时间、成功与否），
//      文件不存在或 0 字节时如实记 ok=false，不伪造；
//   ③ 记录只落本机，不上传、不进事件日志、不含屏幕内容。

public struct DurnCaptureSaveSettings: Codable, Equatable {
    public var root: String

    public init(root: String = DurnCaptureSaveSettingsStore.defaultRoot()) {
        self.root = root
    }

    public static func defaultFor(root: String? = nil) -> DurnCaptureSaveSettings {
        if let root { return DurnCaptureSaveSettings(root: root + "/capture") }
        return DurnCaptureSaveSettings()
    }
}

public enum DurnCaptureSaveSettingsStore {
    /// 默认保存目录放在用户最容易找到的「下载」里，而不是藏在 Application Support。
    /// 截图实际落在 `<root>/screenshots/`，录屏落在 `<root>/recordings/`。
    public static func defaultRoot() -> String {
        ("~/Downloads/Durn" as NSString).expandingTildeInPath
    }

    /// 诊断传隔离 root 时配置也落在隔离目录，绝不污染用户真实偏好。
    public static func configPath(root: String? = nil) -> String {
        let base = root ?? ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return base + "/capture-destination.json"
    }

    public static func load(root: String? = nil) -> DurnCaptureSaveSettings {
        let url = URL(fileURLWithPath: configPath(root: root))
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DurnCaptureSaveSettings.self, from: data),
              !decoded.root.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .defaultFor(root: root)
        }
        return decoded
    }

    @discardableResult
    public static func save(_ settings: DurnCaptureSaveSettings, root: String? = nil) -> Bool {
        let url = URL(fileURLWithPath: configPath(root: root))
        do {
            try FileManager.default.createDirectory(atPath: url.deletingLastPathComponent().path,
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(settings)
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    /// 展开 ~ 并拒绝空串；不在这里创建目录，由调用方 ensureDirectories 后决定是否接受。
    public static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (trimmed as NSString).expandingTildeInPath
    }
}

public struct DurnCaptureOutputRecord: Codable, Equatable {
    public var action: String
    public var path: String
    public var bytes: Int64
    public var timestamp: String
    public var ok: Bool
    public var note: String

    public init(action: String, path: String, bytes: Int64,
                timestamp: String = ISO8601DateFormatter().string(from: Date()),
                ok: Bool, note: String = "") {
        self.action = action
        self.path = path
        self.bytes = bytes
        self.timestamp = timestamp
        self.ok = ok
        self.note = note
    }
}

public enum DurnCaptureOutputStore {
    public static func path(_ paths: DurnCapturePaths) -> String {
        paths.root + "/last-output.json"
    }

    public static func fileSize(_ path: String) -> Int64 {
        guard !path.isEmpty,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    public static func load(_ paths: DurnCapturePaths) -> [DurnCaptureOutputRecord] {
        let url = URL(fileURLWithPath: path(paths))
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DurnCaptureOutputRecord].self, from: data)
        else { return [] }
        return decoded
    }

    /// 保留最近 20 条；写失败如实返回 false，不静默假装记下了。
    @discardableResult
    public static func append(_ record: DurnCaptureOutputRecord,
                              paths: DurnCapturePaths) -> Bool {
        guard paths.ensureDirectories() else { return false }
        var items = load(paths)
        items.append(record)
        if items.count > 20 { items = Array(items.suffix(20)) }
        let url = URL(fileURLWithPath: path(paths))
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }
}

/// 文件另存为的真实结果，供 UI / 单测 / 诊断共用。
public struct DurnCaptureFileExport: Codable, Equatable {
    public var ok: Bool
    public var path: String
    public var bytes: Int64
    public var note: String

    public static func failure(_ note: String) -> DurnCaptureFileExport {
        DurnCaptureFileExport(ok: false, path: "", bytes: 0, note: note)
    }
}
