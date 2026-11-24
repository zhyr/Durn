import Foundation

public struct SearchHit: Equatable {
    public var docKind: String
    public var docID: String
    public var title: String
    public var body: String
    public var rank: Double

    public init(docKind: String, docID: String, title: String, body: String, rank: Double) {
        self.docKind = docKind
        self.docID = docID
        self.title = title
        self.body = body
        self.rank = rank
    }
}

/// SQLite FTS5 全文索引。
///
/// 使用 unicode61 分词器：中文按连续片段作为一个 token，因此中文查询需要完整词条命中；
/// 更细的中文分词需要额外的分词扩展，属于已知限制（见 reports/KNOWN_ISSUES.md）。
public final class SearchIndex {
    public enum IndexKind: String {
        case dictionary, phrase, prompt
    }

    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    public func upsert(kind: IndexKind, docID: String, title: String, body: String) throws {
        try remove(kind: kind, docID: docID)
        let statement = try database.statement("""
        INSERT INTO search_index(doc_kind, doc_id, title, body) VALUES (?, ?, ?, ?);
        """)
        statement.bind(1, kind.rawValue)
        statement.bind(2, docID)
        statement.bind(3, title)
        statement.bind(4, body)
        _ = try statement.step()
    }

    public func remove(kind: IndexKind, docID: String) throws {
        let statement = try database.statement("DELETE FROM search_index WHERE doc_kind = ? AND doc_id = ?;")
        statement.bind(1, kind.rawValue)
        statement.bind(2, docID)
        _ = try statement.step()
    }

    public func rebuild(
        dictionary: DictionaryRepository,
        phrases: PhraseRepository,
        prompts: PromptRepository
    ) throws {
        try database.execute("DELETE FROM search_index;")
        for entry in try dictionary.all(limit: 100000) {
            try upsert(
                kind: .dictionary,
                docID: entry.id,
                title: entry.word,
                body: [entry.word, entry.reading, entry.abbreviation ?? "", entry.category ?? ""].joined(separator: " ")
            )
        }
        for entry in try phrases.all(limit: 100000) {
            try upsert(
                kind: .phrase,
                docID: entry.id,
                title: entry.title,
                body: [entry.title, entry.content, entry.triggerCode ?? "", entry.tags.joined(separator: " ")].joined(separator: " ")
            )
        }
        for entry in try prompts.all(limit: 100000) {
            try upsert(
                kind: .prompt,
                docID: entry.id,
                title: entry.name,
                body: [entry.name, entry.promptDescription, entry.triggerTerms.joined(separator: " ")].joined(separator: " ")
            )
        }
    }

    public func count() throws -> Int {
        let statement = try database.statement("SELECT COUNT(*) FROM search_index;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    public func search(_ query: String, kind: IndexKind? = nil, limit: Int = 20) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 用双引号包裹并转义，避免用户输入被解释为 FTS 查询语法。
        let literal = "\"" + trimmed.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let sql: String
        if kind != nil {
            sql = """
            SELECT doc_kind, doc_id, title, body, bm25(search_index)
            FROM search_index WHERE search_index MATCH ? AND doc_kind = ?
            ORDER BY bm25(search_index) LIMIT ?;
            """
        } else {
            sql = """
            SELECT doc_kind, doc_id, title, body, bm25(search_index)
            FROM search_index WHERE search_index MATCH ?
            ORDER BY bm25(search_index) LIMIT ?;
            """
        }
        let statement = try database.statement(sql)
        statement.bind(1, literal)
        var index: Int32 = 2
        if let kind = kind {
            statement.bind(index, kind.rawValue)
            index += 1
        }
        statement.bind(index, limit)

        var hits: [SearchHit] = []
        while try statement.step() {
            hits.append(SearchHit(
                docKind: statement.text(0) ?? "",
                docID: statement.text(1) ?? "",
                title: statement.text(2) ?? "",
                body: statement.text(3) ?? "",
                rank: statement.double(4)
            ))
        }
        return hits
    }
}

public final class PreferenceRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    public func set(_ key: String, value: String) throws {
        let statement = try database.statement("""
        INSERT INTO user_preferences(key, value, updated_at) VALUES (?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at;
        """)
        statement.bind(1, key)
        statement.bind(2, value)
        statement.bind(3, DurnClock.now())
        _ = try statement.step()
    }

    public func get(_ key: String) throws -> String? {
        let statement = try database.statement("SELECT value FROM user_preferences WHERE key = ?;")
        statement.bind(1, key)
        guard try statement.step() else { return nil }
        return statement.text(0)
    }
}

public final class FeedbackRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    public func record(sessionID: String, candidateID: String, action: String, note: String? = nil) throws {
        let statement = try database.statement("""
        INSERT INTO candidate_feedback(id, session_id, candidate_id, action, created_at, note)
        VALUES (?, ?, ?, ?, ?, ?);
        """)
        statement.bind(1, "feedback_" + UUID().uuidString)
        statement.bind(2, sessionID)
        statement.bind(3, candidateID)
        statement.bind(4, action)
        statement.bind(5, DurnClock.now())
        statement.bind(6, note)
        _ = try statement.step()
    }

    public func count() throws -> Int {
        let statement = try database.statement("SELECT COUNT(*) FROM candidate_feedback;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }
}
