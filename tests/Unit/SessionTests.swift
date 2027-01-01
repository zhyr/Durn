import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

private func typeText(_ session: InputSession, _ text: String) -> SessionOutput {
    var last = SessionOutput.ignored
    for character in text {
        last = session.handle(KeyInput(key: String(character)))
    }
    return last
}

/// 精确读音 → 词映射：用于验证回退链在指定前缀层命中指定词条。
private final class ExactMappingEngine: InputEngine {
    let identifier = "test.exact-mapping"
    let isAvailable = true
    var statusMessage: String { "exact mapping test engine" }
    private let table: [String: [String]]
    private(set) var requests: [(input: String, limit: Int)] = []
    init(_ table: [String: [String]]) { self.table = table }
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        requests.append((request.input, limit))
        guard let words = table[request.input.lowercased()] else { return [] }
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_exact_\(request.input)_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: request.input),
                metadata: CandidateMetadata(source: "test.exact-mapping", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: request.input, score: 0.95),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }
    func reset() {}
}

/// 拓展词排前、完整同音词排后的引擎：验证会话层强制「读音完全匹配优先」。
private final class ExtensionFirstEngine: InputEngine {
    let identifier = "test.extension-first"
    let isAvailable = true
    var statusMessage: String { "extension first test engine" }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard request.input.lowercased() == "shifou" else { return [] }
        return [
            Candidate(
                candidateID: "cand_ext_authorize",
                sessionID: request.sessionID,
                type: .phrase,
                content: CandidateContent(primary: "是否授权", secondary: "shifoushouquan"),
                metadata: CandidateMetadata(source: "test.extension-first", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .prefix, trigger: request.input, score: 1.0),
                ranking: CandidateRanking(priority: 95, personalWeight: 1, usageWeight: 1)
            ),
            Candidate(
                candidateID: "cand_exact_shifou",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: "是否", secondary: "shifou"),
                metadata: CandidateMetadata(source: "test.extension-first", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: request.input, score: 0.85),
                ranking: CandidateRanking(priority: 70)
            )
        ].prefix(limit).map { $0 }
    }

    func reset() {}
}

/// 混合完整匹配与短读音候选，用于验证学习反馈不会破坏匹配层级。
private final class RankingFixtureEngine: InputEngine {
    let identifier = "test.ranking-fixture"
    let isAvailable = true
    var statusMessage: String { "ranking fixture engine" }
    private let input: String
    private let entries: [(word: String, reading: String, score: Double)]

    init(input: String, entries: [(word: String, reading: String, score: Double)]) {
        self.input = input
        self.entries = entries
    }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard request.input.lowercased() == input else { return [] }
        return entries.prefix(limit).enumerated().map { index, entry in
            Candidate(
                candidateID: "cand_ranking_\(index)_\(entry.word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: entry.word, secondary: entry.reading),
                metadata: CandidateMetadata(source: "test.ranking-fixture", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: entry.reading, score: entry.score),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

private struct FixedDictionaryLookup: DictionaryLookup {
    let records: [DictionaryRecord]

    func lookupDictionary(input: String, limit: Int) -> [DictionaryRecord] {
        records.filter {
            $0.reading.hasPrefix(input) || $0.abbreviation?.hasPrefix(input) == true
        }.prefix(limit).map { $0 }
    }
}

private func asyncCandidate(sessionID: String, primary: String) -> Candidate {
    Candidate(
        candidateID: "cand_async_" + primary,
        sessionID: sessionID,
        type: .text,
        content: CandidateContent(primary: primary),
        metadata: CandidateMetadata(source: "async"),
        match: CandidateMatch(strategy: .prefix, trigger: "ni", score: 0.5),
        actions: [.insertTextDefault],
        ranking: CandidateRanking()
    )
}

/// 每个字母一个拼音音节、固定一个汉字：用于精确控制连续上屏累计的汉字数。
private final class PrefixChainEngine: InputEngine {
    let identifier = "test.prefix-chain"
    let isAvailable = true
    var statusMessage: String { "prefix chain test engine" }
    private let syllables = ["a", "b", "c", "d", "e", "f", "g", "h"]
    private let words = ["阿", "波", "次", "的", "饿", "佛", "哥", "喝"]

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        let input = request.input.lowercased()
        guard let index = syllables.firstIndex(where: { input.hasPrefix($0) }) else { return [] }
        return [Candidate(
            candidateID: "cand_chain_\(words[index])_\(input)",
            sessionID: request.sessionID,
            type: .word,
            content: CandidateContent(primary: words[index], secondary: syllables[index]),
            metadata: CandidateMetadata(source: "test.prefix-chain", languages: ["zh-CN"]),
            match: CandidateMatch(strategy: .exact, trigger: syllables[index], score: 0.95),
            ranking: CandidateRanking(priority: 50)
        )]
    }

    func reset() {}
}

private func hanziCount(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { count, scalar in
        let value = scalar.value
        let isHanzi = (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
        return count + (isHanzi ? 1 : 0)
    }
}

/// 回退链弱匹配测试引擎：在某个前缀层返回「组合句 / 模糊纠错」，
/// 真正的词只出现在更短的层，用于验证回退链只接受真词。
private final class WeakBackoffEngine: InputEngine {
    let identifier = "test.weak-backoff"
    let isAvailable = true
    var statusMessage: String { "weak backoff test engine" }

    private func make(
        _ word: String, reading: String, strategy: MatchStrategy, tags: [String], score: Double
    ) -> Candidate {
        Candidate(
            candidateID: "cand_weak_\(reading)_\(word)",
            sessionID: "test",
            type: .phrase,
            content: CandidateContent(primary: word, secondary: reading),
            metadata: CandidateMetadata(source: "durn.native", tags: tags, languages: ["zh-CN"]),
            match: CandidateMatch(strategy: strategy, trigger: reading, score: score),
            ranking: CandidateRanking(priority: 60)
        )
    }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        switch request.input.lowercased() {
        case "yueliduba":
            return [
                make("阅粒独霸", reading: "yueliduba", strategy: .engine,
                     tags: ["dp-composition"], score: 0.8),
                make("阅粒毒吧", reading: "yueliduba", strategy: .fuzzy, tags: [], score: 0.48),
            ].prefix(limit).map { $0 }
        case "yueli":
            return [make("阅粒", reading: "yueli", strategy: .exact, tags: [], score: 0.9)]
        case "yue":
            return [make("阅", reading: "yue", strategy: .exact, tags: [], score: 0.9)]
        default:
            return []
        }
    }

    func reset() {}
}

private struct FixedPhraseLookup: PhraseLookup {
    let records: [PhraseRecord]
    func lookupPhrases(input: String, limit: Int) -> [PhraseRecord] {
        records.filter { $0.triggerCode?.lowercased().hasPrefix(input.lowercased()) == true }
            .prefix(limit).map { $0 }
    }
}

private struct FixedPromptLookup: PromptLookup {
    let records: [PromptRecord]
    func lookupPrompts(input: String, limit: Int) -> [PromptRecord] {
        Array(records.prefix(limit))
    }
}

let sessionSuite = TestSuite(name: "Session", cases: [
    TestCase(name: "full_pinyin_composition_and_space_commit") {
        let session = InputSession()
        let typed = typeText(session, "nihao")
        try expectEqual(typed.composition, "nihao")
        try expectEqual(typed.candidates.first?.content.primary, "你好")
        try expectEqual(typed.state, .presenting)

        let committed = session.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, "你好")
        try expectEqual(committed.composition, "")
        try expectEqual(committed.state, .idle)
    },

    TestCase(name: "prefix_candidate_commits_partially_and_refreshes") {
        // 注入真实原生引擎：xiangdanran 不是整词，首位是前导候选（reading=xiang）。
        // 上屏只消费该前缀、保留残余并刷新候选，实现左侧第一候选连续上屏。
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "xiangdanran")
        try expect(!session.candidates.isEmpty, "xiangdanran 应有候选")
        let first = session.candidates[0]
        let out1 = session.commit(first)
        try expect(out1.committedText != nil && !out1.committedText!.isEmpty, "第一次上屏应有文本")
        try expect(!out1.composition.isEmpty, "部分上屏后组合串应保留残余")
        try expect(out1.composition.count < "xiangdanran".count, "组合串应变短")
        try expectEqual(out1.state, .presenting)
        try expect(!out1.candidates.isEmpty, "残余应刷新出新候选")
        // 再上屏一次：连续消费残余
        let out2 = session.commit(session.candidates[0])
        try expect(out2.committedText != nil && !out2.committedText!.isEmpty, "连续上屏第二次应有文本")
        // 回归：精确整词上屏仍一次性清空组合串（不触发部分上屏）。
        let s2 = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(s2, "nihao")
        let full = s2.commit(s2.candidates[0])
        try expectEqual(full.committedText, "你好")
        try expectEqual(full.composition, "")
        try expectEqual(full.state, .idle)
    },

    TestCase(name: "full_reading_match_outranks_longer_extension") {
        // 即使拓展词带着更高的学习权重，读音与输入完全相等的整词也必须第一。
        let session = InputSession(chineseEngine: ExtensionFirstEngine())
        _ = typeText(session, "shifou")
        try expectEqual(session.candidates.first?.content.primary, "是否")
        try expectEqual(session.candidates.first?.content.secondary, "shifou")
    },

    TestCase(name: "native_prefix_recall_preserves_anchor_and_completion_order") {
        // 使用隔离的个人词频文件：开发机真实使用记录会合理改变首字顺序，
        // 该用例只校验「原生前缀锚点 + 补全」的结构顺序。
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-session-native-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        try expect(engine.isAvailable, "真实 DDB 必须可用于原生候选回归")
        for (input, expected) in [
            ("ni", ["你", "你好"]),
            ("zhong", ["中", "中国"]),
            ("sh", ["是", "世界", "时间"]),
            // zhonggu 是中古的真实读音；忠告读 zhonggao，朙月遗留的
            // zhonggu 错音已按低置信降级，不再抢完整匹配。
            ("zhonggu", ["中古"]),
        ] {
            let session = InputSession(chineseEngine: engine)
            _ = typeText(session, input)
            let actual = session.candidates.prefix(expected.count).map(\.content.primary)
            try expectEqual(Array(actual), expected, "原生输入 \(input) 的首屏候选顺序")
        }
        // 补全块最多保留 1 条，「中文」不再被强行插到第 3 位，但仍必须在候选池中。
        let zhong = InputSession(chineseEngine: engine)
        _ = typeText(zhong, "zhong")
        try expect(zhong.allCandidates.contains { $0.content.primary == "中文" },
                   "剩余补全仍应可在候选池中找到：\(zhong.allCandidates.map(\.content.primary))")
    },

    TestCase(name: "habit_completion_survives_native_deduplication") {
        let engine = DurnNativeEngine()
        try expect(engine.isAvailable, "真实 DDB 必须可用于习惯候选回归")
        var model = ContinuousInputModel()
        let record = BondRecord(
            word: "点击调权", reading: "dianjitiaoquan", confirmations: 2,
            score: 0.9, lastUpdated: Date().timeIntervalSinceReferenceDate
        )
        model.bonds[ContinuousInputModel.bondKey(
            reading: record.reading, word: record.word
        )] = record
        let session = InputSession(chineseEngine: engine, continuousInput: model)
        _ = typeText(session, "dianji")

        try expectEqual(session.candidates.prefix(2).map(\.content.primary), ["点击", "点击调权"])
        let habit = session.allCandidates.first { $0.content.primary == "点击调权" }
        try expectEqual(habit?.metadata.source, "durn.habit", "同词去重不得吞掉习惯来源")
    },

    TestCase(name: "apostrophe_separates_xi_an_and_keeps_display") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-session-apostrophe-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        try expect(engine.isAvailable, "真实 DDB 必须可用于隔音符回归")

        let session = InputSession(chineseEngine: engine)
        _ = typeText(session, "xi")
        let separated = session.handle(KeyInput(key: "'"))
        // 隔音符只记录边界，不改变扁平的查询串；展示串还原成 xi'。
        try expectEqual(session.composition, "xi")
        try expectEqual(separated.composition, "xi'")
        let typed = typeText(session, "an")
        try expectEqual(session.composition, "xian")
        try expectEqual(typed.composition, "xi'an")
        try expectEqual(typed.candidates.first?.content.primary, "西安")
        let committed = session.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, "西安")

