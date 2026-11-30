import AppKit
import Foundation
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

// MARK: - 测试替身

/// 按输入串返回固定候选，避免真实 95 万条词库波动影响行为断言。
private final class MappingEngine: InputEngine {
    let identifier = "test.mapping"
    let isAvailable = true
    var statusMessage: String { "mapping test engine" }
    private let table: [String: [String]]

    init(_ table: [String: [String]]) { self.table = table }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard let words = table[request.input.lowercased()] else { return [] }
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_mapping_\(request.input)_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: request.input),
                metadata: CandidateMetadata(source: "test.mapping", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: request.input, score: 0.95),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

private func typeKeys(_ session: InputSession, _ text: String) -> SessionOutput {
    var last = SessionOutput.ignored
    for character in text { last = session.handle(KeyInput(key: String(character))) }
    return last
}

private func learningCandidate(_ word: String, id: String, score: Double = 0.9) -> Candidate {
    Candidate(
        candidateID: id,
        sessionID: "test",
        type: .word,
        content: CandidateContent(primary: word, secondary: "ceshi"),
        metadata: CandidateMetadata(source: "test.fixed", languages: ["zh-CN"]),
        match: CandidateMatch(strategy: .exact, trigger: "abc", score: score),
        ranking: CandidateRanking(priority: 50)
    )
}

