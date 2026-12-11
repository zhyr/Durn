import Foundation
import Darwin

/// Phase 5 真实时序采集。只有用户通过采集脚本创建 enabled 文件后才写入；
/// 内容仅保存在本机 JSONL，不进入事件日志、同步或网络请求。
public final class ContextTimelineStore {
    public static let shared = ContextTimelineStore()

    private struct Record: Codable {
        var schema: String
        var sessionID: String
        var word: String
        var reading: String
        var timestamp: TimeInterval

        enum CodingKeys: String, CodingKey {
            case schema
            case sessionID = "session_id"
            case word, reading, timestamp
        }
    }

    public let rootURL: URL
    public let enabledURL: URL
    public let dataURL: URL
    public let backupURL: URL
    private let lockURL: URL
    private let maximumBytes: Int
    private let queue: DispatchQueue

    public init(rootURL: URL? = nil, maximumBytes: Int = 8 * 1024 * 1024) {
        let root = rootURL ?? ContextTimelineStore.defaultRootURL()
        self.rootURL = root
        self.enabledURL = root.appendingPathComponent("context-timeline.enabled")
        self.dataURL = root.appendingPathComponent("context-timeline.jsonl")
        self.backupURL = root.appendingPathComponent("context-timeline.jsonl.1")
        self.lockURL = root.appendingPathComponent("context-timeline.lock")
        self.maximumBytes = max(1, maximumBytes)
        self.queue = DispatchQueue(label: "durn.context-timeline.append", qos: .utility)
    }

    public static func defaultRootURL() -> URL {
        if let root = ProcessInfo.processInfo.environment["DURN_CONTEXT_TIMELINE_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn", isDirectory: true)
    }

    /// 主线程只负责校验和投递；锁、目录创建、追加与轮转全部在后台串行队列执行。
    public func record(word: String, reading: String, timestamp: Date, sessionID: String) {
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ContextPredictionModel.isPredictableWord(cleaned, limit: 24),
              let normalized = ContextPredictionModel.normalizedReading(reading) else { return }
        let item = Record(
            schema: "durn.context-timeline.v1",
            sessionID: sessionID,
            word: cleaned,
            reading: normalized,
            timestamp: timestamp.timeIntervalSince1970)
        queue.async {
            // 每次在后台重新检查，stop 删除标记后无需重启输入法即可停止采集。
            guard FileManager.default.fileExists(atPath: self.enabledURL.path),
                  var data = try? JSONEncoder().encode(item) else { return }
            data.append(0x0A)
            self.append(data)
        }
    }

    /// 测试与诊断退出前等待已经投递的记录落盘；输入关键路径不得调用。
    public func flush() {
        queue.sync {}
    }

    private func append(_ data: Data) {
        do {
            try FileManager.default.createDirectory(
                at: rootURL, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch { return }

        let lockFD = open(lockURL.path, O_WRONLY | O_CREAT, mode_t(0o600))
        guard lockFD >= 0 else { return }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX) == 0 else { return }
        defer { flock(lockFD, LOCK_UN) }

        if let attributes = try? FileManager.default.attributesOfItem(atPath: dataURL.path),
           let size = (attributes[.size] as? NSNumber)?.intValue, size >= maximumBytes {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.moveItem(at: dataURL, to: backupURL)
        }

        let fd = open(dataURL.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o600))
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array(data)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                Int(write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset))
            }
            guard written > 0 else { return }
            offset += written
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dataURL.path)
    }
}
