import Foundation
import DurnProtocol

public enum CandidateKnowledgeRepositoryError: Error, Equatable {
    case noPreviousVersion
}

/// 版本化候选知识库。每次发布保存一份完整快照并原子切换 current_version，
/// 因此 Runtime A 只会读到旧版本或新版本，不会读到写了一半的数据。
public final class CandidateKnowledgeRepository {
    private let database: DurnDatabase
    private let currentVersionKey = "current_version"
    private let stateKey = "incremental_state"

    public init(database: DurnDatabase) {
        self.database = database
    }

    public func loadState() -> CandidateKnowledgeState {
        guard let json = try? meta(stateKey), let data = json.data(using: .utf8),
              let state = try? JSONDecoder().decode(CandidateKnowledgeState.self, from: data) else {
            return CandidateKnowledgeState()
        }
        return state
    }

    public func saveState(_ state: CandidateKnowledgeState) throws {
        let data = try JSONEncoder().encode(state)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try setMeta(stateKey, value: json)
    }

    public func currentVersionID() -> String? {
        guard let value = try? meta(currentVersionKey) else { return nil }
        return value
    }

    public func versions() -> [CandidateKnowledgeVersion] {
        (try? allVersions()) ?? []
    }

    public func currentEntries() -> [CandidateKnowledgeStoredEntry] {
        guard let version = currentVersionID() else { return [] }
        return (try? entries(forVersion: version)) ?? []
    }

    /// Runtime A 查询边界：数据库异常时如实返回空召回，不影响基础输入法。
    public func entries(forReadingPrefix prefix: String, limit: Int = 8) -> [CandidateKnowledgeStoredEntry] {
        guard let version = currentVersionID(), !prefix.isEmpty, limit > 0 else { return [] }
        do {
            // reading 是纯 ASCII 拼音，用范围条件命中 (version_id, reading) 索引。
            let statement = try database.statement("""
            SELECT payload_json, hit_count, created_at, last_hit, version_id
            FROM candidate_knowledge_items
            WHERE version_id = ? AND reading >= ? AND reading < ?
            ORDER BY hit_count DESC, confidence DESC, candidate_text ASC
            LIMIT ?;
            """)
            statement.bind(1, version)
            statement.bind(2, prefix)
            statement.bind(3, prefix + "\u{10FFFF}")
            statement.bind(4, limit)
            return try decodeEntries(statement)
        } catch {
            return []
        }
    }

    @discardableResult
    public func recordHit(reading: String, text: String, now: Date = Date()) -> Bool {
        do {
            let statement = try database.statement("""
            UPDATE candidate_knowledge_items
            SET hit_count = hit_count + 1, last_hit = ?
            WHERE version_id = (SELECT value FROM candidate_knowledge_meta WHERE key = 'current_version')
              AND reading = ? AND candidate_text = ?;
            """)
            statement.bind(1, now.timeIntervalSinceReferenceDate)
            statement.bind(2, reading)
            statement.bind(3, text)
            _ = try statement.step()
            return true
        } catch {
            return false
        }
    }