        // 不带隔音符：xian 保持整音节语义，首候选仍是先，西安仍可召回。
        let plain = InputSession(chineseEngine: engine)
        _ = typeText(plain, "xian")
        try expectEqual(plain.candidates.first?.content.primary, "先")
        try expect(plain.candidates.map(\.content.primary).contains("西安"),
                   "xian 仍应召回西安：\(plain.candidates.map(\.content.primary))")

        // 标点键沿用「选中候选 + 半角标点」语义，不把扁平拼音原串带出去。
        let punctuation = InputSession(chineseEngine: engine)
        _ = typeText(punctuation, "xi")
        _ = punctuation.handle(KeyInput(key: "'"))
        _ = typeText(punctuation, "an")
        let comma = punctuation.handle(KeyInput(key: ","))
        try expectEqual(comma.committedText, "西安,")
    },

    TestCase(name: "apostrophe_backspace_and_non_pinyin_guard") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-session-apostrophe-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        let session = InputSession(chineseEngine: engine)
        _ = typeText(session, "xi")
        // 串尾隔音符要展示出来，退格先删它，再删字母。
        try expectEqual(session.handle(KeyInput(key: "'")).composition, "xi'")
        let removedSeparator = session.handle(KeyInput(key: "backspace"))
        try expectEqual(removedSeparator.composition, "xi")
        _ = session.handle(KeyInput(key: "'"))
        let typedA = session.handle(KeyInput(key: "a"))
        try expectEqual(session.composition, "xia")
        try expectEqual(typedA.composition, "xi'a")
        // 退格删掉 a 之后，xi 后面的隔音符也随之失效，展示回到 xi。
        let erased = session.handle(KeyInput(key: "backspace"))
        try expectEqual(erased.composition, "xi")
        try expectEqual(session.composition, "xi")

        // 空组合上的 ' 在显式全角下仍是中文左引号，不是隔音符。
        let punctuation = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth),
            chineseEngine: engine)
        try expectEqual(punctuation.handle(KeyInput(key: "'")).committedText, "‘")
        // 非拼音串（im）上的 ' 是字面字符：默认半角下和整串一起累积，由回车一次上屏。
        let half = InputSession(chineseEngine: engine)
        _ = typeText(half, "im")
        let apostrophe = half.handle(KeyInput(key: "'"))
        try expectEqual(apostrophe.committedText, nil)
        try expectEqual(apostrophe.composition, "im'")
        try expectEqual(half.handle(KeyInput(key: "return")).committedText, "im'")
    },

    TestCase(name: "short_reading_click_boosts_never_outrank_full_match") {
        let input = "nengguanxitong"
        let engine = RankingFixtureEngine(input: input, entries: [
            ("呢", "ne", 0.99), ("能", "neng", 0.99), ("那", "ne", 0.99),
            ("能管系统", input, 0.95), ("能管希同", input, 0.94),
        ])
        let now = Date().timeIntervalSinceReferenceDate
        let policy = SelectionRankingPolicy(records: [
            "ne|呢": SelectionRankingPolicy.Record(score: 8, hits: 15, lastUpdated: now),
            "neng|能": SelectionRankingPolicy.Record(score: 8, hits: 15, lastUpdated: now),
            "ne|那": SelectionRankingPolicy.Record(score: 8, hits: 15, lastUpdated: now),
        ])
        let session = InputSession(chineseEngine: engine, selectionPolicy: policy)
        _ = typeText(session, input)

        try expectEqual(session.candidates.first?.content.primary, "能管系统")
        let primaries = session.allCandidates.map(\.content.primary)
        guard let full = primaries.firstIndex(of: "能管系统") else {
            try expect(false, "缺少完整匹配候选")
            return
        }
        for word in ["呢", "能", "那"] {
            guard let index = primaries.firstIndex(of: word) else {
                try expect(false, "缺少短读音候选 \(word)")
                continue
            }
            try expect(full < index, "短读音点击调权不得压住完整匹配：\(word)")
        }
    },

    TestCase(name: "personal_dictionary_extension_never_outranks_exact_reading") {
        let engine = RankingFixtureEngine(input: "wei", entries: [
            ("未", "wei", 0.96), ("为", "wei", 0.95), ("位", "wei", 0.94),
        ])
        let lookup = FixedDictionaryLookup(records: [
            DictionaryRecord(id: "personal_weide", word: "为的", reading: "weide", frequency: 900),
        ])
        let manager = CandidateManager(providers: [DictionaryCandidateProvider(lookup: lookup)])
        let now = Date().timeIntervalSinceReferenceDate
        let policy = SelectionRankingPolicy(records: [
            // 即使这个扩展词在 wei 下有强正向记录，也不能跨越完整读音层。
            "wei|为的": SelectionRankingPolicy.Record(score: 8, hits: 15, lastUpdated: now),
        ])
        let session = InputSession(
            chineseEngine: engine, candidateManager: manager, selectionPolicy: policy
        )
        _ = typeText(session, "wei")

        try expectEqual(session.candidates.first?.content.primary, "未")
        let primaries = session.allCandidates.map(\.content.primary)
        guard let exact = primaries.firstIndex(of: "未"),
              let extensionIndex = primaries.firstIndex(of: "为的") else {
            try expect(false, "缺少精确候选或个人词典扩展候选")
            return
        }
        try expect(exact < extensionIndex, "个人词典扩展词不得压住 wei 的完整匹配")
    },

    TestCase(name: "personal_dictionary_word_visible_without_usage") {
        let frequency = FileManager.default.temporaryDirectory
            .appendingPathComponent("durn-personal-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: frequency) }
        let engine = DurnNativeEngine(userFrequencyURL: frequency)
        engine.addUserEntries([
            (word: "𠮷", reading: "ji", abbrev: nil, frequency: 5000, type: 1),
        ])
        let lookup = FixedDictionaryLookup(records: [
            DictionaryRecord(id: "custom_ji", word: "𠮷", reading: "ji", frequency: 5000),
        ])
        let manager = CandidateManager(providers: [DictionaryCandidateProvider(lookup: lookup)])
        let session = InputSession(chineseEngine: engine, candidateManager: manager)
        _ = typeText(session, "ji")
        let candidates = session.allCandidates
        guard let first = candidates.first else {
            try expect(false, "ji 应有候选")
            return
        }
        try expectEqual(first.content.primary, "𠮷", "无使用记录的自定义词应直接可见：\(candidates.prefix(6).map(\.content.primary))")
        try expectEqual(first.metadata.source, "personal_dictionary")
    },

    TestCase(name: "personal_dictionary_word_moves_up_after_use") {
        let frequency = FileManager.default.temporaryDirectory
            .appendingPathComponent("durn-personal-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: frequency) }
        let engine = DurnNativeEngine(userFrequencyURL: frequency)
        let lookup = FixedDictionaryLookup(records: [
            DictionaryRecord(id: "custom_a", word: "𠮷", reading: "ji", frequency: 5000),
            DictionaryRecord(id: "custom_b", word: "喆", reading: "ji", frequency: 5000),
        ])
        let manager = CandidateManager(providers: [DictionaryCandidateProvider(lookup: lookup)])
        let session = InputSession(chineseEngine: engine, candidateManager: manager)
        _ = typeText(session, "ji")
        let initial = session.allCandidates.map(\.content.primary)
        let customWords = ["𠮷", "喆"]
        try expect(customWords.allSatisfy { initial.contains($0) },
                   "同音自定义词都应可见：\(initial.prefix(9))")
        // 同分兜底改成稳定 key 后，两个自定义词的相对顺序可能变化；
        // 测试只要求「非首位的那一个使用后前移」。
        guard let movable = customWords.compactMap({ word -> (word: String, index: Int)? in
            guard let index = initial.firstIndex(of: word), index > 0 else { return nil }
            return (word, index)
        }).first else {
            try expect(false, "同音自定义词不应全部在首位：\(initial.prefix(9))")
            return
        }
        try expect(movable.index < max(1, session.configuration.pageSize),
                   "无使用记录的自定义词应在前几页：\(initial.prefix(9))")

        guard let second = session.candidates.first(where: { $0.content.primary == movable.word }) else {
            try expect(false, "缺少可前移的自定义词")
            return
        }
        _ = session.commit(second)
        _ = typeText(session, "ji")
        let after = session.allCandidates.map(\.content.primary)
        guard let afterIndex = after.firstIndex(of: movable.word) else {
            try expect(false, "使用后自定义词仍应可见：\(after.prefix(9))")
            return
        }
        try expect(afterIndex < movable.index,
                   "使用过的自定义词应前移：\(initial.prefix(9)) → \(after.prefix(9))")
    },

    TestCase(name: "personal_dictionary_word_survives_legacy_maxrank_pressure") {
        let frequency = FileManager.default.temporaryDirectory
            .appendingPathComponent("durn-personal-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: frequency) }
        let engine = DurnNativeEngine(userFrequencyURL: frequency)
        let lookup = FixedDictionaryLookup(records: [
            DictionaryRecord(id: "custom_ji", word: "𠮷", reading: "ji", frequency: 5000),
        ])
        let manager = CandidateManager(providers: [DictionaryCandidateProvider(lookup: lookup)])
        let now = Date().timeIntervalSinceReferenceDate
        // 模拟旧版遗留：普通词带着满级 maxRank 与最高正向分。
        let policy = SelectionRankingPolicy(records: [
            "ji|机": SelectionRankingPolicy.Record(score: 8, hits: 99, lastUpdated: now, maxRank: 10),
        ])
        let session = InputSession(
            chineseEngine: engine, candidateManager: manager, selectionPolicy: policy
        )
        _ = typeText(session, "ji")
        let candidates = session.allCandidates
        try expectEqual(candidates.first?.content.primary, "𠮷",
                        "旧版 maxRank 不得永久压住自定义词：\(candidates.prefix(6).map(\.content.primary))")
    },

    TestCase(name: "production_candidate_policy_applies_bounded_negative_feedback") {
        let engine = RankingFixtureEngine(input: "wei", entries: [
            ("未", "wei", 0.96), ("为", "wei", 0.95), ("位", "wei", 0.94),
        ])
        let now = Date().timeIntervalSinceReferenceDate
        let policy = SelectionRankingPolicy(records: [
            "wei|未": SelectionRankingPolicy.Record(score: -8, hits: 15, lastUpdated: now),
        ])
        let session = InputSession(chineseEngine: engine, selectionPolicy: policy)
        _ = typeText(session, "wei")

        let primaries = session.candidates.map(\.content.primary)
        try expectEqual(primaries.first, "为")
        try expectEqual(primaries.firstIndex(of: "未"), 2, "负反馈最多后移两位")
    },

    TestCase(name: "backoff_chain_lists_prefixes_and_recombines") {
        // yueliduban 没有整词时，左侧必须给出从右往左逐字符缩短的回退链：
        // 有词条的层给词（阅粒 / 阅），没词条的层给原样前缀（yueliduba …）。
        let engine = ExactMappingEngine(["yueli": ["阅粒"], "yue": ["阅"], "duban": ["读伴"]])
        let session = InputSession(chineseEngine: engine)
        _ = typeText(session, "yueliduban")
        let primaries = session.allCandidates.map { $0.content.primary }
        for prefix in ["yueliduba", "yuelidub", "yuelid"] {
            try expect(primaries.contains(prefix), "缺少原样前缀位 \(prefix)，实际 \(primaries)")
        }
        guard let i9 = primaries.firstIndex(of: "yueliduba"),
              let i8 = primaries.firstIndex(of: "yuelidub"),
              let i7 = primaries.firstIndex(of: "yuelid") else {
            try expect(false, "原样前缀位不全")
            return
        }
        try expect(i9 < i8 && i8 < i7, "原样前缀位应按从长到短排列")
        try expect(primaries.contains("阅粒"), "yueli 层应给出「阅粒」，实际 \(primaries)")
        try expect(primaries.contains("阅"), "yue 层应给出「阅」，实际 \(primaries)")

        // 选中「阅粒」：只上屏前缀，残余 duban 自动带出「读伴」，零删除组出阅粒读伴。
        guard let yueli = session.allCandidates.first(where: { $0.content.primary == "阅粒" }) else {
            return
        }
        let first = session.commit(yueli)
        try expectEqual(first.committedText, "阅粒")
        try expectEqual(first.composition, "duban")
        guard let duban = session.candidates.first(where: { $0.content.primary == "读伴" }) else {
            try expect(false, "残余 duban 应出「读伴」")
            return
        }
        let second = session.commit(duban)
        try expectEqual(second.committedText, "读伴")
        try expectEqual(second.composition, "")
    },

    TestCase(name: "engine_query_cache_deduplicates_and_resets_without_changing_candidates") {
        let engine = ExactMappingEngine(["yueli": ["阅粒"], "yue": ["阅"], "duban": ["读伴"]])
        let session = InputSession(chineseEngine: engine)
        _ = typeText(session, "yueliduban")
        let expected = session.allCandidates.map(\.candidateID)
        let keys = engine.requests.map { "\($0.input)|\($0.limit)" }
        try expectEqual(Set(keys).count, keys.count, "同一组合内相同引擎查询只能执行一次")

        let firstPassQueryCount = engine.requests.count
        session.reset()
        _ = typeText(session, "yueliduban")
        try expectEqual(engine.requests.count, firstPassQueryCount * 2,
                        "reset 后必须重新查询，不能复用上一轮候选")
        try expectEqual(session.allCandidates.map(\.candidateID), expected)
    },

    TestCase(name: "backoff_raw_prefix_commits_partially") {
        // 原样前缀位自身也走部分上屏：上屏 yueliduba 后残余 n 继续输入。
        let session = InputSession(chineseEngine: ExactMappingEngine([:]))
        _ = typeText(session, "yueliduban")
        guard let raw = session.allCandidates.first(where: { $0.content.primary == "yueliduba" }) else {
            try expect(false, "空词库也必须给出原样前缀位")
            return
        }
        let output = session.commit(raw)
        try expectEqual(output.committedText, "yueliduba")
        try expectEqual(output.composition, "n")
    },

    TestCase(name: "left_column_prefers_the_longest_prefix") {
        // 整串有真实长词时，覆盖最长前缀的候选必须排第一，而不是只吃掉 wo 的「我」。
        // 这里用真实词「人工智能」，不用 DP 组合句（组合句已降为独立弱层）。
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "rengongzhinengzhuanxing")
        guard let first = session.candidates.first else {
            try expect(false, "rengongzhinengzhuanxing 应有候选")
            return
        }
        let reading = (first.content.secondary ?? first.match.matchedTerms.first ?? "")
            .lowercased()
        try expect(reading.count >= 12,
                   "首位应覆盖最长真实前缀，实际 \(first.content.primary)/\(reading)")

        // 整串无匹配时，从右向左回退到最长的可匹配真实前缀。
        let backoff = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(backoff, "rengongzhinengzhuanxin")
        guard let fallback = backoff.candidates.first else {
            try expect(false, "rengongzhinengzhuanxin 应有回退候选")
            return
        }
        let fallbackReading = (fallback.content.secondary ?? fallback.match.matchedTerms.first ?? "")
            .lowercased()
        try expect(fallbackReading.count >= 12,
                   "回退后应命中较长真实前缀，实际 \(fallback.content.primary)/\(fallbackReading)")
    },

    TestCase(name: "continuous_commit_is_bounded_by_natural_sentence") {
        // 32 个音节 = 32 汉字，远超一个自然句段（目标 16，硬上限 24）。
        let session = InputSession(chineseEngine: PrefixChainEngine())
        _ = typeText(session, String(repeating: "abcdefgh", count: 4))
        try expectEqual(session.composition.count, 32)

        var committedTotal = 0
        var maxBurst = 0
        var commits = 0
        var output = SessionOutput.ignored
        while commits < 40, !session.candidates.isEmpty, session.state != .idle {
            output = session.commit(session.candidates[0])
            commits += 1
            let burst = hanziCount(output.committedText ?? "")
            committedTotal += burst
            maxBurst = max(maxBurst, burst)
            // 第 16 次上屏累计到目标长度，应在这一次自动收尾到硬上限 24 汉字。
            if commits == 16 {
                try expectEqual(committedTotal, 24, "目标长度 16 处应自动收尾到硬上限 24")
                try expectEqual(session.composition.count, 8, "收尾后残余 8 个音节留待下一句段")
            }
        }
        // 单次上屏不超过硬上限；连续上屏不会无限串联，最终回到 idle。
        try expect(maxBurst <= 24, "单次上屏 \(maxBurst) 汉字，超过硬上限 24")
        try expectEqual(output.state, .idle)
        try expectEqual(session.composition, "")
        try expectEqual(committedTotal, 32, "整句收尾不得丢字")

        // 句段计数按周期重置：下一轮输入重新拥有完整的自然句段额度。
        _ = typeText(session, String(repeating: "abcdefgh", count: 2) + "abcd")
        for _ in 0..<40 {
            guard !session.candidates.isEmpty, session.state != .idle else { break }
            let next = session.commit(session.candidates[0])
            if next.state == .idle { break }
        }
        try expectEqual(session.composition, "", "新一轮输入同样应在句段上限于自动收尾")
    },

    TestCase(name: "short_partial_commit_keeps_remainder_without_auto_flush") {
        // 短句（未达 16 汉字）仍保留残余，由用户逐词上屏，不会被自动收尾吞掉。
        let session = InputSession(chineseEngine: PrefixChainEngine())
        _ = typeText(session, "abc")
        let first = session.commit(session.candidates[0])
        try expectEqual(first.committedText, "阿")
        try expectEqual(first.composition, "bc")
        try expectEqual(first.state, .presenting)
    },

    TestCase(name: "digit_key_commits_candidate_in_focused_column") {
        // 真实引擎输入 he：焦点在第一列时数字 1 必须直接上屏第一列第一项。
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "he")
        try expect(session.candidates.count >= 2, "he 应有多个候选")
        let first = session.candidates[0].content.primary
        let output = session.handle(KeyInput(key: "1"))
        try expectEqual(output.committedText, first)
        try expectEqual(session.composition, "")
        try expectEqual(output.state, .idle)
    },

    TestCase(name: "tab_moves_focus_across_columns_and_digits_follow_focus") {
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "he")
        try expect(session.candidates.count >= 3, "he 应有多个候选")
        try expect(!session.relatedCandidates.isEmpty, "he 应有关联候选列")
        try expectEqual(session.focus, .list)

        // Tab：第一列 → 第二列，数字键从此作用于第二列。
        let toRelated = session.handle(KeyInput(key: "tab"))
        try expectEqual(toRelated.focus, .detail)
        let second = session.relatedCandidates[0].content.primary
        let committed = session.handle(KeyInput(key: "1"))
        try expectEqual(committed.committedText, second, "第二列焦点下数字 1 应上屏第二列第一项")
    },

    TestCase(name: "explanation_column_off_suppresses_related_and_tab_focus") {
        var configuration = SessionConfiguration()
        configuration.relatedCandidatesEnabled = false
        let session = InputSession(configuration: configuration, chineseEngine: DurnNativeEngine())
        _ = typeText(session, "he")
        try expect(session.candidates.count >= 3, "he 应有多个候选")
        try expect(session.relatedCandidates.isEmpty, "关闭解释扩展列后不得计算相关候选")
        let tab = session.handle(KeyInput(key: "tab"))
        try expectEqual(tab.focus, .list, "Tab 不得把焦点移入不可见的第二列")
        let first = session.candidates[0].content.primary
        let committed = session.handle(KeyInput(key: "1"))
        try expectEqual(committed.committedText, first, "数字键仍作用于可见的第一列")
    },

    TestCase(name: "english_translation_rows_use_fixed_numbers_and_commit_english") {
        let session = InputSession(configuration: SessionConfiguration(), chineseEngine: DurnNativeEngine())
        _ = typeText(session, "ni")
        let withTranslations = session.setEnglishTranslations(["you", "hi there", "hey"])
        try expectEqual(withTranslations.englishTranslations.count, 3)
        // → 进入第二列：先从相关候选开始，↓ 继续向下进入英文翻译 4/5/6。
        var output = session.handle(KeyInput(key: "right"))
        try expectEqual(output.focus, .detail)
        var steps = 0
        while output.englishSelectedIndex < 0, steps < 6 {
            output = session.handle(KeyInput(key: "down"))
            steps += 1
        }
        try expectEqual(output.englishSelectedIndex, 0)
        // 4 固定对应第一条英文，与相关候选实际条数无关。
        let committed = session.handle(KeyInput(key: "4"))
        try expectEqual(committed.committedText, "you", "数字 4 应上屏第一条英文翻译")
    },

    TestCase(name: "tab_returns_from_related_column_to_first_column") {
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "he")
        try expect(!session.relatedCandidates.isEmpty, "he 应有关联候选列")
        _ = session.handle(KeyInput(key: "tab"))
        try expectEqual(session.focus, .detail)
        let back = session.handle(KeyInput(key: "tab"))
        try expectEqual(back.focus, .list)
        // 回到第一列后，数字键重新作用于主列表。
        let first = session.candidates[0].content.primary
        let committed = session.handle(KeyInput(key: "1"))
        try expectEqual(committed.committedText, first)
    },

    TestCase(name: "digit_key_selects_candidate") {
        let session = InputSession()
        _ = typeText(session, "ni")
        try expect(session.candidates.count >= 2, "need at least two candidates for digit selection")
        let expected = session.candidates[1].content.primary
        let output = session.handle(KeyInput(key: "2"))
        try expectEqual(output.committedText, expected)
        try expectEqual(session.composition, "")
    },

    TestCase(name: "backspace_shrinks_composition_then_ignores") {
        let session = InputSession()
        _ = typeText(session, "ni")
        let first = session.handle(KeyInput(key: "backspace"))
        try expectEqual(first.composition, "n")
        try expect(first.handled, "backspace should be handled while composing")
        let second = session.handle(KeyInput(key: "backspace"))
        try expectEqual(second.composition, "")
        try expect(second.handled, "backspace clearing composition should be handled")
        let third = session.handle(KeyInput(key: "backspace"))
        try expect(third.handled == false, "backspace with empty composition must pass through")
    },

    TestCase(name: "escape_cancels_composition") {
        let session = InputSession()
        _ = typeText(session, "ni")
        let output = session.handle(KeyInput(key: "escape"))
        try expect(output.handled, "escape should be handled")
        try expectEqual(output.state, .cancelled)
        try expectEqual(output.composition, "")
        try expect(output.candidates.isEmpty, "candidates must be cleared")
        try expectEqual(session.state, .idle)
    },

    TestCase(name: "up_down_tab_moves_selection") {
        let session = InputSession()
        _ = typeText(session, "ni")
        try expect(session.candidates.count >= 2, "need at least two candidates")
        let down = session.handle(KeyInput(key: "down"))
        try expectEqual(down.selectedIndex, 1)
        let up = session.handle(KeyInput(key: "up"))
        try expectEqual(up.selectedIndex, 0)
        let expanded = session.handle(KeyInput(key: "tab"))
        try expectEqual(expanded.state, .expanded)
    },

    TestCase(name: "mode_switch_uses_english_engine") {
        let session = InputSession()
        session.setMode(.english)
        let typed = typeText(session, "hel")
        try expectEqual(typed.candidates.first?.content.primary, "hello")
        let committed = session.handle(KeyInput(key: "space"))
        // 英文模式空格选词默认自动补一个空格。
        try expectEqual(committed.committedText, "hello ")
        session.setMode(.chinese)
        try expectEqual(session.configuration.mode, .chinese)
    },

    TestCase(name: "stale_async_result_is_rejected_and_fresh_is_accepted") {
        let session = InputSession()
        _ = typeText(session, "ni")
        guard let requestID = session.currentRequestID else {
            throw AssertionFailure(message: "missing request id", file: #file, line: #line)
        }

        let stale = CandidateResult(
            requestID: "req_stale",
            candidates: [asyncCandidate(sessionID: session.configuration.sessionID, primary: "旧")]
        )
        try expect(session.applyAsyncResult(stale) == false, "stale request must be rejected")

        let fresh = CandidateResult(
            requestID: requestID,
            candidates: [asyncCandidate(sessionID: session.configuration.sessionID, primary: "妮")]
        )
        try expect(session.applyAsyncResult(fresh), "fresh request must be accepted")
        try expect(session.candidates.contains { $0.content.primary == "妮" }, "fresh candidate missing")
    },

    TestCase(name: "duplicate_commit_of_same_candidate_is_suppressed") {
        let session = InputSession()
        _ = typeText(session, "ni")
        guard let candidate = session.selectedCandidate else {
            throw AssertionFailure(message: "missing selected candidate", file: #file, line: #line)
        }
        let first = session.commit(candidate)
        try expectEqual(first.committedText, candidate.content.primary)
        let second = session.commit(candidate)
        try expect(second.handled, "duplicate commit must still be consumed")
        try expect(second.committedText == nil, "duplicate commit must not insert text again")
    },

    TestCase(name: "return_commits_raw_composition") {
        let session = InputSession()
        _ = typeText(session, "zzzz")
        let output = session.handle(KeyInput(key: "return"))
        try expectEqual(output.committedText, "zzzz")
    },

    TestCase(name: "navigation_keys_stay_inside_composition_without_candidates") {
        // 英文组合串（字母 + 字面数字）不会产生候选（词表不做数字纠错），组合串仍在。
        // 此时 ↑↓ / 翻页 / Tab / Home / End 若漏给宿主，光标会移进 marked text。
        let session = InputSession(configuration: SessionConfiguration(mode: .english))
        _ = typeText(session, "hello9")
        try expect(session.candidates.isEmpty, "英文字母 + 数字组合串不应有候选")
        for key in ["up", "down", "pageup", "pagedown", "tab", "home", "end", "left"] {
            let output = session.handle(KeyInput(key: key))
            try expect(output.handled, "组合中 \(key) 必须由输入法消费")
            try expectEqual(session.composition, "hello9", "\(key) 不能破坏组合串")
        }

        // 空组合时必须原样交还宿主：方向键 / Tab / Home / End 仍属于应用。
        let idle = InputSession()
        for key in ["up", "down", "pageup", "pagedown", "tab", "home", "end", "left"] {
            try expect(!idle.handle(KeyInput(key: key)).handled,
                       "空闲态 \(key) 必须交还宿主")
        }
    },

    TestCase(name: "tab_toggles_horizontal_candidate_detail") {
        let session = InputSession()
        _ = typeText(session, "nihao")
        guard let selected = session.selectedCandidate else {
            throw AssertionFailure(message: "missing selected candidate", file: #file, line: #line)
        }

        let expanded = session.handle(KeyInput(key: "tab"))
        try expectEqual(expanded.state, .expanded)
        try expect(expanded.detail != nil, "expanded output must carry candidate detail")
        try expectEqual(expanded.detail?.candidate.content.primary, selected.content.primary)
        try expect(expanded.detail?.candidate.id == selected.candidateID, "detail points to wrong candidate")
        try expect(expanded.detail?.availableActions.isEmpty == false, "detail must expose candidate actions")

        let collapsed = session.handle(KeyInput(key: "tab"))
        try expectEqual(collapsed.state, .presenting)
        try expect(collapsed.detail == nil, "collapsed output must not carry detail")

        _ = session.handle(KeyInput(key: "tab"))
        let dismissed = session.handle(KeyInput(key: "escape"))
        try expectEqual(dismissed.state, .presenting)
        try expectEqual(dismissed.composition, "nihao", "escape from detail must keep the composition")
    },

    TestCase(name: "shift_option_space_toggles_chinese_english") {
        let session = InputSession(configuration: SessionConfiguration(outputScript: .traditional))
        _ = typeText(session, "nihao")
        // 只按 Option+Space 不再是切换组合，也不会被当成选词空格。
        let plainOption = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(!plainOption.handled, "仅 Option+Space 不能切换")
        try expectEqual(session.configuration.mode, .chinese, "仅 Option+Space 不能切换")
        try expectEqual(session.composition, "nihao", "非切换按键不能清掉组合串")
        let toggled = session.handle(KeyInput(key: "space", modifiers: [.option, .shift]))
        try expect(toggled.handled, "shift+option+space must be consumed by the input method")
        try expectEqual(session.configuration.mode, .english)
        try expectEqual(session.configuration.outputScript, .english,
                        "Shift+Option+Space 必须启用英文 ASCII 硬约束")
        try expectEqual(toggled.composition, "", "mode switch must clear the previous composition")
        try expect(toggled.candidates.isEmpty, "mode switch must clear old candidates")

        let back = session.handle(KeyInput(key: "space", modifiers: [.option, .shift]))
        try expect(back.handled, "second shift+option+space must be consumed")
        try expectEqual(session.configuration.mode, .chinese)
        try expectEqual(session.configuration.outputScript, .traditional,
                        "返回中文时必须恢复用户原本的繁体偏好")
    },

    TestCase(name: "native_engine_session_commits_nihao") {
        let engine = DurnNativeEngine()
        guard engine.isAvailable else {
            print("[evidence] native session unavailable: \(engine.statusMessage)")
            return
        }
        let session = InputSession(chineseEngine: engine)
        let typed = typeText(session, "nihao")
        try expectEqual(typed.state, .presenting)
        try expect(typed.candidates.contains { $0.content.primary == "你好" }, "native session missing 你好")
        let committed = session.handle(KeyInput(key: "space"))
        print("[evidence] native session commit nihao -> \(committed.committedText ?? "nil")")
        try expectEqual(committed.committedText, "你好")
    },

    TestCase(name: "provider_cache_prefers_fresh_then_serves_stale_exact_for_async_refresh") {
        let freshCache = DurnProviderResultCache(ttl: 5)
        let staleCache = DurnProviderResultCache(ttl: 0)
        let candidate = Candidate(
            sessionID: "cache-test", type: .word,
            content: CandidateContent(primary: "你好"),
            metadata: CandidateMetadata(source: "test"),
            match: CandidateMatch(strategy: .prefix, trigger: "ni", score: 1))
        for cache in [freshCache, staleCache] {
            cache.store([candidate], group: "zh|20|*", input: "ni")
        }
        try expectEqual(freshCache.cached(group: "zh|20|*", input: "ni")?.count, 1)
        try expect(freshCache.cached(group: "zh|20|*", input: "nih") == nil,
                   "不同输入不能伪装成精确缓存")
        try expect(staleCache.cached(group: "zh|20|*", input: "ni") == nil,
                   "过期缓存不能作为 fresh 命中")
        try expectEqual(staleCache.staleExact(group: "zh|20|*", input: "ni")?.count, 1,
                        "过期同前缀必须能作为 stale-while-revalidate 的即时结果")
        staleCache.store([], group: "zh|20|*", input: "ni")
        try expect(staleCache.staleExact(group: "zh|20|*", input: "ni")?.isEmpty == true,
                   "异步刷新后必须用当前数据覆盖")
        freshCache.store([], group: "zh|20|*", input: "ni")
        try expect(freshCache.cached(group: "zh|20|*", input: "ni")?.isEmpty == true,
                   "刷新后的新数据应成为 fresh 命中")
    },

    TestCase(name: "dp_composition_is_weak_tier_and_first_page_capped") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-p0-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }

        let today = InputSession(chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(today, "jintiantianqihenhao")
        let todayAll = today.allCandidates
        let compositions = todayAll.filter { CandidatePolicy.isComposition($0) }
        try expect(!compositions.isEmpty, "整句至少保留 top1 组合")
        try expect(todayAll.contains { $0.content.primary == "今天天气很好" },
                   "top1 整句不得消失：\(todayAll.prefix(12).map(\.content.primary))")
        try expect(!todayAll.contains { $0.content.primary == "今天提案气恨好" },
                   "低质组句不得进入候选：\(todayAll.prefix(12).map(\.content.primary))")
        if let composition = compositions.first {
            try expectEqual(
                CandidatePolicy.tier(for: composition, input: "jintiantianqihenhao"),
                .composition, "组合句必须有独立弱层")
        }
        let todayFirstPageCompositions = today.candidates.filter { CandidatePolicy.isComposition($0) }
        try expect(todayFirstPageCompositions.count <= 1,
                   "首屏最多 1 条组合：\(today.candidates.map(\.content.primary))")
        try expectEqual(todayFirstPageCompositions.first?.content.primary, "今天天气很好")
        guard let todayIndex = todayAll.firstIndex(where: { $0.content.primary == "今天" }) else {
            try expect(false, "长整句应能看到真实短词「今天」")
            return
        }
        try expect(todayIndex <= 2, "「今天」应进入首屏前部：\(todayAll.prefix(6).map(\.content.primary))")

        let yueli = InputSession(chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(yueli, "yueliduban")
        let yueliAll = yueli.allCandidates
        try expectEqual(yueliAll.first?.content.primary, "阅粒",
                        "回退链真词应排在组合句之前：\(yueliAll.prefix(8).map(\.content.primary))")
        try expect(yueli.candidates.filter { CandidatePolicy.isComposition($0) }.count <= 1,
                   "首屏最多 1 条组合：\(yueli.candidates.map(\.content.primary))")
    },

    TestCase(name: "backoff_chain_ignores_compositions_and_fuzzy_hits") {
        let session = InputSession(chineseEngine: WeakBackoffEngine())
        _ = typeText(session, "yueliduban")
        let primaries = session.allCandidates.map(\.content.primary)
        try expect(!primaries.contains("阅粒独霸"), "组合句不得冒充回退层真词：\(primaries)")
        try expect(!primaries.contains("阅粒毒吧"), "模糊纠错不得冒充回退层真词：\(primaries)")
        try expect(primaries.contains("yueliduba"), "缺词时仍应保留原样前缀位：\(primaries)")
        try expect(primaries.contains("阅粒"), "较短层真词必须保留：\(primaries)")
        try expect(primaries.contains("阅"), "更短层真词必须保留：\(primaries)")
    },

    TestCase(name: "preview_select_stays_in_tier_until_commit") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-p0-select-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        var wide = SessionConfiguration()
        wide.pageSize = 20
        wide.maxCandidates = 40
        let session = InputSession(
            configuration: wide, chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(session, "shi")
        try expect(session.candidates.count > 12, "需要至少 13 个候选")
        let target = session.allCandidates[12]
        _ = session.select(at: 12)
        try expectEqual(session.selectionPolicy.selectionBoost(for: target, input: "shi"), 0,
                        "预览单击不得立即记 select")
        // 移动光标会确认这次单击不是双击上屏，此时才落账。
        _ = session.handle(KeyInput(key: "down"))
        _ = session.handle(KeyInput(key: "up"))
        let boost = session.selectionPolicy.selectionBoost(for: target, input: "shi")
        try expect(boost > 0, "确认后的单击应有弱正向反馈")
        try expect(!session.selectionPolicy.isTierPromoted(input: "shi", word: target.content.primary),
                   "一次单击不得提升层级")
        try expectEqual(
            CandidatePolicy.tier(for: target, input: "shi", selectionBoost: boost, promoted: false),
            .exact, "单击后仍应留在 exact 层")

        let replay = InputSession(
            configuration: wide, chineseEngine: DurnNativeEngine(userFrequencyURL: temp),
            selectionPolicy: session.selectionPolicy)
        _ = typeText(replay, "shi")
        guard let moved = replay.allCandidates.firstIndex(where: {
            $0.content.primary == target.content.primary
        }) else {
            try expect(false, "复现查询应保留原候选")
            return
        }
        try expect(moved >= 9, "单击最多在本层前移 maxPromotion=3 位：12 → \(moved)")
        try expect(moved > 0, "单击不得跨层到首位")

        // 双击的第一次单击不记 select：只保留一次 commit。
        let doubleClick = InputSession(
            configuration: wide, chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(doubleClick, "shi")
        let doubled = doubleClick.allCandidates[12]
        _ = doubleClick.select(at: 12)
        _ = doubleClick.commit(doubled)
        let record = doubleClick.selectionPolicy.records[
            SelectionRankingPolicy.key(input: "shi", word: doubled.content.primary)]
        try expectEqual(record?.positiveHits, 1, "双击第一次单击不得记 select")
        try expectEqual(record?.commitHits, 1)

        // 一次 commit 即可提升层级（被确认的词回到首位）。
        guard let chosen = replay.allCandidates.first(where: {
            $0.content.primary == target.content.primary
        }) else { return }
        _ = replay.commit(chosen)
        _ = typeText(replay, "shi")
        try expectEqual(replay.candidates.first?.content.primary, target.content.primary,
                        "commit 后允许提升层级")
    },

    TestCase(name: "related_commit_does_not_penalize_left_column") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-p0-related-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let session = InputSession(chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(session, "danzi")
        let leftBefore = session.allCandidates.prefix(3).map(\.content.primary)
        guard let relatedIndex = session.relatedCandidates.firstIndex(where: {
            $0.content.primary == "担子"
        }) else {
            try expect(false, "右列应包含同音词「担子」")
            return
        }
        let output = session.commitRelated(at: relatedIndex)
        try expectEqual(output.committedText, "担子")
        for word in leftBefore where word != "担子" {
            let score = session.selectionPolicy.records[
                SelectionRankingPolicy.key(input: "danzi", word: word)]?.score ?? 0
            try expect(score >= 0, "右列上屏不得惩罚左列「\(word)」：\(score)")
        }

        // 左侧上屏只惩罚同一页、位于所选位置之前、用户实际移动经过的最多 3 项。
        let skipSession = InputSession(chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(skipSession, "wei")
        let passed = skipSession.allCandidates.prefix(3).map(\.content.primary)
        for _ in 0..<3 { _ = skipSession.handle(KeyInput(key: "down")) }
        _ = skipSession.commit(skipSession.candidates[skipSession.selectedIndex])
        let negative = skipSession.selectionPolicy.records
            .filter { $0.value.score < 0 }
            .map(\.key).sorted()
        let expected = passed.map { SelectionRankingPolicy.key(input: "wei", word: $0) }.sorted()
        try expectEqual(negative, expected, "只应惩罚同页且实际经过的候选")

        // 没有移动、直接鼠标 / 数字键选中后面的候选：前面未被用户经过，不惩罚。
        let direct = InputSession(chineseEngine: DurnNativeEngine(userFrequencyURL: temp))
        _ = typeText(direct, "wei")
        _ = direct.commit(direct.allCandidates[3])
        let unvisited = direct.selectionPolicy.records.filter { $0.value.score < 0 }
        try expect(unvisited.isEmpty,
                   "未经过的候选不得记 skip：\(unvisited.map(\.key).sorted())")
    },

    TestCase(name: "completion_respects_negative_feedback") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-p0-completion-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let now = Date().timeIntervalSinceReferenceDate
        let policy = SelectionRankingPolicy(records: [
            "wei|微生物": SelectionRankingPolicy.Record(score: -8, hits: 15, lastUpdated: now),
            "wei|微软": SelectionRankingPolicy.Record(score: -8, hits: 15, lastUpdated: now),
        ])
        let session = InputSession(
            chineseEngine: DurnNativeEngine(userFrequencyURL: temp), selectionPolicy: policy)
        _ = typeText(session, "wei")
        let all = session.allCandidates
        try expectEqual(all.first?.content.primary, "为", "负反馈补全不得抢走 exact 首位")
        let exactIndices = all.indices.filter {
            CandidatePolicy.tier(for: all[$0], input: "wei") == .exact
        }
        guard let lastExact = exactIndices.max() else {
            try expect(false, "wei 应有 exact 候选")
            return
        }
        for word in ["微生物", "微软"] {
            guard let position = all.firstIndex(where: { $0.content.primary == word }) else {
                try expect(false, "\(word) 仍应在候选池中")
                continue
            }
            try expect(position > lastExact,
                       "负 boost 补全不得重新插到 exact 之前：\(word)@\(position) lastExact=\(lastExact)")
        }
    },

    TestCase(name: "prefix_shortcuts_stay_on_top_weak_prompt_matches_do_not") {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-p0-shortcut-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let phrase = PhraseRecord(
            id: "phrase_aif", title: "AI 助手", content: "请帮我写代码", triggerCode: "aif")
        let phraseManager = CandidateManager(providers: [
            PhraseCandidateProvider(lookup: FixedPhraseLookup(records: [phrase]))
        ])
        for input in ["aif", "ai"] {
            let session = InputSession(
                chineseEngine: DurnNativeEngine(userFrequencyURL: temp),
                candidateManager: phraseManager)
            _ = typeText(session, input)
            try expectEqual(session.candidates.first?.content.primary, "请帮我写代码",
                            "快捷码 \(input) 的精确/前缀命中必须置顶")
            try expectEqual(session.candidates.first?.metadata.source, "phrase_library")
        }

        let prompt = PromptRecord(
            id: "prompt_exact", name: "AIF助手", triggerTerms: ["aif"], template: "模板")
        let promptManager = CandidateManager(providers: [
            PromptCandidateProvider(matcher: IntentMatcher(
                lookup: FixedPromptLookup(records: [prompt])))
        ])
        for input in ["aif", "ai"] {
            let session = InputSession(
                chineseEngine: DurnNativeEngine(userFrequencyURL: temp),
                candidateManager: promptManager)
            _ = typeText(session, input)
            try expectEqual(session.candidates.first?.content.primary, "AIF助手",
                            "Prompt 精确/前缀 trigger 必须置顶")
            try expectEqual(session.candidates.first?.metadata.source, "personal_prompt_library")
        }

        var keyword = Candidate(
            candidateID: "prompt_keyword", sessionID: "test", type: .prompt,
            content: CandidateContent(primary: "baogao"),
            metadata: CandidateMetadata(source: "personal_prompt_library"),
            match: CandidateMatch(strategy: .keyword, trigger: "bao", score: 0.75),
            ranking: CandidateRanking(priority: 60)
        )
        try expectEqual(CandidatePolicy.tier(for: keyword, input: "bao"), .extended,
                        "Prompt keyword 弱匹配必须降到扩展层")
        keyword.match.strategy = .fuzzy
        try expectEqual(CandidatePolicy.tier(for: keyword, input: "bao"), .extended,
                        "Prompt fuzzy 弱匹配必须降到扩展层")
    },

    TestCase(name: "english_apostrophe_stays_inside_composition") {
        // 英文态撇号是单词的一部分：不能像中文标点那样先提交当前段。
        let engine = EnglishEngine(
            lexicon: ["don't": "do not 的缩写"],
            frequency: ["don't": 850_000_000])
        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: engine)
        _ = typeText(session, "don't")
        try expectEqual(session.composition, "don't", "撇号必须留在组合串里")
        try expectEqual(session.candidates.first?.content.primary, "don't")
        try expectEqual(session.handle(KeyInput(key: "space")).committedText, "don't ",
                        "空格上屏必须是完整缩写，而不是 don + '")

        // 弯引号同样并入组合串，并按 ASCII 撇号匹配。
        let curly = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: engine)
        _ = typeText(curly, "don\u{2019}t")
        try expectEqual(curly.composition, "don't", "弯引号必须归一为 ASCII 撇号")
        try expectEqual(curly.candidates.first?.content.primary, "don't")

        // 中文态的隔音符语义不受影响：xi'an 仍是音节分隔，不进入英文撇号分支。
        let chinese = InputSession(chineseEngine: ExactMappingEngine(["xian": ["西安"]]))
        _ = typeText(chinese, "xi")
        _ = chinese.handle(KeyInput(key: "'"))
        try expectEqual(chinese.composition, "xi", "中文隔音符不改变组合串")
        try expectEqual(chinese.syllableBreaks, [2], "中文隔音符必须记录音节边界")
    },

    TestCase(name: "english_session_keeps_engine_order_and_commits_complete_word") {
        // 2026-12 实测：引擎原始 top1 正确（apply），会话层却把它翻到第 8 位
        // （apply → reply / happy）。根因是英文非完全匹配候选全被丢进 extended，
        // 引擎的编辑距离纠错候选（.fuzzy strategy）还进了模糊音层，压在完整词前面。
        // 现在英文候选统一进 englishPrefix 层，按引擎原始次序稳定输出。
        let engine = EnglishEngine(
            lexicon: ["apply": "申请"],
            frequency: ["apply": 200_000_000, "applying": 90_000_000, "apple": 500_000_000,
                        "reply": 400_000_000, "happy": 600_000_000])
        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: engine)
        _ = typeText(session, "apply")
        try expectEqual(session.candidates.first?.content.primary, "apply",
                        "完整词必须首候选：\(session.candidates.map { $0.content.primary })")
        try expectEqual(session.handle(KeyInput(key: "space")).committedText, "apply ",
                        "单空格必须上屏用户敲完的完整词")

        // 非完全匹配的前缀候选：会话 top1 必须等于引擎 top1（不按词频重排）。
        let prefixEngine = EnglishEngine(frequency: [
            "applying": 90_000_000, "apple": 500_000_000, "appl": 1_000,
            "reply": 400_000_000, "happy": 600_000_000])
        let raw = prefixEngine.candidates(
            for: MatchRequest(sessionID: "s", input: "appl", mode: .english), limit: 9)
        let prefixSession = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: prefixEngine)
        _ = typeText(prefixSession, "appl")
        try expectEqual(prefixSession.candidates.first?.content.primary, raw.first?.content.primary,
                        "英文前缀候选顺序必须与引擎一致：会话 \(prefixSession.candidates.map { $0.content.primary }) vs 引擎 \(raw.map { $0.content.primary })")
    },

    TestCase(name: "english_session_restores_contraction_when_input_is_not_a_word") {
        // dont / cant 不是真实词：会话层必须让还原候选（don't / can't）置顶并上屏；
        // 这条在旧实现里依赖 extended 层按 usageWeight 重排才碰巧成立。
        let engine = EnglishEngine(
            lexicon: ["don't": "do not 的缩写", "can't": "cannot 的缩写"],
            frequency: ["don't": 850_000_000, "can't": 780_000_000,
                        "dont": 20_071_832, "cant": 8_363_193])
        for (typed, expected) in [("dont", "don't "), ("cant", "can't ")] {
            let session = InputSession(
                configuration: SessionConfiguration(mode: .english), englishEngine: engine)
            _ = typeText(session, typed)
            try expectEqual(session.handle(KeyInput(key: "space")).committedText, expected,
                            "\(typed) 必须上屏 \(expected)")
        }
    },

    TestCase(name: "fullwidth_mode_only_affects_punctuation") {
        let session = InputSession(configuration: SessionConfiguration(
            mode: .chinese, punctuationWidth: .fullWidth))
        // 数字与 Shift+字母保持 ASCII。
        try expectEqual(session.handle(KeyInput(key: "1")).committedText, "1")
        try expectEqual(
            session.handle(KeyInput(key: "H", modifiers: [.shift])).committedText, "H")
        // 英文单词整串保持 ASCII。
        for key in "item" { _ = session.handle(KeyInput(key: String(key))) }
        try expectEqual(session.composition, "item")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "item")
        // 标点仍然是全角。
        try expectEqual(session.handle(KeyInput(key: ".")).committedText, "。")
        // 数字后的点保持半角：交给宿主插入 ASCII 小数点，不再映射成全角「．」。
        try expectEqual(session.handle(KeyInput(key: "3")).committedText, "3")
        let numericDot = session.handle(KeyInput(key: "."))
        try expectEqual(numericDot.committedText, nil)
        try expectEqual(numericDot.handled, false)
        try expectEqual(session.handle(KeyInput(key: "1")).committedText, "1")
    },

    TestCase(name: "single_letter_pinyin_digit_selection_and_identifier_literals") {
        let session = InputSession()
        _ = session.handle(KeyInput(key: "a"))
        let first = session.candidates.first?.content.primary
        try expect(first != nil, "a 必须是合法单音节候选")
        try expectEqual(session.handle(KeyInput(key: "1")).committedText, first,
                        "a 是合法单音节，数字必须选词")
        _ = session.handle(KeyInput(key: "v"))
        _ = session.handle(KeyInput(key: "1"))
        try expectEqual(session.composition, "v1", "v1 仍是标识串")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "v1")

        for key in "fe80" { _ = session.handle(KeyInput(key: String(key))) }
        try expectEqual(session.composition, "fe80", "fe 不是合法音节，fe80 必须整串字面")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "fe80")

        for key in "v2ex" { _ = session.handle(KeyInput(key: String(key))) }
        try expectEqual(session.composition, "v2ex", "v2ex 必须整串字面")
    },

    TestCase(name: "digit_literal_context_from_host_identifier_and_user_list") {
        let previousHost = DurnTextAssistEnvironment.hostContextProvider
        DurnTextAssistEnvironment.hostContextProvider = { .unknown }
        // 断言失败也要把全局宿主快照还原，否则后面的用例会继承 Safari / 终端语境。
        defer { DurnTextAssistEnvironment.hostContextProvider = previousHost }
        // 对照：普通文本框 + 空词表，data（da + ta）是合法拼音，数字仍是候选序号。
        let plain = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(plain, "data")
        let plainFirst = plain.candidates.first?.content.primary
        try expectEqual(plain.handle(KeyInput(key: "1")).committedText, plainFirst,
                        "普通文本框里 data1 仍按拼音选词")

        // 用户字面词表：只有表内整串才字面，拼音词不受影响。
        var configuration = SessionConfiguration()
        configuration.digitLiteralWords = ["data", "make", "name"]
        let userList = InputSession(configuration: configuration, chineseEngine: DurnNativeEngine())
        _ = typeText(userList, "data")
        _ = userList.handle(KeyInput(key: "1"))
        try expectEqual(userList.composition, "data1", "词表命中后 data1 必须是标识符")
        try expectEqual(userList.handle(KeyInput(key: "return")).committedText, "data1")

        let pinyinWord = InputSession(configuration: configuration, chineseEngine: DurnNativeEngine())
        _ = typeText(pinyinWord, "shuru")
        try expect(pinyinWord.handle(KeyInput(key: "3")).committedText != nil,
                   "词表未命中时 shuru3 仍按候选序号选词")

        // 宿主语境：终端 / 编辑器 / 地址栏里数字一律字面。
        let hosts: [(String, Bool, Bool)] = [
            ("com.apple.Terminal", true, false),
            ("com.microsoft.VSCode", false, false),
            ("com.apple.Safari", true, true),
        ]
        for (bundle, isCLI, isAddressBar) in hosts {
            DurnTextAssistEnvironment.hostContextProvider = {
                DurnHostContextSnapshot(bundleIdentifier: bundle,
                                        isBrowser: DurnTextAssistPolicy.isBrowser(bundleIdentifier: bundle),
                                        isAddressBar: isAddressBar,
                                        axTrusted: true, detection: "unit", isCLIHost: isCLI)
            }
            let hosted = InputSession(chineseEngine: DurnNativeEngine())
            _ = typeText(hosted, "data")
            _ = hosted.handle(KeyInput(key: "1"))
            try expectEqual(hosted.composition, "data1", "\(bundle) 里 data1 必须字面")
        }
        DurnTextAssistEnvironment.hostContextProvider = { .unknown }

        // 标识符前文：变量名 / 代码里 data1 属于标识符。
        let identifier = InputSession(chineseEngine: DurnNativeEngine())
        identifier.setPrecededByIdentifier(true)
        _ = typeText(identifier, "data")
        _ = identifier.handle(KeyInput(key: "1"))
        try expectEqual(identifier.composition, "data1", "标识符前文时 data1 必须字面")
    },

    TestCase(name: "space_commits_moved_highlight_and_keeps_literal_when_not_moved") {
        var configuration = SessionConfiguration()
        configuration.pageSize = 5
        let table = [
            "tiff": ["tiff", "提", "体"],
            "tiffx": ["tiffx", "提"],
            "tiffy": ["tiffy", "提"],
            "shuru": ["输入法", "输入"],
        ]
        let session = InputSession(configuration: configuration,
                                   chineseEngine: ExactMappingEngine(table))
        _ = typeText(session, "tiff")
        try expectEqual(session.candidates.first?.content.primary, "tiff")
        // 未移动高亮：空格仍是字面空格（首候选是 ASCII 串）。
        try expectEqual(session.handle(KeyInput(key: "space")).composition, "tiff ",
                        "未移动高亮时空格必须保持字面")
        _ = session.handle(KeyInput(key: "return"))

        // 移动高亮后：空格提交当前高亮项，而不是再追加一个空格。
        let moved = InputSession(configuration: configuration,
                                 chineseEngine: ExactMappingEngine(table))
        _ = typeText(moved, "tiff")
        _ = moved.handle(KeyInput(key: "down"))
        let highlighted = moved.candidates[moved.selectedIndex].content.primary
        try expect(highlighted != "tiff", "down 必须把高亮移到中文候选")
        let committed = moved.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, highlighted, "移动过高亮后空格必须上屏高亮候选")
        try expectEqual(committed.composition, "")

        // 合法拼音未移动时仍按原语义选词（前文行为不变）。
        let plainPinyin = InputSession(configuration: configuration,
                                       chineseEngine: ExactMappingEngine(table))
        _ = typeText(plainPinyin, "shuru")
        let pinyinFirst = plainPinyin.candidates.first?.content.primary
        try expectEqual(plainPinyin.handle(KeyInput(key: "space")).committedText, pinyinFirst,
                        "合法拼音未移动高亮时仍按原语义选词")

        // 组合串再变化：高亮意图作废，空格回到字面。
        let refilled = InputSession(configuration: configuration,
                                    chineseEngine: ExactMappingEngine(table))
        _ = typeText(refilled, "tiff")
        _ = refilled.handle(KeyInput(key: "down"))
        _ = typeText(refilled, "x")
        _ = refilled.handle(KeyInput(key: "space"))
        try expectEqual(refilled.composition, "tiffx ", "组合串变化后不得沿用旧高亮")
        _ = refilled.handle(KeyInput(key: "return"))

        // 失焦：控制器调用 clearSelectionMovement 后同样作废。
        let blurred = InputSession(configuration: configuration,
                                   chineseEngine: ExactMappingEngine(table))
        _ = typeText(blurred, "tiff")
        _ = blurred.handle(KeyInput(key: "down"))
        blurred.clearSelectionMovement()
        try expectEqual(blurred.handle(KeyInput(key: "space")).composition, "tiff ",
                        "失焦后空格必须回到字面")
        _ = blurred.handle(KeyInput(key: "return"))

        // 上屏后：高亮意图随组合串一起重置（resetComposition），新一轮只按新候选判定。
        let nextRound = InputSession(configuration: configuration,
                                     chineseEngine: ExactMappingEngine(table))
        _ = typeText(nextRound, "tiff")
        _ = nextRound.handle(KeyInput(key: "down"))
        let firstCommit = nextRound.handle(KeyInput(key: "space"))
        try expect(firstCommit.committedText != nil, "移动高亮后空格必须上屏")
        try expectEqual(nextRound.composition, "")
        _ = typeText(nextRound, "tiffy")
        try expectEqual(nextRound.candidates.first?.content.primary, "tiffy",
                        "新一轮的首候选仍是 ASCII 原串")
        try expectEqual(nextRound.handle(KeyInput(key: "space")).composition, "tiffy ",
                        "上屏后的新一轮输入不得继承旧高亮")
    }
])
