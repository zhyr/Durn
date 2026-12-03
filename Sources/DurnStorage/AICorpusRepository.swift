import Foundation

public struct AICorpusEntry: Codable, Equatable {
    public let id: Int64
    public let reading: String
    public let word: String
    public let confidence: Double
    public let source: String
    public let endpointHost: String?
    public let hitCount: Int
    public let status: String
    public let createdAt: Int64
    public let lastHit: Int64?
    public let lastPrompt: String?

    public init(
        id: Int64,
        reading: String,
        word: String,
        confidence: Double,
        source: String,
        endpointHost: String?,
        hitCount: Int,
        status: String,
        createdAt: Int64,
        lastHit: Int64?,
        lastPrompt: String?
    ) {
        self.id = id
        self.reading = reading
        self.word = word
        self.confidence = confidence
        self.source = source
        self.endpointHost = endpointHost
        self.hitCount = hitCount
        self.status = status
        self.createdAt = createdAt
        self.lastHit = lastHit
        self.lastPrompt = lastPrompt
    }
}

private func aiCorpusLog(_ message: String) {
    FileHandle.standardError.write(("[durn] ai.corpus " + message + "\n").data(using: .utf8) ?? Data())
}

/// AI 生成候选的运行时覆盖语料库：按 (reading, word) 去重，记录命中次数，
/// 供候选链路在主词库之外补充 AI 召回的词。不参与排序/策略决策，仅提供存取。
public final class AICorpusRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    @discardableResult
    public func upsert(
        reading: String,
        word: String,
        confidence: Double = 0,
        source: String = "ai.corpus",
        endpointHost: String? = nil,
        prompt: String? = nil
    ) -> Bool {
        do {
            let statement = try database.statement("""
            INSERT INTO ai_corpus(reading, word, confidence, source, endpoint_host, last_prompt, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(reading, word) DO UPDATE SET
                confidence = excluded.confidence,
                source = excluded.source,
                endpoint_host = excluded.endpoint_host,
                last_prompt = excluded.last_prompt,
                created_at = excluded.created_at;
            """)
            statement.bind(1, reading)
            statement.bind(2, word)
            statement.bind(3, confidence)
            statement.bind(4, source)
            statement.bind(5, endpointHost)
            statement.bind(6, prompt)
            statement.bind(7, Int(Date().timeIntervalSince1970))
            _ = try statement.step()
            return true
        } catch {
            aiCorpusLog("upsert failed: \(error)")
            return false
        }
    }

    public func entries(forReading reading: String) -> [AICorpusEntry] {
        do {
            let statement = try database.statement("""
            SELECT id, reading, word, confidence, source, endpoint_host, hit_count, status,
                   created_at, IFNULL(last_hit, -1), last_prompt
            FROM ai_corpus
            WHERE reading = ?
            ORDER BY hit_count DESC, confidence DESC;
            """)
            statement.bind(1, reading)
            var entries: [AICorpusEntry] = []
            while try statement.step() {
                let lastHitRaw = statement.int(9)
                entries.append(AICorpusEntry(
                    id: Int64(statement.int(0)),
                    reading: statement.text(1) ?? "",
                    word: statement.text(2) ?? "",
                    confidence: statement.double(3),
                    source: statement.text(4) ?? "ai.corpus",
                    endpointHost: statement.text(5),
                    hitCount: statement.int(6),
                    status: statement.text(7) ?? "active",
                    createdAt: Int64(statement.int(8)),
                    lastHit: lastHitRaw >= 0 ? Int64(lastHitRaw) : nil,
                    lastPrompt: statement.text(10)
                ))
            }
            return entries
        } catch {
            aiCorpusLog("entries failed: \(error)")
            return []
        }
    }

    @discardableResult
    public func recordHit(reading: String, word: String) -> Bool {
        do {
            let statement = try database.statement("""
            UPDATE ai_corpus SET hit_count = hit_count + 1, last_hit = ? WHERE reading = ? AND word = ?;
            """)
            statement.bind(1, Int(Date().timeIntervalSince1970))
            statement.bind(2, reading)
            statement.bind(3, word)
            _ = try statement.step()
            return true
        } catch {
            aiCorpusLog("recordHit failed: \(error)")
            return false
        }
    }

    public func purge(olderThanDays days: Int, minHitCount: Int = 0) -> Int {
        do {
            let cutoff = Int(Date().timeIntervalSince1970) - days * 86400
            var removed = 0
            try database.transaction {
                let countStmt = try database.statement(
                    "SELECT COUNT(*) FROM ai_corpus WHERE created_at < ? AND hit_count <= ?;"
                )
                countStmt.bind(1, cutoff)
                countStmt.bind(2, minHitCount)
                guard try countStmt.step() else { return }
                removed = countStmt.int(0)

                let deleteStmt = try database.statement(
                    "DELETE FROM ai_corpus WHERE created_at < ? AND hit_count <= ?;"
                )
                deleteStmt.bind(1, cutoff)
                deleteStmt.bind(2, minHitCount)
                _ = try deleteStmt.step()
            }
            return removed
        } catch {
            aiCorpusLog("purge failed: \(error)")
            return 0
        }
    }

    /// 总量上限裁剪：超过 maxCount 时，按「最久未命中（NULL 视为 0）→ 最旧」优先删除，
    /// 把表规模压回 maxCount，防膨胀。返回删除条数。
    public func trim(toMax maxCount: Int) -> Int {
        guard maxCount >= 0 else { return 0 }
        do {
            let total = count()
            let excess = total - maxCount
            guard excess > 0 else { return 0 }
            let statement = try database.statement("""
            DELETE FROM ai_corpus WHERE id IN (
                SELECT id FROM ai_corpus
                ORDER BY (hit_count > 0) ASC, IFNULL(last_hit, 0) ASC, created_at ASC
                LIMIT ?
            );
            """)
            statement.bind(1, excess)
            _ = try statement.step()
            return excess
        } catch {
            aiCorpusLog("trim failed: \(error)")
            return 0
        }
    }

    public func clear() -> Int {
        do {
            var removed = 0
            try database.transaction {
                let countStmt = try database.statement("SELECT COUNT(*) FROM ai_corpus;")
                guard try countStmt.step() else { return }
                removed = countStmt.int(0)
                try database.execute("DELETE FROM ai_corpus;")
            }
            return removed
        } catch {
            aiCorpusLog("clear failed: \(error)")
            return 0
        }
    }

    public func count() -> Int {
        do {
            let statement = try database.statement("SELECT COUNT(*) FROM ai_corpus;")
            guard try statement.step() else { return 0 }
            return statement.int(0)
        } catch {
            aiCorpusLog("count failed: \(error)")
            return 0
        }
    }
}
