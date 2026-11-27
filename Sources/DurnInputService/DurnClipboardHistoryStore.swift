import AppKit
import Foundation
import DurnStorage

// K-032：剪贴板历史保存真源。
// 表结构、索引、SQL 与 Perch DataStore.swift 等价；只去掉 AI 打标的 tag / item_tag 表、
// 笔记 kind 分支、Markdown 归档与 iCloud 整文件替换（用户明确不需要）。
// 用项目已有的 DurnDatabase（sqlite3_open_v2 + WAL + foreign_keys=ON），
// 不新造第二套数据库连接层。

public enum DurnClipboardHistoryError: Error, CustomStringConvertible {
    case unavailable(String)

    public var description: String {
        switch self {
        case .unavailable(let message): return "clipboard history store unavailable: \(message)"
        }
    }
}

private enum DurnSQLValue {
    case string(String)
    case integer(Int64)
    case null
}

public final class DurnClipboardHistoryStore {
    public let root: URL
    public private(set) var openError: String?
    private let database: DurnDatabase?

    public var isAvailable: Bool { database != nil }

    /// 非抛出构造：存储不可用时保留错误信息交由 UI 如实展示，
    /// 绝不退化成「内存假列表」让用户以为历史已保存。
    public init(root: URL = DurnClipboardHistoryPaths.root) {
        self.root = root
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: DurnClipboardHistoryPaths.images(root), withIntermediateDirectories: true)
            let db = try DurnDatabase(path: DurnClipboardHistoryPaths.database(root).path)
            try db.execute(DurnClipboardHistoryStore.schemaSQL)
            self.database = db
            self.openError = nil
        } catch {
            self.database = nil
            self.openError = "\(error)"
        }
    }

    // Perch DataStore.swift:35-75（去掉 tag / item_tag 两表及对应索引）。
    // maintree 保留为「一段连续复制」的容器：60 秒聚合与 m.title 搜索都依赖它，
    // 因此不能为了省事改成单表，否则就不是「完全复用保存/搜索机制」。
    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS maintree (
        id          TEXT PRIMARY KEY,
        title       TEXT DEFAULT '',
        kind        TEXT NOT NULL DEFAULT 'clipboard',
        created_at  INTEGER NOT NULL,
        updated_at  INTEGER NOT NULL,
        archived_at INTEGER DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS chunk (
        id             TEXT PRIMARY KEY,
        maintree_id    TEXT NOT NULL REFERENCES maintree(id) ON DELETE CASCADE,
        content        TEXT NOT NULL,
        attachment     TEXT NOT NULL DEFAULT '',
        source_app     TEXT NOT NULL DEFAULT '',
        created_at     INTEGER NOT NULL,
        updated_at     INTEGER NOT NULL,
        last_copied_at INTEGER
    );
    CREATE INDEX IF NOT EXISTS idx_maintree_updated ON maintree (updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_maintree_kind ON maintree (kind, updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_chunk_tree ON chunk (maintree_id, updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_chunk_updated ON chunk (updated_at DESC);
    CREATE TABLE IF NOT EXISTS app_meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """

    private func db() throws -> DurnDatabase {
        guard let database else {
            throw DurnClipboardHistoryError.unavailable(openError ?? "database not open")
        }
        return database
    }

    private func bind(_ statement: SQLiteStatement, _ values: [DurnSQLValue]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .string(let text): statement.bind(index, text)
            case .integer(let number): statement.bind(index, Int(number))
            case .null: statement.bind(index, nil as String?)
            }
        }
    }

    private func run(_ sql: String, _ values: [DurnSQLValue] = []) throws {
        let statement = try db().statement(sql)
        bind(statement, values)
        _ = try statement.step()
    }

    private func query<T>(_ sql: String, _ values: [DurnSQLValue] = [],
                          _ map: (SQLiteStatement) throws -> T) throws -> [T] {
        let statement = try db().statement(sql)
        bind(statement, values)
        var result: [T] = []
        while try statement.step() { result.append(try map(statement)) }
        return result
    }

    private static func newID(_ prefix: String) -> String {
        "\(prefix)_\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
    }

    // MARK: - 保存机制

    /// 最近一次更新的 clipboard 分段（Perch latestUpdatedChunk）。
    private func latestUpdatedChunk() throws -> (treeID: String, updatedMs: Int64)? {
        let rows = try query(
            """
            SELECT c.maintree_id AS tid, c.updated_at AS ua
            FROM chunk c JOIN maintree m ON m.id = c.maintree_id
            WHERE m.kind = 'clipboard'
            ORDER BY c.updated_at DESC, c.created_at DESC LIMIT 1
            """
        ) { statement in
            (treeID: statement.text(0) ?? "", updatedMs: Int64(statement.int(1)))
        }
        return rows.first
    }

    private func treeUpdatedMs(_ treeID: String) throws -> Int64 {
        let rows = try query("SELECT updated_at FROM maintree WHERE id = ?",
                             [.string(treeID)]) { statement in Int64(statement.int(0)) }
        return rows.first ?? 0
    }

    /// 外部复制入库。60 秒内的连续复制并入同一棵 maintree，否则新建（Perch externalInsert）。
    /// 返回新建的 chunk id；调用方负责把「过短复制」再删掉。
    @discardableResult
    public func insertExternal(content: String, attachment: String = "",
                               source: String, atMs: Int64 = DurnClipboardTime.msNow()) throws -> String {
        let handle = try db()
        let treeID: String
        if let top = try latestUpdatedChunk(), atMs - top.updatedMs <= DurnClipboardConfig.mergeWindowMs {
            treeID = top.treeID
        } else {
            treeID = Self.newID("tree")
            try run(
                "INSERT INTO maintree (id, title, kind, created_at, updated_at, archived_at) VALUES (?, '', 'clipboard', ?, ?, 0)",
                [.string(treeID), .integer(atMs), .integer(atMs)])
        }
        let oldUpdated = try treeUpdatedMs(treeID)
        let chunkID = Self.newID("chunk")
        try run(
            "INSERT INTO chunk (id, maintree_id, content, attachment, source_app, created_at, updated_at, last_copied_at) VALUES (?,?,?,?,?,?,?,NULL)",
            [.string(chunkID), .string(treeID), .string(content), .string(attachment),
             .string(source), .integer(atMs), .integer(atMs)])
        try run("UPDATE maintree SET updated_at = ? WHERE id = ?",
                [.integer(max(atMs, oldUpdated)), .string(treeID)])
        _ = handle
        return chunkID
    }

    /// 从历史里再复制一次：只更新 updated_at / last_copied_at 与树时间，不新增 chunk
    /// （Perch performSelfCopy）。这是「列表不会无限自我增殖」的关键。
    @discardableResult
    public func performSelfCopy(chunkID: String,
                                atMs: Int64 = DurnClipboardTime.msNow()) throws -> Bool {
        guard let info = try chunkInfo(chunkID) else { return false }
        let oldUpdated = try treeUpdatedMs(info.treeID)
        try run("UPDATE chunk SET updated_at = ?, last_copied_at = ? WHERE id = ?",
                [.integer(atMs), .integer(atMs), .string(chunkID)])
        try run("UPDATE maintree SET updated_at = ? WHERE id = ?",
                [.integer(max(atMs, oldUpdated)), .string(info.treeID)])
        return true
    }

    public func chunkInfo(_ chunkID: String) throws -> (treeID: String, content: String, source: String)? {
        let rows = try query(
            "SELECT maintree_id, content, source_app FROM chunk WHERE id = ?",
            [.string(chunkID)]) { statement in
            (treeID: statement.text(0) ?? "", content: statement.text(1) ?? "",
             source: statement.text(2) ?? "")
        }
        return rows.first
    }

    public func fullContent(chunkID: String) throws -> String? {
        let rows = try query("SELECT content FROM chunk WHERE id = ?",
                             [.string(chunkID)]) { $0.text(0) ?? "" }
        return rows.first
    }

    // MARK: - 删除与清空

    /// 安全约束：附件相对路径必须解析到本 root 下的 images/ 目录，防止路径穿越删除。
    public func removeAttachmentIfExists(_ relative: String) {
        guard !relative.isEmpty, relative.hasPrefix("images/") else { return }
        let imagesRoot = DurnClipboardHistoryPaths.images(root).standardizedFileURL.path
        let target = root.appendingPathComponent(relative).standardizedFileURL.path
        guard target.hasPrefix(imagesRoot + "/") else { return }
        try? FileManager.default.removeItem(atPath: target)
    }

    @discardableResult
    public func deleteChunk(_ chunkID: String) throws -> Bool {
        guard let info = try chunkInfo(chunkID) else { return false }
        let attachments = try query(
            "SELECT attachment FROM chunk WHERE id = ?", [.string(chunkID)]) { $0.text(0) ?? "" }
        try run("DELETE FROM chunk WHERE id = ?", [.string(chunkID)])
        if let attachment = attachments.first { removeAttachmentIfExists(attachment) }
        let summary = try query(
            "SELECT COALESCE(MAX(updated_at), 0) AS m, COUNT(*) AS c FROM chunk WHERE maintree_id = ?",
            [.string(info.treeID)]) { statement in
            (max: Int64(statement.int(0)), count: statement.int(1))
        }
        if let value = summary.first, value.count == 0 {
            try run("DELETE FROM maintree WHERE id = ?", [.string(info.treeID)])
        } else if let value = summary.first {
            try run("UPDATE maintree SET updated_at = ? WHERE id = ?",
                    [.integer(value.max), .string(info.treeID)])
        }
        return true
    }

    /// 只清 clipboard 历史，返回删掉的分段数（Perch deleteAllClipboardHistory）。
    /// 库里没有 note 类型，因此等价于清空全部分段 + 全部 clipboard 树。
    @discardableResult
    public func clearAll() throws -> Int {
        let removed = try totalCount()
        let attachments = try query("SELECT attachment FROM chunk") { $0.text(0) ?? "" }
        try run("DELETE FROM chunk")
        try run("DELETE FROM maintree WHERE kind = 'clipboard'")
        for attachment in attachments { removeAttachmentIfExists(attachment) }
        return removed
    }

    // MARK: - 列表：最近 99 条去重（Perch fetchClipboardRecentUnique）

    public func recentUnique(limit: Int = DurnClipboardConfig.clipboardRecentLimit) throws -> [DurnClipboardHistoryItem] {
        guard limit > 0 else { return [] }
        let batch = limit + 100
        var items: [DurnClipboardHistoryItem] = []
        var seen = Set<String>()
        var offset = 0
        while items.count < limit {
            let rows: [DurnClipboardHistoryItem] = try query(
                """
                SELECT c.id AS id, c.maintree_id AS tid, c.content AS content, c.attachment AS at,
                       c.source_app AS sa, c.created_at AS ca, c.updated_at AS ua,
                       COALESCE(c.last_copied_at, 0) AS lca
                FROM chunk c
                JOIN maintree m ON m.id = c.maintree_id
                WHERE m.kind = 'clipboard'
                ORDER BY c.updated_at DESC, c.created_at DESC, c.id
                LIMIT ? OFFSET ?
                """,
                [.integer(Int64(batch)), .integer(Int64(offset))]) { statement in
                let lastCopied = Int64(statement.int(7))
                return DurnClipboardHistoryItem(
                    id: statement.text(0) ?? "",
                    treeID: statement.text(1) ?? "",
                    content: statement.text(2) ?? "",
                    attachment: statement.text(3) ?? "",
                    sourceApp: statement.text(4) ?? "",
                    createdAtMs: Int64(statement.int(5)),
                    updatedAtMs: Int64(statement.int(6)),
                    // Perch 的 intOpt 把 NULL 映射为 nil；0 在毫秒纪元里不是合法时间，等价映射。
                    lastCopiedMs: lastCopied == 0 ? nil : lastCopied)
            }
            if rows.isEmpty { break }
            for item in rows where seen.insert(item.dedupeKey).inserted {
                items.append(item)
                if items.count == limit { break }
            }
            if rows.count < batch { break }
            offset += batch
        }
        return items
    }

    /// 库中 clipboard 分段原始行数（含重复内容，一条不删）。
    public func totalCount() throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS c FROM chunk c JOIN maintree m ON m.id = c.maintree_id WHERE m.kind = 'clipboard'"
        ) { $0.int(0) }
        return rows.first ?? 0
    }

    /// 60 秒聚合产生的树数量。真实自检接口：用来证明「连续复制并入同一棵树」
    /// 与「删除最后一个分段时整树一并删除」确实是 SQL 层的效果，而不是文案。
    public func treeCount() throws -> Int {
        let rows = try query("SELECT COUNT(*) AS c FROM maintree WHERE kind = 'clipboard'") { $0.int(0) }
        return rows.first ?? 0
    }

    // MARK: - 搜索（Perch searchChunks）

    public func search(keyword: String) throws -> [DurnClipboardSearchResult] {
        guard let pattern = DurnClipboardSearchQuery.pattern(keyword) else { return [] }
        return try query(
            """
            SELECT c.id AS cid, c.maintree_id AS tid, c.content, c.source_app AS sa,
                   c.attachment AS at, c.updated_at AS cua, m.updated_at AS tua,
                   m.title, m.kind
            FROM chunk c
            JOIN maintree m ON m.id = c.maintree_id
            WHERE LOWER(c.content) LIKE ? ESCAPE '\\' OR LOWER(m.title) LIKE ? ESCAPE '\\'
            ORDER BY m.updated_at DESC, c.updated_at DESC
            LIMIT ?
            """,
            [.string(pattern), .string(pattern),
             .integer(Int64(DurnClipboardConfig.searchLimit))]) { statement in
            DurnClipboardSearchResult(
                chunkID: statement.text(0) ?? "",
                treeID: statement.text(1) ?? "",
                treeTitle: statement.text(7) ?? "",
                content: statement.text(2) ?? "",
                sourceApp: statement.text(3) ?? "",
                attachment: statement.text(4) ?? "",
                treeKind: statement.text(8) ?? "",
                chunkUpdatedAtMs: Int64(statement.int(5)),
                treeUpdatedAtMs: Int64(statement.int(6)))
        }
    }

    // MARK: - 图片附件（Perch ClipboardImage.savePNG）

    public func savePNG(_ data: Data, atMs: Int64 = DurnClipboardTime.msNow()) throws -> String {
        let dayKey = DurnClipboardTime.dayKey(atMs)
        let directory = DurnClipboardHistoryPaths.images(root)
            .appendingPathComponent(dayKey, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = String(format: "%06x", Int.random(in: 0...0xFFFFFF))
        let name = "img_\(atMs)_\(stamp).png"
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        return "images/\(dayKey)/\(name)"
    }
}
