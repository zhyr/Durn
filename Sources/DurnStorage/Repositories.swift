import Foundation

private func encodeStringArray(_ values: [String]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(values), let text = String(data: data, encoding: .utf8) else {
        return "[]"
    }
    return text
}

private func decodeStringArray(_ text: String?) -> [String] {
    guard let text = text, let data = text.data(using: .utf8) else { return [] }
    return (try? JSONDecoder().decode([String].self, from: data)) ?? []
}

public final class DictionaryRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    @discardableResult
    public func upsert(_ entry: DictionaryEntry) throws -> DictionaryEntry {
        let statement = try database.statement("""
        INSERT INTO user_dictionary(id, word, reading, abbreviation, category, frequency, weight, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            word = excluded.word,
            reading = excluded.reading,
            abbreviation = excluded.abbreviation,
            category = excluded.category,
            frequency = excluded.frequency,
            weight = excluded.weight,
            updated_at = excluded.updated_at;
        """)
        statement.bind(1, entry.id)
        statement.bind(2, entry.word)
        statement.bind(3, entry.reading)
        statement.bind(4, entry.abbreviation)
        statement.bind(5, entry.category)
        statement.bind(6, entry.frequency)
        statement.bind(7, entry.weight)
        statement.bind(8, entry.createdAt)
        statement.bind(9, entry.updatedAt)
        _ = try statement.step()
        return entry
    }

    public func delete(id: String) throws {
        let statement = try database.statement("DELETE FROM user_dictionary WHERE id = ?;")
        statement.bind(1, id)
        _ = try statement.step()
    }

    public func count() throws -> Int {
        let statement = try database.statement("SELECT COUNT(*) FROM user_dictionary;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    public func all(limit: Int = 500) throws -> [DictionaryEntry] {
        let statement = try database.statement("""
        SELECT id, word, reading, abbreviation, category, frequency, weight, created_at, updated_at
        FROM user_dictionary ORDER BY updated_at DESC LIMIT ?;
        """)
        statement.bind(1, limit)
        var entries: [DictionaryEntry] = []
        while try statement.step() {
            entries.append(DictionaryEntry(
                id: statement.text(0) ?? "",
                word: statement.text(1) ?? "",
                reading: statement.text(2) ?? "",
                abbreviation: statement.text(3),
                category: statement.text(4),
                frequency: statement.int(5),
                weight: statement.double(6),
                createdAt: statement.text(7) ?? "",
                updatedAt: statement.text(8) ?? ""
            ))
        }
        return entries
    }

    /// 精确读音/缩写优先，其次前缀匹配；用于输入主链路，必须走索引。
    public func lookup(input: String, limit: Int = 20) throws -> [DictionaryEntry] {
        let lowered = input.lowercased()
        let statement = try database.statement("""
        SELECT id, word, reading, abbreviation, category, frequency, weight, created_at, updated_at
        FROM user_dictionary
        WHERE reading = ?1 OR abbreviation = ?1 OR reading LIKE ?2 OR abbreviation LIKE ?2
        ORDER BY CASE WHEN reading = ?1 OR abbreviation = ?1 THEN 0 ELSE 1 END,
                 frequency DESC, weight DESC, length(reading) ASC
        LIMIT ?3;
        """)
        statement.bind(1, lowered)
        statement.bind(2, lowered + "%")
        statement.bind(3, limit)
        var entries: [DictionaryEntry] = []
        while try statement.step() {
            entries.append(DictionaryEntry(
                id: statement.text(0) ?? "",
                word: statement.text(1) ?? "",
                reading: statement.text(2) ?? "",
                abbreviation: statement.text(3),
                category: statement.text(4),
                frequency: statement.int(5),
                weight: statement.double(6),
                createdAt: statement.text(7) ?? "",
                updatedAt: statement.text(8) ?? ""
            ))
        }
        return entries
    }

    public func incrementFrequency(id: String) throws {
        let statement = try database.statement("""
        UPDATE user_dictionary SET frequency = frequency + 1, updated_at = ? WHERE id = ?;
        """)
        statement.bind(1, DurnClock.now())
        statement.bind(2, id)
        _ = try statement.step()
    }
}

