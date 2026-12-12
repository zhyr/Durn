import Foundation
import DurnProtocol
import DurnCore
import DurnEngines
import DurnSession

/// 2026-11-26 功能对齐全量回归（K-025）。
/// 上一轮 `698b0da` 引入了固定候选窗、中英混输、模糊音分组、个性化调频、
/// 学单词模式与 Shift 大写，但没有附带任何单测；本 suite 把这些行为钉死，
/// 并同时覆盖本轮修复的「混输兜底位抢排序 / Shift+D 冲突 / 长度口径」三处回归。
let featureParitySuite = TestSuite(name: "FeatureParity", cases: [

    TestCase(name: "panel_defaults_to_fixed_bottom_center_with_123px_inset") {
        let settings = DurnSettings.default
        try expectEqual(settings.panelAnchor, .bottomCenter, "候选窗默认必须固定在屏幕中间底部")
        try expectEqual(settings.panelBottomInset, 123, "底部边距默认 123px")
        try expect(settings.panelAnchor.explanatoryText.contains("不随光标"),
                   "固定锚点的说明必须明确不跟随光标 / 扩展容器")
    },

    TestCase(name: "mixed_input_recognizes_english_tokens_but_not_valid_pinyin") {
        try expect(MixedInputDetector.shouldOfferRawCandidate(raw: "upan", query: "upan"),
                   "upan 不是合法拼音序列，应识别为中英混输")
        try expect(MixedInputDetector.shouldOfferRawCandidate(raw: "prompt", query: "prompt"),
                   "prompt 应识别为中英混输")
        try expect(MixedInputDetector.shouldOfferRawCandidate(raw: "U盘", query: "upan"),
                   "含大写字母的组合串一律按混输处理")
        try expect(!MixedInputDetector.shouldOfferRawCandidate(raw: "nihao", query: "nihao"),
                   "合法拼音串不得追加 ASCII 兜底位")
        try expect(!MixedInputDetector.shouldOfferRawCandidate(raw: "yiyi", query: "yiyi"),
                   "yiyi 是合法拼音，不能当成英文词")
    },

    TestCase(name: "mixed_raw_candidate_is_low_priority_fallback") {
        let fallback = MixedInputDetector.candidate(raw: "abc", query: "abc", sessionID: "s1")
        try expect(fallback.metadata.tags.contains("raw-fallback"), "兜底位必须可识别")
        try expect(fallback.match.score <= 0.35, "兜底位分数必须低于真实词库候选")
        let real = EnglishEngine.defaultWords.contains("hello")
            ? EnglishEngine().candidates(for: MatchRequest(sessionID: "s1", input: "hel", mode: .english), limit: 1).first
            : nil
        if let real = real {
            try expect(RankingEngine().score(fallback) < RankingEngine().score(real),
                       "兜底位排序分必须低于英文补全候选")
        }
    },

    TestCase(name: "english_mode_completion_is_not_overshadowed_by_mixed_fallback") {
        let session = InputSession()
        session.setMode(.english)
        for character in "hel" { _ = session.handle(KeyInput(key: String(character))) }
        try expectEqual(session.candidates.first?.content.primary, "hello",
                        "英文模式下 hello 必须排在 hel 原样位之前")
        try expect(!session.candidates.contains { $0.metadata.source == "durn.mixed" },
                   "英文模式不应注入中英混输兜底位")
    },

    TestCase(name: "shift_letter_commits_uppercase_when_composition_is_empty") {
        let session = InputSession()
        let output = session.handle(KeyInput(key: "d", modifiers: [.shift]))
        try expectEqual(output.committedText, "D", "组合为空时 Shift+D 直接上屏大写 D")
        try expectEqual(session.composition, "", "直接上屏不得留下组合串")
    },

    TestCase(name: "shift_letter_is_temp_english_even_while_composing") {
        // Shift+字母 在主流输入法里只有一个语义：临时英文大写。
        // 组合中也不能被右侧扩展列的「Shift+D」别名抢走。
        let session = InputSession()
        for character in "ni" { _ = session.handle(KeyInput(key: String(character))) }
        try expect(!session.relatedCandidates.isEmpty, "ni 应产生右侧相关候选")
        let output = session.handle(KeyInput(key: "d", modifiers: [.shift]))
        try expectEqual(output.focus, .list, "Shift+D 不能把焦点移进第二列")
        try expectEqual(session.composition, "nid", "大写字母按小写归一后进入查询串")
        try expectEqual(session.rawComposition, "niD", "展示串必须保留用户敲出的大写")
        // 组合为空时仍是直接上屏大写字母。
        let idle = InputSession()
        try expectEqual(idle.handle(KeyInput(key: "d", modifiers: [.shift])).committedText, "D")
    },

    TestCase(name: "personal_frequency_table_contains_requested_phrases") {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("assets/personal-frequency.tsv")
        let text = try String(contentsOf: url, encoding: .utf8)
        let entries = PersonalFrequency.parse(text)
        let byReading = Dictionary(entries.map { ($0.reading, $0.word) }) { lhs, _ in lhs }
        try expectEqual(byReading["yiyi"], "意义", "yiyi 必须有「意义」")
        try expectEqual(byReading["haxitaige"], "哈希泰格", "haxitaige 必须有「哈希泰格」")
        try expectEqual(byReading["yueli"], "阅粒", "yueli 必须有「阅粒」")
        try expectEqual(byReading["upan"], "U盘", "upan 必须有「U盘」")
        try expectEqual(byReading["celve"], "策略", "celve 必须有「策略」")
    },

    TestCase(name: "fuzzy_pinyin_groups_are_independently_switchable") {
        try expectEqual(FuzzyPinyinRules.groups.count, 13, "模糊音应覆盖 13 组（含 3 组正字法等价）")
        try expectEqual(FuzzyPinyinRules.defaultEnabledIDs, DurnFuzzyPinyin.defaultEnabledRules)
        try expectEqual(FuzzyPinyinRules.resolved(nil), FuzzyPinyinRules.defaultEnabledIDs)
        try expect(FuzzyPinyinRules.resolved([]).isEmpty, "空集合必须关闭全部模糊音")
        try expectEqual(FuzzyPinyinRules.resolved(["initial-nl"]), ["initial-nl"])
        let enabled = FuzzyPinyinRules.variants(for: "nan", enabled: ["initial-nl"])
        try expect(enabled.contains { $0.0 == "lan" }, "n/l 模糊应生成 lan")
        try expect(FuzzyPinyinRules.variants(for: "nan", enabled: []).isEmpty,
                   "关闭组后不得再生成模糊音变体")
        try expect(FuzzyPinyinRules.variants(for: "lv", enabled: ["umlaut"]).contains { $0.0 == "lu" },
                   "ü/v/u 组必须双向生效")
    },

    TestCase(name: "english_glossary_returns_word_meaning_and_example") {
        let glossary = EnglishGlossary()
        let gloss = glossary.gloss(for: "修复")
        try expectEqual(gloss?.primary, "repair", "学单词模式必须显示对应英文单词")
        try expect(!(gloss?.examples.isEmpty ?? true), "学单词模式必须显示例句")
        try expectEqual(glossary.gloss(for: "意义")?.primary.isEmpty, false,
                        "「意义」也应命中本地释义")
        let ascii = glossary.gloss(for: "prompt")
        try expectEqual(ascii?.primary, "prompt", "未收录 ASCII 串应合成可读英文词条")
        try expect(!(ascii?.examples.isEmpty ?? true), "ASCII 词条也要给例句")
    },

    TestCase(name: "composition_length_limits_share_one_constant") {
        let shared = ContinuousInputParameters.sharedMaxInputLength
        try expectEqual(shared, 128, "统一上限应为 128（与 DURN_MAX_READING 一致）")
        try expectEqual(ContinuousInputParameters().maxCompositionLength, shared)
        try expectEqual(ContinuousInputParameters().maxSuggestionInputLength, shared)
        try expectEqual(InputSession().configuration.maxCompositionLength, shared)
        // 旧实现：音节切分 <= 96、纠错 <= 96、typo <= 16、音节级模糊音 <= 64。
        // 100 字符的合法拼音串在这些模块里会静默失效，与「连续输入长度扩大」不自洽。
        let long = String(repeating: "zhang", count: 20)
        try expectEqual(long.count, 100)
        try expect(PinyinSyllables.segmentation(long) != nil, "100 字符合法拼音串必须仍能切分")
        let corrections = PinyinHabitCorrector.corrections(for: long, limit: 4, enabled: ["nasal"])
        try expect(!corrections.isEmpty, "100 字符输入时拼音纠错不得静默失效")
    },

    TestCase(name: "selection_ranking_parameters_match_product_proposal") {
        let p = SelectionRankingPolicy.Parameters()
        try expectEqual(p.selectWeight, 0.5, "单击选中权重")
        try expectEqual(p.commitWeight, 2.0, "上屏权重")
        try expectEqual(p.relatedCommitWeight, 1.6, "右侧相关候选上屏权重")
        try expectEqual(p.retractWeight, -0.3, "隐式纠正（删除/改选）权重，弱于 skip")
        try expectEqual(p.maxScore, 8.0, "S 上限")
        try expectEqual(p.halfLifeDays, 30.0, "30 天半衰")
        try expectEqual(p.minHitsForPermanentBoost, 2, "hits >= 2 才完整提权")
        try expectEqual(p.boostCoefficient, 0.08, "终分系数")
        try expectEqual(p.rankInformationCoefficient, 0.25, "rank 信息量系数")
        try expectEqual(p.maxPromotion, 3, "单次最多前移 3 位")
        try expect(!p.immediateReorder, "本轮列表不得原地跳动")
        try expect(p.globalLearnEnabled, "C++ 全局 learn 保留但降级")
        try expectEqual(p.globalLearnScale, 0.382, "全局 learn 缩放")
    },
])
