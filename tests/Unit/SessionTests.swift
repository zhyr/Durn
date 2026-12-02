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
    init(_ table: [String: [String]]) { self.table = table }
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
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
        // 整串有匹配时，覆盖最长前缀的候选必须排第一，而不是只吃掉 wo 的「我」。
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(session, "woyaohele")
        guard let first = session.candidates.first else {
            try expect(false, "woyaohele 应有候选")
            return
        }
        let reading = (first.content.secondary ?? first.match.matchedTerms.first ?? "")
            .lowercased()
        try expect(reading.count >= 6,
                   "首位应覆盖最长前缀，实际 \(first.content.primary)/\(reading)")

        // 整串无匹配时，从右向左回退到最长的可匹配前缀。
        let backoff = InputSession(chineseEngine: DurnNativeEngine())
        _ = typeText(backoff, "woyaohel")
        guard let fallback = backoff.candidates.first else {
            try expect(false, "woyaohel 应有回退候选")
            return
        }
        let fallbackReading = (fallback.content.secondary ?? fallback.match.matchedTerms.first ?? "")
            .lowercased()
        try expect(fallbackReading.count >= 6,
                   "回退后应命中较长前缀，实际 \(fallback.content.primary)/\(fallbackReading)")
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

    TestCase(name: "option_space_toggles_chinese_english") {
        let session = InputSession(configuration: SessionConfiguration(outputScript: .traditional))
        _ = typeText(session, "nihao")
        let toggled = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(toggled.handled, "option+space must be consumed by the input method")
        try expectEqual(session.configuration.mode, .english)
        try expectEqual(session.configuration.outputScript, .english,
                        "Option+Space 必须启用英文 ASCII 硬约束")
        try expectEqual(toggled.composition, "", "mode switch must clear the previous composition")
        try expect(toggled.candidates.isEmpty, "mode switch must clear old candidates")

        let back = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(back.handled, "second option+space must be consumed")
        try expectEqual(session.configuration.mode, .chinese)
        try expectEqual(session.configuration.outputScript, .traditional,
                        "返回中文时必须恢复用户原本的繁体偏好")
    },

    TestCase(name: "rime_engine_session_commits_nihao") {
        let engine = RimeInputEngine(fallback: PinyinEngine())
        guard engine.isAvailable else {
            print("[evidence] rime session unavailable: \(engine.statusMessage)")
            return
        }
        let session = InputSession(chineseEngine: engine)
        let typed = typeText(session, "nihao")
        try expectEqual(typed.state, .presenting)
        try expect(typed.candidates.contains { $0.content.primary == "你好" }, "rime session missing 你好")
        let committed = session.handle(KeyInput(key: "space"))
        print("[evidence] rime session commit nihao -> \(committed.committedText ?? "nil")")
        try expectEqual(committed.committedText, "你好")
    }
])
