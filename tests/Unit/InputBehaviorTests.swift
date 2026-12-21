import Foundation
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

// MARK: - 测试替身

/// 固定候选引擎：让排序 / 输出模式 / 右侧关联的断言不受真实词库波动影响。
private final class FixedEngine: InputEngine {
    let identifier = "test.fixed"
    let isAvailable = true
    var statusMessage: String { "fixed test engine" }
    private let words: [String]

    init(_ words: [String]) { self.words = words }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_fixed_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: request.input),
                metadata: CandidateMetadata(source: "test.fixed", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: request.input,
                                      score: 0.92 - Double(index) * 0.04),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

private func type(_ session: InputSession, _ text: String) -> SessionOutput {
    var last = SessionOutput.ignored
    for character in text { last = session.handle(KeyInput(key: String(character))) }
    return last
}

private func fixedCandidate(_ word: String, id: String, score: Double, reading: String = "ceshi") -> Candidate {
    Candidate(
        candidateID: id,
        sessionID: "test",
        type: .word,
        content: CandidateContent(primary: word, secondary: reading),
        metadata: CandidateMetadata(source: "test.fixed", languages: ["zh-CN"]),
        match: CandidateMatch(strategy: .exact, trigger: "abc", score: score),
        ranking: CandidateRanking(priority: 50)
    )
}

