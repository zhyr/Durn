import Foundation
import DurnEngines
import DurnProtocol

let engineSuite = TestSuite(name: "Engines", cases: [
    TestCase(name: "pinyin_exact_reading_ranks_word_first") {
        let engine = PinyinEngine()
        let request = MatchRequest(sessionID: "s", input: "nihao")
        let candidates = engine.candidates(for: request, limit: 9)
        try expectEqual(candidates.first?.content.primary, "你好")
        try expect(candidates.allSatisfy { CandidateValidator.isValid($0) }, "engine produced invalid candidate")
    },

    TestCase(name: "pinyin_prefix_returns_longer_words") {
        let engine = PinyinEngine()
        let request = MatchRequest(sessionID: "s", input: "zhong")
        let candidates = engine.candidates(for: request, limit: 9)
        try expectEqual(candidates.first?.content.primary, "中")
        let words = candidates.map { $0.content.primary }
        try expect(words.contains("中国"), "中国 missing: \(words)")
        try expect(words.contains("中文"), "中文 missing: \(words)")
    },

    TestCase(name: "pinyin_abbreviation_shortcut") {
        let engine = PinyinEngine()
        let candidates = engine.candidates(for: MatchRequest(sessionID: "s", input: "aif"), limit: 9)
        try expectEqual(candidates.first?.content.primary, "人工智能转型")
        try expectEqual(candidates.first?.match.strategy, .abbreviation)
    },

    TestCase(name: "pinyin_rejects_non_ascii_and_empty_input") {
        let engine = PinyinEngine()
        try expect(engine.candidates(for: MatchRequest(sessionID: "s", input: ""), limit: 9).isEmpty, "empty input should return nothing")
        try expect(engine.candidates(for: MatchRequest(sessionID: "s", input: "ni2"), limit: 9).isEmpty, "digit input should return nothing")
        try expect(engine.candidates(for: MatchRequest(sessionID: "s", input: "中文"), limit: 9).isEmpty, "cjk input should return nothing")
    },

    TestCase(name: "english_prefix_completion_is_deterministic") {
        let engine = EnglishEngine()
        let candidates = engine.candidates(for: MatchRequest(sessionID: "s", input: "hel", mode: .english), limit: 5)
        let words = candidates.map { $0.content.primary }
        try expectEqual(Array(words.prefix(2)), ["hello", "help"])
        try expectEqual(candidates.first?.type, .word)
    },

    TestCase(name: "english_lexicon_prefix_correction_and_gloss") {
        // 随包词表（word → 中文释义）驱动：前缀补全 + 中文释义 + 拼写纠错。
        let engine = EnglishEngine(lexicon: [
            "courage": "勇气；胆量",
            "courageous": "勇敢的",
            "connectivity": "连接；连通性",
            "moon": "月亮"
        ])
        // 前缀补全：短词在前，且带中文释义（英文学习）。
        let prefix = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "cour", mode: .english), limit: 5)
        try expectEqual(prefix.map { $0.content.primary }, ["courage", "courageous"])
        try expectEqual(prefix.first?.metadata.description, "勇气；胆量")

        // 拼写纠错：courge（漏了 a）→ courage，标记为 fuzzy。
        let corrected = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "courge", mode: .english), limit: 5)
        try expect(corrected.contains { $0.content.primary == "courage" },
                   "拼写纠错必须给出 courage，实际 \(corrected.map { $0.content.primary })")
        try expectEqual(corrected.first { $0.content.primary == "courage" }?.match.strategy, .fuzzy)

        // conectivity（漏了 n）→ connectivity。
        let missing = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "conectivity", mode: .english), limit: 5)
        try expect(missing.contains { $0.content.primary == "connectivity" },
                   "拼写纠错必须给出 connectivity，实际 \(missing.map { $0.content.primary })")

        // 前缀已经够多时不跑纠错，避免每键全词表 DP。
        let exact = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "moon", mode: .english), limit: 5)
        try expectEqual(exact.first?.content.primary, "moon")
        try expectEqual(exact.first?.match.strategy, .exact)
    },

    TestCase(name: "english_frequency_ranking_and_phonetic_fuzzy") {
        // Google 词频排序：help（6.1 亿）> held（0.76 亿）> hello（0.33 亿）。
        let ranked = EnglishEngine(frequency: [
            "help": 611_054_034, "hello": 32_960_381, "held": 76_100_888
        ]).candidates(for: MatchRequest(sessionID: "s", input: "hel", mode: .english), limit: 5)
        try expectEqual(ranked.map { $0.content.primary }, ["help", "held", "hello"])

        // 词频表里的非词 token（hel）不享受「完整单词置顶」，仍按词频排在 help 后。
        let exact = EnglishEngine(frequency: ["hel": 1, "help": 611_054_034])
            .candidates(for: MatchRequest(sessionID: "s", input: "hel", mode: .english), limit: 5)
        try expectEqual(Array(exact.prefix(2)).map { $0.content.primary }, ["help", "hel"])
        try expectEqual(exact.first { $0.content.primary == "hel" }?.match.strategy, .prefix)

        // 输入本身是词典完整单词时，必须压过词频更高的拓展词。
        let exactWord = EnglishEngine(
            lexicon: ["moon": "月亮"],
            frequency: ["moon": 1, "moonlight": 1_000_000])
            .candidates(for: MatchRequest(sessionID: "s", input: "moon", mode: .english), limit: 5)
        try expectEqual(exactWord.first?.content.primary, "moon")
        try expectEqual(exactWord.first?.match.strategy, .exact)

        // 模糊音：kerrage 与 courage 编辑距离为 3，靠发音骨架命中。
        let fuzzy = EnglishEngine(lexicon: ["courage": "勇气；胆量"])
            .candidates(for: MatchRequest(sessionID: "s", input: "kerrage", mode: .english), limit: 5)
        try expect(fuzzy.contains { $0.content.primary == "courage" },
                   "模糊音必须给出 courage，实际 \(fuzzy.map { $0.content.primary })")
        try expectEqual(fuzzy.first { $0.content.primary == "courage" }?.match.strategy, .fuzzy)
    },

    TestCase(name: "english_single_letter_fast_path_keeps_frequency_order") {
        // 生产量级词表会走索引快路径；单字母直接取预计算 top 列表。
        var lexicon = ["hello": "你好", "help": "帮助", "have": "有"]
        for index in 0..<1200 {
            lexicon["hword\(index)"] = "占位"
            lexicon["zword\(index)"] = "占位"
        }
        let engine = EnglishEngine(
            lexicon: lexicon,
            frequency: ["have": 200, "hello": 100, "help": 90])
        let top = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "h", mode: .english), limit: 3)
        try expectEqual(top.map { $0.content.primary }, ["have", "hello", "help"])

        // limit 超过预计算容量时回退通用路径，排序保持一致。
        let wide = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "h", mode: .english), limit: 70)
        try expectEqual(wide.count, 70)
        try expectEqual(Array(wide.prefix(3)).map { $0.content.primary }, ["have", "hello", "help"])
    },

    TestCase(name: "rime_translator_maps_records_and_clamps_score") {
        let records = [
            RimeCandidateRecord(text: "你", score: 1.5),
            RimeCandidateRecord(text: "   ", score: 0.5),
            RimeCandidateRecord(text: "你好", comment: "nihao", score: 0.8)
        ]
        let candidates = RimeCandidateTranslator.translate(records: records, sessionID: "s", trigger: "ni", startingIndex: 5)
        try expectEqual(candidates.count, 2)
        try expectEqual(candidates[0].candidateID, "cand_rime_5")
        try expectEqual(candidates[0].match.score, 1.0)
        try expectEqual(candidates[0].type, .text)
        try expectEqual(candidates[1].candidateID, "cand_rime_7")
        try expectEqual(candidates[1].type, .phrase)
        try expectEqual(candidates[1].metadata.source, "rime")
        try expect(candidates.allSatisfy { CandidateValidator.isValid($0) }, "rime candidates invalid")
    },

    TestCase(name: "rime_runtime_probe_reports_actionable_status") {
        let status = RimeRuntimeProbe.probe(environment: [:])
        try expect(status.sessionUsable == false, "probe must not claim session usable without opening it")
        try expect(!status.message.isEmpty, "probe message empty")
        print("[evidence] rime probe: library=\(status.libraryPath ?? "none") version=\(status.libraryVersion ?? "none") shared=\(status.sharedDataDirectory ?? "none")")
    },

    TestCase(name: "rime_library_version_matches_vendored_header") {
        guard let path = RimeRuntimeProbe.candidateLibraryPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            print("[evidence] rime library absent; skipping version check")
            return
        }
        let version = RimeLibraryInspector.currentVersion(path: path)
        print("[evidence] rime library \(path) current_version=\(version ?? "unreadable") "
              + "abi_baseline=\(RimeInputEngine.supportedAPIVersion)")
        // librime 1.x ABI 向后兼容，断言「不低于内置头文件基线」而不是字符串相等：
        // 系统 Squirrel 自带 1.16.0 时旧断言会误判兼容路径不可用（K-025）。
        guard let version = version else {
            try expect(false, "无法读取本机 librime 的 LC_ID_DYLIB 版本")
            return
        }
        try expect(RimeInputEngine.isCompatibleVersion(version),
                   "本机 librime \(version) 不满足 rime_api.h \(RimeInputEngine.supportedAPIVersion) ABI 基线")
        try expect(RimeInputEngine.isCompatibleVersion("1.8.5"), "基线版本必须兼容")
        try expect(!RimeInputEngine.isCompatibleVersion("1.8.4"), "低于基线必须拒绝")
        try expect(!RimeInputEngine.isCompatibleVersion("2.0.0"), "跨主版本必须拒绝")
    },

    TestCase(name: "rime_engine_creates_real_session_and_queries_candidates") {
        let engine = RimeInputEngine(fallback: nil)
        guard engine.isAvailable else {
            print("[evidence] rime engine unavailable: \(engine.statusMessage)")
            return
        }
        defer { engine.deactivate() }
        print("[evidence] rime session: \(engine.statusMessage) schemaSelected=\(engine.schemaSelected)")

        let candidates = engine.candidates(for: MatchRequest(sessionID: "s", input: "nihao"), limit: 9)
        let words = candidates.map { $0.content.primary }
        print("[evidence] rime nihao -> \(words.prefix(5))")
        try expect(!candidates.isEmpty, "rime returned no candidates for nihao")
        try expect(words.contains("你好"), "你好 missing from rime candidates: \(words)")
        try expect(candidates.allSatisfy { CandidateValidator.isValid($0) }, "rime candidate invalid")

        // 增量喂键：先 n/ni，再 nihao，必须与直接查询一致。
        let incremental = RimeInputEngine(fallback: nil)
        guard incremental.isAvailable else { return }
        defer { incremental.deactivate() }
        _ = incremental.candidates(for: MatchRequest(sessionID: "s", input: "n"), limit: 9)
        _ = incremental.candidates(for: MatchRequest(sessionID: "s", input: "ni"), limit: 9)
        let extended = incremental.candidates(for: MatchRequest(sessionID: "s", input: "nihao"), limit: 9)
            .map { $0.content.primary }
        print("[evidence] rime incremental n->ni->nihao -> \(extended.prefix(5))")
        try expect(extended.contains("你好"), "incremental feed lost 你好: \(extended)")

        // 回退后重新输入不同前缀，会话必须重置而不是沿用旧组合。
        engine.reset()
        let afterReset = engine.candidates(for: MatchRequest(sessionID: "s", input: "zhongguo"), limit: 9)
            .map { $0.content.primary }
        print("[evidence] rime after reset zhongguo -> \(afterReset.prefix(5))")
        try expect(!afterReset.isEmpty, "rime returned no candidates after reset")
    }
])
