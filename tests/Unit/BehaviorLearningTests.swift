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
                // 同分候选按稳定 key 排序会改变固定词表的顺序；测试夹具用递减分数
                // 明确表达「这是引擎原始顺序」，避免与真实同分兜底混淆。
                match: CandidateMatch(
                    strategy: .exact, trigger: request.input,
                    score: max(0.5, 0.95 - Double(index) * 0.01)),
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

    // MARK: 拼音正字法等价（条件 ü / 零声母 / 韵母缩写）

    TestCase(name: "orthography_contextual_umlaut_maps_jqx_to_standard") {
        let enabled: Set<String> = ["umlaut-context"]
        for (typed, standard) in [("jv", "ju"), ("qv", "qu"), ("xv", "xu"), ("yv", "yu"),
                                  ("jve", "jue"), ("xve", "xue"), ("yve", "yue"),
                                  ("jvan", "juan"), ("yvan", "yuan"), ("xvn", "xun")] {
            let hits = PinyinOrthography.variants(for: typed, enabled: enabled)
            try expect(hits.contains { $0.standard == standard && $0.kind == .contextual },
                       "\(typed) must map to standard \(standard)")
        }
        // n/l 后的 u 是普通 u，不能碰：lu「路」≠ lü「绿」。
        try expect(PinyinOrthography.variants(for: "lu", enabled: enabled).isEmpty,
                   "n/l + u must not be treated as contextual umlaut")
    },

    TestCase(name: "orthography_zero_initial_expands_bare_finals") {
        let enabled: Set<String> = ["zero-initial"]
        for (typed, standard) in [("ve", "yue"), ("van", "yuan"), ("vn", "yun"),
                                  ("iu", "you"), ("uei", "wei"), ("uen", "wen"),
                                  ("in", "yin"), ("ie", "ye"), ("uo", "wo")] {
            let hits = PinyinOrthography.variants(for: typed, enabled: enabled)
            try expect(hits.contains { $0.standard == standard && $0.kind == .zeroInitial },
                       "\(typed) must expand to standard \(standard)")
        }
        // 零声母只在音节起点生效，不能把 liu 的 iu 改成 you。
        try expect(!PinyinOrthography.variants(for: "liu", enabled: enabled)
            .contains { $0.standard == "lyou" || $0.standard == "you" },
                   "zero-initial must not rewrite medial iu inside a syllable")
    },

    TestCase(name: "orthography_contraction_expands_iou_uei_uen") {
        let enabled: Set<String> = ["contraction"]
        for (typed, standard) in [("liou", "liu"), ("jiou", "jiu"), ("guei", "gui"),
                                  ("huei", "hui"), ("luen", "lun"), ("guen", "gun")] {
            let hits = PinyinOrthography.variants(for: typed, enabled: enabled)
            try expect(hits.contains { $0.standard == standard && $0.kind == .contraction },
                       "\(typed) must contract to \(standard)")
        }
        try expect(PinyinOrthography.variants(for: "liu", enabled: enabled).isEmpty,
                   "already-contracted spelling must not generate a variant")
    },

    TestCase(name: "orthography_are_equivalent_uses_phonemic_key") {
        for (lhs, rhs) in [("celue", "celve"), ("lve", "lue"), ("jv", "ju"),
                           ("liou", "liu"), ("guei", "gui"), ("luen", "lun"),
                           ("ve", "yue"), ("van", "yuan"), ("you", "iou"),
                           ("jun", "jvn"), ("yi", "i"), ("wu", "u")] {
            try expect(PinyinOrthography.areEquivalent(lhs, rhs),
                       "\(lhs) and \(rhs) are the same phoneme, two spellings")
        }
        try expect(!PinyinOrthography.areEquivalent("celue", "celue"),
                   "identical strings are not an equivalence variant")
    },

    TestCase(name: "orthography_preserves_phonetic_distinctions") {
        for (left, right, reason) in PinyinOrthography.phoneticDistinctions {
            try expect(!PinyinOrthography.areEquivalent(left, right), reason)
        }
        // 近似音交给模糊音组，不能混进等价层冒充同一个音。
        try expect(!PinyinOrthography.areEquivalent("zheng", "zhen"),
                   "retroflex pairing is fuzzy, not equivalent")
        try expect(!PinyinOrthography.areEquivalent("lan", "lang"),
                   "nasal pairing is fuzzy, not equivalent")
        try expect(!PinyinOrthography.isEquivalenceRule("fuzzy-nasal"),
                   "fuzzy rules must stay in the correction tier")
        try expect(PinyinOrthography.isEquivalenceRule("orthography-contraction"),
                   "orthography rules belong to the exact tier")
    },

    TestCase(name: "orthography_groups_independently_switchable") {
        let off = PinyinHabitCorrector.corrections(for: "liou", limit: 12, enabled: [])
        try expect(!off.contains { $0.rule == "orthography-contraction" },
                   "disabled group must not generate contraction")
        let on = PinyinHabitCorrector.corrections(for: "liou", limit: 12,
                                                  enabled: ["contraction"])
        try expect(on.contains { $0.rule == "orthography-contraction" && $0.input == "liu" },
                   "enabled group must generate liou → liu")
        let umlautOn = PinyinHabitCorrector.corrections(for: "jve", limit: 12,
                                                        enabled: ["umlaut-context"])
        try expect(umlautOn.contains { $0.rule == "orthography-contextual" && $0.input == "jue" },
                   "enabled group must generate jve → jue")
    },

    TestCase(name: "correction_rules_cover_retroflex_and_nasal") {
        let retroflex = PinyinHabitCorrector.corrections(for: "zhang", limit: 12)
        try expect(retroflex.contains { $0.rule == "retroflex-flat" && $0.input == "zang" },
                   "zh/z confusion must be generated")
        let nasal = PinyinHabitCorrector.corrections(for: "zheng", limit: 12)
        try expect(nasal.contains { $0.rule == "nasal-flat" && $0.input == "zhen" },
                   "ng/n confusion must be generated")
    },

    TestCase(name: "near_key_variants_are_last_first_same_row") {
        // 末位优先：ceshii 的 index 4 与 index 5 都有合法变体。
        // 末位 i 的左邻键 u 不能单独成音节（u 不是合法拼音），右邻键 o 可以，
        // 因此首个变体是 ceshio；若从左往右扫，会先生成靠前的 ceshui。
        let variants = PinyinHabitCorrector.nearKeyVariants(for: "ceshii", max: 8)
        try expectEqual(variants.first, "ceshio", "必须从末位往前、每个位置先左后右")
        try expect(variants.contains("ceshui"), "靠前位置的合法变体也应保留")
        try expect(variants.count <= 8, "变体数量必须有界")
        try expect(variants.allSatisfy { PinyinSyllables.isValidSequence($0) },
                   "只保留合法拼音变体：\(variants)")
        // 典型误击：p→o、s→a、b→n 都必须是同排左右邻键。
        try expectEqual(PinyinHabitCorrector.nearKeyVariants(for: "zhonggup").first,
                        "zhongguo")
        try expect(PinyinHabitCorrector.nearKeyVariants(for: "nihso").contains("nihao"),
                   "s 的左邻键 a 必须生成 nihao")
        try expectEqual(PinyinHabitCorrector.nearKeyVariants(for: "womeb").first, "women")
    },

    TestCase(name: "near_key_correction_tier_precedes_substring") {
        let nearKey = Candidate(
            candidateID: "cand_nearkey_zhongguo",
            sessionID: "test",
            type: .word,
            content: CandidateContent(primary: "中国", secondary: "zhongguo", raw: "zhongguo"),
            metadata: CandidateMetadata(
                source: "durn.native",
                tags: ["pinyin-correction", "near-key-correction"]),
            match: CandidateMatch(
                strategy: .engine, trigger: "zhonggup", score: 0.84,
                confidence: "medium", matchedTerms: ["zhongguo"]),
            ranking: CandidateRanking(priority: 76)
        )
        let substring = Candidate(
            candidateID: "cand_zhonggu",
            sessionID: "test",
            type: .word,
            content: CandidateContent(primary: "中古", secondary: "zhonggu"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .engine, trigger: "zhonggu", score: 0.9),
            ranking: CandidateRanking(priority: 80)
        )
        try expectEqual(CandidatePolicy.tier(for: nearKey, input: "zhonggup"), .nearKey)
        try expectEqual(CandidatePolicy.tier(for: substring, input: "zhonggup"), .substring)
        let ordered = CandidatePolicy.order([substring, nearKey], input: "zhonggup")
        try expectEqual(ordered.first?.content.primary, "中国",
                        "非法整串下，经过校验的近键修正必须排在 substring 之前")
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
        try expectEqual(upgraded.parameters.globalLearnScale, 0.382)
        try expectEqual(upgraded.parameters.immediateReorder, false)
    },

    TestCase(name: "global_learn_defaults_to_downgraded_prior") {
        let parameters = SelectionRankingPolicy.Parameters()
        try expectEqual(parameters.globalLearnEnabled, true)
        try expectEqual(parameters.globalLearnScale, 0.382)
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

    TestCase(name: "session_liou_shows_contracted_liu_candidate") {
        let engine = MappingEngine(["liu": ["流"], "gui": ["归"], "lun": ["论"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        let output = typeKeys(session, "liou")
        try expect(output.candidates.contains { $0.content.primary == "流" },
                   "liou 应通过韵母缩写等价命中「流」")
        try expect(output.correctionHint?.contains("liu") == true,
                   "面板应显示 liou ≡ liu 的等价提示")
    },

    TestCase(name: "session_jvece_shows_contextual_juece_candidate") {
        let engine = MappingEngine(["juece": ["决策"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        let output = typeKeys(session, "jvece")
        try expect(output.candidates.contains { $0.content.primary == "决策" },
                   "jvece 应通过条件 ü 等价命中「决策」")
    },

    TestCase(name: "session_short_zero_initial_shows_yue_candidate") {
        let engine = MappingEngine(["yue": ["月"], "yin": ["因"], "wu": ["五"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        let short = typeKeys(session, "ve")
        try expect(short.candidates.contains { $0.content.primary == "月" },
                   "2 字符 ve 必须能零声母补写成 yue 并命中「月」")
        let bareSession = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        let bare = typeKeys(bareSession, "u")
        try expect(bare.candidates.contains { $0.content.primary == "五" },
                   "单字符 u 必须能补写成 wu 并命中「五」")
    },

    TestCase(name: "candidate_commit_callback_covers_keyboard_and_panel_paths") {
        // 个人词频学习挂在 onCandidateCommitted 上，必须覆盖空格选词、数字选词
        // 与面板点击三条路径，否则同一词只有鼠标上屏才会被学习。
        let engine = MappingEngine(["nihao": ["你好", "拟好"]])
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 9),
            chineseEngine: engine
        )
        var committed: [String] = []
        session.onCandidateCommitted = { committed.append($0.content.primary) }

        _ = typeKeys(session, "nihao")
        _ = session.handle(KeyInput(key: "space"))
        try expectEqual(committed, ["你好"], "空格选词必须触发上屏回调")

        _ = typeKeys(session, "nihao")
        _ = session.handle(KeyInput(key: "2"))
        try expectEqual(committed, ["你好", "拟好"], "数字选词必须触发上屏回调")

        _ = typeKeys(session, "nihao")
        guard let candidate = session.candidates.first(where: {
            $0.content.primary == "你好"
        }) else {
            try expect(false, "面板点击路径需要候选")
            return
        }
        _ = session.commit(candidate)
        try expectEqual(committed, ["你好", "拟好", "你好"], "面板点击必须触发上屏回调")
    },

    TestCase(name: "implicit_retraction_demotes_deleted_candidate") {
        // 隐式负反馈的会话效果：删掉刚上屏的「未」后重新输入，它应被有界后移，
        // 让同音候选「为」接手首位。降权幅度受 maxDemotion 约束，不会乱序。
        let engine = MappingEngine(["wei": ["未", "为", "位"]])
        let session = InputSession(chineseEngine: engine)
        _ = typeKeys(session, "wei")
        try expectEqual(session.candidates.first?.content.primary, "未",
                        "无反馈时应保持引擎原始顺序")
        _ = session.handle(KeyInput(key: "escape"))
        session.recordRetraction(input: "wei", word: "未")
        _ = typeKeys(session, "wei")
        let words = session.candidates.map(\.content.primary)
        try expectEqual(words.first, "为", "被删除的词应让出首位：\(words)")
        try expectEqual(words.firstIndex(of: "未"), 2, "负反馈最多后移 maxDemotion=2 位：\(words)")
    },

    TestCase(name: "escape_abandon_requires_navigation_without_commit") {
        let engine = MappingEngine(["abc": ["甲", "乙", "丙"]])
        let session = InputSession(chineseEngine: engine)
        _ = typeKeys(session, "abc")
        // 直接 Esc 只是取消本轮输入，没有「不想要首选词」的语义。
        _ = session.handle(KeyInput(key: "escape"))
        let key = SelectionRankingPolicy.key(input: "abc", word: "甲")
        try expect(session.selectionPolicy.records[key] == nil,
                   "未移动就 Esc 不得惩罚首选词")

        // 移动过候选但最终没有上屏，才记一次 abandon。
        _ = typeKeys(session, "abc")
        _ = session.handle(KeyInput(key: "down"))
        _ = session.handle(KeyInput(key: "escape"))
        let score = session.selectionPolicy.records[key]?.score ?? 0
        try expect(score < 0, "移动后放弃本轮组合应弱化首选词：\(score)")

        // 鼠标 / 数字键直接选中不是「移动经过」，不产生 abandon。
        let clicked = InputSession(chineseEngine: engine)
        _ = typeKeys(clicked, "abc")
        _ = clicked.select(at: 1)
        _ = clicked.handle(KeyInput(key: "escape"))
        try expect(clicked.selectionPolicy.records[key] == nil,
                   "点击选中后 Esc 不得惩罚首选词")
    },

    TestCase(name: "single_char_learning_overcomes_legacy_maxrank_bias") {
        // 线上数据：wei|未 maxRank=10、wei|为 maxRank=3，两者 score 都已封顶 8。
        // 旧的 maxRank 位置加成让「未」永久领先，之后无论选多少次「为」都排不到第一。
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-wei-freq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = DurnNativeEngine(
            userFrequencyURL: directory.appendingPathComponent("freq.tsv"))
        let now = Date().timeIntervalSinceReferenceDate
        let policy = SelectionRankingPolicy(records: [
            "wei|未": SelectionRankingPolicy.Record(
                score: 8, hits: 48, lastUpdated: now - 60, maxRank: 10),
            "wei|为": SelectionRankingPolicy.Record(
                score: 8, hits: 46, lastUpdated: now - 600, maxRank: 3),
        ])
        let session = InputSession(chineseEngine: engine, selectionPolicy: policy)

        _ = typeKeys(session, "wei")
        try expectEqual(session.candidates.first?.content.primary, "未",
                        "初始按最近确认时间排序，未应领先："
                        + "all=\(session.allCandidates.map(\.content.primary))")

        guard let wei = session.allCandidates.first(where: { $0.content.primary == "为" }) else {
            try expect(false, "wei 候选中必须包含「为」")
            return
        }
        _ = session.commit(wei)
        _ = typeKeys(session, "wei")
        try expectEqual(session.candidates.first?.content.primary, "为",
                        "再选一次「为」后，最近确认应让它排到第一")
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
        // 只有用户实际移动经过首位、再选择后面的候选才算「跳过」。
        _ = session.handle(KeyInput(key: "down"))
        _ = session.commit(session.candidates[session.selectedIndex])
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

    // MARK: 排序正确性回归

    TestCase(name: "abbreviation_prefix_is_extended_not_exact") {
        func candidate(tags: [String]) -> Candidate {
            Candidate(
                candidateID: "cand_abbrev_\(tags.joined(separator: "_"))",
                sessionID: "test",
                type: .word,
                content: CandidateContent(primary: "启椟测试", secondary: "qiduceshi"),
                metadata: CandidateMetadata(source: "durn.native", tags: tags),
                match: CandidateMatch(
                    strategy: .abbreviation, trigger: "qdc", score: 0.9),
                ranking: CandidateRanking()
            )
        }
        // 精确缩写（trigger == input）仍与完全匹配同层。
        try expectEqual(
            CandidatePolicy.tier(for: candidate(tags: ["abbreviation-exact"]), input: "qdc"),
            .exact)
        // 只是「输入是缩写的前缀」时不能再拿到 exact 待遇。
        try expectEqual(
            CandidatePolicy.tier(for: candidate(tags: ["abbreviation-prefix"]), input: "qdc"),
            .extended)
        // 第三方 Provider 没有标签时保持旧语义，避免兼容回退。
        try expectEqual(CandidatePolicy.tier(for: candidate(tags: []), input: "qdc"), .exact)

        // 引擎侧必须真的把「输入是缩写前缀」标出来，否则上面的策略分支不会生效。
        let pinyin = PinyinEngine()
        let request = MatchRequest(sessionID: "abbrev-test", input: "jg", mode: .chinese)
        guard let prefixCandidate = pinyin.candidates(for: request, limit: 20).first(where: {
            $0.match.strategy == .abbreviation
        }) else {
            try expect(false, "PinyinEngine 应召回 jg 的缩写前缀候选")
            return
        }
        try expect(prefixCandidate.metadata.tags.contains("abbreviation-prefix"),
                   "缩写前缀候选必须带 abbreviation-prefix 标签")
        try expectEqual(
            CandidatePolicy.tier(for: prefixCandidate, input: "jg"), .extended)
    },

    TestCase(name: "raw_fallback_never_enters_clicked_layer") {
        let raw = Candidate(
            candidateID: "cand_raw_pinyin",
            sessionID: "test",
            type: .text,
            content: CandidateContent(primary: "nihao", secondary: "nihao"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .exact, trigger: "nihao", score: 0.35),
            ranking: CandidateRanking()
        )
        try expect(CandidatePolicy.isRawFallback(raw, input: "nihao"),
                   "durn.native 拼音原样位必须识别为 rawFallback")
        try expectEqual(
            CandidatePolicy.tier(
                for: raw, input: "nihao", selectionBoost: 1.0, promoted: true),
            .rawFallback,
            "原样拼音兜底被选过一次也不能进入 clicked 层")
        let chinese = Candidate(
            candidateID: "cand_nihao",
            sessionID: "test",
            type: .word,
            content: CandidateContent(primary: "你好", secondary: "nihao"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .exact, trigger: "nihao", score: 0.96),
            ranking: CandidateRanking(staticFrequency: 9_000_000)
        )
        let ordered = CandidatePolicy.order(
            [raw, chinese], input: "nihao",
            boosts: [raw.candidateID: 1.0], promotedIDs: [raw.candidateID])
        try expectEqual(ordered.first?.content.primary, "你好",
                        "原样兜底不得因一次选择长期压住中文词")
    },

    TestCase(name: "negative_feedback_does_not_cross_input_strings") {
        let now = Date()
        var negative = SelectionRankingPolicy()
        negative.record(.skip, input: "niha", word: "你好", rank: 0, now: now)
        try expectEqual(
            negative.boost(input: "nihao", word: "你好", reading: "nihao", now: now),
            0, "负反馈不得从 niha 继承到 nihao")
        var positive = SelectionRankingPolicy()
        positive.record(.commit, input: "niha", word: "你好", rank: 0, now: now)
        try expect(
            positive.boost(input: "nihao", word: "你好", reading: "nihao", now: now) > 0,
            "正向同音泛化必须继续生效")
    },

    TestCase(name: "homophone_generalization_tie_is_deterministic") {
        let base = Date(timeIntervalSinceReferenceDate: 1_000)
        var policy = SelectionRankingPolicy()
        policy.record(.select, input: "abcd", word: "甲", rank: 0, now: base)
        policy.record(
            .select, input: "abce", word: "甲", rank: 0,
            now: base.addingTimeInterval(60))
        // 同绝对值时应按 lastUpdated / key 稳定选择，不能受 Dictionary 遍历顺序影响。
        let values = Set((0..<32).map { _ in
            policy.boost(input: "abcf", word: "甲", reading: "abcf",
                         now: base.addingTimeInterval(120))
        })
        try expectEqual(values.count, 1, "同分泛化结果必须确定：\(values)")
    },

    TestCase(name: "negatively_learned_habit_word_leaves_personal_layer") {
        let now = Date()
        let stamp = now.timeIntervalSinceReferenceDate
        let model = ContinuousInputModel(bonds: [
            "hezi|和子": BondRecord(
                word: "和子", reading: "hezi", confirmations: 2,
                score: 0.9, lastUpdated: stamp)
        ])
        let engine = MappingEngine(["hezi": ["合子"]])
        var policy = SelectionRankingPolicy()
        policy.record(.skip, input: "hezi", word: "和子", rank: 0, now: now)
        policy.record(.skip, input: "hezi", word: "和子", rank: 0, now: now)
        try expect(policy.isDemoted(input: "hezi", word: "和子", now: now),
                   "两次 skip 后习惯词应被标记为 demoted")
        let session = InputSession(
            chineseEngine: engine, selectionPolicy: policy, continuousInput: model)
        let output = typeKeys(session, "hezi")
        let words = output.candidates.map(\.content.primary)
        try expectEqual(words.first, "合子",
                        "负反馈后错误习惯词必须让出个人层：\(words)")
        try expect(words.contains("和子"), "习惯词仍应保留召回：\(words)")
    },

    TestCase(name: "strong_repeat_commit_demotes_wrong_habit_word") {
        let now = Date()
        let stamp = now.timeIntervalSinceReferenceDate
        let model = ContinuousInputModel(bonds: [
            "hezi|和子": BondRecord(
                word: "和子", reading: "hezi", confirmations: 2,
                score: 0.9, lastUpdated: stamp)
        ])
        let engine = MappingEngine(["hezi": ["合子"]])
        var policy = SelectionRankingPolicy()
        // 用户连续三次上屏正确词，即使没有显式否定习惯词，也应让出个人层。
        for _ in 0..<3 {
            policy.record(.commit, input: "hezi", word: "合子", rank: 0, now: now)
        }
        let session = InputSession(
            chineseEngine: engine, selectionPolicy: policy, continuousInput: model)
        let words = typeKeys(session, "hezi").candidates.map(\.content.primary)
        try expectEqual(words.first, "合子",
                        "强重复上屏后错误习惯词必须降层：\(words)")
    },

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
