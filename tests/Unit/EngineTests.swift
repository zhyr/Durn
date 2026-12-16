import Foundation
import DurnCore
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

    TestCase(name: "english_apostrophe_input_normalizes_and_restores_contractions") {
        // 词表只存 ASCII 撇号；输入可能是智能标点产生的弯引号，也可能是漏打。
        let engine = EnglishEngine(
            lexicon: [
                "don't": "do not 的缩写",
                "it's": "it is 的缩写",
                "we're": "we are 的缩写",
                "i've": "I have 的缩写",
                "its": "它的",
                "were": "是（过去式）"
            ],
            frequency: [
                "don't": 850_000_000, "it's": 1_200_000_000, "we're": 420_000_000,
                "i've": 520_000_000, "can't": 780_000_000, "its": 900_000_000,
                "were": 300_000_000, "dont": 20_000_000, "cant": 8_000_000
            ])
        func query(_ text: String, limit: Int = 6) -> [Candidate] {
            engine.candidates(for: MatchRequest(sessionID: "s", input: text, mode: .english), limit: limit)
        }

        // 直引号完整输入 = 精确命中。
        let straight = query("don't")
        try expectEqual(straight.first?.content.primary, "don't")
        try expectEqual(straight.first?.match.strategy, .exact)

        // 弯引号（U+2019）与直引号等价，不再整串返回空。
        let curly = query("don\u{2019}t")
        try expectEqual(curly.first?.content.primary, "don't",
                        "弯引号输入必须归一到 ASCII 撇号：\(curly.map { $0.content.primary })")

        // 漏打撇号：dont 不是真实词（词频表里的错拼 token），don't 必须置顶并带标签。
        let restored = query("dont")
        try expectEqual(Array(restored.prefix(2)).map { $0.content.primary }, ["don't", "dont"],
                        "dont 必须给出 don't：\(restored.map { $0.content.primary })")
        try expectEqual(restored.first { $0.content.primary == "don't" }?.match.strategy, .fuzzy)
        try expect(restored.first { $0.content.primary == "don't" }?
            .metadata.tags.contains("apostrophe-restored") == true,
                   "还原候选必须带 apostrophe-restored 标签")

        // 低频错拼（cant 800 万 < 阈值）直接把 can't 顶到第一位。
        let cant = query("cant")
        try expectEqual(cant.first?.content.primary, "can't",
                        "cant 应还原为 can't 并置顶：\(cant.map { $0.content.primary })")

        // 本身是完整单词时不能被缩写挤掉：its 第一，it's 紧随。
        let its = query("its")
        try expectEqual(its.first?.content.primary, "its")
        try expectEqual(Array(its.prefix(2)).map { $0.content.primary }, ["its", "it's"])

        // 're / 've 前缀输入：we'r → we're；ive → I've（大小写由 canonical 决定）。
        try expect(query("we'r").contains { $0.content.primary == "we're" },
                   "we'r 必须补全 we're")
        let ive = query("ive")
        try expectEqual(ive.first?.content.primary, "i've",
                        "ive 应还原为 i've：\(ive.map { $0.content.primary })")
    },

    TestCase(name: "english_canonical_case_for_proper_nouns_and_acronyms") {
        let engine = EnglishEngine(
            lexicon: ["openai": "OpenAI 人工智能公司", "nasa": "美国国家航空航天局"],
            frequency: ["openai": 300_000_000, "nasa": 60_000_000],
            canonical: ["openai": "OpenAI", "nasa": "NASA"])
        let openai = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "openai", mode: .english), limit: 3)
        try expectEqual(openai.first?.content.primary, "OpenAI")
        try expectEqual(openai.first?.metadata.title, "OpenAI")
        let nasa = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "nas", mode: .english), limit: 3)
        try expectEqual(nasa.first?.content.primary, "NASA",
                        "缩写必须按规范大写展示与上屏")
    },

    TestCase(name: "english_extra_lexicon_covers_contractions_abbreviations_and_tech") {
        // 随包补充词库必须真实存在且覆盖三类缺口；解析由 EnglishGlossary 负责，
        // 这里直接校验资产本身，避免「资源没随包」时静默退回旧词表。
        let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url = root.appendingPathComponent("assets/english-extra.tsv")
        let text = try String(contentsOf: url, encoding: .utf8)
        var rows: [(word: String, category: String)] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3, Int(parts[1]) != nil else { continue }
            rows.append((String(parts[0]), String(parts[2])))
        }
        try expect(rows.count >= 300, "补充词库至少 300 条，实际 \(rows.count)")
        let words = Set(rows.map { $0.word.lowercased() })
        let canonicalWords = Set(rows.map { $0.word })
        let categories = Set(rows.map { $0.category })
        for required in ["don't", "it's", "we're", "i've", "can't", "openai", "kubernetes", "nasa"] {
            try expect(words.contains(required), "补充词库缺少 \(required)")
        }
        for category in ["contraction", "abbrev", "tech", "company"] {
            try expect(categories.contains(category), "补充词库缺少分类 \(category)")
        }
        // 2026-12 英文输入评估补缺（见 docs/Durn-英文输入能力评估-2026-12.md）：
        // 表外缩写、词典缺失的真实词、现代技术词、现代词、专名 canonical、人工搭配。
        for required in ["he'll", "she'll", "it'll", "that'll", "there'll",
                         "mustn't", "mightn't", "y'know", "c'mon"] {
            try expect(words.contains(required), "补充词库缺少表外缩写 \(required)")
        }
        for required in ["its", "were", "ill", "wed", "no", "a", "i"] {
            try expect(words.contains(required), "补充词库缺少真实词 \(required)")
        }
        for required in ["emoji", "chatbot", "tokenization", "finetune", "onboarding",
                         "offboarding", "webhook", "microservice", "serverless",
                         "agentic", "zeroshot", "async", "agi"] {
            try expect(words.contains(required), "补充词库缺现代词 \(required)")
        }
        for required in ["macOS", "iOS", "AWS", "Linux", "Android", "Python", "Swift",
                         "Google", "Microsoft", "Apple", "Zoom", "Nike", "Adidas", "I"] {
            try expect(canonicalWords.contains(required), "补充词库缺专名规范拼写 \(required)")
        }
        for required in ["thank you", "such as", "take care of", "as soon as possible"] {
            try expect(words.contains(required), "补充词库缺人工搭配 \(required)")
        }
        for category in ["core", "name", "phrase"] {
            try expect(categories.contains(category), "补充词库缺少分类 \(category)")
        }
    },


    TestCase(name: "english_index_path_correction_keeps_recall") {
        // 生产量级词表走预构建索引：拼写纠错与模糊音必须仍然召回正确词，
        // 不能因为「按词长 / 字母集合预筛 + 提前结束」而漏掉等长的正确拼写。
        var lexicon = ["connectivity": "连通性", "courage": "勇气"]
        for index in 0..<1200 {
            lexicon["zword\(index)"] = "占位"
            lexicon["hword\(index)"] = "占位"
        }
        let engine = EnglishEngine(lexicon: lexicon)
        let typo = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "conectivity", mode: .english), limit: 5)
        try expect(typo.contains { $0.content.primary == "connectivity" },
                   "索引路径必须召回 connectivity，实际 \(typo.map { $0.content.primary })")
        try expectEqual(typo.first { $0.content.primary == "connectivity" }?.match.strategy, .fuzzy)

        let phonetic = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "kerrage", mode: .english), limit: 5)
        try expect(phonetic.contains { $0.content.primary == "courage" },
                   "索引路径必须按发音骨架召回 courage，实际 \(phonetic.map { $0.content.primary })")

        // 英文态误输入拼音（无任何英文前缀命中）：只允许返回有界的纠错候选，
        // 不得因为全词表扫描而把单键拖到数百毫秒（耗时由 perf 门禁覆盖）。
        let pinyin = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "zhongguo", mode: .english), limit: 9)
        try expect(pinyin.count <= 9, "纠错候选必须受 limit 约束")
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

    TestCase(name: "english_complete_frequency_word_is_exact_and_first") {
        // 2026-12 实测：词频表里的完整词（no / too / seem / open）以前不算词典词，
        // 完整键入后被词频更高的屈折形式压到第 2 位（no → not、too → tools、
        // seem → seems、open → OpenAI），NGSL 2212 的单空格命中率只有 89.51%。
        let engine = EnglishEngine(
            lexicon: ["no": "不；没有"],
            frequency: [
                "no": 937_112_320, "not": 2_633_487_000, "now": 611_387_000,
                "too": 176_093_000, "tools": 400_000_000, "took": 150_000_000,
                "seem": 100_000_000, "seems": 150_000_000, "seemed": 120_000_000
            ])
        func query(_ text: String) -> [Candidate] {
            engine.candidates(for: MatchRequest(sessionID: "s", input: text, mode: .english), limit: 5)
        }
        for word in ["no", "too", "seem"] {
            let candidates = query(word)
            try expectEqual(candidates.first?.content.primary, word,
                            "\(word) 必须是首候选：\(candidates.map { $0.content.primary })")
            try expectEqual(candidates.first?.match.strategy, .exact,
                            "\(word) 完整键入必须是完全匹配")
        }
    },

    TestCase(name: "english_complete_word_is_inserted_outside_prefix_window") {
        // elect / ban 被 electronics / bank 等高词频长词挤出前缀 top-K：
        // 完整输入是真实词时必须无条件补进候选并置顶，不能只在「已在前 K 名」时提前。
        var lexicon: [String: String] = [:]
        var frequency: [String: Int] = [:]
        for index in 0..<1200 {
            lexicon["introword\(index)"] = "占位"
            frequency["introword\(index)"] = 1_000 + index
        }
        frequency["electronics"] = 90_000_000
        frequency["election"] = 80_000_000
        frequency["electric"] = 70_000_000
        frequency["electrical"] = 60_000_000
        frequency["electricity"] = 50_000_000
        frequency["electron"] = 40_000_000
        frequency["electronic"] = 30_000_000
        frequency["electrode"] = 20_000_000
        frequency["elect"] = 10_000_000

        let engine = EnglishEngine(lexicon: lexicon, frequency: frequency)
        let candidates = engine.candidates(
            for: MatchRequest(sessionID: "s", input: "elect", mode: .english), limit: 9)
        try expectEqual(candidates.first?.content.primary, "elect",
                        "完整词必须插进候选并置顶：\(candidates.map { $0.content.primary })")
        try expectEqual(candidates.first?.match.strategy, .exact)
    },

    TestCase(name: "english_real_word_gate_keeps_prefix_segments_unpinned") {
        // 词频表是 n-gram token 统计，不是词典：hel（52 万）是打字中途的片段，
        // 不能因为「完整键入」就被置顶，否则 hel → hello 的前缀补全被打断。
        let segment = EnglishEngine(frequency: [
            "hel": 521_616, "help": 611_054_034, "hello": 32_960_381
        ]).candidates(for: MatchRequest(sessionID: "s", input: "hel", mode: .english), limit: 5)
        try expectEqual(segment.first?.content.primary, "help",
                        "hel 不是真实词，不能置顶：\(segment.map { $0.content.primary })")
        try expectEqual(segment.first { $0.content.primary == "hel" }?.match.strategy, .prefix)

        // 缺撇号缩写词干（dont / cant / wont）不是真实词：还原候选必须置顶，
        // 否则「无撇号缩写还原」会从 33/56 掉到 3/56（粗粒度 exact 修复的副作用）。
        let contraction = EnglishEngine(
            lexicon: ["don't": "do not 的缩写", "can't": "cannot 的缩写", "won't": "will not 的缩写"],
            frequency: [
                "don't": 850_000_000, "can't": 780_000_000, "won't": 430_000_000,
                "dont": 20_071_832, "cant": 8_363_193, "wont": 3_978_693
            ])
        for (typed, expected) in [("dont", "don't"), ("cant", "can't"), ("wont", "won't")] {
            let candidates = contraction.candidates(
                for: MatchRequest(sessionID: "s", input: typed, mode: .english), limit: 5)
            try expectEqual(candidates.first?.content.primary, expected,
                            "\(typed) 应还原为 \(expected)：\(candidates.map { $0.content.primary })")
        }

        // 词典里独立成词的形式（its / were）仍然按真实词优先，还原排第二。
        let standalone = EnglishEngine(
            lexicon: ["its": "它的", "were": "be 的过去式", "it's": "it is 的缩写", "we're": "we are 的缩写"],
            frequency: ["its": 525_627_757, "were": 570_699_558,
                        "it's": 1_200_000_000, "we're": 420_000_000])
        let its = standalone.candidates(
            for: MatchRequest(sessionID: "s", input: "its", mode: .english), limit: 3)
        try expectEqual(Array(its.prefix(2)).map { $0.content.primary }, ["its", "it's"],
                        "its 是真词，不能被 it's 顶掉：\(its.map { $0.content.primary })")
        let were = standalone.candidates(
            for: MatchRequest(sessionID: "s", input: "were", mode: .english), limit: 3)
        try expectEqual(Array(were.prefix(2)).map { $0.content.primary }, ["were", "we're"],
                        "were 是真词，不能被 we're 顶掉：\(were.map { $0.content.primary })")
    },

    TestCase(name: "english_lexicon_drops_annotation_keys_and_keeps_curated_phrases") {
        // CC-CEDICT 反查里的多词 key 是释义注解（"according to belief"、
        // "such things as ..."），不是固定搭配：必须从英文候选索引里过滤，
        // 否则首词前缀下会堆一屏噪声。人工确认的搭配（phrase 行）保留。
        let lexicon = EnglishGlossary.sharedEnglishLexicon
        for phrase in ["such as", "because of", "according to", "thank you", "of course"] {
            try expect(lexicon[phrase] != nil, "人工搭配 \(phrase) 必须保留在候选索引里")
        }
        for noise in ["according to belief", "according to custom", "such things as ..."] {
            try expect(lexicon[noise] == nil, "释义注解 \(noise) 必须被过滤")
        }
        try expect(lexicon["hello"] != nil, "单词条目不受多词过滤影响")
    },


    // Rime 兼容策略已完整搬入 C++ 内核；这里验证原生引擎自身，
    // 不再实例化 librime、也不再依赖用户 ~/Library/Rime 目录。
    TestCase(name: "native_kernel_probe_reports_actionable_status") {
        let engine = DurnNativeEngine()
        print("[evidence] native engine: available=\(engine.isAvailable) \(engine.statusMessage)")
        try expect(!engine.statusMessage.isEmpty, "native engine status empty")
    },

    TestCase(name: "native_engine_rime_algebra_rules_in_kernel") {
        let engine = DurnNativeEngine()
        try expect(engine.isAvailable, "native kernel unavailable: \(engine.statusMessage)")
        // 这些拼写全部来自 rime-ice 的 derive 规则；内核必须自己召回。
        let expectations: [(String, String)] = [
            ("hzi", "知"),   // zhi → hzi（声母+元音换位）
            ("wia", "外"),   // wai → wia
            ("qni", "亲"),   // qin → qni
            ("qnig", "请"),  // qing → qnig
            ("dnog", "动"),  // dong → dnog
            ("lui", "流"),   // liu → lui
            ("lng", "狼"),   // lang → lng
            ("dna", "但")    // dan → dna
        ]
        for (input, expected) in expectations {
            let words = engine.candidates(for: MatchRequest(sessionID: "s", input: input), limit: 9)
                .map { $0.content.primary }
            print("[evidence] algebra \(input) -> \(words.prefix(3))")
            try expect(words.contains(expected), "\(input) 应经内核 algebra 召回 \(expected)，实际 \(words)")
        }
    },

    TestCase(name: "native_engine_creates_real_session_and_queries_candidates") {
        let engine = DurnNativeEngine()
        try expect(engine.isAvailable, "native kernel unavailable: \(engine.statusMessage)")
        let candidates = engine.candidates(for: MatchRequest(sessionID: "s", input: "nihao"), limit: 9)
        let words = candidates.map { $0.content.primary }
        print("[evidence] native nihao -> \(words.prefix(5))")
        try expect(!candidates.isEmpty, "native returned no candidates for nihao")
        try expect(words.contains("你好"), "你好 missing from native candidates: \(words)")
        try expect(candidates.allSatisfy { CandidateValidator.isValid($0) }, "native candidate invalid")

        // 同一引擎增量喂键与直接查询必须一致；reset 后不沿用旧组合。
        _ = engine.candidates(for: MatchRequest(sessionID: "s", input: "n"), limit: 9)
        _ = engine.candidates(for: MatchRequest(sessionID: "s", input: "ni"), limit: 9)
        let extended = engine.candidates(for: MatchRequest(sessionID: "s", input: "nihao"), limit: 9)
            .map { $0.content.primary }
        try expect(extended.contains("你好"), "incremental feed lost 你好: \(extended)")
        engine.reset()
        let afterReset = engine.candidates(for: MatchRequest(sessionID: "s", input: "zhongguo"), limit: 9)
            .map { $0.content.primary }
        print("[evidence] native after reset zhongguo -> \(afterReset.prefix(5))")
        try expect(!afterReset.isEmpty, "native returned no candidates after reset")
    }
])
