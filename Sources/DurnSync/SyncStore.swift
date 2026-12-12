import Foundation

/// 本地同步仓库。全部写入 ~/Library/Application Support/Durn/sync/，
/// 不依赖任何云端服务；网络中断时本地数据始终可独立使用。
public final class SyncStore {
    private let lock = NSLock()
    private let stateURL: URL
    private let recordsURL: URL
    private let auditURL: URL
    private let outboxURL: URL

    public init(root: URL = SyncPaths.root) {
        self.stateURL = root.appendingPathComponent("state.json")
        self.recordsURL = root.appendingPathComponent("records.json")
        self.auditURL = root.appendingPathComponent("audit.jsonl")
        self.outboxURL = root.appendingPathComponent("outbox.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - 状态

    public func state() -> SyncState {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func updateState(_ mutate: (inout SyncState) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var value = (try? Data(contentsOf: stateURL))
            .flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? .default
        mutate(&value)
        writeJSON(value, to: stateURL)
    }

    // MARK: - 记录

    public func records() -> [SyncRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: recordsURL),
              let decoded = try? JSONDecoder().decode([SyncRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    /// 桥接层把 SQLite 里的词库 / 短语 / Prompt / 偏好映射成 SyncRecord 后写入。
    /// 同一 ID 只保留较新版本，重复调用是幂等的。
    public func ingest(_ incoming: [SyncRecord]) {
        lock.lock()
        defer { lock.unlock() }
        var byID: [String: SyncRecord] = [:]
        for record in readRecordsLocked() { byID[record.id] = record }
        for record in incoming {
            if let current = byID[record.id], current.updatedAt >= record.updatedAt { continue }
            byID[record.id] = record
        }
        writeJSON(Array(byID.values), to: recordsURL)
    }

    public func export(scopes: Set<SyncScope>) -> [SyncRecord] {
        records().filter { scopes.contains($0.scope) && !$0.deleted }
    }

    /// 合并远端数据。返回冲突列表供 UI 与审计使用，冲突不会覆盖本地。
    @discardableResult
    public func apply(
        remote: [SyncRecord],
        peerName: String,
        channel: SyncChannel,
        confirmed: Bool
    ) -> MergeResult {
        lock.lock()
        defer { lock.unlock() }
        let local = readRecordsLocked()
        let result = SyncMerge.merge(local: local, remote: remote)
        writeJSON(result.merged, to: recordsURL)
        appendAuditLocked(SyncAuditEntry(
            timestamp: Date().timeIntervalSince1970,
            kind: .snapshot,
            channel: channel,
            peerName: peerName,
            scopeNames: Array(Set(remote.map(\.scope.displayName))).sorted(),
            recordCount: remote.count,
            confirmed: confirmed,
            result: "应用 \(result.appliedRemote) 条，保留本地 \(result.keptLocal) 条，冲突 \(result.conflicts.count) 条"
        ))
        return result
    }

    public func clearRecords() {
        lock.lock()
        defer { lock.unlock() }
        writeJSON([SyncRecord](), to: recordsURL)
    }

    // MARK: - 待投递队列

    /// 未送达的剪贴板内容：进程重启后仍能补发，不会因为一次掉线永久丢失。
    public func outbox() -> [SyncOutboxEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: outboxURL),
              let decoded = try? JSONDecoder().decode([SyncOutboxEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveOutbox(_ entries: [SyncOutboxEntry]) {
        lock.lock()
        defer { lock.unlock() }
        writeJSON(entries, to: outboxURL)
        // 队列里是剪贴板明文，只允许本用户读取。
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: outboxURL.path)
    }

    // MARK: - 审计

    public func appendAudit(_ entry: SyncAuditEntry) {
        lock.lock()
        defer { lock.unlock() }
        appendAuditLocked(entry)
    }

    public func audit(limit: Int = 40) -> [SyncAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let text = try? String(contentsOf: auditURL, encoding: .utf8) else { return [] }
        let entries = text.split(separator: "\n").compactMap { line -> SyncAuditEntry? in
            guard let data = String(line).data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(SyncAuditEntry.self, from: data)
        }
        return Array(entries.suffix(limit).reversed())
    }

    // MARK: - 内部

    private func readRecordsLocked() -> [SyncRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let decoded = try? JSONDecoder().decode([SyncRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func appendAuditLocked(_ entry: SyncAuditEntry) {
        guard let data = try? JSONEncoder().encode(entry),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        if let handle = try? FileHandle(forWritingTo: auditURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: auditURL, options: .atomic)
        }
    }
}