    /// 合并本轮候选并发布新快照。低质量条目只在新版本里淘汰，旧版本保持不变以便回滚。
    @discardableResult
    public func publish(
        newCandidates: [CandidateKnowledgeCandidate],
        state: CandidateKnowledgeState,
        trigger: CandidateKnowledgeTrigger,
        now: Date = Date(),
        maxEntries: Int = 2000,
        staleDays: Int = 90
    ) throws -> CandidateKnowledgeVersion {
        try database.transaction {
            let stamp = now.timeIntervalSinceReferenceDate
            var merged: [String: CandidateKnowledgeStoredEntry] = [:]
            if let current = try meta(currentVersionKey) {
                for entry in try entries(forVersion: current) {
                    merged[CandidateKnowledgeRepository.identity(entry.candidate)] = entry
                }
            }
            for candidate in newCandidates {
                let key = CandidateKnowledgeRepository.identity(candidate)
                if let previous = merged[key] {
                    merged[key] = CandidateKnowledgeStoredEntry(
                        candidate: candidate,
                        hitCount: previous.hitCount,
                        createdAt: previous.createdAt,
                        lastHit: previous.lastHit,
                        versionID: "")
                } else {
                    merged[key] = CandidateKnowledgeStoredEntry(
                        candidate: candidate, createdAt: stamp, versionID: "")
                }
            }
            let cutoff = stamp - TimeInterval(max(1, staleDays)) * 86_400
            var entries = merged.values.filter {
                $0.hitCount > 0 || $0.createdAt >= cutoff
            }.sorted {
                if $0.hitCount != $1.hitCount { return $0.hitCount > $1.hitCount }
                if $0.candidate.confidence != $1.candidate.confidence {
                    return $0.candidate.confidence > $1.candidate.confidence
                }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return CandidateKnowledgeRepository.identity($0.candidate)
                    < CandidateKnowledgeRepository.identity($1.candidate)
            }
            if entries.count > max(1, maxEntries) {
                entries.removeLast(entries.count - max(1, maxEntries))
            }

            let version = CandidateKnowledgeVersion(
                id: UUID().uuidString,
                createdAt: stamp,
                recordCount: entries.count,
                trigger: trigger)
            let versionStatement = try database.statement("""
            INSERT INTO candidate_knowledge_versions(id, created_at, record_count, source_trigger)
            VALUES (?, ?, ?, ?);
            """)
            versionStatement.bind(1, version.id)
            versionStatement.bind(2, stamp)
            versionStatement.bind(3, entries.count)
            versionStatement.bind(4, trigger.rawValue)
            _ = try versionStatement.step()

            for entry in entries {
                let data = try JSONEncoder().encode(entry.candidate)
                let payload = String(data: data, encoding: .utf8) ?? "{}"
                let statement = try database.statement("""
                INSERT INTO candidate_knowledge_items(
                    version_id, reading, candidate_text, candidate_type, confidence,
                    provenance, payload_json, hit_count, created_at, last_hit)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
                statement.bind(1, version.id)
                statement.bind(2, entry.candidate.reading)
                statement.bind(3, entry.candidate.candidateText)
                statement.bind(4, entry.candidate.candidateType.rawValue)
                statement.bind(5, entry.candidate.confidence)
                statement.bind(6, entry.candidate.provenance.rawValue)
                statement.bind(7, payload)
                statement.bind(8, entry.hitCount)
                statement.bind(9, entry.createdAt)
                if let lastHit = entry.lastHit {
                    statement.bind(10, lastHit)
                } else {
                    statement.bind(10, nil as String?)
                }
                _ = try statement.step()
            }
            try setMeta(currentVersionKey, value: version.id)
            try saveState(state)
            // 保留最近五版，至少包含一个可回滚版本；版本内容本身不可变。
            try database.execute("""
            DELETE FROM candidate_knowledge_versions
            WHERE id NOT IN (
                SELECT id FROM candidate_knowledge_versions
                ORDER BY created_at DESC, rowid DESC LIMIT 5
            );
            """)
            try database.execute("""
            DELETE FROM candidate_knowledge_items
            WHERE version_id NOT IN (SELECT id FROM candidate_knowledge_versions);
            """)
            return version
        }
    }

    /// 只切换 current_version，不修改任何候选内容；失败时不改变当前版本。
    @discardableResult
    public func rollback() throws -> CandidateKnowledgeVersion {
        try database.transaction {
            let versions = try allVersions()
            guard let current = try meta(currentVersionKey),
                  let index = versions.firstIndex(where: { $0.id == current }),
                  index + 1 < versions.count else {
                throw CandidateKnowledgeRepositoryError.noPreviousVersion
            }
            let previous = versions[index + 1]
            try setMeta(currentVersionKey, value: previous.id)
            return previous
        }
    }

    @discardableResult
    public func clear() -> Int {
        let removed = currentEntries().count
        do {
            try database.transaction {
                try database.execute("DELETE FROM candidate_knowledge_items;")
                try database.execute("DELETE FROM candidate_knowledge_versions;")
                try database.execute("DELETE FROM candidate_knowledge_meta;")
            }
            return removed
        } catch {
            return 0
        }
    }

    // MARK: - 内部

    private static func identity(_ candidate: CandidateKnowledgeCandidate) -> String {
        candidate.reading + "\u{1F}" + candidate.candidateText
    }

    private func meta(_ key: String) throws -> String? {
        let statement = try database.statement(
            "SELECT value FROM candidate_knowledge_meta WHERE key = ?;")
        statement.bind(1, key)
        guard try statement.step() else { return nil }
        return statement.text(0)
    }

    private func setMeta(_ key: String, value: String) throws {
        let statement = try database.statement("""
        INSERT INTO candidate_knowledge_meta(key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value;
        """)
        statement.bind(1, key)
        statement.bind(2, value)
        _ = try statement.step()
    }

    private func allVersions() throws -> [CandidateKnowledgeVersion] {
        let statement = try database.statement("""
        SELECT id, created_at, record_count, source_trigger
        FROM candidate_knowledge_versions
        ORDER BY created_at DESC, rowid DESC;
        """)
        var result: [CandidateKnowledgeVersion] = []
        while try statement.step() {
            result.append(CandidateKnowledgeVersion(
                id: statement.text(0) ?? "",
                createdAt: statement.double(1),
                recordCount: statement.int(2),
                trigger: CandidateKnowledgeTrigger(rawValue: statement.text(3) ?? "") ?? .manual))
        }
        return result
    }

    private func entries(forVersion version: String) throws -> [CandidateKnowledgeStoredEntry] {
        let statement = try database.statement("""
        SELECT payload_json, hit_count, created_at, last_hit, version_id
        FROM candidate_knowledge_items
        WHERE version_id = ?
        ORDER BY reading ASC, candidate_text ASC;
        """)
        statement.bind(1, version)
        return try decodeEntries(statement)
    }

    private func decodeEntries(_ statement: SQLiteStatement) throws -> [CandidateKnowledgeStoredEntry] {
        var result: [CandidateKnowledgeStoredEntry] = []
        while try statement.step() {
            guard let payload = statement.text(0), let data = payload.data(using: .utf8),
                  let candidate = try? JSONDecoder().decode(
                    CandidateKnowledgeCandidate.self, from: data) else { continue }
            let lastHit = statement.double(3)
            result.append(CandidateKnowledgeStoredEntry(
                candidate: candidate,
                hitCount: statement.int(1),
                createdAt: statement.double(2),
                lastHit: lastHit > 0 ? lastHit : nil,
                versionID: statement.text(4) ?? ""))
        }
        return result
    }
}
