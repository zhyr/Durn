import Foundation
import DurnStorage

private func makeAITestRoot(_ label: String) -> String {
    let path = NSTemporaryDirectory() + "/durn-unit-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

private func removeAITestRoot(_ path: String) {
    try? FileManager.default.removeItem(atPath: path)
}

let aiCorpusSuite = TestSuite(name: "AICorpus", cases: [
    TestCase(name: "migration_is_idempotent_on_empty_database") {
        let root = makeAITestRoot("ai-schema-empty")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        // 空库上连续迁移两次：第二次必须是 no-op，不报错、不丢表。
        try SchemaMigrator.migrate(database)
        try SchemaMigrator.migrate(database)
        try expectEqual(try database.userVersion(), SchemaMigrator.currentVersion)
        try expect(try database.integrityCheck(), "integrity check failed")
        let repo = AICorpusRepository(database: database)
        try expectEqual(repo.count(), 0)
    },

    TestCase(name: "migration_upgrades_previous_version_and_preserves_data") {
        let root = makeAITestRoot("ai-schema-upgrade")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        // 模拟停留在上一版本（version 1）的库：v1 的 user_dictionary 已是完整列定义
        // （真实 v1→v2 只新增 ai_corpus，不改旧表），把 user_version 固定为 1。
        try database.execute("""
        CREATE TABLE user_dictionary (
            id TEXT PRIMARY KEY,
            word TEXT NOT NULL,
            reading TEXT NOT NULL,
            abbreviation TEXT,
            category TEXT,
            frequency INTEGER NOT NULL DEFAULT 0,
            weight REAL NOT NULL DEFAULT 1.0,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        INSERT INTO user_dictionary(id, word, reading, created_at, updated_at)
        VALUES ('dict_keep', '保留词', 'baoliu', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
        """)
        try database.execute("PRAGMA user_version = 1;")
        try expectEqual(try database.userVersion(), 1)

        // 升级到当前版本，再跑一次确认幂等。
        try SchemaMigrator.migrate(database)
        try SchemaMigrator.migrate(database)
        try expectEqual(try database.userVersion(), SchemaMigrator.currentVersion)
        try expect(try database.integrityCheck(), "integrity check failed after upgrade")

        let repo = AICorpusRepository(database: database)
        try expectEqual(repo.count(), 0)
        try expect(repo.upsert(reading: "ceshi", word: "测试"), "upsert after upgrade must succeed")
        try expectEqual(repo.count(), 1)

        // 旧表数据必须保留。
        let dictionary = DictionaryRepository(database: database)
        try expectEqual(try dictionary.lookup(input: "baoliu", limit: 5).first?.word, "保留词")
    },

    TestCase(name: "upsert_deduplicates_and_updates_confidence") {
        let root = makeAITestRoot("ai-upsert")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        let repo = AICorpusRepository(database: database)

        try expect(repo.upsert(reading: "nihao", word: "你好", confidence: 0.5), "first upsert")
        try expect(
            repo.upsert(reading: "nihao", word: "你好", confidence: 0.9, endpointHost: "api.example.com", prompt: "translate"),
            "second upsert must dedup"
        )
        try expectEqual(repo.count(), 1, "same reading+word must not create a second row")

        let entries = repo.entries(forReading: "nihao")
        try expectEqual(entries.count, 1)
        try expectEqual(entries.first?.confidence, 0.9, "confidence must update on conflict")
        try expectEqual(entries.first?.endpointHost, "api.example.com")
        try expectEqual(entries.first?.lastPrompt, "translate")
        try expectEqual(entries.first?.source, "ai.corpus")
        try expect((entries.first?.createdAt ?? 0) > 0, "created_at must be set")
    },

    TestCase(name: "entries_ordered_by_hit_count_then_confidence") {
        let root = makeAITestRoot("ai-order")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        let repo = AICorpusRepository(database: database)

        // hit_count 是主排序键：低置信度但被命中过的词应排在高置信度零命中词之前。
        repo.upsert(reading: "duo", word: "多", confidence: 0.9)
        repo.upsert(reading: "duo", word: "夺", confidence: 0.3)
        try expect(repo.recordHit(reading: "duo", word: "夺"), "recordHit must succeed")

        let duo = repo.entries(forReading: "duo")
        try expectEqual(duo.count, 2)
        try expectEqual(duo[0].word, "夺", "hit entry must rank first")
        try expectEqual(duo[1].word, "多")

        // confidence 是同级 tie-break：同命中次数时高置信度优先。
        repo.upsert(reading: "ci", word: "词", confidence: 0.8)
        repo.upsert(reading: "ci", word: "辞", confidence: 0.4)
        let ci = repo.entries(forReading: "ci")
        try expectEqual(ci.count, 2)
        try expectEqual(ci[0].word, "词", "higher confidence must rank first on tie")
        try expectEqual(ci[1].word, "辞")
    },

    TestCase(name: "record_hit_increments_and_sets_last_hit") {
        let root = makeAITestRoot("ai-hit")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        let repo = AICorpusRepository(database: database)

        repo.upsert(reading: "dian", word: "点")
        try expectEqual(repo.entries(forReading: "dian").first?.hitCount, 0)
        try expect(repo.entries(forReading: "dian").first?.lastHit == nil, "last_hit starts nil")

        try expect(repo.recordHit(reading: "dian", word: "点"), "recordHit must succeed")
        try expect(repo.recordHit(reading: "dian", word: "点"), "second recordHit must succeed")

        let entry = repo.entries(forReading: "dian").first
        try expectEqual(entry?.hitCount, 2, "hit_count must increment")
        try expect((entry?.lastHit ?? 0) > 0, "last_hit must be set after hit")
    },

    TestCase(name: "purge_removes_only_stale_zero_hit_entries") {
        let root = makeAITestRoot("ai-purge")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        let repo = AICorpusRepository(database: database)

        let now = Int(Date().timeIntervalSince1970)
        let old = now - 100 * 86400
        // 旧且零命中 → 应删除；旧但有命中 → 保留；新且零命中 → 保留。
        try database.execute("""
        INSERT INTO ai_corpus(reading, word, created_at, hit_count) VALUES ('a', '旧零', \(old), 0);
        INSERT INTO ai_corpus(reading, word, created_at, hit_count) VALUES ('b', '旧命中', \(old), 3);
        INSERT INTO ai_corpus(reading, word, created_at, hit_count) VALUES ('c', '新零', \(now), 0);
        """)
        try expectEqual(repo.count(), 3)

        let removed = repo.purge(olderThanDays: 30, minHitCount: 0)
        try expectEqual(removed, 1, "only one stale zero-hit row must be removed")
        try expectEqual(repo.count(), 2)
        try expectEqual(repo.entries(forReading: "a").count, 0, "stale zero-hit row must be gone")
        try expectEqual(repo.entries(forReading: "b").first?.word, "旧命中", "stale row with hits must survive")
        try expectEqual(repo.entries(forReading: "c").first?.word, "新零", "recent zero-hit row must survive")
    },

    TestCase(name: "clear_empties_ai_corpus_without_touching_other_tables") {
        let root = makeAITestRoot("ai-clear")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)

        let repo = AICorpusRepository(database: database)
        repo.upsert(reading: "qing", word: "清")
        repo.upsert(reading: "qing", word: "青")
        try expectEqual(repo.count(), 2)

        let dictionary = DictionaryRepository(database: database)
        try dictionary.upsert(DictionaryEntry(id: "dict_survive", word: "幸存", reading: "xingcun"))

        let removed = repo.clear()
        try expectEqual(removed, 2, "clear must report removed row count")
        try expectEqual(repo.count(), 0, "ai_corpus must be empty after clear")

        // 其它表的数据必须完好无损。
        try expectEqual(try dictionary.count(), 1, "dictionary table must be untouched by clear")
        try expectEqual(try dictionary.lookup(input: "xingcun", limit: 5).first?.word, "幸存")
    },

    TestCase(name: "trim_caps_total_count_keeping_most_recently_hit") {
        let root = makeAITestRoot("ai-trim")
        defer { removeAITestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        let repo = AICorpusRepository(database: database)

        let now = Int(Date().timeIntervalSince1970)
        // A 从未命中且最旧、B 命中过、C 从未命中但较新。裁到 1 条应保留 B（命中过）。
        try database.execute("""
        INSERT INTO ai_corpus(reading, word, created_at, hit_count, last_hit) VALUES ('a','旧零',\(now - 500),0,NULL);
        INSERT INTO ai_corpus(reading, word, created_at, hit_count, last_hit) VALUES ('b','命中',\(now - 400),2,\(now - 10));
        INSERT INTO ai_corpus(reading, word, created_at, hit_count, last_hit) VALUES ('c','新零',\(now - 300),0,NULL);
        """)
        try expectEqual(repo.count(), 3)

        let removed = repo.trim(toMax: 1)
        try expectEqual(removed, 2, "trim to 1 must remove 2 of 3 rows")
        try expectEqual(repo.count(), 1)
        try expectEqual(repo.entries(forReading: "b").first?.word, "命中",
                        "trim must keep the most-recently-hit record")
        try expectEqual(repo.entries(forReading: "a").count, 0, "oldest never-hit row must be trimmed")

        // 不超上限时不删。
        try expectEqual(repo.trim(toMax: 5), 0)
    }
])
