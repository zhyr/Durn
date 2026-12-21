import Foundation
import DurnStorage
import DurnRuntime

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

    TestCase(name: "personal_data_edit_and_delete_are_immediate") {
        let root = makeTestRoot("personal-edit")
        defer { removeTestRoot(root) }
        let database = try DurnDatabase(path: root + "/durn.sqlite")
        defer { database.close() }
        try SchemaMigrator.migrate(database)

        let dictionary = DictionaryRepository(database: database)
        try dictionary.upsert(DictionaryEntry(
            id: "dict_wenshu", word: "旧词", reading: "jiuci", abbreviation: "jc",
            category: "personal", frequency: 7, weight: 2.0,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"))
        let foundEntry = try dictionary.all().first(where: { $0.id == "dict_wenshu" })
        try expect(foundEntry != nil, "fixture missing")
        var entry = foundEntry!
        entry.word = "文枢"
        entry.reading = "wenshu"
        entry.abbreviation = "wenshu"
        entry.updatedAt = "2026-01-02T00:00:00Z"
        try dictionary.upsert(entry)

        let saved = try dictionary.all().first(where: { $0.id == "dict_wenshu" })
        try expectEqual(saved?.word, "文枢")
        try expectEqual(saved?.reading, "wenshu")
        try expectEqual(saved?.abbreviation, "wenshu")
        try expectEqual(saved?.category, "personal", "编辑不能丢分类")
        try expectEqual(saved?.frequency, 7, "编辑不能重置使用频次")
        try expectEqual(saved?.createdAt, "2026-01-01T00:00:00Z", "编辑不能改写创建时间")
        try expectEqual(try dictionary.lookup(input: "wenshu", limit: 5).first?.word, "文枢")
        try expectEqual(try dictionary.lookup(input: "jiuci", limit: 5).count, 0, "旧读音必须立即失效")

        try dictionary.delete(id: "dict_wenshu")
        try expectEqual(try dictionary.all().count, 0)
        try expectEqual(try dictionary.lookup(input: "wenshu", limit: 5).count, 0, "删除后立即召回不到")

        let phrases = PhraseRepository(database: database)
        try phrases.upsert(PhraseEntry(id: "phrase_edit", title: "旧标题", content: "旧内容", triggerCode: "old"))
        let foundPhrase = try phrases.all().first(where: { $0.id == "phrase_edit" })
        try expect(foundPhrase != nil, "phrase fixture missing")
        var phrase = foundPhrase!
        phrase.title = "新标题"
        phrase.content = "新内容"
        phrase.triggerCode = "new"
        try phrases.upsert(phrase)
        try expectEqual(try phrases.lookup(input: "new", limit: 5).first?.title, "新标题")
        try expectEqual(try phrases.lookup(input: "old", limit: 5).count, 0)
        try phrases.delete(id: "phrase_edit")
        try expectEqual(try phrases.all().count, 0)

        let prompts = PromptRepository(database: database)
        try prompts.upsert(PromptEntry(id: "prompt_edit", name: "旧助手", triggerTerms: ["旧"], template: "旧模板"))
        let foundPrompt = try prompts.all().first(where: { $0.id == "prompt_edit" })
        try expect(foundPrompt != nil, "prompt fixture missing")
        var prompt = foundPrompt!
        prompt.name = "新助手"
        prompt.template = "新模板"
        prompt.triggerTerms = ["新"]
        try prompts.upsert(prompt)
        try expectEqual(try prompts.enabled().first?.name, "新助手")
        try expectEqual(try prompts.enabled().first?.triggerTerms, ["新"])
        try prompts.delete(id: "prompt_edit")
        try expectEqual(try prompts.all().count, 0)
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

    TestCase(name: "rime_dict_yaml_import_parses_upstream_lexicons") {
        let rime = """
        # Rime dictionary
        # encoding: utf-8
        ---
        name: sample
        version: "1.0"
        import_tables:
          - cn_dicts/base
        ...
        你好\tnǐ hǎo\t27365
        中国\tzhong guo\t20000
        输入法\tshu ru fa
        ㄓ\tzhi
        人工智能转型\trengongzhinengzhuanxing\t100
        """
        let bundle = try ImportParser.parseRime(text: rime, kind: .dictionary)
        let byWord = Dictionary(uniqueKeysWithValues: bundle.dictionary.map { ($0.word, $0.reading) })
        try expectEqual(byWord["你好"], "nihao", "声调符号必须转成无声调 ASCII")
        try expectEqual(byWord["中国"], "zhongguo", "空格分隔音节必须连写")
        try expectEqual(byWord["输入法"], "shurufa", "权重列可省略")
        try expectEqual(byWord["ㄓ"], nil, "注音符号反查行必须剔除")
        try expectEqual(byWord["人工智能转型"], "rengongzhinengzhuanxing")
        try expectEqual(bundle.dictionary.first(where: { $0.word == "你好" })?.frequency, 27365)
        try expect(bundle.dictionary.allSatisfy { $0.category == "rime-import" }, "导入来源必须可追溯")
    },

    TestCase(name: "rime_dict_yaml_import_rejects_non_dictionary_and_empty_files") {
        try expectThrows(ImportError.self, "Rime 词库不能导入成短语") {
            _ = try ImportParser.parseRime(text: "你好\tnihao\t1\n", kind: .phrase)
        }
        try expectThrows(ImportError.self, "纯 YAML 头没有词条必须报错") {
            _ = try ImportParser.parseRime(text: "---\nname: empty\n...\n", kind: .dictionary)
        }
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
    },

    TestCase(name: "runtime_shared_reuses_single_instance_per_process") {
        let root = makeTestRoot("shared-runtime")
        defer {
            DurnRuntime.configureSharedForDiagnostics(paths: nil)
            removeTestRoot(root)
        }
        DurnRuntime.configureSharedForDiagnostics(paths: DurnPaths(root: root))
        guard let first = DurnRuntime.shared, let second = DurnRuntime.shared else {
            try expect(false, "共享 runtime 必须可创建")
            return
        }
        try expect(first === second, "同一进程内默认 runtime 必须是同一个实例，不能每客户端重开库")
    }
])