let behaviorLearningSuite = TestSuite(name: "BehaviorLearning", cases: [
    // MARK: 拼音习惯纠错

    TestCase(name: "celue_corrects_to_celve_by_u_v_habit") {
        let corrections = PinyinHabitCorrector.corrections(for: "celue", limit: 3)
        try expect(!corrections.isEmpty, "celue must produce habit-based corrections")
        try expectEqual(corrections.first?.input, "celve", "词库以 v 表示 ü，celue 应修正为 celve")
        try expectEqual(corrections.first?.rule, "u-to-v")
        try expect(corrections.allSatisfy { $0.input != "celue" }, "never return the original input")
    },

    TestCase(name: "pinyin_syllable_validation") {
        try expectEqual(PinyinSyllables.isValidSequence("celue"), true)
        try expectEqual(PinyinSyllables.isValidSequence("celve"), true)
        try expectEqual(PinyinSyllables.isValidSequence("xyzq"), false)
        try expectEqual(PinyinSyllables.isValidSequence("nihao"), true)
        try expectEqual(PinyinSyllables.segmentation("celue"), ["ce", "lu", "e"])
    },

    TestCase(name: "reading_key_collapses_homophones") {
        try expectEqual(PinyinHabitCorrector.readingKey("zheng"),
                        PinyinHabitCorrector.readingKey("zhen"))
        try expectEqual(PinyinHabitCorrector.readingKey("celve"),
                        PinyinHabitCorrector.readingKey("celue"))
        try expectEqual(PinyinHabitCorrector.readingKey("shi"),
                        PinyinHabitCorrector.readingKey("si"))
    },

    TestCase(name: "correction_rules_cover_retroflex_and_nasal") {
        let retroflex = PinyinHabitCorrector.corrections(for: "zhang", limit: 12)
        try expect(retroflex.contains { $0.rule == "retroflex-flat" && $0.input == "zang" },
                   "zh/z confusion must be generated")
        let nasal = PinyinHabitCorrector.corrections(for: "zheng", limit: 12)
        try expect(nasal.contains { $0.rule == "nasal-flat" && $0.input == "zhen" },
                   "ng/n confusion must be generated")
    },

    TestCase(name: "habit_counts_raise_correction_confidence") {
        let baseline = PinyinHabitCorrector.corrections(for: "celue", limit: 1).first?.confidence ?? 0
        let learned = PinyinHabitCorrector.corrections(
            for: "celue", limit: 1, habitCounts: [PinyinHabitStore.key(raw: "celue", corrected: "celve"): 3]
        ).first?.confidence ?? 0
        try expect(learned > baseline, "用户确认过的修正必须更可信")
    },

    // MARK: 连续输入粘接 / offset

    TestCase(name: "two_consecutive_single_chars_bond_into_new_word") {
        var model = ContinuousInputModel()
        let first = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false,
                                       keyOffsetMs: 120)
        try expect(first.isEmpty, "single character alone is not a word")
        let second = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false,
                                        keyOffsetMs: 130)
        try expect(second.contains { $0.word == "调权" && $0.reading == "tiaoquan" },
                   "连续单字上屏应自动组合成新词")
    },

    TestCase(name: "bond_includes_preceding_phrase") {
        var model = ContinuousInputModel()
        _ = model.recordCommit(word: "点击", reading: "dianji", editedBeforeCommit: false, keyOffsetMs: 100)
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        let proposals = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false,
                                           keyOffsetMs: 100)
        try expect(proposals.contains { $0.word == "点击调权" && $0.reading == "dianjitiaoquan" },
                   "点击 + 调 + 权 应粘成完整新词")
    },

    TestCase(name: "punctuation_boundary_breaks_bond_chain") {
        var model = ContinuousInputModel()
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        let proposals = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false,
                                           keyOffsetMs: 100, boundary: true)
        try expect(proposals.isEmpty, "标点后的片段不能与前面的字粘接")
    },

    TestCase(name: "long_gap_offset_breaks_bond_chain") {
        var model = ContinuousInputModel()
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false,
                               keyOffsetMs: 100, now: start)
        let proposals = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false,
                                           keyOffsetMs: 100, now: start.addingTimeInterval(5))
        try expect(proposals.isEmpty, "超过自适应断句阈值应另起一段")
        try expectEqual(model.offsetStatistics.segmentSamples, 0)
    },

    TestCase(name: "boundary_threshold_adapts_to_typing_rhythm") {
        var model = ContinuousInputModel()
        var clock = Date(timeIntervalSinceReferenceDate: 2_000_000)
        for index in 0..<10 {
            _ = model.recordCommit(word: index.isMultiple(of: 2) ? "甲" : "乙",
                                   reading: "jia", editedBeforeCommit: false,
                                   keyOffsetMs: 80, now: clock)
            clock = clock.addingTimeInterval(0.2)
        }
        let stats = model.offsetStatistics
        try expect(stats.segmentSamples >= 6, "需要足够样本才能自适应")
        try expect(abs(stats.boundaryThresholdMs - 500) < 0.01,
                   "median 200ms × 2.5 → 500ms，实得 \(stats.boundaryThresholdMs)")
        try expectEqual(stats.medianKeyOffsetMs, 80)
    },

    TestCase(name: "delete_then_reinput_raises_confidence") {
        var plain = ContinuousInputModel()
        var edited = ContinuousInputModel()
        _ = plain.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        _ = edited.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: true, keyOffsetMs: 100)
        let a = plain.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false, keyOffsetMs: 100)
        let b = edited.recordCommit(word: "权", reading: "quan", editedBeforeCommit: true, keyOffsetMs: 100)
        let aScore = a.first { $0.word == "调权" }?.confidence ?? 0
        let bScore = b.first { $0.word == "调权" }?.confidence ?? 0
        try expect(bScore > aScore, "删除后重输入是更强的确认信号")
    },

    TestCase(name: "habit_words_are_suggested_from_prefix") {
        var model = ContinuousInputModel()
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        _ = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false, keyOffsetMs: 100)
        let suggestions = model.suggestions(for: "tiao", limit: 3)
        try expectEqual(suggestions.first?.word, "调权")
        try expectEqual(suggestions.first?.reading, "tiaoquan")
    },

    TestCase(name: "new_word_injection_requires_second_confirmation") {
        var model = ContinuousInputModel()
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        _ = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false, keyOffsetMs: 100)
        try expect(model.takePendingInjections().isEmpty, "首次只弱展示，不写词库")
        _ = model.recordCommit(word: "调", reading: "tiao", editedBeforeCommit: false, keyOffsetMs: 100)
        _ = model.recordCommit(word: "权", reading: "quan", editedBeforeCommit: false, keyOffsetMs: 100)
        let injections = model.takePendingInjections()
        try expect(injections.contains { $0.word == "调权" }, "二次确认后注入个人词库")
        try expect(model.takePendingInjections().isEmpty, "同一词不重复注入")
    },

    TestCase(name: "ascii_and_punctuation_are_not_recorded_as_words") {
        var model = ContinuousInputModel()
        let proposals = model.recordCommit(word: "www", reading: "www", editedBeforeCommit: false,
                                           keyOffsetMs: 100)
        try expect(proposals.isEmpty, "ASCII 原始串不能产生新词")
        try expectEqual(model.segments.count, 0, "原始拼音串不进入中文粘接链")
    },

    // MARK: 点击调权五个对齐项

    TestCase(name: "negative_feedback_demotes_with_cap") {
        let candidates = (0..<5).map { index in
            learningCandidate(["甲", "乙", "丙", "丁", "戊"][index], id: "c\(index)")
        }
        var policy = SelectionRankingPolicy()
        policy.record(.skip, input: "abc", word: "甲", rank: 0)
        policy.record(.skip, input: "abc", word: "甲", rank: 0)
        let reordered = policy.reorder(candidates, input: "abc")
        let index = reordered.firstIndex { $0.content.primary == "甲" }
        try expectEqual(index, 2, "最多后移 maxDemotion=2 位")
        try expect(policy.boost(input: "abc", word: "甲") < 0, "负反馈必须形成负提权")
    },

    TestCase(name: "homophone_generalization_shares_partial_boost") {
        var policy = SelectionRankingPolicy()
        policy.record(.commit, input: "celue", word: "策略", rank: 0)
        let exact = policy.boost(input: "celue", word: "策略")
        let generalized = policy.boost(input: "celve", word: "策略")
        try expect(exact > 0, "精确串必须有正向提权")
        try expect(generalized > 0 && generalized < exact, "同音跨串只继承部分提权")
    },

    TestCase(name: "threshold_parameters_are_persisted_and_old_json_is_upgradable") {
        var policy = SelectionRankingPolicy(
            parameters: SelectionRankingPolicy.Parameters(
                halfLifeDays: 7, minHitsForPermanentBoost: 3, maxPromotion: 1,
                immediateReorder: true, globalLearnEnabled: false, globalLearnScale: 0.1
            )
        )
        policy.record(.commit, input: "abc", word: "甲", rank: 0)
        let decoded = try JSONDecoder().decode(
            SelectionRankingPolicy.self, from: JSONEncoder().encode(policy)
        )
        try expectEqual(decoded.parameters.halfLifeDays, 7)
        try expectEqual(decoded.parameters.minHitsForPermanentBoost, 3)
        try expectEqual(decoded.parameters.maxPromotion, 1)
        try expectEqual(decoded.parameters.immediateReorder, true)
        try expectEqual(decoded.parameters.globalLearnEnabled, false)

        let legacy = """
        {"parameters":{"selectWeight":0.5},"records":{"abc|甲":{"score":1.0,"hits":2,"lastUpdated":0,"maxRank":0}}}
        """
        let upgraded = try JSONDecoder().decode(SelectionRankingPolicy.self, from: Data(legacy.utf8))
        try expectEqual(upgraded.records["abc|甲"]?.hits, 2, "旧文件不能丢学习记录")
        try expectEqual(upgraded.parameters.globalLearnScale, 0.35)
        try expectEqual(upgraded.parameters.immediateReorder, false)
    },

    TestCase(name: "global_learn_defaults_to_downgraded_prior") {
        let parameters = SelectionRankingPolicy.Parameters()
        try expectEqual(parameters.globalLearnEnabled, true)
        try expectEqual(parameters.globalLearnScale, 0.35)
        try expectEqual(parameters.halfLifeDays, 30)
        try expectEqual(parameters.minHitsForPermanentBoost, 2)
        try expectEqual(parameters.maxPromotion, 3)
    },

    // MARK: 会话链路集成

    TestCase(name: "session_celue_shows_corrected_celve_candidate") {
        let engine = MappingEngine(["celve": ["策略"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        let output = typeKeys(session, "celue")
        try expect(output.candidates.contains { $0.content.primary == "策略" },
                   "celue 应通过拼音习惯修正召回「策略」")
        try expect(output.correctionHint?.contains("celve") == true, "面板应显示拼音修正提示")
        let commit = session.handle(KeyInput(key: "space"))
        try expectEqual(commit.committedText, "策略")
        let learnings = session.takeCorrectionLearnings()
        try expect(learnings.contains { $0.raw == "celue" && $0.corrected == "celve" },
                   "上屏确认应产生本机习惯计数事件")
    },

    TestCase(name: "native_engine_celue_maps_to_celve") {
        let engine = DurnNativeEngine()
        try expect(engine.isAvailable, "真实 DDB 必须可用于端到端断言")
        let session = InputSession(chineseEngine: engine)
        let output = typeKeys(session, "celue")
        try expect(output.candidates.contains { $0.content.primary == "策略" },
                   "真实词库里 celve→策略，celue 必须能修正命中")
    },

    TestCase(name: "session_bonded_phrase_appears_on_next_input") {
        let engine = MappingEngine([
            "dianji": ["点击"], "tiao": ["调"], "quan": ["权"]
        ])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        for reading in ["dianji", "tiao", "quan"] {
            _ = typeKeys(session, reading)
            _ = session.handle(KeyInput(key: "space"))
        }
        try expect(session.continuousInput.bonds["dianjitiaoquan|点击调权"] != nil,
                   "点击 + 调 + 权 形成新词")
        let next = typeKeys(session, "dianji")
        try expect(next.candidates.contains { $0.content.primary == "点击调权" },
                   "下次输入 dianji 应按习惯优先展示已学新词")
    },

    TestCase(name: "session_bonded_phrase_from_multi_char_words") {
        // 词 + 词组配：阅粒(yueli) + 读伴(duban) 必须粘成「阅粒读伴」，
        // 并在下次整串输入 yueliduban 时作为习惯词排到第一。
        let engine = MappingEngine(["yueli": ["阅粒"], "duban": ["读伴"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        _ = typeKeys(session, "yueliduban")
        guard let first = session.allCandidates.first(where: { $0.content.primary == "阅粒" }) else {
            try expect(false, "回退链必须给出「阅粒」")
            return
        }
        let partial = session.commit(first)
        try expectEqual(partial.committedText, "阅粒")
        try expectEqual(partial.composition, "duban")
        guard let second = session.candidates.first(where: { $0.content.primary == "读伴" }) else {
            try expect(false, "残余 duban 必须出「读伴」")
            return
        }
        _ = session.commit(second)
        let record = session.continuousInput.bonds["yueliduban|阅粒读伴"]
        try expect(record != nil, "阅粒 + 读伴 应粘成阅粒读伴")
        try expectEqual(record?.confirmations, 1, "同一次组配不能重复确认")

        // 重复一遍 → 第二次确认，不能拼出「阅粒读伴阅粒读伴」之类的重复词。
        _ = typeKeys(session, "yueliduban")
        if let again = session.allCandidates.first(where: { $0.content.primary == "阅粒" }) {
            _ = session.commit(again)
        }
        if let again = session.candidates.first(where: { $0.content.primary == "读伴" }) {
            _ = session.commit(again)
        }
        try expectEqual(session.continuousInput.bonds["yueliduban|阅粒读伴"]?.confirmations, 2,
                        "重复组配应累计确认次数")
        try expect(session.continuousInput.bonds.values.contains {
            $0.word.contains("阅粒读伴阅粒读伴")
        } == false, "不能拼出重复词")

        let output = typeKeys(session, "yueliduban")
        try expectEqual(output.candidates.first?.content.primary, "阅粒读伴",
                        "已学新词必须排在整串输入的第一位")
    },

    TestCase(name: "session_skip_records_negative_feedback") {
        let engine = MappingEngine(["abc": ["甲", "乙"]])
        let session = InputSession(chineseEngine: engine)
        _ = typeKeys(session, "abc")
        guard session.candidates.count >= 2 else {
            try expect(false, "stub engine must return two candidates")
            return
        }
        _ = session.commit(session.candidates[1])
        try expect(session.selectionPolicy.boost(input: "abc", word: "甲") < 0,
                   "跳过首位候选必须记为负反馈")
    },

    TestCase(name: "menu_exposes_input_habit_toggles") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        // 开关类配置只在偏好设置里改；菜单只保留导航与独立窗口。
        try expect(find("输入习惯…", in: menu.items) != nil, "输入习惯必须直达偏好设置")
        try expect(find("拼音习惯纠错", in: menu.items) == nil, "纠错开关不应再出现在菜单")
        try expect(find("连续输入自动组词", in: menu.items) == nil, "粘接开关不应再出现在菜单")
        try expect(find("查看学习习惯模型…", in: menu.items) != nil, "本机模型文件入口必须存在")
    },

    TestCase(name: "legacy_settings_keep_new_switches_enabled") {
        let legacy = """
        {"schemaVersion":1,"pageSize":6,"fuzzyMatchEnabled":false}
        """
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: Data(legacy.utf8))
        try expectEqual(decoded.fuzzyMatchEnabled, false)
        try expectEqual(decoded.pinyinCorrectionEnabled, true)
        try expectEqual(decoded.continuousBondingEnabled, true)
    },

    // MARK: 2026-11-28 用户实机反馈：he / zi / disan 第一位必须是词库词

    /// 用户本机 continuous-input.json 里真实存在的脏习惯词：
    /// hezi|和子、zizi|字子、disanlieliecong|第三类列从。
    /// 它们只是把输入串当前缀，绝不能因为「学过一次」就顶到第一列首位。
    TestCase(name: "junk_habit_extension_never_outranks_exact_word") {
        let now = Date().timeIntervalSinceReferenceDate
        let model = ContinuousInputModel(bonds: [
            "hezi|和子": BondRecord(word: "和子", reading: "hezi", confirmations: 1,
                                    score: 0.9, lastUpdated: now),
            "zizi|字子": BondRecord(word: "字子", reading: "zizi", confirmations: 1,
                                    score: 0.9, lastUpdated: now),
            "disanlieliecong|第三类列从": BondRecord(
                word: "第三类列从", reading: "disanlieliecong",
                confirmations: 1, score: 0.9, lastUpdated: now)
        ])
        let engine = MappingEngine([
            "he": ["和", "何", "合"],
            "zi": ["子", "自", "字"],
            "disan": ["第三"]
        ])
        let session = InputSession(chineseEngine: engine, continuousInput: model)

        _ = typeKeys(session, "he")
        try expectEqual(session.candidates.first?.content.primary, "和",
                        "he 的第一位必须是 和，不能是习惯扩展词 和子")
        let heCommitted = session.handle(KeyInput(key: "1"))
        try expectEqual(heCommitted.committedText, "和", "he + 1 必须上屏 和")

        _ = typeKeys(session, "zi")
        try expectEqual(session.candidates.first?.content.primary, "子",
                        "zi 的第一位必须是 子，不能是习惯扩展词 字子")
        let ziCommitted = session.handle(KeyInput(key: "1"))
        try expectEqual(ziCommitted.committedText, "子", "zi + 1 必须上屏 子")

        _ = typeKeys(session, "disan")
        try expectEqual(session.candidates.first?.content.primary, "第三",
                        "disan 的第一位必须是 第三，不能是习惯扩展词 第三类列从")
        let disanCommitted = session.handle(KeyInput(key: "1"))
        try expectEqual(disanCommitted.committedText, "第三", "disan + 1 必须上屏 第三")
    }
])
