import Foundation
import DurnEngines
import DurnProtocol
import DurnCore
import DurnSession

// 原生引擎测试直接用 Rust 编译器产出的真实 DDB，不使用任何 mock 词库。
// 测试前置：scripts/test-unit.sh 会先执行 scripts/build-dict.sh。

private func request(_ input: String, script: DurnOutputScript = .simplified) -> MatchRequest {
    MatchRequest(sessionID: "native-test", input: input, mode: .chinese, outputScript: script)
}

private func primary(_ candidates: [Candidate]) -> [String] {
    candidates.map(\.content.primary)
}

private func isolatedEngine() -> (DurnNativeEngine, URL) {
    let temp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-native-tests-\(UUID().uuidString).tsv")
    return (DurnNativeEngine(userFrequencyURL: temp), temp)
}

let nativeEngineSuite = TestSuite(name: "NativeEngine", cases: [
    TestCase(name: "ddb_dictionary_loads_without_librime") {
        let engine = DurnNativeEngine()
        try expect(engine.isAvailable, "原生引擎必须能独立加载 DDB：\(engine.statusMessage)")
        try expect(engine.entryCount >= 400, "基础词库至少应包含数百条词条，实际 \(engine.entryCount)")
        try expect(engine.statusMessage.contains("C++17"), "状态必须标明 C++17 内核")
    },

    TestCase(name: "syllable_split_handles_ambiguous_xian") {
        let engine = DurnNativeEngine()
        let cuts = engine.split("xian")
        try expect(cuts.contains("xian"), "xian 优先按整体音节切分")
        try expect(cuts.contains("xi an"), "xian 也应保留 xi/an 的歧义切法")
        try expect(engine.split("nihao").contains("ni hao"), "nihao 应切为 ni hao")
        try expect(engine.split("123").isEmpty, "非法拼音不得产出切分")
    },

    TestCase(name: "full_pinyin_exact_match") {
        let engine = DurnNativeEngine()
        let result = engine.candidates(for: request("nihao"), limit: 9)
        try expectEqual(result.first?.content.primary, "你好")
        try expect(result.first?.match.strategy == .exact, "整串全拼必须是精确召回")
        try expect((result.first?.match.score ?? 0) > 0.9, "精确召回置信度应高于 0.9")
    },

    TestCase(name: "raw_pinyin_candidate_is_low_priority_and_pinyin_only") {
        // 默认语料已合并 squirrel / rime-ice 的 95 万条基础词库，nihao 有充足
        // 真实候选，不应再占用「候选不足时的拼音原样兜底位」。
        let engine = DurnNativeEngine()
        let result = engine.candidates(for: request("nihao"), limit: 9)
        try expectEqual(result.first?.content.primary, "你好")
        try expect(!primary(result).contains("nihao"),
                   "真实候选充足时不得追加拼音原样兜底位")

        // 兜底能力本身仍要回归：用 test-unit.sh 生成的「仅 Durn 自有 574 条」
        // 精简词库验证，避免它随默认大词库合并而失去测试覆盖。
        guard let defaultURL = DurnNativeEngine.resolveDictionaryURL() else {
            try expect(false, "无法定位默认 DDB")
            return
        }
        let minimalURL = defaultURL.deletingLastPathComponent()
            .appendingPathComponent("durn-minimal.ddb")
        try expect(FileManager.default.fileExists(atPath: minimalURL.path),
                   "test-unit.sh 必须生成精简词库 \(minimalURL.path)")
        let minimal = DurnNativeEngine(dictionaryURL: minimalURL)
        try expect(minimal.isAvailable, "精简词库必须可独立加载")
        let fallback = minimal.candidates(for: request("nihao"), limit: 9)
        try expectEqual(fallback.first?.content.primary, "你好")
        let rawIndex = fallback.firstIndex(where: { $0.content.primary == "nihao" })
        try expect(rawIndex != nil, "精简词库下应提供拼音原样上屏位")
        if let index = rawIndex {
            try expect(index > 0, "原样上屏位不得抢占中文候选首位")
            try expect(fallback[index].match.score < 0.5, "原样上屏位必须是低分兜底")
        }
        // 非拼音快捷码不得追加原样候选，避免污染意图入口。
        let shortcut = primary(engine.candidates(for: request("aif"), limit: 9))
        try expect(!shortcut.contains("aif"), "非拼音快捷码不得追加原样候选")
    },

    TestCase(name: "prefix_recall_prefers_frequent_words") {
        // 隔离个人词频：开发机的真实使用记录会合理抬升「年/你们」，
        // 把「你好」挤出 ni 的短前缀保底席位；该用例只校验词库召回。
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-native-prefix-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        let result = primary(engine.candidates(for: request("ni"), limit: 9))
        try expectEqual(result.first, "你")
        try expect(result.contains("你好"), "高频词「你好」必须进入 ni 的候选")
        if let index = result.firstIndex(of: "你好") {
            // 合并 95 万条语料后，ni 的精确组有几十个生僻同音字（兒/擬/膩…），
            // 引擎用「精确组限流 8 条 + 短前缀高频索引」保证常用词不被完全挤出。
            try expect(index < 9, "「你好」不应被生僻同音字挤出候选列表，实际位置 \(index + 1)")
        }
    },

    TestCase(name: "generated_initials_recall") {
        let engine = DurnNativeEngine()
        let result = primary(engine.candidates(for: request("rgzn"), limit: 9))
        try expect(result.contains("人工智能"), "简拼 rgzn 应命中「人工智能」")
    },

    TestCase(name: "custom_shortcut_recalls_phrase") {
        let engine = DurnNativeEngine()
        let result = engine.candidates(for: request("aif"), limit: 9)
        try expectEqual(result.first?.content.primary, "人工智能转型")
        try expect(result.first?.type == .phrase, "自定义快捷码应保留短语类型")
        try expect(result.first?.match.strategy == .abbreviation, "aif 属于自定义缩写召回")
    },

    TestCase(name: "prompt_shortcut_is_not_executed") {
        let engine = DurnNativeEngine()
        let result = engine.candidates(for: request("code"), limit: 9)
        try expect(result.first?.type == .prompt, "code 应召回代码审查 Prompt")
        try expect(result.first?.permissions.networkRequired == false,
                   "Prompt 候选只上屏，不得声明网络依赖或自动执行")
    },

    TestCase(name: "fuzzy_zh_z_recall") {
        let engine = DurnNativeEngine()
        let result = primary(engine.candidates(for: request("zongguo"), limit: 9))
        try expect(result.contains("中国"), "平翘舌模糊音 zongguo 应召回中国")
    },

    // 正字法等价必须在 C++ 自有内核层直接命中，不能只靠 Swift 会话层兜。
    // 数据全在 DDB + orthographicIndex，不依赖 librime 或任何外部词库。
    TestCase(name: "native_engine_orthographic_equivalents_in_kernel") {
        let engine = DurnNativeEngine()
        let cases: [(String, String)] = [
            ("lue", "略"),      // l + üe，词库存 lve
            ("celue", "策略"),  // 词库存 celve
            ("jv", "句"),       // j/q/x 后 ü 写作 u，词库存 ju
            ("jve", "决"),      // 词库存 jue
            ("liou", "流"),     // iou 缩写为 iu
            ("guei", "规"),     // uei 缩写为 ui
            ("luen", "论"),     // uen 缩写为 un
            ("ve", "月")        // 零声母 ü → yue
        ]
        for (input, expected) in cases {
            let words = primary(engine.candidates(for: request(input), limit: 9))
            try expect(words.contains(expected),
                       "内核层 \(input) 应等价命中「\(expected)」，实际为 \(words.prefix(3))")
        }
    },

    TestCase(name: "native_engine_orthography_preserves_distinctions") {
        let engine = DurnNativeEngine()
        // 正字法等价层不得合并真正的音韵差异：lu≠lü。
        // 注意 zi↔zhi 现由 Rime algebra 的模糊音组显式提供（用户可感知的策略），
        // 不再用它验证「等价不越界」；该语义由 PinyinOrthography 单测守护。
        let lu = primary(engine.candidates(for: request("lu"), limit: 9))
        try expect(!lu.contains("绿"), "lu（路）不得等价到 lü（绿）")
    },

    TestCase(name: "rare_variant_does_not_outrank_common_exact_words") {
        let engine = DurnNativeEngine()
        let words = primary(engine.candidates(for: request("guanjian"), limit: 100))
        try expectEqual(words.first, "关键")
        try expect(words.count > 1 && words[1] != "筦鍵",
                   "冷僻异体「筦鍵」不得占据第 2 位：\(words.prefix(6))")
        guard let rare = words.firstIndex(of: "筦鍵") else {
            try expect(false, "冷僻异体仍须保留召回，不能被删除：\(words.prefix(20))")
            return
        }
        for common in ["管件", "管见"] {
            guard let index = words.firstIndex(of: common) else {
                try expect(false, "同音常用词「\(common)」必须保留召回：\(words.prefix(20))")
                continue
            }
            try expect(index < rare,
                       "「\(common)」必须排在冷僻异体「筦鍵」之前：\(words.prefix(12))")
        }
    },

    TestCase(name: "cold_variants_rank_after_standard_words_across_cases") {
        let engine = DurnNativeEngine()
        // 覆盖同音异体、繁简变体、形近异体、单字异体四类：
        // 正体 / 常用词必须在冷僻异体之前，且异体词仍可召回。
        let cases: [(input: String, standard: String, variant: String)] = [
            ("guanjian", "关键", "筦鍵"),
            ("aganzhengzhuan", "阿甘正传", "阿甘正傳"),
            ("aihongbiandi", "哀鸿遍地", "哀鴻遍地"),
            ("mimi", "秘密", "祕密"),
            ("shenme", "什么", "什麼"),
            ("me", "么", "麼")
        ]
        for item in cases {
            let words = primary(engine.candidates(for: request(item.input), limit: 100))
            guard let standard = words.firstIndex(of: item.standard),
                  let variant = words.firstIndex(of: item.variant) else {
                try expect(false,
                           "\(item.input) 必须同时召回正体「\(item.standard)」与异体「\(item.variant)」：\(words.prefix(12))")
                continue
            }
            try expect(standard < variant,
                       "\(item.input):「\(item.standard)」必须排在「\(item.variant)」之前：\(words.prefix(12))")
        }
    },

    TestCase(name: "session_first_screen_puts_common_words_before_cold_variant") {
        let engine = DurnNativeEngine()
        let configuration = SessionConfiguration(
            sessionID: "rare-variant-session", maxCandidates: 200, pageSize: 200)
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output: SessionOutput?
        for character in "guanjian" {
            output = session.handle(KeyInput(key: String(character)))
        }
        let words = output?.candidates.map(\.content.primary) ?? []
        try expectEqual(words.first, "关键")
        try expect(words.count > 1 && words[1] != "筦键",
                   "会话层第 2 位不得是冷僻异体：\(words.prefix(8))")
        guard let rare = words.firstIndex(where: { $0 == "筦键" || $0 == "筦鍵" }) else {
            try expect(false, "冷僻异体必须仍可通过翻页召回：\(words.prefix(20))")
            return
        }
        for common in ["管件", "管见", "管家", "官价"] {
            guard let index = words.firstIndex(of: common) else {
                try expect(false, "常用词「\(common)」必须保留召回：\(words.prefix(20))")
                continue
            }
            try expect(index < rare,
                       "会话层「\(common)」必须排在冷僻异体之前：\(words.prefix(16))")
        }
    },

    TestCase(name: "zhuanhuan_keeps_common_word_first_without_personal_history") {
        // 「转圜」在本机被个人词频/selection-rank 抬到过首位；隔离个人记录后，
        // 词典层必须仍是「转换」在前。它与 guanjian/筦键 的默认权重缺陷不同：
        // 转圜有真实语料权重（base 1300），高排位来自用户自己的选择记录。
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-native-zhuanhuan-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        let words = primary(engine.candidates(for: request("zhuanhuan"), limit: 100))
        try expectEqual(words.first, "转换")
        guard let common = words.firstIndex(of: "转换"),
              let variant = words.firstIndex(of: "转圜") else {
            try expect(false, "「转换」「转圜」都必须保留召回：\(words.prefix(12))")
            return
        }
        try expect(common < variant, "「转换」必须排在「转圜」之前：\(words.prefix(8))")
    },

    TestCase(name: "personal_frequency_cannot_resurrect_low_confidence_variant") {
        // 即使个人词频把「筦鍵」权重拉到 2.0，它也不能回到完全匹配层；
        // 用户自定义词条（tier0 注入）与前缀快捷码的置顶不受影响。
        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-native-variant-freq-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: temp) }
        let now = String(Int(Date().timeIntervalSince1970))
        try "筦鍵\t2.0\t\(now)\n".write(to: temp, atomically: true, encoding: .utf8)
        let engine = DurnNativeEngine(userFrequencyURL: temp)
        let configuration = SessionConfiguration(
            sessionID: "rare-variant-personal", maxCandidates: 200, pageSize: 200)
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output: SessionOutput?
        for character in "guanjian" {
            output = session.handle(KeyInput(key: String(character)))
        }
        let words = output?.candidates.map(\.content.primary) ?? []
        try expectEqual(words.first, "关键")
        try expect(words.count > 1 && words[1] != "筦键",
                   "个人词频不得把冷僻异体顶到第 2 位：\(words.prefix(8))")
        guard let rare = words.firstIndex(where: { $0 == "筦键" || $0 == "筦鍵" }) else {
            try expect(false, "冷僻异体仍须保留召回：\(words.prefix(20))")
            return
        }
        for common in ["管件", "管见"] {
            guard let index = words.firstIndex(of: common) else {
                try expect(false, "常用词「\(common)」必须保留召回：\(words.prefix(20))")
                continue
            }
            try expect(index < rare,
                       "个人词频下「\(common)」仍须排在冷僻异体之前：\(words.prefix(16))")
        }
    },

    TestCase(name: "xiufu_prefers_repair_and_pushes_rare_variant_out") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let words = primary(engine.candidates(for: request("xiufu"), limit: 100))
        try expectEqual(words.first, "修复")
        // 引擎层仍保留召回；用户可见的会话层由 CandidatePolicy 把它降到扩展层。
        let configuration = SessionConfiguration(
            sessionID: "xiufu-session", maxCandidates: 200, pageSize: 200)
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output: SessionOutput?
        for character in "xiufu" {
            output = session.handle(KeyInput(key: String(character)))
        }
        let sessionWords = output?.candidates.map(\.content.primary) ?? []
        try expectEqual(sessionWords.first, "修复")
        let firstPage = Array(sessionWords.prefix(20))
        try expect(!firstPage.contains("脩脯") && !firstPage.contains("修脯"),
                   "「脩脯/修脯」不得进入 xiufu 首屏：\(firstPage)")
    },

    TestCase(name: "xuanran_prefers_render_over_rare_literal") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let words = primary(engine.candidates(for: request("xuanran"), limit: 100))
        try expectEqual(words.first, "渲染")
        guard let common = words.firstIndex(of: "渲染"),
              let rare = words.firstIndex(of: "泫然") else {
            try expect(false, "「渲染」「泫然」都必须保留召回：\(words.prefix(12))")
            return
        }
        try expect(common < rare, "「渲染」必须排在「泫然」之前：\(words.prefix(8))")
    },

    TestCase(name: "script_mode_reorders_traditional_and_simplified_entries") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let simplified = [
            ("shenme", "什么", "什麼"),
            ("aganzhengzhuan", "阿甘正传", "阿甘正傳"),
            ("me", "么", "麼")
        ]
        for item in simplified {
            let words = primary(engine.candidates(
                for: request(item.0, script: .simplified), limit: 100))
            guard let common = words.firstIndex(of: item.1),
                  let variant = words.firstIndex(of: item.2) else {
                try expect(false, "\(item.0) 简繁两体都必须保留召回：\(words.prefix(12))")
                continue
            }
            try expect(common < variant,
                       "简体模式 \(item.0)：「\(item.1)」应排在「\(item.2)」之前：\(words.prefix(10))")
        }
        // 繁体模式：同一条目顺序反转，简体词必须让位给繁体/正体词。
        for item in simplified {
            let words = primary(engine.candidates(
                for: request(item.0, script: .traditional), limit: 100))
            guard let common = words.firstIndex(of: item.1),
                  let variant = words.firstIndex(of: item.2) else {
                try expect(false, "\(item.0) 繁体模式必须保留两体召回：\(words.prefix(12))")
                continue
            }
            try expect(variant < common,
                       "繁体模式 \(item.0)：「\(item.2)」应排在「\(item.1)」之前：\(words.prefix(10))")
        }
    },

    TestCase(name: "session_script_mode_keeps_matching_variant_first") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        for (script, expected) in [
            (DurnOutputScript.simplified, "什么"),
            (DurnOutputScript.traditional, "什麼")
        ] {
            let configuration = SessionConfiguration(
                sessionID: "script-mode-\(script.rawValue)", maxCandidates: 200,
                pageSize: 200, outputScript: script)
            let session = InputSession(configuration: configuration, chineseEngine: engine)
            var output: SessionOutput?
            for character in "shenme" {
                output = session.handle(KeyInput(key: String(character)))
            }
            let words = output?.candidates.map(\.content.primary) ?? []
            try expectEqual(words.first, expected,
                            "\(script.rawValue) 会话首候选必须是同脚本常用词：\(words.prefix(8))")
        }
    },

    TestCase(name: "daily_high_frequency_words_keep_first_candidate") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let cases: [(String, String)] = [
            ("xiexie", "谢谢"),
            ("nihao", "你好"),
            ("zaijian", "再见"),
            ("duibuqi", "对不起"),
            ("qingwen", "请问"),
            ("meiguanxi", "没关系"),
            ("bukeqi", "不客气"),
            ("gongxi", "恭喜")
        ]
        for (input, expected) in cases {
            let words = primary(engine.candidates(for: request(input), limit: 9))
            try expectEqual(words.first, expected, "\(input) 首候选必须是日常高频词：\(words)")
        }
    },

    TestCase(name: "user_entries_and_shortcuts_bypass_script_penalty") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        // 用户自定义繁体词：简体模式下不能被当成“繁体词条”压下去。
        engine.addUserEntries([
            (word: "啟櫝測試", reading: "qiduceshi", abbrev: "qdc",
             frequency: 9000, type: 1)
        ])
        let custom = primary(engine.candidates(
            for: request("qiduceshi", script: .simplified), limit: 9))
        try expectEqual(custom.first, "啟櫝測試")
        // 前缀快捷码同样不受简繁降权影响。
        let shortcut = primary(engine.candidates(
            for: request("qdc", script: .traditional), limit: 9))
        try expect(shortcut.contains("啟櫝測試"), "自定义缩写不得被简繁模式压制：\(shortcut)")
    },

    TestCase(name: "composition_does_not_pollute_exact_hits") {
        let engine = DurnNativeEngine()
        let exact = primary(engine.candidates(for: request("rengongzhinengzhuanxing"), limit: 9))
        try expectEqual(exact.first, "人工智能转型")
        try expect(!exact.contains("人工智能转行"), "已有精确词条时不得再拼出噪音短语")
        let shurufa = primary(engine.candidates(for: request("shurufa"), limit: 9))
        try expectEqual(shurufa.first, "输入法")
        try expect(!shurufa.contains("输入发"), "单字组合必须被禁止")
    },

    TestCase(name: "long_pinyin_without_exact_word_still_yields_chinese") {
        let engine = DurnNativeEngine()
        // xiangdanran 不是词库整词：过去只剩拼音原样兜底，现在必须召回中文候选，
        // 且存在 reading 短于整串的前导候选，供会话层逐词（第一候选）连续上屏。
        let cands = engine.candidates(for: request("xiangdanran"), limit: 9)
        try expect(!cands.isEmpty, "xiangdanran 不得为空")
        try expect(primary(cands).contains("想"), "应召回前导字「想」")
        let leading = cands.first { ($0.content.secondary?.count ?? 0) < "xiangdanran".count }
        try expect(leading != nil, "应有 reading 短于整串的前导候选")
        try expectEqual(leading?.content.secondary, "xiang")
        // 不破坏精确词：仍首位精确命中，且不被前导候选污染。
        try expectEqual(primary(engine.candidates(for: request("rengongzhinengzhuanxing"), limit: 9)).first,
                        "人工智能转型")
        try expectEqual(primary(engine.candidates(for: request("shurufa"), limit: 9)).first, "输入法")
    },

    TestCase(name: "leading_candidates_do_not_displace_full_match") {
        // 用户词的整串真实命中必须保留在前几位，不能被前导单字挤出 limit 窗口。
        let (engine2, _) = isolatedEngine()
        engine2.addUserEntries([
            (word: "启椟测试", reading: "qiduceshi", abbrev: "qdc", frequency: 9000, type: 1)
        ])
        try expect(primary(engine2.candidates(for: request("qiduceshi"), limit: 9)).contains("启椟测试"),
                   "用户词全拼必须精确命中且不被前导候选挤出")
    },

    TestCase(name: "user_dictionary_injection_and_clear") {
        let (engine, _) = isolatedEngine()
        // 用自定义缩写 qdc 检查：长度 3 不会触发短语组合，才能干净地验证注入前后。
        try expect(!primary(engine.candidates(for: request("qdc"), limit: 9)).contains("启椟测试"),
                   "注入前自定义缩写不应命中该词条")
        engine.addUserEntries([
            (word: "启椟测试", reading: "qiduceshi", abbrev: "qdc", frequency: 9000, type: 1)
        ])
        let byShortcut = primary(engine.candidates(for: request("qdc"), limit: 9))
        try expect(byShortcut.contains("启椟测试"), "个人词条的自定义缩写必须参与召回")
        let byReading = primary(engine.candidates(for: request("qiduceshi"), limit: 9))
        try expect(byReading.contains("启椟测试"), "个人词条的全拼必须精确命中")
        engine.clearUserEntries()
        try expect(!primary(engine.candidates(for: request("qdc"), limit: 9)).contains("启椟测试"),
                   "清理后个人词条必须退出召回")
        try expect(engine.candidates(for: request("nihao"), limit: 9).first?.content.primary == "你好",
                   "清理用户词条不得破坏静态词典")
    },

    TestCase(name: "user_entry_snapshot_replacement_updates_and_clears_correctly") {
        let (engine, _) = isolatedEngine()
        let first = [(word: "启椟测试", reading: "qiduceshi", abbrev: "qdc",
                      frequency: UInt32(9000), type: Int32(1))]
        engine.replaceUserEntries(first)
        try expect(primary(engine.candidates(for: request("qdc"), limit: 9)).contains("启椟测试"),
                   "首次注入后个人词必须命中")
        engine.replaceUserEntries(first)
        try expect(primary(engine.candidates(for: request("qdc"), limit: 9)).contains("启椟测试"),
                   "相同快照重复对齐不得丢失个人词")

        let changed = [(word: "启椟新词", reading: "qiduceshi", abbrev: "qdc",
                        frequency: UInt32(9000), type: Int32(1))]
        engine.replaceUserEntries(changed)
        let updated = primary(engine.candidates(for: request("qdc"), limit: 9))
        try expect(updated.contains("启椟新词"), "快照变化后必须注入新词")
        try expect(!updated.contains("启椟测试"), "快照变化后必须移除旧词")
        engine.replaceUserEntries([])
        try expect(!primary(engine.candidates(for: request("qdc"), limit: 9)).contains("启椟新词"),
                   "空快照必须移除全部个人词")
    },

    TestCase(name: "learning_boosts_selected_word") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let before = engine.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        for _ in 0..<6 { engine.learn(word: "你好") }
        let after = engine.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        try expect(after > before, "用户上屏反馈必须提升词频得分：\(before) -> \(after)")
    },

    TestCase(name: "native_engine_orthography_respects_syllable_boundaries") {
        let engine = DurnNativeEngine()
        // zhangwei = zhang+wei，zhangui = zhan+gui：两者扁平音韵键相同，
        // 但音节边界不同，绝不能互相召回。
        let zhangwei = primary(engine.candidates(for: request("zhangwei"), limit: 9))
        try expectEqual(zhangwei.first, "张伟",
                        "zhangwei 首候选应为张伟，实际 \(zhangwei.prefix(3))")
        try expect(!zhangwei.contains("展柜"),
                   "zhangui 与 zhangwei 跨音节，不得作为正字法等价命中：\(zhangwei)")

        // 同音多解不能被边界校验误伤：方案 / 反感，先 / 西安。
        let fangan = primary(engine.candidates(for: request("fangan"), limit: 9))
        try expect(fangan.contains("方案"), "fangan 应召回方案：\(fangan)")
        try expect(fangan.contains("反感"), "fangan 应召回反感：\(fangan)")
        let xian = primary(engine.candidates(for: request("xian"), limit: 9))
        try expect(xian.contains("先"), "xian 整体音节应召回先：\(xian)")
        try expect(xian.contains("西安"), "xian 也应召回 xi/an 的西安：\(xian)")

        // 合法正字法等价仍按音节对齐命中。
        for (input, expected) in [("celue", "策略"), ("liou", "流"), ("jvece", "决策")] {
            let words = primary(engine.candidates(for: request(input), limit: 9))
            try expect(words.contains(expected),
                       "\(input) 的合法等价不能被误伤，应命中「\(expected)」：\(words.prefix(5))")
        }
    },

    TestCase(name: "explicit_apostrophe_forces_syllable_boundary") {
        let engine = DurnNativeEngine()
        func list(_ input: String, _ breaks: [Int]) -> [String] {
            primary(engine.candidates(
                for: MatchRequest(sessionID: "native-test", input: input,
                                  mode: .chinese, syllableBoundaries: breaks),
                limit: 9))
        }

        // 不带隔音符：xian 仍是整音节，先/现/线 在前，西安排在第 4。
        let xian = list("xian", [])
        try expectEqual(xian.first, "先", "xian 的整音节语义必须保持不变：\(xian)")
        try expect(xian.firstIndex(of: "西安") ?? 99 > 0, "xian 里西安不得跑到首位：\(xian)")

        // 带隔音符：xi'an 只在 xi|an 的音节边界上召回，西安必须首位，
        // 读音同为 xian 的整音节单字全部退出。
        let xianSeparated = list("xian", [2])
        try expectEqual(xianSeparated.first, "西安", "xi'an 首候选应为西安：\(xianSeparated)")
        for single in ["先", "现", "线", "见", "显", "仙"] {
            try expect(!xianSeparated.contains(single),
                       "xi'an 不得召回整音节单字「\(single)」：\(xianSeparated)")
        }

        // fang'an：扁平串是 fangan，边界在第 4 个字母；方案在 fang 的同音池里
        // 排第 8，带边界后必须首位。
        let fang = list("fang", [])
        try expectEqual(fang.first, "方", "fang 首候选保持「方」：\(fang)")
        let fangSeparated = list("fangan", [4])
        try expectEqual(fangSeparated.first, "方案", "fang'an 首候选应为方案：\(fangSeparated)")
        for single in ["方", "放", "房", "防", "仿", "芳", "访"] {
            try expect(!fangSeparated.contains(single),
                       "fang'an 不得召回整音节单字「\(single)」：\(fangSeparated)")
        }

        // zhang'an：扁平串是 zhangan，边界在第 5 个字母。词库没有两字「张安」，
        // 但 zhang 的整音节单字必须全部消失，只剩能按 zhang|an 对齐的多字词。
        let zhangSeparated = list("zhangan", [5])
        try expect(!zhangSeparated.isEmpty, "zhang'an 应召回按 zhang|an 对齐的多字词")
        try expect(zhangSeparated.allSatisfy { $0.count >= 2 },
                   "zhang'an 不应召回单字：\(zhangSeparated)")
        for single in ["张", "章", "长", "掌", "丈", "帐", "仗"] {
            try expect(!zhangSeparated.contains(single),
                       "zhang'an 不得召回整音节单字「\(single)」：\(zhangSeparated)")
        }
    },

    TestCase(name: "explicit_apostrophe_keeps_plain_input_unchanged") {
        let engine = DurnNativeEngine()
        // 没有显式边界的请求与旧版完全一致：西安仍可被 xian 召回，但不在首位。
        let plain = primary(engine.candidates(for: request("xian"), limit: 9))
        try expect(plain.contains("先"), "xian 必须继续召回先：\(plain)")
        try expect(plain.contains("西安"), "xian 必须继续召回西安：\(plain)")
        let separated = primary(engine.candidates(
            for: MatchRequest(sessionID: "native-test", input: "xian",
                              mode: .chinese, syllableBoundaries: [2]), limit: 9))
        try expectEqual(separated.first, "西安", "xi'an 首候选应为西安：\(separated)")
        // 中文原样上屏位不应在显式边界下把扁平拼音 xian 塞回候选列表。
        try expect(!separated.contains("xian"),
                   "xi'an 不应提供扁平拼音原样上屏位：\(separated)")
    },

    TestCase(name: "personal_frequency_does_not_affect_unused_words") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        let before = engine.candidates(for: request("zhongguo"), limit: 9).first?.match.score
        for _ in 0..<6 { engine.learn(word: "你好") }
        let after = engine.candidates(for: request("zhongguo"), limit: 9).first?.match.score
        try expect(before == after,
                   "学习其他词不得改变未使用词的得分：\(String(describing: before)) -> \(String(describing: after))")
    },

    TestCase(name: "personal_frequency_decays_over_time") {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-freq-decay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date().timeIntervalSince1970
        let fresh = directory.appendingPathComponent("fresh.tsv")
        let stale = directory.appendingPathComponent("stale.tsv")
        // 用一个非精确、分数未触顶的前缀候选观察个人词频带来的增量。
        // 键必须与词条存储词一致（词库中该词写作「長尾巴」）。
        let freshLine = "長尾巴\t8\t\(now)\n"
        let staleLine = "長尾巴\t8\t\(now - 60 * 24 * 3600)\n"
        try freshLine.write(to: fresh, atomically: true, encoding: .utf8)
        try staleLine.write(to: stale, atomically: true, encoding: .utf8)
        let freshEngine = DurnNativeEngine(userFrequencyURL: fresh)
        let staleEngine = DurnNativeEngine(userFrequencyURL: stale)
        func learnedScore(_ engine: DurnNativeEngine) -> Double {
            engine.candidates(for: request("zhangwei"), limit: 12)
                .first { $0.content.primary == "長尾巴" }?.match.score ?? 0
        }
        let freshScore = learnedScore(freshEngine)
        let staleScore = learnedScore(staleEngine)
        try expect(freshScore > staleScore,
                   "60 天未使用的词应按半衰期回落：fresh=\(freshScore) stale=\(staleScore) list=\(primary(freshEngine.candidates(for: request("zhangwei"), limit: 12)))")
    },

    TestCase(name: "personal_frequency_caps_entries_and_writes_atomically") {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-freq-cap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("freq.tsv")
        let now = Date().timeIntervalSince1970
        var payload = ""
        for index in 0..<6000 {
            // 用互不相同、且都在单条权重上限内的权重，避免并列时淘汰结果不确定。
            payload += "w\(index)\t\(1000.0 - Double(index) * 0.1)\t\(now)\n"
        }
        try payload.write(to: source, atomically: true, encoding: .utf8)
        let engine = DurnNativeEngine(userFrequencyURL: source)
        engine.deactivate()
        let saved = try String(contentsOf: source, encoding: .utf8)
        let lines = saved.split(separator: "\n")
        try expect(lines.count <= 5000,
                   "个人词频条目必须封顶 5000，实际 \(lines.count)")
        try expect(lines.contains(where: { $0.hasPrefix("w0\t") }),
                   "高频词必须保留：lines=\(lines.count) head=\(saved.prefix(80))")
        try expect(!lines.contains(where: { $0.hasPrefix("w5999\t") }),
                   "超出上限的低频词必须淘汰")
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        try expect(!leftovers.contains(where: { $0.contains(".tmp.") }),
                   "原子写不得留下临时文件：\(leftovers)")
    },

    TestCase(name: "personal_frequency_persists_across_engine_instances") {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-freq-persist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("freq.tsv")
        let baselineURL = directory.appendingPathComponent("baseline.tsv")
        let baseline = DurnNativeEngine(userFrequencyURL: baselineURL)
        let before = baseline.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        let engine = DurnNativeEngine(userFrequencyURL: shared)
        for _ in 0..<6 { engine.learn(word: "你好") }
        engine.deactivate()
        let restored = DurnNativeEngine(userFrequencyURL: shared)
        let after = restored.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        try expect(after > before,
                   "重启/重载后个人词频必须生效：\(before) -> \(after)")
        let firstLine = try String(contentsOf: shared, encoding: .utf8)
            .split(separator: "\n").first.map(String.init) ?? ""
        try expect(firstLine.split(separator: "\t").count == 3,
                   "个人词频文件应包含 word/weight/timestamp 三列：\(firstLine)")
    },

    TestCase(name: "personal_frequency_penalty_weakens_only_learned_words") {
        let (engine, temp) = isolatedEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        // 「长尾巴」是 changwei 的前缀候选，基础分未触顶，能观察到个人权重变化。
        func score() -> Double {
            engine.candidates(for: request("changwei"), limit: 12)
                .first { $0.content.primary == "长尾巴" }?.match.score ?? 0
        }
        let baseline = score()
        for _ in 0..<6 { engine.learn(word: "长尾巴") }
        let learned = score()
        engine.penalize(word: "长尾巴")
        let penalized = score()
        try expect(learned > baseline, "学习后分数应上升：\(baseline) -> \(learned)")
        try expect(penalized < learned, "隐式负反馈应降低分数：\(learned) -> \(penalized)")
        try expect(penalized > baseline, "单次降权必须弱于 6 次学习，不能打到冷门：\(penalized)")

        // 未学习过的词不产生任何变化（更不会创建负数记录）。
        let before = primary(engine.candidates(for: request("changwei"), limit: 12))
        engine.penalize(word: "从未学习过的词")
        let after = primary(engine.candidates(for: request("changwei"), limit: 12))
        try expect(before == after, "惩罚未学习过的词不得影响任何排序")
    },

    TestCase(name: "personal_frequency_loads_legacy_two_column_file") {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-freq-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("freq.tsv")
        let empty = directory.appendingPathComponent("empty.tsv")
        // 旧版本只有 word<TAB>count 两列；升级后必须继续生效。
        try "你好\t6\n".write(to: legacy, atomically: true, encoding: .utf8)
        let upgraded = DurnNativeEngine(userFrequencyURL: legacy)
        let baseline = DurnNativeEngine(userFrequencyURL: empty)
        let upgradedScore = upgraded.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        let baselineScore = baseline.candidates(for: request("nihao"), limit: 9).first?.match.score ?? 0
        try expect(upgradedScore > baselineScore,
                   "旧两列词频文件必须平滑升级：\(baselineScore) -> \(upgradedScore)")
    },

    TestCase(name: "literary_entries_require_complete_exact_pinyin") {
        let engine = DurnNativeEngine()
        let xiehouyu = "八仙过海——各显神通"
        let full = "baxianguohaigexianshentong"
        try expect(primary(engine.candidates(for: request(full), limit: 30)).contains(xiehouyu),
                   "完整全拼必须召回歇后语")
        for prefix in ["baxian", "baxianguohai", "bxghgxst"] {
            try expect(!primary(engine.candidates(for: request(prefix), limit: 30)).contains(xiehouyu),
                       "短前缀 / 简拼不得召回歇后语：\(prefix)")
        }
        let quote = "我们生活在阴沟里，但有人依然仰望星空"
        let quoteReading = "womenshenghuozaiyingoulidanyourenyiranyangwangxingkong"
        try expect(primary(engine.candidates(for: request(quoteReading), limit: 30)).contains(quote),
                   "完整全拼必须召回名人名言")
        try expect(!primary(engine.candidates(for: request("womenshenghuo"), limit: 30)).contains(quote),
                   "名言不得混入日常短输入")
    },

    TestCase(name: "short_prefix_recall_uses_frequency_index_not_full_scan") {
        // 1~5 字母前缀过去按 reading 字典序扫 4096 条，n/ni/zhon 的 P50 都在
        // 0.5ms 量级。频率索引把召回与显示拆开后，应稳定落在几十微秒内。
        let engine = DurnNativeEngine()
        for input in ["n", "ni", "zhon"] {
            guard let bench = engine.benchmark(input: input, iterations: 300) else {
                try expect(false, "\(input) benchmark 必须返回结果")
                continue
            }
            try expect(bench.p50Micros < 200,
                       "\(input) 短前缀 P50 应低于 200us，实测 \(bench.p50Micros)us")
        }
    },

    TestCase(name: "exact_recall_returns_more_than_legacy_sixteen") {
        // 高同音单字（yi/shi/ji）的精确候选不应在召回阶段就被 16 条上限截断；
        // 召回上限与显示上限拆开后，限流只负责候选池规模，不改变首屏语义。
        let engine = DurnNativeEngine()
        let exact = engine.candidates(for: request("yi"), limit: 100)
            .filter { $0.match.strategy == .exact }
        try expect(exact.count > 16,
                   "yi 的精确候选召回数应超过旧的 16 条上限，实际 \(exact.count)")
    },

    TestCase(name: "query_latency_is_sub_millisecond") {
        let engine = DurnNativeEngine()
        let bench = engine.benchmark(input: "nihao", iterations: 500)
        try expect(bench != nil, "benchmark 必须返回结果")
        if let bench = bench {
            try expect(bench.p50Micros < 500,
                       "单轮查询 P50 应低于 500us，实测 \(bench.p50Micros)us")
        }
    },

    TestCase(name: "default_chinese_engine_is_native") {
        try expect(DurnSettings.default.chineseEngine == .native,
                   "默认中文引擎必须是 Durn 自有内核，而不是 librime")
    },

    TestCase(name: "legacy_settings_json_defaults_to_native") {
        let legacy = """
        {"schemaVersion":1,"pageSize":7,"enabledProviders":{"rime":true}}
        """
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: Data(legacy.utf8))
        try expect(decoded.chineseEngine == .native, "旧偏好快照升级后应使用原生引擎")
        try expectEqual(decoded.pageSize, 7, "升级不得丢弃已有偏好")
    }
])