public final class PhraseRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    @discardableResult
    public func upsert(_ entry: PhraseEntry) throws -> PhraseEntry {
        let statement = try database.statement("""
        INSERT INTO phrases(id, title, content, trigger_code, category, tags, usage_count, enabled, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title = excluded.title,
            content = excluded.content,
            trigger_code = excluded.trigger_code,
            category = excluded.category,
            tags = excluded.tags,
            usage_count = excluded.usage_count,
            enabled = excluded.enabled,
            updated_at = excluded.updated_at;
        """)
        statement.bind(1, entry.id)
        statement.bind(2, entry.title)
        statement.bind(3, entry.content)
        statement.bind(4, entry.triggerCode)
        statement.bind(5, entry.category)
        statement.bind(6, encodeStringArray(entry.tags))
        statement.bind(7, entry.usageCount)
        statement.bind(8, entry.enabled ? 1 : 0)
        statement.bind(9, entry.updatedAt)
        _ = try statement.step()
        return entry
    }

    public func delete(id: String) throws {
        let statement = try database.statement("DELETE FROM phrases WHERE id = ?;")
        statement.bind(1, id)
        _ = try statement.step()
    }

    public func count() throws -> Int {
        let statement = try database.statement("SELECT COUNT(*) FROM phrases;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    public func all(limit: Int = 500) throws -> [PhraseEntry] {
        let statement = try database.statement("""
        SELECT id, title, content, trigger_code, category, tags, usage_count, enabled, updated_at
        FROM phrases ORDER BY updated_at DESC LIMIT ?;
        """)
        statement.bind(1, limit)
        var entries: [PhraseEntry] = []
        while try statement.step() {
            entries.append(PhraseEntry(
                id: statement.text(0) ?? "",
                title: statement.text(1) ?? "",
                content: statement.text(2) ?? "",
                triggerCode: statement.text(3),
                category: statement.text(4),
                tags: decodeStringArray(statement.text(5)),
                usageCount: statement.int(6),
                enabled: statement.int(7) == 1,
                updatedAt: statement.text(8) ?? ""
            ))
        }
        return entries
    }

    public func lookup(input: String, limit: Int = 20) throws -> [PhraseEntry] {
        let lowered = input.lowercased()
        // 单字符查询不参与标题匹配：`title LIKE '%l%'` 会让「Local-first」
        // 「启椟 Durn」这类标题在只敲一个字母时整条命中。编码仍按精确 / 前缀召回。
        let matchesTitle = input.count > 1
        let statement = try database.statement("""
        SELECT id, title, content, trigger_code, category, tags, usage_count, enabled, updated_at
        FROM phrases
        WHERE enabled = 1 AND (trigger_code = ?1 OR trigger_code LIKE ?2\(matchesTitle ? " OR title LIKE ?3" : ""))
        ORDER BY CASE WHEN trigger_code = ?1 THEN 0 ELSE 1 END, usage_count DESC
        LIMIT ?4;
        """)
        statement.bind(1, lowered)
        statement.bind(2, lowered + "%")
        if matchesTitle { statement.bind(3, "%" + input + "%") }
        statement.bind(4, limit)
        var entries: [PhraseEntry] = []
        while try statement.step() {
            entries.append(PhraseEntry(
                id: statement.text(0) ?? "",
                title: statement.text(1) ?? "",
                content: statement.text(2) ?? "",
                triggerCode: statement.text(3),
                category: statement.text(4),
                tags: decodeStringArray(statement.text(5)),
                usageCount: statement.int(6),
                enabled: statement.int(7) == 1,
                updatedAt: statement.text(8) ?? ""
            ))
        }
        return entries
    }

    public func incrementUsage(id: String) throws {
        let statement = try database.statement("""
        UPDATE phrases SET usage_count = usage_count + 1, updated_at = ? WHERE id = ?;
        """)
        statement.bind(1, DurnClock.now())
        statement.bind(2, id)
        _ = try statement.step()
    }
}

public final class PromptRepository {
    private let database: DurnDatabase

    public init(database: DurnDatabase) {
        self.database = database
    }

    @discardableResult
    public func upsert(_ entry: PromptEntry) throws -> PromptEntry {
        let variablesJSON = (try? String(data: JSONEncoder().encode(entry.variables), encoding: .utf8)) ?? "{}"
        let statement = try database.statement("""
        INSERT INTO prompts(id, name, description, trigger_terms, template, variables, output_format, model_provider, enabled, version, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            description = excluded.description,
            trigger_terms = excluded.trigger_terms,
            template = excluded.template,
            variables = excluded.variables,
            output_format = excluded.output_format,
            model_provider = excluded.model_provider,
            enabled = excluded.enabled,
            version = excluded.version,
            updated_at = excluded.updated_at;
        """)
        statement.bind(1, entry.id)
        statement.bind(2, entry.name)
        statement.bind(3, entry.promptDescription)
        statement.bind(4, encodeStringArray(entry.triggerTerms))
        statement.bind(5, entry.template)
        statement.bind(6, variablesJSON)
        statement.bind(7, entry.outputFormat)
        statement.bind(8, entry.modelProvider)
        statement.bind(9, entry.enabled ? 1 : 0)
        statement.bind(10, entry.version)
        statement.bind(11, entry.updatedAt)
        _ = try statement.step()
        return entry
    }

    public func delete(id: String) throws {
        let statement = try database.statement("DELETE FROM prompts WHERE id = ?;")
        statement.bind(1, id)
        _ = try statement.step()
    }

    public func count() throws -> Int {
        let statement = try database.statement("SELECT COUNT(*) FROM prompts;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    public func all(limit: Int = 500) throws -> [PromptEntry] {
        let statement = try database.statement("""
        SELECT id, name, description, trigger_terms, template, variables, output_format, model_provider, enabled, version, updated_at
        FROM prompts ORDER BY updated_at DESC LIMIT ?;
        """)
        statement.bind(1, limit)
        var entries: [PromptEntry] = []
        while try statement.step() {
            let variablesData = (statement.text(5) ?? "{}").data(using: .utf8) ?? Data()
            let variables = (try? JSONDecoder().decode([String: String].self, from: variablesData)) ?? [:]
            entries.append(PromptEntry(
                id: statement.text(0) ?? "",
                name: statement.text(1) ?? "",
                promptDescription: statement.text(2) ?? "",
                triggerTerms: decodeStringArray(statement.text(3)),
                template: statement.text(4) ?? "",
                variables: variables,
                outputFormat: statement.text(6),
                modelProvider: statement.text(7),
                enabled: statement.int(8) == 1,
                version: statement.int(9),
                updatedAt: statement.text(10) ?? ""
            ))
        }
        return entries
    }

    public func enabled(limit: Int = 200) throws -> [PromptEntry] {
        try all(limit: limit).filter { $0.enabled }
    }
}
