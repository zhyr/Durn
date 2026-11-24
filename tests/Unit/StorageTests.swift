import Foundation
import DurnStorage

private func makeTestRoot(_ label: String) -> String {
    let path = NSTemporaryDirectory() + "/durn-unit-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

private func removeTestRoot(_ path: String) {
    try? FileManager.default.removeItem(atPath: path)
}

let storageSuite = TestSuite(name: "Storage", cases: [
    TestCase(name: "schema_migration_enables_fts5_search") {
        let root = makeTestRoot("schema")
        defer { removeTestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)
        try expectEqual(try database.userVersion(), SchemaMigrator.currentVersion)
        try expect(try database.integrityCheck(), "integrity check failed")

        let index = SearchIndex(database: database)
        try index.upsert(kind: .dictionary, docID: "d1", title: "输入法", body: "输入法 shurufa")
        try expectEqual(try index.search("输入法", limit: 5).first?.docID, "d1")
        try expectEqual(try index.search("shurufa", limit: 5).first?.docID, "d1")
        try expectEqual(try index.search("  ", limit: 5).count, 0)
    },

    TestCase(name: "repositories_upsert_lookup_and_increment") {
        let root = makeTestRoot("repo")
        defer { removeTestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)

        let dictionary = DictionaryRepository(database: database)
        try dictionary.upsert(DictionaryEntry(id: "dict_qidu", word: "启椟", reading: "qidu", abbreviation: "qd", weight: 0.8))
        try expectEqual(try dictionary.lookup(input: "qidu", limit: 5).first?.word, "启椟")
        try expectEqual(try dictionary.lookup(input: "qd", limit: 5).first?.word, "启椟")
        try dictionary.incrementFrequency(id: "dict_qidu")
        try expectEqual(try dictionary.lookup(input: "qidu", limit: 5).first?.frequency, 1)
        try expectEqual(try dictionary.count(), 1)

        let phrases = PhraseRepository(database: database)
        try phrases.upsert(PhraseEntry(id: "phrase_1", title: "Durn 介绍", content: "启椟 Durn 是本地优先的输入法", triggerCode: "durn"))
        try expectEqual(try phrases.lookup(input: "durn", limit: 5).first?.title, "Durn 介绍")
        try expectEqual(try phrases.count(), 1)

        let prompts = PromptRepository(database: database)
        try prompts.upsert(PromptEntry(id: "prompt_1", name: "写作助手", triggerTerms: ["写作"], template: "请帮我写作"))
        try expectEqual(try prompts.enabled().count, 1)
        try expectEqual(try prompts.enabled().first?.triggerTerms, ["写作"])
    },

    TestCase(name: "json_import_normalizes_and_deduplicates") {
        let json = """
        [
          {"word": "你好", "reading": "Ni Hao"},
          {"word": "你好", "reading": "nihao"},
          {"word": "世界", "reading": "shijie", "frequency": "7", "weight": 1.5}
        ]
        """
        let bundle = try ImportParser.parseJSON(data: Data(json.utf8), kind: .dictionary)
        try expectEqual(bundle.totalRows, 3)
        try expectEqual(bundle.recordCount, 2)
        try expectEqual(bundle.duplicates, 1)
        try expectEqual(bundle.dictionary[0].reading, "nihao")
        try expectEqual(bundle.dictionary[1].frequency, 7)
        try expectEqual(bundle.dictionary[1].weight, 1.5)
    },

    TestCase(name: "json_import_rejects_missing_required_fields") {
        let json = #"[{"word": "你好"}]"#
        try expectThrows(ImportError.self, "missing reading must fail validation") {
            _ = try ImportParser.parseJSON(data: Data(json.utf8), kind: .dictionary)
        }
        let malformed = #"{"word": "你好"}"#
        try expectThrows(ImportError.self, "top level must be array") {
            _ = try ImportParser.parseJSON(data: Data(malformed.utf8), kind: .dictionary)
        }
    },

    TestCase(name: "csv_import_parses_dictionary_rows") {
        let csv = """
        word,reading,abbreviation,frequency
        你好,NiHao,nh,3
        世界,ShiJie,sj,1
        """
        let bundle = try ImportParser.parseCSV(text: csv, kind: .dictionary)
        try expectEqual(bundle.recordCount, 2)
        try expectEqual(bundle.dictionary[0].reading, "nihao")
        try expectEqual(bundle.dictionary[0].abbreviation, "nh")
        try expectEqual(bundle.dictionary[0].frequency, 3)
    },

    TestCase(name: "snapshot_is_consistent_and_readable") {
        let root = makeTestRoot("snapshot")
        defer { removeTestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        try SchemaMigrator.migrate(database)
        try DictionaryRepository(database: database).upsert(DictionaryEntry(id: "dict_1", word: "你好", reading: "nihao"))
        try database.snapshot(to: root + "/snapshot.sqlite")
        database.close()

        let snapshot = try DurnDatabase(path: root + "/snapshot.sqlite", mode: .readOnly)
        defer { snapshot.close() }
        try expectEqual(try DictionaryRepository(database: snapshot).count(), 1)
        try expect(try snapshot.integrityCheck(), "snapshot integrity check failed")
    },

    TestCase(name: "preferences_and_feedback_persist") {
        let root = makeTestRoot("meta")
        defer { removeTestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)

        let preferences = PreferenceRepository(database: database)
        try preferences.set("input.mode", value: "chinese")
        try expectEqual(try preferences.get("input.mode"), "chinese")
        try preferences.set("input.mode", value: "english")
        try expectEqual(try preferences.get("input.mode"), "english")

        let feedback = FeedbackRepository(database: database)
        try feedback.record(sessionID: "s1", candidateID: "c1", action: "commit")
        try expectEqual(try feedback.count(), 1)
    },

    TestCase(name: "corrupt_database_is_rejected_at_open") {
        let root = makeTestRoot("corrupt")
        defer { removeTestRoot(root) }
        let path = root + "/corrupt.sqlite"
        try Data("this is not a sqlite database".utf8).write(to: URL(fileURLWithPath: path))
        try expectThrows(SQLiteError.self, "corrupt database must be rejected") {
            _ = try DurnDatabase(path: path)
        }
    }
])
