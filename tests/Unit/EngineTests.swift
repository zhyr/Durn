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