let inputBehaviorSuite = TestSuite(name: "InputBehavior", cases: [
    // MARK: 组合串中间标点

    TestCase(name: "url_seed_dot_enters_literal_run") {
        let session = InputSession()
        _ = type(session, "www")
        let dot = session.handle(KeyInput(key: "."))
        try expectEqual(dot.committedText, nil, "网址种子后的点号不得提前上屏")
        try expectEqual(dot.composition, "www.")
        try expectEqual(dot.handled, true)
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "www.")
    },

    TestCase(name: "punctuation_splits_segments_into_full_url") {
        let session = InputSession()
        var text = ""
        for part in ["www", ".", "baidu", ".", "com"] {
            let output = type(session, part)
            text += output.committedText ?? ""
        }
        text += session.handle(KeyInput(key: "return")).committedText ?? ""
        try expectEqual(text, "www.baidu.com")
    },

    TestCase(name: "punctuation_uses_explicitly_selected_candidate") {
        let session = InputSession(
            configuration: SessionConfiguration(punctuationPolicy: .rawPreferred))
        _ = type(session, "ni")
        let moved = session.handle(KeyInput(key: "down"))
        guard moved.selectedIndex < session.candidates.count else {
            throw AssertionFailure(message: "no second candidate", file: #file, line: #line)
        }
        let expected = session.candidates[moved.selectedIndex].content.primary
        let dot = session.handle(KeyInput(key: "."))
        try expectEqual(dot.committedText, expected + ".")
    },

    TestCase(name: "punctuation_selected_candidate_policy_and_explicit_width") {
        // 策略只决定标点前上屏哪段文本；宽度完全由独立的全局字段决定。
        let half = InputSession(configuration: SessionConfiguration(
            punctuationPolicy: .selectedCandidate, punctuationWidth: .halfWidth))
        _ = type(half, "nihao")
        try expectEqual(half.handle(KeyInput(key: ",")).committedText, "你好,")

        let full = InputSession(configuration: SessionConfiguration(
            punctuationPolicy: .selectedCandidate, punctuationWidth: .fullWidth))
        _ = type(full, "nihao")
        try expectEqual(full.handle(KeyInput(key: ",")).committedText, "你好，")
    },

    TestCase(name: "punctuation_passes_through_when_width_is_half") {
        let session = InputSession(configuration: SessionConfiguration(punctuationWidth: .halfWidth))
        let dot = session.handle(KeyInput(key: "."))
        try expectEqual(dot.handled, false)
        try expect(dot.committedText == nil, "idle punctuation must not insert text")
    },

    TestCase(name: "punctuation_defaults_to_half_width") {
        // 默认半角：空组合串把标点交还宿主，宿主插入 ASCII 半角。
        let chinese = InputSession()
        let idle = chinese.handle(KeyInput(key: ","))
        try expectEqual(idle.handled, false)
        try expect(idle.committedText == nil, "默认半角时空组合不自行上屏标点")

        // 中文拼音组合：先上屏候选，再插入半角标点。
        let pinyin = InputSession()
        _ = type(pinyin, "nihao")
        try expectEqual(pinyin.handle(KeyInput(key: ",")).committedText, "你好,")

        // 英文状态：保持半角；空组合串交还宿主。
        let english = InputSession(configuration: SessionConfiguration(mode: .english))
        _ = type(english, "hello")
        try expectEqual(english.handle(KeyInput(key: ",")).committedText, "hello,")
        let englishIdle = InputSession(configuration: SessionConfiguration(mode: .english))
        try expectEqual(englishIdle.handle(KeyInput(key: ".")).handled, false)

        // 网址 / 文件名不是合法拼音，点号进入字面串，由回车整串上屏。
        let url = InputSession()
        _ = type(url, "www")
        try expectEqual(url.handle(KeyInput(key: ".")).committedText, nil)
        try expectEqual(url.composition, "www.")
    },

    // 符号键分语境：中文句读一下即出；邮箱 / 网址 / 编程语境进入字面串，整串上屏。
    TestCase(name: "symbol_keys_enter_literal_run_in_tech_contexts") {
        // 普通中文句读：zhuangtai 再按 . 直接上屏「状态.」（默认半角）。
        let chineseDot = InputSession(chineseEngine: FixedEngine(["状态"]))
        _ = type(chineseDot, "zhuangtai")
        try expectEqual(chineseDot.handle(KeyInput(key: ".")).committedText, "状态.",
                        "默认半角下 . 必须直接上屏候选 + 半角句号")
        try expectEqual(chineseDot.composition, "", "上屏后不需要再按空格")

        // 邮箱：@ 进入字面串，不得把拼音候选上屏；回车整串上屏。
        let email = InputSession(chineseEngine: FixedEngine([]))
        _ = type(email, "zhuangtai")
        let at = email.handle(KeyInput(key: "@"))
        try expectEqual(at.committedText, nil, "@ 不得提前上屏拼音候选")
        try expectEqual(email.composition, "zhuangtai@")
        _ = type(email, "163.com")
        try expectEqual(email.composition, "zhuangtai@163.com")
        try expectEqual(email.handle(KeyInput(key: "return")).committedText, "zhuangtai@163.com")

        // 显式半角：只影响中文句读，不影响字面串。
        let half = InputSession(configuration: SessionConfiguration(punctuationWidth: .halfWidth),
                                chineseEngine: FixedEngine(["状态"]))
        _ = type(half, "zhuangtai")
        try expectEqual(half.handle(KeyInput(key: ".")).committedText, "状态.")

        // 编程：C++ 输出半角 C++（Shift+C 直通后 ++ 继续直通，不得变全角）。
        let cpp = InputSession(chineseEngine: FixedEngine([]))
        try expectEqual(cpp.handle(KeyInput(key: "C", modifiers: [.shift])).committedText, "C")
        try expectEqual(cpp.handle(KeyInput(key: "+")).committedText, "+")
        try expectEqual(cpp.handle(KeyInput(key: "+")).committedText, "+")
        try expectEqual(cpp.composition, "")
        // 小写输入同样进入字面串。
        let lower = InputSession(chineseEngine: FixedEngine([]))
        _ = lower.handle(KeyInput(key: "c"))
        _ = lower.handle(KeyInput(key: "+"))
        _ = lower.handle(KeyInput(key: "+"))
        try expectEqual(lower.composition, "c++")
        try expectEqual(lower.handle(KeyInput(key: "return")).committedText, "c++")

        // 英文模式同样进入字面串，符号不跟随全角标点。
        let english = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(english, "hello")
        try expectEqual(english.handle(KeyInput(key: "+")).committedText, nil)
        try expectEqual(english.composition, "hello+")
        try expectEqual(english.handle(KeyInput(key: "return")).committedText, "hello+")

        let englishFull = InputSession(
            configuration: SessionConfiguration(mode: .english, punctuationWidth: .fullWidth),
            englishEngine: EnglishEngine())
        _ = type(englishFull, "hello")
        _ = englishFull.handle(KeyInput(key: "+"))
        try expectEqual(englishFull.composition, "hello+", "字面串里的符号保持 ASCII")

        // 无候选（非法拼音）：符号进入字面串，回车整串上屏。
        let raw = InputSession(chineseEngine: FixedEngine([]))
        _ = type(raw, "qzqz")
        try expectEqual(raw.handle(KeyInput(key: "#")).committedText, nil)
        try expectEqual(raw.composition, "qzqz#")
        try expectEqual(raw.handle(KeyInput(key: "return")).committedText, "qzqz#")

        // 选中项不是第一条时，句读必须跟随「当前候选」，而不是永远取第一条。
        let moved = InputSession(chineseEngine: FixedEngine(["甲词", "乙词"]))
        _ = type(moved, "ceshi")
        _ = moved.handle(KeyInput(key: "down"))
        try expectEqual(moved.handle(KeyInput(key: ".")).committedText, "乙词.")

        // 空组合：默认半角交还宿主；显式全角才由会话上屏全角符号。
        let idleDefault = InputSession()
        try expectEqual(idleDefault.handle(KeyInput(key: "@")).handled, false)
        let idleFull = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        try expectEqual(idleFull.handle(KeyInput(key: "@")).committedText, "＠")
        let idleEnglish = InputSession(configuration: SessionConfiguration(mode: .english))
        try expectEqual(idleEnglish.handle(KeyInput(key: "@")).handled, false)
        let idleHalf = InputSession(configuration: SessionConfiguration(punctuationWidth: .halfWidth))
        try expectEqual(idleHalf.handle(KeyInput(key: "@")).handled, false)
    },

    TestCase(name: "literal_run_space_accumulates_instead_of_completion") {
        // 统一口径：网址 / 邮箱这类非拼音字面串里，空格是真实空格，
        // 随整串一起累积，由回车一次上屏；不再有「空格选更短补全」的改写路径。
        let url = InputSession()
        _ = type(url, "www")
        _ = url.handle(KeyInput(key: "."))
        let spaced = url.handle(KeyInput(key: "space"))
        try expectEqual(spaced.committedText, nil, "字面串里的空格不能触发选词或提前上屏")
        try expectEqual(url.composition, "www. ")
        try expectEqual(url.handle(KeyInput(key: "return")).committedText, "www. ")

        let email = InputSession()
        _ = type(email, "user@example.com")
        try expectEqual(email.handle(KeyInput(key: "space")).committedText, nil)
        try expectEqual(email.composition, "user@example.com ")

        // 更长的补全仍由空格采纳（hello@ → hello@gmail.com），不能被字面提交抢走。
        let completion = InputSession(
            configuration: SessionConfiguration(mode: .english, textAssistEnabled: true),
            englishEngine: FixedEngine(["hello@gmail.com"]))
        _ = type(completion, "hello@")
        try expectEqual(completion.handle(KeyInput(key: "space")).committedText, "hello@gmail.com ",
                        "更长补全的空格采纳语义必须保留")

        // 合法拼音命令在非终端宿主里仍让位选词（du → 读）。
        let command = InputSession(chineseEngine: FixedEngine(["读", "度"]))
        _ = type(command, "du")
        try expectEqual(command.handle(KeyInput(key: "space")).committedText, "读",
                        "非终端宿主里 du 的空格仍是选词，不能被字面提交抢走")

        // 非默认回车策略下，网址种子的回车也必须整串原样上屏。
        let seeded = InputSession(
            configuration: SessionConfiguration(returnPolicy: .firstCandidate))
        _ = type(seeded, "www.")
        try expectEqual(seeded.handle(KeyInput(key: "return")).committedText, "www.",
                        "回车策略不能让网址种子丢点号")
    },

    TestCase(name: "space_literal_policy_follows_host_and_pinyin") {
        let previous = DurnTextAssistEnvironment.hostContextProvider
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }

        // 普通文本框：非拼音串但有中文简称候选（www → 勿忘我）仍可选词。
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Notes", isCLIHost: false)
        }
        let text = InputSession(chineseEngine: FixedEngine(["勿忘我"]))
        _ = type(text, "www")
        try expectEqual(text.handle(KeyInput(key: "space")).committedText, "勿忘我",
                        "普通文本框里的简称候选不能被字面规则废掉")

        // 终端：同一串必须是字面空格。
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Terminal", isCLIHost: true)
        }
        let cli = InputSession(chineseEngine: FixedEngine(["勿忘我"]))
        _ = type(cli, "www")
        try expectEqual(cli.handle(KeyInput(key: "space")).committedText, nil)
        try expectEqual(cli.composition, "www ")

        // 终端里多字母合法拼音仍然选词：宿主规则不能把正常中文输入废掉。
        let pinyin = InputSession(chineseEngine: FixedEngine(["张"]))
        _ = type(pinyin, "zhang")
        try expectEqual(pinyin.handle(KeyInput(key: "space")).committedText, "张")
    },

    TestCase(name: "non_pinyin_identifiers_accumulate_literally") {
        // data-id / fn(a,b)：连字符、括号、逗号都是字符本身，整串由回车一次上屏。
        let hyphen = InputSession(chineseEngine: FixedEngine(["打他"]))
        _ = type(hyphen, "data-id")
        try expectEqual(hyphen.composition, "data-id")
        try expectEqual(hyphen.handle(KeyInput(key: "space")).committedText, nil,
                        "标识串里的空格按字面累积，不能触发选词")
        try expectEqual(hyphen.composition, "data-id ")
        try expectEqual(hyphen.handle(KeyInput(key: "return")).committedText, "data-id ")

        let call = InputSession(chineseEngine: FixedEngine(["啊"]))
        _ = type(call, "fn(a,b)")
        try expectEqual(call.composition, "fn(a,b)", "括号与逗号不能被提前分段成候选")
        try expectEqual(call.handle(KeyInput(key: "return")).committedText, "fn(a,b)")
    },

    TestCase(name: "abbreviation_space_is_blocked_after_ascii_identifier") {
        // 独立上下文（聊天 / 正文）：aif + 空格仍展开简称。
        let chat = InputSession(chineseEngine: PinyinEngine())
        _ = type(chat, "aif")
        try expect(chat.candidates.contains { $0.content.primary == "人工智能转型" },
                   "aif 必须保留简称候选")
        try expectEqual(chat.handle(KeyInput(key: "space")).committedText, "人工智能转型")

        // 前文是 ASCII 标识符（foo| 后接着打）：同一次输入是代码 / 变量名，不能展开。
        let identifier = InputSession(chineseEngine: PinyinEngine())
        identifier.setPrecededByIdentifier(true)
        _ = type(identifier, "aif")
        try expectEqual(identifier.handle(KeyInput(key: "space")).committedText, nil,
                        "标识符前文不能展开简称")
        try expectEqual(identifier.composition, "aif ")
        try expectEqual(identifier.handle(KeyInput(key: "return")).committedText, "aif ")
    },

    TestCase(name: "paging_alias_rolls_back_when_identifier_continues") {
        // 同一个编辑器里：- / = 先按翻页消费；下一个键若继续标识符，
        // 说明用户其实在敲字面串，把别名回滚补回去（不看应用身份）。
        let session = InputSession(chineseEngine: FixedEngine(["打他"]))
        _ = type(session, "data")
        let page = session.handle(KeyInput(key: "prevpage", pagingAlias: "-"))
        try expect(page.handled, "别名先按翻页消费")
        try expectEqual(session.composition, "data")
        _ = session.handle(KeyInput(key: "i"))
        try expectEqual(session.composition, "data-i", "下一个键继续标识符时把 - 回滚成字面")
        _ = session.handle(KeyInput(key: "d"))
        try expectEqual(session.composition, "data-id")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "data-id")

        let equals = InputSession(chineseEngine: FixedEngine(["磨得"]))
        _ = type(equals, "data")
        _ = equals.handle(KeyInput(key: "nextpage", pagingAlias: "="))
        _ = equals.handle(KeyInput(key: "1"))
        try expectEqual(equals.composition, "data=1", "等号别名同样回滚")

        // 中文标点 / 空格是选词动作，不触发回滚：翻页结果保留。
        let dot = InputSession(chineseEngine: FixedEngine(["打他"]))
        _ = type(dot, "data")
        _ = dot.handle(KeyInput(key: "prevpage", pagingAlias: "-"))
        try expectEqual(dot.handle(KeyInput(key: ".")).committedText, "打他.",
                        "翻页后按中文标点不能被回滚成字面句点")

        let space = InputSession(chineseEngine: FixedEngine(["甲", "乙"]))
        _ = type(space, "data")
        _ = space.handle(KeyInput(key: "nextpage", pagingAlias: "="))
        try expectEqual(space.handle(KeyInput(key: "space")).committedText, "甲",
                        "翻页后按空格仍是选词")
    },

    TestCase(name: "paging_alias_digit_selects_candidate_after_real_page_flip") {
        // 真翻过页之后数字回到候选序号语义：第 2 页按 2 选本页第 2 个，
        // 不能再把 `=` / `-` 与数字一起追加进组合串（shi=2）。
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 6, pageSize: 3),
            chineseEngine: FixedEngine(["是", "世界", "四", "时", "事", "使"]))
        _ = type(session, "shi")
        _ = session.handle(KeyInput(key: "nextpage", pagingAlias: "="))
        try expectEqual(session.candidates.map(\.content.primary), ["时", "事", "使"],
                        "等号别名必须真的翻到第 2 页")
        let selected = session.handle(KeyInput(key: "2"))
        try expectEqual(selected.committedText, "事", "真翻页后数字按序号选第 2 个候选")
        try expectEqual(session.composition, "", "不允许把 =2 追加进组合串")

        // 未翻页（第 1 页按 `-` 是无效果空操作）时别名不算生效：数字仍按字面回滚。
        let boundary = InputSession(
            configuration: SessionConfiguration(maxCandidates: 6, pageSize: 3),
            chineseEngine: FixedEngine(["是", "世界", "四", "时", "事", "使"]))
        _ = type(boundary, "shi")
        _ = boundary.handle(KeyInput(key: "prevpage", pagingAlias: "-"))
        _ = boundary.handle(KeyInput(key: "2"))
        try expectEqual(boundary.composition, "shi-2",
                        "未真的翻页时保持既有字面回滚规则")
    },

    TestCase(name: "paging_alias_digit_stays_literal_in_literal_first_hosts") {
        // 终端 / 代码编辑器 / 地址栏本来就要求字面符号：真翻页后数字仍是字面，
        // 保证 data=1 这类写法不被改写成中文候选。普通文本框仍按序号选词（见上一条）。
        let original = DurnTextAssistEnvironment.hostContextProvider
        defer { DurnTextAssistEnvironment.hostContextProvider = original }
        let hosts = [
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Terminal",
                                    applicationName: "Terminal", isCLIHost: true),
            DurnHostContextSnapshot(bundleIdentifier: "com.microsoft.VSCode",
                                    applicationName: "Code"),
            DurnHostContextSnapshot(bundleIdentifier: "com.google.Chrome",
                                    applicationName: "Chrome", isBrowser: true, isAddressBar: true)
        ]
        for host in hosts {
            DurnTextAssistEnvironment.hostContextProvider = { host }
            let session = InputSession(
                configuration: SessionConfiguration(maxCandidates: 6, pageSize: 3),
                chineseEngine: FixedEngine(["是", "世界", "四", "时", "事", "使"]))
            _ = type(session, "shi")
            _ = session.handle(KeyInput(key: "nextpage", pagingAlias: "="))
            try expectEqual(session.candidates.map(\.content.primary), ["时", "事", "使"],
                            "\(host.bundleIdentifier) 也要真的翻页")
            let digit = session.handle(KeyInput(key: "2"))
            try expectEqual(digit.committedText, nil,
                            "\(host.bundleIdentifier) 里真翻页后数字不能选词")
            try expectEqual(session.composition, "shi=2",
                            "\(host.bundleIdentifier) 里数字仍按字面回滚")

            let literal = InputSession(
                configuration: SessionConfiguration(maxCandidates: 6, pageSize: 3),
                chineseEngine: FixedEngine(["是", "世界", "四", "时", "事", "使"]))
            _ = type(literal, "data")
            _ = literal.handle(KeyInput(key: "nextpage", pagingAlias: "="))
            _ = literal.handle(KeyInput(key: "1"))
            try expectEqual(literal.composition, "data=1",
                            "\(host.bundleIdentifier) 里 data=1 不能被改写")
        }
    },

    TestCase(name: "english_word_terminator_commits_whole_string") {
        // 英文单词这类自然语言单元 + 终止标点：整串一次上屏，后续输入不再并进同一串。
        let session = InputSession()
        _ = type(session, "ok")
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "ok,")
        try expectEqual(session.composition, "")
        _ = type(session, "hello")
        try expectEqual(session.handle(KeyInput(key: ";")).committedText, "hello;")

        // 机器串继续累积到回车：含数字 / 符号就不算自然语言单元。
        let machine = InputSession()
        _ = type(machine, "v2ex")
        _ = machine.handle(KeyInput(key: ","))
        try expectEqual(machine.composition, "v2ex,")
        try expectEqual(machine.handle(KeyInput(key: "return")).committedText, "v2ex,")

        // 句号不做词表猜测：usr. 继续累积，避免误把 usr 当英文词。
        let period = InputSession()
        _ = type(period, "usr")
        _ = period.handle(KeyInput(key: "."))
        try expectEqual(period.composition, "usr.")
        _ = type(period, "b")
        try expectEqual(period.composition, "usr.b", "句号后的字母继续累积成机器串")

        // 合法拼音保持「取词 + 标点」。
        let pinyin = InputSession(chineseEngine: FixedEngine(["中"]))
        _ = type(pinyin, "zhong")
        try expectEqual(pinyin.handle(KeyInput(key: ",")).committedText, "中,")
    },

    TestCase(name: "chinese_literal_digits_stay_half_width_and_keep_numeric_dot") {
        let session = InputSession()
        var committed = ""
        for character in "0.1.4" {
            let output = session.handle(KeyInput(key: String(character)))
            if output.handled {
                committed += output.committedText ?? ""
            } else {
                committed += String(character)
            }
        }
        // 中文态、没有候选时，字面数字也保持 ASCII 半角：0.1.4 原样上屏，
        // 不再出现「０．１．４」这类全角数字与全角小数点。
        try expectEqual(committed, "0.1.4",
                        "中文态字面版本号也必须保持半角数字与半角小数点")
        try expectEqual(session.composition, "", "数字逐段上屏，不留下组合串")
    },

    TestCase(name: "out_of_range_digit_is_swallowed_only_in_pinyin_context") {
        // 新口径（2026-12）：数字只在「多字母合法拼音」里当候选序号。
        // 越界序号仍必须由输入法消费：漏给宿主会把 ASCII 数字插进 marked text，
        // 表现为「拼音后面莫名多出一个 3」，组合串与插入点一起错位。
        // 非拼音字面串里的数字则原样累积，见 non_pinyin_digits_are_literal。
        let session = InputSession(chineseEngine: FixedEngine(["甲词", "乙词"]))
        _ = type(session, "zhang")
        try expect(PinyinSyllables.isValidSequence("zhang"), "本用例需要合法拼音组合串")
        let count = session.candidates.count
        try expect(count >= 1 && count < 9, "本用例需要一页装得下的候选，实际 \(count)")
        let zero = session.handle(KeyInput(key: "0"))
        try expect(zero.handled, "0 不是选词序号，必须被输入法消费")
        try expect(zero.committedText == nil, "吞掉数字时不能上屏任何文本")
        let beyond = session.handle(KeyInput(key: String(count + 1)))
        try expect(beyond.handled, "超出候选数的数字同样不能漏给宿主")
        try expect(beyond.committedText == nil, "越界数字不能上屏")
        try expectEqual(session.composition, "zhang", "吞键不能改动正在输入的组合串")
        try expectEqual(session.candidates.count, count, "吞键不能改动候选列表")
        // 有效序号仍然是选词。
        let valid = session.handle(KeyInput(key: "1"))
        try expect(valid.committedText != nil, "合法序号必须继续选词上屏")
    },

    TestCase(name: "non_pinyin_digits_are_literal") {
        // 非拼音组合串里的数字按真实字符累积：fe80 / v1.2.3 / 端口 / 密码
        // 不能被当成候选序号吞掉或改写成汉字。
        let previous = DurnTextAssistEnvironment.hostContextProvider
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Terminal", isCLIHost: true)
        }
        let hex = InputSession(chineseEngine: FixedEngine(["反而"]))
        _ = type(hex, "fe")
        let digit = hex.handle(KeyInput(key: "8"))
        try expectEqual(digit.committedText, nil, "fe8 的数字不能被选词吞掉")
        try expectEqual(hex.composition, "fe8", "数字必须进入字面串")

        let version = InputSession(chineseEngine: FixedEngine([]))
        _ = type(version, "v1.2.3")
        try expectEqual(version.composition, "v1.2.3")
        try expectEqual(version.handle(KeyInput(key: "return")).committedText, "v1.2.3")
    },

    TestCase(name: "correction_composition_digit_selects_visible_candidate") {
        // 非法拼音一旦给出修正候选，普通文本框里数字应选当前页对应项。
        // 回车仍按默认策略上屏原串：sku / huicche 要保留这条退路。
        func nativeSession() -> InputSession {
            InputSession(
                configuration: SessionConfiguration(maxCandidates: 30, pageSize: 7),
                chineseEngine: DurnNativeEngine())
        }

        let huicche = nativeSession()
        let typed = type(huicche, "huicche")
        try expect(typed.correctionHint?.contains("huiche") == true,
                   "huicche 应给出拼音修正提示，实际 \(typed.correctionHint ?? "nil")")
        guard let index = typed.candidates.firstIndex(where: { $0.content.primary == "回车" }) else {
            throw AssertionFailure(message: "huicche 候选应包含「回车」，实际 \(typed.candidates.map(\.content.primary))",
                                   file: #file, line: #line)
        }
        try expect(index < 9, "回车必须落在数字键可选范围内")
        let selected = huicche.handle(KeyInput(key: String(index + 1)))
        try expectEqual(selected.committedText, "回车",
                        "修正态按数字应上屏对应候选，不能把数字写进 huicche")
        try expectEqual(huicche.composition, "", "整词修正候选上屏后组合串应清空")

        let second = nativeSession()
        let secondTyped = type(second, "huicche")
        try expect(secondTyped.candidates.count >= 2, "huicche 至少要有两个可见候选")
        let secondWord = secondTyped.candidates[1].content.primary
        let secondCommit = second.handle(KeyInput(key: "2"))
        try expectEqual(secondCommit.committedText, secondWord,
                        "修正态数字 2 必须上屏当前第 2 项，实际候选 \(secondTyped.candidates.map(\.content.primary))")

        let rawReturn = nativeSession()
        _ = type(rawReturn, "huicche")
        try expectEqual(rawReturn.handle(KeyInput(key: "return")).committedText, "huicche",
                        "修正态回车仍上屏原串，不能改成首选修正词")

        let sku = nativeSession()
        _ = type(sku, "sku")
        try expectEqual(sku.handle(KeyInput(key: "return")).committedText, "sku",
                        "sku 回车必须继续原样上屏")

        let longTypo = nativeSession()
        let longTyped = type(longTypo, "suanfaouhje")
        try expect(longTyped.correctionHint?.contains("suanfaouhe") == true,
                   "suanfaouhje 应给出拼音修正提示")
        guard let phraseIndex = longTyped.candidates.firstIndex(where: { $0.content.primary == "算法耦合" }) else {
            throw AssertionFailure(message: "suanfaouhje 当前页应包含「算法耦合」，实际 \(longTyped.candidates.map(\.content.primary))",
                                   file: #file, line: #line)
        }
        let phrase = longTypo.handle(KeyInput(key: String(phraseIndex + 1)))
        try expectEqual(phrase.committedText, "算法耦合",
                        "修正态数字应能直接上屏第 N 位整词「算法耦合」")
    },

    TestCase(name: "literal_digit_prefixes_stay_literal_without_correction_hint") {
        // 无修正提示的字母前缀继续把数字当字面：fe80 / www1 / v1 不能被选词吃掉。
        let fe = InputSession(chineseEngine: DurnNativeEngine())
        _ = type(fe, "fe")
        try expect(fe.handle(KeyInput(key: "8")).committedText == nil, "fe8 的数字不能选词")
        try expectEqual(fe.composition, "fe8", "fe 无修正提示，数字必须进入字面串")

        let www = InputSession(chineseEngine: DurnNativeEngine())
        _ = type(www, "www")
        try expect(www.handle(KeyInput(key: "1")).committedText == nil, "www1 的数字不能选词")
        try expectEqual(www.composition, "www1", "www 无修正提示，数字必须进入字面串")

        let v1 = InputSession(chineseEngine: DurnNativeEngine())
        _ = type(v1, "v")
        try expectEqual(v1.handle(KeyInput(key: "1")).composition, "v1",
                        "单字母 v 即使有等价提示，数字仍是字面")

        // 回退引擎会把 fe 近键修正成 de，并给出「的」。两字母前缀仍必须让 fe80 打完。
        let fallback = InputSession()
        _ = type(fallback, "fe")
        try expectEqual(fallback.handle(KeyInput(key: "8")).composition, "fe8",
                        "回退引擎上的 fe 即使出现近键提示，数字也不能选词")
        _ = fallback.handle(KeyInput(key: "0"))
        try expectEqual(fallback.composition, "fe80", "fe80 必须整串字面")
    },

    TestCase(name: "correction_digit_selection_stays_literal_in_literal_first_hosts") {
        let previous = DurnTextAssistEnvironment.hostContextProvider
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Terminal", isCLIHost: true)
        }
        let session = InputSession(chineseEngine: DurnNativeEngine())
        let typed = type(session, "huicche")
        try expect(typed.correctionHint?.contains("huiche") == true,
                   "终端里仍可展示修正候选，但不改变数字字面策略")
        let digit = session.handle(KeyInput(key: "1"))
        try expect(digit.committedText == nil, "终端宿主里修正串的数字不能选词上屏")
        try expectEqual(session.composition, "huicche1", "终端宿主里数字必须进入字面串")
    },

    TestCase(name: "chinese_digit_selects_candidate_before_literal_conversion") {
        let session = InputSession()
        _ = type(session, "nihao")
        try expect(!session.candidates.isEmpty, "先要有候选")
        let first = session.candidates.first?.content.primary
        let output = session.handle(KeyInput(key: "1"))
        try expectEqual(output.committedText, first,
                        "存在候选时数字键仍是选词，不能变成字面数字")
    },

    TestCase(name: "full_width_keys_are_classified_by_their_half_width_form") {
        // 全角数字 / 字母不是标点：必须先进入数字 / 字母分支，不能再被交还宿主。
        try expect(KeyInput(key: "１").isDigit, "全角数字必须按数字处理")
        try expect(!KeyInput(key: "１").isPunctuation, "全角数字不是标点")
        try expect(KeyInput(key: "Ｈ").isCharacter, "全角字母必须按字母处理")
        try expect(!KeyInput(key: "Ｈ").isPunctuation, "全角字母不是标点")
        try expect(KeyInput(key: "，").isPunctuation, "全角标点仍是标点")
        // 全角标点输入在默认半角下必须主动换成 ASCII，不能交还宿主后又被插回全角。
        let punctuation = InputSession()
        try expectEqual(punctuation.handle(KeyInput(key: "，")).committedText, ",")
        try expectEqual(punctuation.handle(KeyInput(key: "！")).committedText, "!")
    },

    TestCase(name: "full_width_key_events_commit_half_width_by_default") {
        // 事件层 / 会话层统一归一：全角数字、Shift+全角字母、完整英文单词
        // 在默认半角配置下都必须按 ASCII 上屏，而不是由宿主插入全角字符。
        let session = InputSession(chineseEngine: FixedEngine([]))
        try expectEqual(session.handle(KeyInput(key: "１")).committedText, "1")
        try expectEqual(session.handle(KeyInput(key: "２")).committedText, "2")
        try expectEqual(session.handle(KeyInput(key: "Ｈ", modifiers: [.shift])).committedText, "H")
        for character in "ｈｅｌｌｏ" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        try expectEqual(session.composition, "hello", "全角字母组合串必须归一为半角")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "hello")

        // 显式全角：只改变标点宽度，数字 / Shift+字母 / 英文单词仍按 ASCII 上屏。
        let full = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth),
            chineseEngine: FixedEngine([]))
        try expectEqual(full.handle(KeyInput(key: "1")).committedText, "1")
        try expectEqual(full.handle(KeyInput(key: "H", modifiers: [.shift])).committedText, "H")
        for character in "hello" {
            _ = full.handle(KeyInput(key: String(character)))
        }
        try expectEqual(full.handle(KeyInput(key: "return")).committedText, "hello")
        try expectEqual(full.handle(KeyInput(key: ".")).committedText, "。")
    },

    TestCase(name: "chinese_digits_stay_half_width_in_url_port_context") {
        let session = InputSession(
            configuration: SessionConfiguration(textAssistEnabled: true),
            chineseEngine: FixedEngine(["你好"]))
        var committed = ""
        for character in "localhost:3000" {
            let output = session.handle(KeyInput(key: String(character)))
            committed += output.committedText ?? ""
        }
        committed += session.handle(KeyInput(key: "return")).committedText ?? ""
        try expect(committed.contains("3000"),
                   "端口 / 网址必须保持半角数字，不能被全角化：\(committed)")
    },

    TestCase(name: "half_width_policy_keeps_chinese_literal_digits_ascii") {
        let session = InputSession(
            configuration: SessionConfiguration(punctuationPolicy: .rawPreferred))
        let output = session.handle(KeyInput(key: "7"))
        try expectEqual(output.committedText, "7",
                        "网址友好 / 半角策略下数字仍保持半角")
    },

    TestCase(name: "punctuation_width_matrix_is_chinese_scoped") {
        // 宽度只作用于中文态；英文态始终 ASCII 半角，避免同一设置产生两套语义。
        func make(_ mode: InputMode, _ width: DurnPunctuationWidth) -> InputSession {
            InputSession(configuration: SessionConfiguration(mode: mode, punctuationWidth: width),
                         chineseEngine: FixedEngine(["汉字"]),
                         englishEngine: EnglishEngine())
        }

        // 中文 · 全角
        let zhFull = make(.chinese, .fullWidth)
        try expectEqual(zhFull.handle(KeyInput(key: ",")).committedText, "，", "中文全角：空组合也全角")
        _ = type(zhFull, "ni")
        try expectEqual(zhFull.handle(KeyInput(key: ",")).committedText, "汉字，")

        // 中文 · 半角
        let zhHalf = make(.chinese, .halfWidth)
        try expectEqual(zhHalf.handle(KeyInput(key: ",")).handled, false, "中文半角：空组合交还宿主")
        _ = type(zhHalf, "ni")
        try expectEqual(zhHalf.handle(KeyInput(key: ",")).committedText, "汉字,")

        // 英文 · 全角设置也只输出半角（宽度是中文态行为）
        let enFull = make(.english, .fullWidth)
        try expectEqual(enFull.handle(KeyInput(key: ",")).handled, false,
                        "英文态不跟随中文全角设置")
        _ = type(enFull, "hello")
        try expectEqual(enFull.handle(KeyInput(key: ",")).committedText, "hello,")

        // 英文 · 半角
        let enHalf = make(.english, .halfWidth)
        try expectEqual(enHalf.handle(KeyInput(key: ",")).handled, false, "英文半角：空组合交还宿主")
        _ = type(enHalf, "hello")
        try expectEqual(enHalf.handle(KeyInput(key: ",")).committedText, "hello,")
    },

    TestCase(name: "punctuation_width_toggles_from_half_default") {
        let session = InputSession()
        try expectEqual(session.togglePunctuationWidth(), .fullWidth, "默认半角，第一次切全角")
        _ = type(session, "nihao")
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "你好，",
                        "中文全角仍上屏候选，不退回拼音")
        try expectEqual(session.togglePunctuationWidth(), .halfWidth)
        _ = type(session, "nihao")
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "你好,")

        let english = InputSession(configuration: SessionConfiguration(mode: .english))
        try expectEqual(english.togglePunctuationWidth(), .fullWidth, "英文态第一次切也写同一字段")
        try expectEqual(english.handle(KeyInput(key: ".")).handled, false,
                        "英文态不因全角设置改变标点")
        _ = type(english, "hello")
        try expectEqual(english.handle(KeyInput(key: ",")).committedText, "hello,")

        let traditional = InputSession(
            configuration: SessionConfiguration(outputScript: .traditional),
            chineseEngine: FixedEngine(["简体中文"]))
        try expectEqual(traditional.togglePunctuationWidth(), .fullWidth)
        _ = type(traditional, "ceshi")
        try expectEqual(traditional.handle(KeyInput(key: ",")).committedText, "簡體中文，",
                        "繁体模式同样支持全角")
        try expectEqual(traditional.togglePunctuationWidth(), .halfWidth)
        _ = type(traditional, "ceshi")
        try expectEqual(traditional.handle(KeyInput(key: ",")).committedText, "簡體中文,")
    },

    TestCase(name: "punctuation_toggle_keeps_live_composition") {
        // 全/半角只改「后续字符」的宽度，主流输入法切换宽度不会丢掉已敲的拼音。
        let session = InputSession()
        _ = type(session, "nihao")
        try expect(!session.composition.isEmpty, "先造出真实组合串")
        let before = session.candidates.map(\.content.primary)
        _ = session.togglePunctuationWidth()
        try expectEqual(session.composition, "nihao", "全半角切换后组合串必须保留")
        try expectEqual(session.rawComposition, "nihao", "原始组合串也必须保留")
        try expectEqual(session.candidates.map(\.content.primary), before,
                       "候选列表不能因为切宽度而重建或清空")
        try expectEqual(session.configuration.punctuationWidth, .fullWidth,
                        "全/半角选择必须写进配置（随后由控制器落盘）")
        // 组合串继续按新宽度收尾：全角下上屏候选 + 全角逗号。
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "你好，")
    },

    TestCase(name: "punctuation_width_comes_from_settings_and_survives_mode_switch") {
        var settings = DurnSettings.default
        settings.punctuationWidth = .halfWidth
        let session = InputSession(configuration: SessionConfiguration.applying(settings))
        try expectEqual(session.configuration.punctuationWidth, .halfWidth)

        // 中英切换、简繁切换都不能改宽度。
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        try expectEqual(session.configuration.punctuationWidth, .halfWidth, "切英文不改宽度")
        try expectEqual(session.handle(KeyInput(key: ",")).handled, false, "英文半角交还宿主")
        _ = session.switchToFreshMode(.chinese, chineseOutputScript: .traditional)
        try expectEqual(session.configuration.punctuationWidth, .halfWidth, "切回中文仍是用户选的半角")
        try expectEqual(session.handle(KeyInput(key: ",")).handled, false, "中文半角同样交还宿主")

        // 设置热重载立刻生效（宽度只有一个真源）。
        settings.punctuationWidth = .fullWidth
        session.apply(SessionConfiguration.applying(settings))
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "，")
    },

    TestCase(name: "punctuation_width_persists_across_restart") {
        // 快捷键只负责把新宽度交给控制器落盘；这里验证 settings 往返 + 新会话
        // 直接按上次选择启动（等价于重启输入法）。
        var settings = DurnSettings.default
        settings.punctuationWidth = .fullWidth
        let data = try JSONEncoder().encode(settings)
        let reloaded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(reloaded.punctuationWidth, .fullWidth, "重启后必须保持用户选择")

        let session = InputSession(configuration: SessionConfiguration.applying(reloaded))
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "，",
                        "新会话第一下标点就按上次选择")
    },

    TestCase(name: "punctuation_toggle_continues_after_settings_change") {
        // 设置页 / 菜单（写 settings）之后，Shift+Ctrl+. 仍然从这个值继续切换。
        var settings = DurnSettings.default
        settings.punctuationWidth = .fullWidth
        let session = InputSession(configuration: SessionConfiguration.applying(settings))
        try expectEqual(session.togglePunctuationWidth(), .halfWidth)
        try expectEqual(session.togglePunctuationWidth(), .fullWidth)
        try expectEqual(session.configuration.punctuationWidth, .fullWidth)
    },

    TestCase(name: "legacy_punctuation_policy_migrates_to_width") {
        func decode(_ json: String) throws -> DurnSettings {
            try JSONDecoder().decode(DurnSettings.self, from: Data(json.utf8))
        }
        let legacyFull = try decode(#"{"schemaVersion":1,"punctuationPolicy":"fullWidth"}"#)
        try expectEqual(legacyFull.punctuationPolicy, .selectedCandidate)
        try expectEqual(legacyFull.punctuationWidth, .fullWidth)

        let legacyRaw = try decode(#"{"schemaVersion":1,"punctuationPolicy":"rawPreferred"}"#)
        try expectEqual(legacyRaw.punctuationPolicy, .rawPreferred)
        try expectEqual(legacyRaw.punctuationWidth, .halfWidth, "旧版网址友好隐含半角")

        let legacySelected = try decode(#"{"schemaVersion":1,"punctuationPolicy":"selectedCandidate"}"#)
        try expectEqual(legacySelected.punctuationWidth, .halfWidth, "旧版候选策略隐含半角")

        let current = try decode(#"{"schemaVersion":1,"punctuationPolicy":"followInputState","punctuationWidth":"fullWidth"}"#)
        try expectEqual(current.punctuationWidth, .fullWidth, "新字段优先，不被迁移覆盖")
    },

    TestCase(name: "punctuation_maps_symbols_and_hyphen_in_url") {
        try expect(KeyInput(key: "-").isPunctuation, "hyphen must be punctuation")
        try expect(KeyInput(key: "/").isPunctuation, "slash must be punctuation")
        try expect(!KeyInput(key: "space").isPunctuation, "special keys are not punctuation")
        try expectEqual(KeyEventMapper.keyInput(keyCode: 18, charactersIgnoringModifiers: "1",
                                              characters: "!", modifiers: [.shift])?.key, "!")
        try expectEqual(KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "/")?.key, "/")
        let session = InputSession()
        _ = type(session, "my")
        // 2026-12 口径：ASCII 标识串里的 - 是字面字符，不能提前分段提交。
        try expectEqual(session.handle(KeyInput(key: "-")).committedText, nil)
        try expectEqual(session.composition, "my-")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "my-")
    },

    // MARK: 简体 / 繁体 / 英文输出模式

    TestCase(name: "script_switch_mid_composition_keeps_input_and_rewrites_candidates") {
        // 简繁切换是「输出字形」状态，不是一次新的输入：切换后必须保留已敲的
        // 组合串，并把当前候选立刻换成新字形，而不是等下一轮输入才生效。
        var configuration = SessionConfiguration(outputScript: .simplified)
        let session = InputSession(configuration: configuration,
                                   chineseEngine: FixedEngine(["简体中文"]))
        _ = type(session, "ceshi")
        try expectEqual(session.composition, "ceshi")
        try expect(session.candidates.contains { $0.content.primary == "简体中文" },
                   "前置条件：简体态候选必须是简体字形")

        configuration.outputScript = .traditional
        session.apply(configuration)
        try expectEqual(session.composition, "ceshi", "简繁切换不能丢掉正在输入的组合串")
        try expect(session.candidates.contains { $0.content.primary == "簡體中文" },
                   "当前候选必须立即按繁体重写，实际 \(session.candidates.map(\.content.primary))")
        try expect(!session.candidates.contains { $0.content.primary == "简体中文" },
                   "简体候选不能在繁体态继续留在列表里")
    },

    TestCase(name: "script_normalizer_converts_both_directions") {
        try expectEqual(ScriptNormalizer.normalizedText("简体中文", script: .traditional), "簡體中文")
        try expectEqual(ScriptNormalizer.normalizedText("簡體中文", script: .simplified), "简体中文")
        try expectEqual(ScriptNormalizer.normalizedText("report.md", script: .traditional), "report.md")
        try expect(ScriptNormalizer.isASCII("www.baidu.com"), "URL must be ASCII")
    },

    TestCase(name: "script_normalizer_preserves_lossy_simplified_conversions") {
        // ICU 的 Traditional-Simplified 缺词义判断，会把这些规范简体字错误合并。
        // 归一化必须按位置保留原字，否则「著」在 zhu 下会变成「着」而彻底消失。
        let preserved: [(word: String, reading: String)] = [
            ("著", "zhu"), ("显著", "xianzhu"), ("编著", "bianzhu"),
            ("显著提高", "xianzhutigao"), ("俱乐部", "julebu"),
            ("乾坤", "qiankun"), ("乾隆", "qianlong"),
            ("慰藉", "weijie"), ("狼藉", "langji"), ("瞭望", "liaowang"),
            ("姊妹", "zimei"), ("哪吒", "nezha"), ("大阪", "daban"),
            ("摔跤", "shuaijiao"), ("苎麻", "zhuma"),
            ("宫商角徵羽", "gongshangjiaozhiyu"), ("樊於期", "fanwuqi"),
            ("幺麽", "yaomo")
        ]
        for item in preserved {
            try expectEqual(
                ScriptNormalizer.normalizedText(item.word, script: .simplified, reading: item.reading),
                item.word, "\(item.word) 不得被 ICU 错误简化")
        }
        // 真正该简化的仍要简化：多音字按读音保留，其余读音正常转换。
        try expectEqual(
            ScriptNormalizer.normalizedText("乾淨", script: .simplified, reading: "ganjing"), "干净")
        try expectEqual(
            ScriptNormalizer.normalizedText("著", script: .simplified, reading: "zhe"), "着")
        try expectEqual(
            ScriptNormalizer.normalizedText("徵集", script: .simplified, reading: "zhengji"), "征集")
        // 繁体混合词只保留需要保留的字，其余照常转简体。
        try expectEqual(
            ScriptNormalizer.normalizedText("俱樂部", script: .simplified, reading: "julebu"), "俱乐部")
        try expectEqual(
            ScriptNormalizer.normalizedText("顯著", script: .simplified, reading: "xianzhu"), "显著")
    },

    TestCase(name: "native_candidates_keep_polyphonic_and_ambiguous_simplified_words") {
        // 全链路回归：真实 DDB + 会话归一化 + 候选策略，而不是只测引擎原始输出。
        // 用 5 条/页、30 条池，覆盖「单字上限 + 翻页是否能到」这一层。
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 30, pageSize: 5),
            chineseEngine: DurnNativeEngine())
        _ = type(session, "zhu")
        let zhuWords = session.allCandidates.map(\.content.primary)
        // 单字上限 + 真实字频：这些常用 zhu 字都必须能在 30 条池内翻到。
        for word in ["著", "注", "珠", "逐", "筑", "柱", "嘱"] {
            try expect(zhuWords.contains(word),
                       "zhu 候选池缺少常用字「\(word)」，实际：\(zhuWords)")
        }
        if let index = zhuWords.firstIndex(of: "著") {
            try expect(index / 5 < session.pageCount,
                       "「著」在第 \(index + 1) 条，超出现有 \(session.pageCount) 页")
        }

        session.reset()
        _ = type(session, "xianzhu")
        let xianzhuWords = session.allCandidates.map(\.content.primary)
        try expect(xianzhuWords.contains("显著"),
                   "xianzhu 候选必须包含「显著」，实际：\(xianzhuWords)")

        // 同一类 ICU 逐字失真：整词归一后必须仍是词库里的简体词，而不是错字。
        let equivalents: [(input: String, word: String)] = [
            ("julebu", "俱乐部"), ("zimei", "姊妹"), ("liaowang", "瞭望"),
            ("daban", "大阪"), ("shuaijiao", "摔跤"), ("qiankun", "乾坤")
        ]
        for item in equivalents {
            session.reset()
            _ = type(session, item.input)
            let words = session.allCandidates.map(\.content.primary)
            try expect(words.contains(item.word),
                       "\(item.input) 候选必须包含「\(item.word)」，实际：\(words)")
        }

        // 上屏是第二次归一化：已选中的「显著」不能被 ICU 再简化成「显着」。
        session.reset()
        _ = type(session, "xianzhu")
        let target = session.candidates.firstIndex { $0.content.primary == "显著" }
        try expect(target != nil, "xianzhu 候选池缺少「显著」")
        if let target {
            _ = session.select(at: target)
            try expectEqual(session.handle(KeyInput(key: "space")).committedText, "显著",
                            "上屏不得把「显著」二次简化为「显着」")
        }
    },

    TestCase(name: "script_normalizer_dedupes_by_display_and_reading") {
        let simplified = fixedCandidate("点击", id: "simplified", score: 0.9, reading: "dianji")
        var traditional = fixedCandidate("點擊", id: "traditional", score: 0.8, reading: "dianji")
        traditional.type = .phrase
        let zhong = fixedCandidate("重", id: "zhong", score: 0.7, reading: "zhong")
        let chong = fixedCandidate("重", id: "chong", score: 0.6, reading: "chong")

        let normalized = ScriptNormalizer.normalize(
            [simplified, traditional, zhong, chong], script: .simplified
        )
        try expectEqual(normalized.count, 3, "简繁与类型重复应合并，多音字必须保留")
        try expectEqual(normalized.filter { $0.content.primary == "点击" }.count, 1)
        try expectEqual(Set(normalized.filter { $0.content.primary == "重" }
            .compactMap(\.content.secondary)), Set(["zhong", "chong"]))
    },

    TestCase(name: "candidate_policy_keeps_abbreviation_and_orthography_exact") {
        var abbreviation = fixedCandidate(
            "人工智能转型", id: "abbreviation", score: 0.9,
            reading: "rengongzhinengzhuanxing"
        )
        abbreviation.match.strategy = .abbreviation
        var equivalent = fixedCandidate("策略", id: "equivalent", score: 0.9, reading: "celve")
        equivalent.metadata.tags = ["pinyin-equivalent"]
        try expectEqual(CandidatePolicy.tier(for: abbreviation, input: "aif"), .exact)
        try expectEqual(CandidatePolicy.tier(for: equivalent, input: "celue"), .exact)
    },

    TestCase(name: "traditional_mode_only_outputs_traditional_characters") {
        let engine = FixedEngine(["无尾无柄轮虫", "简体中文", "测试"])
        let session = InputSession(
            configuration: SessionConfiguration(outputScript: .traditional),
            chineseEngine: engine)
        _ = type(session, "ceshi")
        try expect(!session.candidates.isEmpty, "traditional mode must keep candidates")
        for candidate in session.candidates {
            try expectEqual(candidate.content.primary,
                            ScriptNormalizer.normalizedText(candidate.content.primary, script: .traditional))
            try expectEqual(candidate.metadata.languages, ["zh-TW"])
        }
        let committed = session.handle(KeyInput(key: "space")).committedText ?? ""
        try expect(!committed.contains("无") && !committed.contains("简"), "simplified char leaked: \(committed)")
    },

    TestCase(name: "english_space_appends_space_and_return_does_not") {
        // 英文模式空格选词自动补一个空格（默认开启）。
        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(session, "hel")
        try expectEqual(session.handle(KeyInput(key: "space")).committedText, "hello ")

        // 偏好设置关闭后保持原样。
        let plain = InputSession(
            configuration: SessionConfiguration(mode: .english, englishAutoSpace: false),
            englishEngine: EnglishEngine())
        _ = type(plain, "hel")
        try expectEqual(plain.handle(KeyInput(key: "space")).committedText, "hello")

        // 回车选词不补空格。
        let enter = InputSession(
            configuration: SessionConfiguration(mode: .english, returnPolicy: .firstCandidate),
            englishEngine: EnglishEngine())
        _ = type(enter, "hel")
        try expectEqual(enter.handle(KeyInput(key: "return")).committedText, "hello")
    },

    TestCase(name: "english_return_commits_candidate_with_default_policy") {
        // 默认 returnPolicy 是「上屏原始输入串」，但英文模式的回车应上屏当前候选，
        // 与空格一致（只是不自动补空格）；没有候选时才回退原样上屏。
        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(session, "hel")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "hello",
                        "英文模式回车必须上屏当前候选")
        try expectEqual(session.composition, "", "回车上屏后组合串必须清空")
    },

    TestCase(name: "english_symbol_input_skips_dictionary_correction") {
        // 英文 + 符号不应进入编辑距离纠错：词表里没有可匹配项，纠错只会遍历全词表，
        // 表现为「符号上屏很卡」。引擎应直接返回空，由会话原样上屏。
        let engine = EnglishEngine()
        let request = MatchRequest(sessionID: "test", input: "hello@", mode: .english)
        try expect(engine.candidates(for: request).isEmpty,
                   "含符号的英文串不应返回词表候选")

        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(session, "hello")
        try expectEqual(session.handle(KeyInput(key: "@")).committedText, nil,
                        "符号进入字面串，不中途上屏")
        try expectEqual(session.composition, "hello@")
        try expect(session.candidates.isEmpty, "含符号的英文串不应残留词表候选")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "hello@",
                        "回车整串原样上屏")

        // 字母 + 数字这类同样没有候选的组合串，空格仍必须留下一个空格（不能吞空格）。
        let digits = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(digits, "hello9")
        try expect(digits.candidates.isEmpty, "含数字的英文串不应有候选")
        try expectEqual(digits.handle(KeyInput(key: "space")).committedText, "hello9 ",
                        "无候选时空格原样上屏，且必须真的留下一个空格")
    },

    // 全角标点对表：键盘每个符号键的 Shift / 非 Shift 形态都必须出对应中文标点。
    TestCase(name: "full_width_symbol_keys_map_to_chinese_punctuation") {
        let pairs: [(String, String)] = [
            (",", "，"), (".", "。"), ("?", "？"), ("!", "！"), (":", "："), (";", "；"),
            ("(", "（"), (")", "）"), ("[", "【"), ("]", "】"), ("<", "《"), (">", "》"),
            ("\\", "、"), ("_", "——"), ("-", "－"), ("`", "·"), ("~", "～"),
            ("=", "＝"), ("/", "／"), ("|", "｜"), ("{", "｛"), ("}", "｝")
        ]
        func fullSession() -> InputSession {
            InputSession(configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        }
        for (key, expected) in pairs {
            let session = fullSession()
            try expectEqual(session.handle(KeyInput(key: key)).committedText, expected,
                            "全角下 \(key) 应输出 \(expected)")
        }
        // 引号必须成对交替，不能永远只有左引号。
        let double = fullSession()
        try expectEqual(double.handle(KeyInput(key: "\"")).committedText, "“")
        try expectEqual(double.handle(KeyInput(key: "\"")).committedText, "”")
        let single = fullSession()
        try expectEqual(single.handle(KeyInput(key: "'")).committedText, "‘")
        try expectEqual(single.handle(KeyInput(key: "'")).committedText, "’")
    },

    // 反斜杠（顿号）只在合法拼音语境里取词；非拼音字面串里是真实字符。
    TestCase(name: "backslash_maps_to_chinese_dunhao_in_pinyin_context") {
        let idle = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        try expectEqual(idle.handle(KeyInput(key: "\\")).committedText, "、")

        // 合法拼音：取词后再接全角顿号。
        let pinyin = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth),
            chineseEngine: FixedEngine(["张"]))
        _ = type(pinyin, "zhang")
        try expectEqual(pinyin.handle(KeyInput(key: "\\")).committedText, "张、",
                        "合法拼音之后按反斜杠仍是顿号")

        // 非拼音：反斜杠按真实字符进入字面串，等回车整串上屏。
        let literal = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        _ = type(literal, "phase")
        let output = literal.handle(KeyInput(key: "\\"))
        try expectEqual(output.committedText, nil, "非拼音字面串里的反斜杠不能提前改写")
        try expectEqual(literal.composition, "phase\\")

        // 显式全角下反斜杠始终是顿号。
        let afterDigit = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        _ = afterDigit.handle(KeyInput(key: "1"))
        try expectEqual(afterDigit.handle(KeyInput(key: "\\")).committedText, "、",
                        "数字之后按反斜杠仍输出顿号")
    },

    // 英文模式与默认半角状态下，反斜杠必须保持 ASCII。
    TestCase(name: "backslash_stays_ascii_in_english_and_half_width_states") {
        let englishIdle = InputSession(configuration: SessionConfiguration(mode: .english))
        let passthrough = englishIdle.handle(KeyInput(key: "\\"))
        try expectEqual(passthrough.handled, false, "英文空组合把反斜杠交还宿主")
        try expect(passthrough.committedText == nil, "英文态不能把反斜杠变成顿号")

        let englishTyping = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(englishTyping, "hello")
        try expectEqual(englishTyping.handle(KeyInput(key: "\\")).committedText, "hello\\",
                        "英文组合串里的反斜杠保持 ASCII 并直接上屏")

        let halfWidth = InputSession(configuration: SessionConfiguration(punctuationWidth: .halfWidth))
        _ = type(halfWidth, "phase")
        let output = halfWidth.handle(KeyInput(key: "\\"))
        try expectEqual(output.committedText, nil, "默认半角下非拼音串里的反斜杠按字面累积")
        try expectEqual(halfWidth.composition, "phase\\")
        try expectEqual(halfWidth.handle(KeyInput(key: "return")).committedText, "phase\\",
                        "整串上屏时反斜杠保持 ASCII")
    },

    // 相邻符号键核对：合法拼音组合串下都走中文全角；网址 / 文件上下文仍半角。
    // `'` 例外：它在拼音组合串里是音节隔音符（xi'an），不再提交中文引号。
    TestCase(name: "adjacent_symbol_keys_keep_chinese_and_url_semantics") {
        let pairs: [(String, String)] = [
            (";", "；"), ("[", "【"), ("]", "】"),
            (",", "，"), (".", "。"), ("/", "／")
        ]
        for (key, expected) in pairs {
            let session = InputSession(
                configuration: SessionConfiguration(punctuationWidth: .fullWidth))
            _ = type(session, "nihao")
            try expectEqual(session.handle(KeyInput(key: key)).committedText, "你好" + expected,
                            "拼音组合串后 \(key) 应输出 \(expected)")
        }
        // 隔音符优先于中文引号：组合串不变，只记录边界并展示。
        let separation = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        _ = type(separation, "nihao")
        let boundary = separation.handle(KeyInput(key: "'"))
        try expectEqual(boundary.committedText, nil, "隔音符不应提交任何文本")
        try expectEqual(boundary.composition, "nihao'", "隔音符应留作音节边界")
        try expectEqual(boundary.candidates.first?.content.primary, "你好")
        // 混合 ASCII（网址 / 文件名）上下文：这些键进入字面串，不能被顿号修复带偏。
        let url = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        _ = type(url, "www")
        try expectEqual(url.handle(KeyInput(key: ".")).committedText, nil)
        try expectEqual(url.composition, "www.")
        let path = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        _ = type(path, "www")
        try expectEqual(path.handle(KeyInput(key: "/")).committedText, nil)
        try expectEqual(path.composition, "www/")
    },

    // 密码 / 端口 / 版本号：英文态数字必须按字面输入，不能被当成候选序号。
    TestCase(name: "english_digits_are_literal_not_candidate_selection") {
        let session = InputSession(
            configuration: SessionConfiguration(mode: .english), englishEngine: EnglishEngine())
        _ = type(session, "ab")
        let output = session.handle(KeyInput(key: "1"))
        try expect(output.committedText == nil,
                   "英文态按数字不应把候选上屏：\(output.committedText ?? "")")
        try expect(session.composition.hasSuffix("1"),
                   "数字应进入组合串：\(session.composition)")
    },

    TestCase(name: "english_mode_filters_cjk_and_commits_ascii") {
        let engine = FixedEngine(["无尾无柄轮虫", "简体中文"])
        let session = InputSession(
            configuration: SessionConfiguration(outputScript: .english),
            chineseEngine: engine)
        _ = type(session, "abc")
        for candidate in session.candidates {
            try expect(ScriptNormalizer.isASCII(candidate.content.primary),
                       "CJK candidate leaked into english mode: \(candidate.content.primary)")
        }
        // abc 不是合法拼音，空格按字面累积；这里用回车验证 CJK 过滤后的整串上屏。
        let committed = session.handle(KeyInput(key: "return")).committedText ?? ""
        try expectEqual(committed, "abc")
    },

    TestCase(name: "switching_output_script_normalizes_current_candidates") {
        let engine = FixedEngine(["简体中文"])
        let session = InputSession(chineseEngine: engine)
        _ = type(session, "ceshi")
        try expect(session.candidates.contains { $0.content.primary == "简体中文" }, "simplified baseline missing")
        session.apply(SessionConfiguration(outputScript: .traditional))
        try expect(session.candidates.contains { $0.content.primary == "簡體中文" }, "live candidates were not converted")
    },

    TestCase(name: "legacy_settings_defaults_to_simplified_and_half_width") {
        let legacy = """
        {"schemaVersion":1,"pageSize":6,"defaultMode":"chinese","spacePolicy":"selectedCandidate"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: legacy)
        try expectEqual(decoded.outputScript, .simplified)
        try expectEqual(decoded.punctuationPolicy, .followInputState)
        try expectEqual(decoded.punctuationWidth, .halfWidth)
        try expectEqual(decoded.pageSize, 6, "existing preferences must survive the upgrade")
    },

    // MARK: 选中重排策略

    TestCase(name: "selection_policy_records_confidence_and_decay") {
        var policy = SelectionRankingPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        policy.record(.commit, input: "abc", word: "目标", rank: 4, now: start)
        let once = policy.boost(input: "abc", word: "目标", now: start)
        policy.record(.commit, input: "abc", word: "目标", rank: 4, now: start.addingTimeInterval(60))
        let twice = policy.boost(input: "abc", word: "目标", now: start.addingTimeInterval(120))
        try expect(twice > once, "repeated confirmation must strengthen the boost")
        let stale = policy.boost(input: "abc", word: "目标", now: start.addingTimeInterval(365 * 86_400))
        try expect(stale < twice / 2, "old feedback must decay")
        try expectEqual(policy.records[SelectionRankingPolicy.key(input: "abc", word: "目标")]?.hits, 2)
    },

    TestCase(name: "implicit_correction_requires_full_exact_deletion") {
        var tracker = ImplicitCorrectionTracker()
        let start = 1_000_000.0
        tracker.recordCommit(word: "未来", input: "weilai", reading: "weilai",
                             text: "未来", now: start)
        // 只删掉一个字不是选错，不能降权。
        try expect(tracker.observeBackspace(textBeforeCursor: "未来", now: start + 0.5) == nil,
                   "部分删除不得降权")
        try expectEqual(tracker.pending?.remainingText, "未")
        // 删满整个词才返回待降权词，且只返回一次。
        let rejected = tracker.observeBackspace(textBeforeCursor: "未", now: start + 1.0)
        try expectEqual(rejected?.word, "未来")
        try expect(tracker.observeBackspace(textBeforeCursor: "", now: start + 1.5) == nil,
                   "同一次删除不得重复降权")
    },

    TestCase(name: "implicit_correction_ignores_normal_editing_and_expired_window") {
        var tracker = ImplicitCorrectionTracker()
        let start = 1_000_000.0
        tracker.recordCommit(word: "未来", input: "weilai", reading: "weilai",
                             text: "未来", now: start)
        // 光标前不是刚上屏的文本：正常编辑，立即停止追踪。
        try expect(tracker.observeBackspace(textBeforeCursor: "其他文字", now: start + 0.5) == nil,
                   "正常编辑不得触发降权")
        try expect(tracker.pending == nil, "匹配失败后必须停止追踪")
        // 超出 4 秒窗口不再判为纠正。
        tracker.recordCommit(word: "未来", input: "weilai", reading: "weilai",
                             text: "未来", now: start)
        try expect(tracker.observeBackspace(textBeforeCursor: "未来", now: start + 5) == nil,
                   "超时退格不得降权")
        try expect(tracker.pending == nil, "超时后必须清理追踪状态")
    },

    TestCase(name: "implicit_correction_detects_fast_reselect_same_reading") {
        var tracker = ImplicitCorrectionTracker()
        let start = 1_000_000.0
        tracker.recordCommit(word: "未", input: "wei", reading: "wei", text: "未", now: start)
        // 同输入同读音换词 = 纠正。
        try expectEqual(
            tracker.observeCommit(word: "为", input: "wei", reading: "wei", now: start + 1)?.word,
            "未"
        )
        // 不同输入 / 同一个词 / 超出 2 秒窗口都不算。
        try expect(tracker.observeCommit(word: "为", input: "weilai", reading: "wei", now: start + 1) == nil,
                   "不同输入不得视为改选")
        try expect(tracker.observeCommit(word: "未", input: "wei", reading: "wei", now: start + 1) == nil,
                   "同一个词不得视为改选")
        try expect(tracker.observeCommit(word: "为", input: "wei", reading: "wei", now: start + 3) == nil,
                   "超出时间窗不得视为改选")
    },

    TestCase(name: "retraction_feedback_is_weaker_than_skip") {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var retract = SelectionRankingPolicy()
        retract.record(.retract, input: "wei", word: "未", rank: 0, now: now)
        var skip = SelectionRankingPolicy()
        skip.record(.skip, input: "wei", word: "未", rank: 0, now: now)
        let retractBoost = retract.boost(input: "wei", word: "未", now: now)
        let skipBoost = skip.boost(input: "wei", word: "未", now: now)
        try expect(retractBoost < 0, "隐式纠正必须是负反馈")
        try expect(retractBoost > skipBoost, "隐式纠正应比明确的跳过更弱")
    },

    TestCase(name: "selection_policy_promotes_with_position_cap") {
        let candidates = (0..<6).map {
            fixedCandidate("词\($0)", id: "c\($0)", score: 0.92 - Double($0) * 0.05)
        }
        var policy = SelectionRankingPolicy()
        for _ in 0..<4 {
            policy.record(.commit, input: "abc", word: "词5", rank: 5)
        }
        let reordered = policy.reorder(candidates, input: "abc")
        let index = reordered.firstIndex { $0.content.primary == "词5" } ?? -1
        try expect(index >= 2, "promotion exceeded maxPromotion=3: \(index)")
        try expect(index < 5, "feedback did not promote the chosen word")
        try expectEqual(policy.reorder(candidates, input: "xyz"), candidates,
                       "feedback must be conditioned on the input string")
    },

    TestCase(name: "session_commit_feedback_changes_next_query_order") {
        let engine = FixedEngine(["甲词", "乙词", "丙词", "丁词", "戊词"])
        let session = InputSession(chineseEngine: engine)
        _ = type(session, "abc")
        let initial = session.candidates.firstIndex { $0.content.primary == "丁词" } ?? -1
        try expect(initial == 3, "unexpected baseline order")
        _ = session.handle(KeyInput(key: "escape"))

        for _ in 0..<3 {
            _ = type(session, "abc")
            _ = session.select(at: 3)
            guard let candidate = session.selectedCandidate else {
                throw AssertionFailure(message: "missing selected candidate", file: #file, line: #line)
            }
            _ = session.commit(candidate)
        }
        _ = type(session, "abc")
        let promoted = session.candidates.firstIndex { $0.content.primary == "丁词" } ?? -1
        try expect(promoted < initial, "user feedback did not correct the initial ranking")
    },

    TestCase(name: "selection_policy_json_roundtrip") {
        var policy = SelectionRankingPolicy()
        policy.record(.select, input: "abc", word: "甲词", rank: 2)
        policy.record(.commit, input: "abc", word: "甲词", rank: 2)
        let data = try JSONEncoder().encode(policy)
        let restored = try JSONDecoder().decode(SelectionRankingPolicy.self, from: data)
        try expectEqual(restored, policy)
    },

    // MARK: 右侧相关性前三与焦点

    TestCase(name: "related_selector_prefers_same_reading_and_excludes_anchor") {
        let anchor = fixedCandidate("你好", id: "anchor", score: 0.9, reading: "nihao")
        let pool = [
            anchor,
            fixedCandidate("你豪", id: "r1", score: 0.5, reading: "nihao"),
            fixedCandidate("测试", id: "r2", score: 0.8, reading: "ceshi"),
            fixedCandidate("拟好", id: "r3", score: 0.4, reading: "nihao"),
            fixedCandidate("无关", id: "r4", score: 0.3, reading: "wuguan"),
            fixedCandidate("好你", id: "r5", score: 0.2, reading: "haoni")
        ]
        let related = RelatedCandidateSelector.top(3, anchor: anchor, from: pool)
        // 2026-11-28：第二列只收「同音 / 共享读音前缀」的候选，
        // 测试（ceshi）、无关（wuguan）、好你（haoni）都与 nihao 无关，必须被排除。
        try expectEqual(related.count, 2)
        try expect(!related.contains { $0.content.primary == "你好" }, "anchor must be excluded")
        try expectEqual(related.first?.content.primary, "你豪", "same reading should rank first")
        try expect(!related.contains { $0.content.primary == "测试" }, "无关候选不能进第二列")
    },

    TestCase(name: "related_column_prefers_homophones_over_prefix_extensions") {
        // 第二列口径（2026-11-28）：同音不同字优先；只是共享输入前缀的长词靠后。
        let anchor = fixedCandidate("第三", id: "anchor", score: 0.9, reading: "disan")
        let pool = [
            anchor,
            fixedCandidate("第三百三十", id: "p1", score: 0.8, reading: "disanbaisanshi"),
            fixedCandidate("第叁", id: "h1", score: 0.5, reading: "disan"),
            fixedCandidate("地三", id: "h2", score: 0.4, reading: "disan")
        ]
        let related = RelatedCandidateSelector.top(3, anchor: anchor, from: pool, input: "disan")
        try expectEqual(related.first?.content.primary, "第叁",
                        "同音不同字必须排在共享前缀的长扩展词之前")
        try expect(!related.contains { $0.content.primary == "第三" }, "锚点自身不进第二列")
        try expect(related.contains { $0.content.primary == "第三百三十" },
                   "同音词不足时仍保留共享前缀的高频短语")
    },

    TestCase(name: "right_key_focuses_first_related_candidate") {
        let session = InputSession()
        _ = type(session, "ni")
        try expect(!session.relatedCandidates.isEmpty, "need related candidates for this case")
        let right = session.handle(KeyInput(key: "right"))
        try expectEqual(right.focus, .detail)
        try expectEqual(right.relatedSelectedIndex, 0)
        try expectEqual(right.relatedCandidates.count, session.relatedCandidates.count)

        // Shift+D 不再是「进入右侧」的别名义：Shift+字母 必须始终是临时英文大写，
        // 否则用户在组合中想敲大写 D 会被静默换成焦点移动（主流输入法没有这种分流）。
        let shifted = InputSession()
        _ = type(shifted, "ni")
        let shiftD = shifted.handle(KeyInput(key: "d", modifiers: [.shift]))
        try expectEqual(shiftD.focus, .list, "Shift+D 不能抢走右侧焦点")
        try expectEqual(shifted.rawComposition, "niD", "Shift+D 应作为大写字母进入组合串")
    },

    TestCase(name: "related_focus_moves_returns_and_commits") {
        let session = InputSession(chineseEngine: FixedEngine(["甲词", "乙词", "丙词", "丁词", "戊词"]))
        _ = type(session, "abc")
        let related = session.relatedCandidates
        try expect(related.count >= 2, "need at least two related candidates")
        _ = session.handle(KeyInput(key: "right"))
        let down = session.handle(KeyInput(key: "down"))
        try expectEqual(down.relatedSelectedIndex, 1)
        let committed = session.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, related[1].content.primary)
        try expectEqual(committed.focus, .list)
        try expectEqual(committed.composition, "")
    },

    TestCase(name: "left_or_escape_returns_to_list_without_cancelling") {
        let session = InputSession()
        _ = type(session, "ni")
        _ = session.handle(KeyInput(key: "right"))
        let left = session.handle(KeyInput(key: "left"))
        try expectEqual(left.focus, .list)
        try expectEqual(left.composition, "ni")
        _ = session.handle(KeyInput(key: "right"))
        let escaped = session.handle(KeyInput(key: "escape"))
        try expectEqual(escaped.focus, .list)
        try expectEqual(escaped.composition, "ni")
    },

    TestCase(name: "digit_key_commits_related_candidate_by_number") {
        let session = InputSession(chineseEngine: FixedEngine(["甲词", "乙词", "丙词", "丁词", "戊词"]))
        _ = type(session, "abc")
        let related = session.relatedCandidates
        try expect(related.count >= 2, "need at least two related candidates")
        _ = session.handle(KeyInput(key: "right"))
        let committed = session.handle(KeyInput(key: "2"))
        try expectEqual(committed.committedText, related[1].content.primary)
    },

    TestCase(name: "candidate_policy_tiebreak_is_deterministic") {
        var a = fixedCandidate("甲", id: "a", score: 0.8, reading: "jia")
        var b = fixedCandidate("乙", id: "b", score: 0.8, reading: "jia")
        a.ranking = CandidateRanking(priority: 50, personalWeight: 0.5, usageWeight: 0.1)
        b.ranking = CandidateRanking(priority: 50, personalWeight: 0.5, usageWeight: 0.1)

        var diagnostics = TieBreakDiagnostics()
        let byRecency = CandidatePolicy.order(
            [a, b], input: "jia", recencies: ["a": 100, "b": 200], diagnostics: &diagnostics)
        try expectEqual(byRecency.map(\.content.primary), ["乙", "甲"],
                        "同分先按最近一次正向确认")
        try expect(diagnostics.recency > 0, "应记录 recency 兜底来源")

        // 同分但词频不同：0.5 个人权重 + 0 使用权重 与 0.25 + 0.5 的总分完全相等。
        var c = fixedCandidate("丙", id: "c", score: 0.8, reading: "jia")
        var d = fixedCandidate("丁", id: "d", score: 0.8, reading: "jia")
        c.ranking = CandidateRanking(priority: 50, personalWeight: 0.5, usageWeight: 0.0)
        d.ranking = CandidateRanking(priority: 50, personalWeight: 0.25, usageWeight: 0.5)
        diagnostics = TieBreakDiagnostics()
        let byFrequency = CandidatePolicy.order([c, d], input: "jia", diagnostics: &diagnostics)
        try expectEqual(byFrequency.map(\.content.primary), ["丁", "丙"],
                        "同分再按静态词频")
        try expect(diagnostics.frequency > 0, "应记录 frequency 兜底来源")

        // 同分、同词频、同确认时间：稳定 key 决定顺序，与输入数组顺序无关。
        var e = fixedCandidate("甲", id: "e", score: 0.8, reading: "jia")
        var f = fixedCandidate("乙", id: "f", score: 0.8, reading: "jia")
        e.ranking = CandidateRanking(priority: 50, personalWeight: 0.5, usageWeight: 0.1)
        f.ranking = CandidateRanking(priority: 50, personalWeight: 0.5, usageWeight: 0.1)
        diagnostics = TieBreakDiagnostics()
        let forward = CandidatePolicy.order([e, f], input: "jia", diagnostics: &diagnostics)
        let backward = CandidatePolicy.order([f, e], input: "jia")
        try expectEqual(forward.map(\.content.primary), backward.map(\.content.primary),
                        "同分结果必须可重复")
        try expect(diagnostics.stableKey > 0, "应记录 stableKey 兜底来源")
    },

    TestCase(name: "negative_feedback_does_not_refresh_last_confirmed") {
        var policy = SelectionRankingPolicy()
        let confirmed = Date(timeIntervalSinceReferenceDate: 1_000)
        policy.record(.commit, input: "wei", word: "为", rank: 0, now: confirmed)
        try expectEqual(policy.lastConfirmed(input: "wei", word: "为"),
                        confirmed.timeIntervalSinceReferenceDate)
        let later = confirmed.addingTimeInterval(60)
        policy.record(.skip, input: "wei", word: "为", rank: 0, now: later)
        try expectEqual(policy.lastConfirmed(input: "wei", word: "为"),
                        confirmed.timeIntervalSinceReferenceDate,
                        "负反馈不得刷新最近确认时间")
        let record = policy.records[SelectionRankingPolicy.key(input: "wei", word: "为")]
        try expectEqual(record?.lastUpdated, later.timeIntervalSinceReferenceDate,
                        "衰减锚点仍需随负反馈刷新")
        try expect(policy.isTierPromoted(input: "wei", word: "为", now: later),
                   "已 commit 的词即使被跳过仍保持层级提升")

        var selectOnly = SelectionRankingPolicy()
        selectOnly.record(.select, input: "shi", word: "石", rank: 12, now: confirmed)
        try expect(!selectOnly.isTierPromoted(input: "shi", word: "石", now: confirmed),
                   "一次单击不得提升层级")
        selectOnly.record(.select, input: "shi", word: "石", rank: 12, now: later)
        try expect(selectOnly.isTierPromoted(input: "shi", word: "石", now: later),
                   "两次显式选择才允许提升层级")
    },

    // MARK: 字面 vs 功能键：Shift 符号与字面锁

    TestCase(name: "shift_symbol_is_literal_and_keeps_literal_case") {
        let session = InputSession()
        // 字面串里的数字是字符本身，大写不能被中文态归一成小写。
        // v 不是普通话单音节，v1B 保持标识串；a1 现在会按单字母拼音选词。
        _ = type(session, "v1B")
        // @ 与不按 Shift 时是同一语义：邮箱/标识串里继续累积，
        // 不能把 v1B 先按拼音上屏成中文（真实键盘 @ 必须 Shift+2）。
        let at = session.handle(KeyInput(key: "@", modifiers: [.shift]))
        try expectEqual(at.committedText, nil)
        try expectEqual(session.composition, "v1b@", "组合串归一化存储为小写")
        // 已进入邮箱上下文后，| 不是 email 字符：按「原串 + 符号」一次上屏，
        // 大小写仍取自原始输入 v1B。
        let bar = session.handle(KeyInput(key: "|", modifiers: [.shift]))
        try expectEqual(bar.committedText, "v1B@|")
        try expectEqual(session.composition, "")
        let empty = InputSession()
        let literal = empty.handle(KeyInput(key: "|", modifiers: [.shift]))
        try expectEqual(literal.committedText, "|", "组合串为空时 Shift 符号直接插入")
    },

    TestCase(name: "shift_symbol_commits_pinyin_candidate_first") {
        let session = InputSession()
        _ = type(session, "zhang")
        let expected = session.candidates.first?.content.primary
        let output = session.handle(KeyInput(key: "!", modifiers: [.shift]))
        try expectEqual(output.committedText, (expected ?? "zhang") + "!")
        try expect(!session.isLiteralLockActive, "Shift 符号不应触发字面锁")
    },

    TestCase(name: "literal_lock_passes_characters_and_restores_chinese") {
        let session = InputSession()
        _ = session.enterLiteralLock()
        var text = ""
        for character in "P@ssw0rd-123" {
            text += session.handle(KeyInput(key: String(character))).committedText ?? ""
        }
        try expectEqual(text, "P@ssw0rd-123", "锁内整串按真实字符直通，0 不丢、@ 不变中文符号")
        try expectEqual(session.configuration.mode, .chinese, "字面锁不改变输入模式")
        try expectEqual(session.handle(KeyInput(key: "return")).handled, false,
                       "回车交还宿主插入换行并结束锁")
        try expect(!session.isLiteralLockActive, "回车必须解除字面锁")
        _ = type(session, "zhongguo")
        try expectEqual(session.handle(KeyInput(key: "space")).committedText, "中国",
                       "解锁后恢复中文")
    },

    TestCase(name: "literal_lock_escape_exits_and_keeps_written_text") {
        let session = InputSession()
        _ = session.enterLiteralLock()
        _ = session.handle(KeyInput(key: "a"))
        let escaped = session.handle(KeyInput(key: "escape"))
        try expectEqual(escaped.handled, true)
        try expect(!session.isLiteralLockActive, "Esc 直接退出锁，已上屏的字面不回滚")
    },

    TestCase(name: "triple_left_shift_toggles_lock_but_slow_taps_do_not") {
        let session = InputSession()
        for _ in 0..<3 { _ = session.registerLeftShiftTap() }
        try expect(session.isLiteralLockActive, "连续三次左 Shift 进入字面锁")
        for _ in 0..<3 { _ = session.registerLeftShiftTap() }
        try expect(!session.isLiteralLockActive, "再连按三次退出")

        for _ in 0..<2 {
            _ = session.registerLeftShiftTap()
            session.advanceLiteralLockClock(by: 1.0)
        }
        _ = session.registerLeftShiftTap()
        try expect(!session.isLiteralLockActive, "间隔过长的连按不能误触发")
    },

    TestCase(name: "literal_lock_idle_timeout_restores_chinese") {
        let session = InputSession()
        for _ in 0..<3 { _ = session.registerLeftShiftTap() }
        _ = session.handle(KeyInput(key: "x"))
        session.advanceLiteralLockClock(by: session.literalLockIdleTimeout + 1)
        let output = session.handle(KeyInput(key: "z"))
        try expect(!session.isLiteralLockActive, "空闲超时自动解除")
        try expectEqual(output.composition, "z", "超时后的第一次输入直接按中文组词")
    }
])
