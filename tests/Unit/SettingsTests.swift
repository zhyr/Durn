import Foundation
import DurnCore
import DurnEngines
import DurnInputService
import DurnPlugins
import DurnProtocol
import DurnSession

private final class FixedCandidatesEngine: InputEngine {
    let identifier = "test.fixed"
    var isAvailable: Bool { true }
    var statusMessage: String { "test fixed candidates" }
    private let words: [String]

    init(_ words: [String]) { self.words = words }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        Array(words.prefix(limit)).enumerated().map { index, word in
            Candidate(
                candidateID: "cand_fixed_\(index)",
                sessionID: request.sessionID,
                type: .text,
                content: CandidateContent(primary: word, raw: request.input),
                metadata: CandidateMetadata(source: "test", languages: ["zh-CN"]),
                // 固定词表用递减分数锁定原始顺序，翻页测试不依赖同分兜底。
                match: CandidateMatch(
                    strategy: .prefix, trigger: request.input,
                    score: max(0.5, 0.9 - Double(index) * 0.001)),
                actions: [.insertTextDefault],
                ranking: CandidateRanking(priority: 50)
            )
        }
    }
}

private final class StubProvider: CandidateProvider {
    let identifier: String
    private let word: String
    init(identifier: String, word: String) { self.identifier = identifier; self.word = word }

    func match(_ request: MatchRequest) -> [Candidate] {
        [Candidate(
            candidateID: "cand_\(identifier)",
            sessionID: request.sessionID,
            type: .text,
            content: CandidateContent(primary: word),
            metadata: CandidateMetadata(source: identifier),
            match: CandidateMatch(strategy: .exact, trigger: request.input, score: 1.0),
            actions: [.insertTextDefault],
            ranking: CandidateRanking(priority: 50)
        )]
    }
}

let settingsSuite = TestSuite(name: "Settings", cases: [
    TestCase(name: "default_settings_are_normalized_and_clamped") {
        let defaults = DurnSettings.default
        try expectEqual(defaults.pageSize, 5)
        try expectEqual(defaults.maxCandidates, 30)
        try expect(defaults.isProviderEnabled("dictionary.personal"), "personal dictionary must be enabled by default")
        try expect(!defaults.isRoadmapEnabled("voiceInput"), "roadmap capabilities must be off by default")
        var invalid = defaults
        invalid.pageSize = 999
        invalid.maxCandidates = -1
        invalid.candidateFontSize = 999
        invalid.syncProvider = "unknown"
        let fixed = invalid.normalized()
        try expectEqual(fixed.pageSize, 10)
        try expect(fixed.maxCandidates >= fixed.pageSize, "candidate pool must cover one page")
        try expectEqual(fixed.candidateFontSize, 24)
        try expectEqual(fixed.syncProvider, "none")
    },

    TestCase(name: "settings_store_roundtrip_and_notification") {
        let suite = "com.durn.tests." + UUID().uuidString
        let store = DurnSettingsStore(suiteName: suite)
        var value = DurnSettings.default
        value.pageSize = 7
        value.spacePolicy = .rawComposition
        value.glossStyle = .plain
        value.enabledProviders["phrase.personal"] = false
        value.roadmapFeatures["translation"] = true
        var notified = false
        let token = NotificationCenter.default.addObserver(
            forName: DurnSettingsStore.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in notified = true }
        store.save(value)
        let loaded = store.load()
        NotificationCenter.default.removeObserver(token)
        try expectEqual(loaded.pageSize, 7)
        try expectEqual(loaded.spacePolicy, .rawComposition)
        try expectEqual(loaded.glossStyle, .plain)
        try expect(!loaded.isProviderEnabled("phrase.personal"), "provider switch must persist")
        try expect(loaded.isRoadmapEnabled("translation"), "roadmap preference must persist")
        try expect(notified, "save must notify running input controllers")
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    },

    TestCase(name: "knowledge_context_scoring_preference_is_persistent_and_gated") {
        var value = DurnSettings.default
        try expect(!value.predictiveKnowledgeContextScoringEnabled, "知识上下文打分必须默认关闭")
        value.predictiveKnowledgeContextScoringEnabled = true
        try expect(!SessionConfiguration.applying(value).predictiveKnowledgeContextScoringEnabled,
                   "未授权知识生产时不得向上文 Provider 传上文或启用打分")
        value.predictiveKnowledgeEnabled = true
        try expect(SessionConfiguration.applying(value).predictiveKnowledgeContextScoringEnabled,
                   "两个偏好同时开启才会话生效")

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expect(decoded.predictiveKnowledgeContextScoringEnabled, "用户选择必须持久化")
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "predictiveKnowledgeContextScoringEnabled")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let legacy = try JSONDecoder().decode(DurnSettings.self, from: legacyData)
        try expect(!legacy.predictiveKnowledgeContextScoringEnabled, "旧偏好缺键必须保持默认关闭")
    },

    TestCase(name: "recommended_strategy_defaults_are_locked") {
        let defaults = DurnSettings.default
        // 个人频率学习（ContinuousInputModel）没有独立偏好开关，始终参与上屏学习；
        // 这里锁定的是「上下文 prefill 默认开启但只做扩展层补全」这条推荐策略。
        try expect(defaults.predictiveInputEnabled, "上下文 prefill 默认开启")
        try expect(!defaults.predictiveKnowledgeEnabled, "LLM 知识生产必须默认关闭")
        try expect(!defaults.predictiveKnowledgeContextScoringEnabled,
                   "LLM 知识上下文打分必须默认关闭，由用户显式配置")

        let configuration = SessionConfiguration.applying(defaults)
        try expect(configuration.predictiveInputEnabled,
                   "prefill 默认参与召回，但排序由 CandidatePolicy 限制在扩展层")
        try expect(!configuration.predictiveKnowledgeContextScoringEnabled,
                   "默认不得向 Provider 传上文或开启知识打分")
        try expect(!configuration.predictiveEnglishInputEnabled, "英文预测实验默认关闭")
        try expect(!configuration.predictiveMixedInputEnabled, "混输预测实验默认关闭")
        try expect(configuration.enabledProviderIDs?.contains("durn.knowledge") == false,
                   "未授权知识生产时不得召回 durn.knowledge")
    },

    TestCase(name: "english_glossary_formats_parenthesized_brief") {
        let glossary = EnglishGlossary()
        let hit = glossary.gloss(for: "输入法")
        try expectEqual(hit?.primary, "input method")
        try expectEqual(glossary.brief(for: "输入法", style: .parentheses), "(input method)")
        try expectEqual(glossary.brief(for: "输入法", style: .plain), "input method")
        try expect(glossary.brief(for: "输入法", style: .detailOnly) == nil, "detailOnly must not render inline")
        try expectEqual(glossary.gloss(for: "input method")?.primary, "input method")
        try expect(glossary.brief(for: "不存在的词", style: .parentheses) == nil, "unknown words must not produce fake gloss")
        var custom = glossary
        custom.merge(["自定义": EnglishGloss(primary: "custom term", examples: ["example"])])
        try expectEqual(custom.brief(for: "自定义", style: .parentheses), "(custom term)")
    },

    TestCase(name: "candidate_paging_keeps_selection_and_commit_consistent") {
        let words = (1...12).map { "词\($0)" }
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 20, pageSize: 5),
            chineseEngine: FixedCandidatesEngine(words)
        )
        // 数字选词只在「多字母合法拼音」里生效，因此用 shi 建立中文候选语境。
        var first = SessionOutput.ignored
        for character in "shi" { first = session.handle(KeyInput(key: String(character))) }
        try expectEqual(first.candidates.count, 5)
        try expectEqual(first.pageCount, 3)
        try expectEqual(first.totalCandidateCount, 12)
        try expectEqual(first.candidates.first?.content.primary, "词1")

        let second = session.handle(KeyInput(key: "nextpage"))
        try expectEqual(second.pageIndex, 1)
        try expectEqual(second.candidates.first?.content.primary, "词6")

        let third = session.handle(KeyInput(key: "prevpage"))
        try expectEqual(third.pageIndex, 0)

        // 上下键在页尾自动翻页，数字键只作用于当前页。
        for _ in 0..<5 { _ = session.handle(KeyInput(key: "down")) }
        try expectEqual(session.pageIndex, 1)
        let committed = session.handle(KeyInput(key: "1"))
        try expectEqual(committed.committedText, "词6")
    },

    TestCase(name: "minus_equals_flip_whole_screen_with_configured_page_size") {
        func press(_ keyCode: UInt16, _ chars: String, _ session: InputSession) -> SessionOutput {
            let snapshot = DurnKeyEventSnapshot(
                keyCode: keyCode, characters: chars,
                charactersIgnoringModifiers: chars,
                composition: session.composition,
                candidateCount: session.candidates.count,
                candidatePageCount: session.pageCount,
                panelVisible: true)
            guard let input = DurnInputController.keyInput(for: snapshot) else {
                return session.handle(KeyInput(key: chars))
            }
            return session.handle(input)
        }
        // 翻页只对「合法拼音 + 多页候选」生效，因此先用 shi 建立选词态。
        func typePinyin(_ session: InputSession) {
            for character in "shi" { _ = session.handle(KeyInput(key: String(character))) }
        }

        // 每屏 5 条：= 一次翻 5 条；最后一页不足整屏时停在末页。
        let five = InputSession(
            configuration: SessionConfiguration(maxCandidates: 20, pageSize: 5),
            chineseEngine: FixedCandidatesEngine((1...12).map { "词\($0)" }))
        typePinyin(five)
        try expectEqual(five.candidates.count, 5)
        var output = press(24, "=", five)
        try expectEqual(output.pageIndex, 1)
        try expectEqual(output.candidates.first?.content.primary, "词6", "步长必须是 5 条")
        try expectEqual(output.selectedIndex, 0, "翻页后选中项落到新页首项")
        output = press(24, "=", five)
        try expectEqual(output.pageIndex, 2)
        try expectEqual(output.candidates.first?.content.primary, "词11")
        try expectEqual(output.candidates.count, 2, "最后一页只有剩余 2 条")
        output = press(24, "=", five)
        try expectEqual(output.pageIndex, 2, "末页再向下翻不得越界")
        try expectEqual(output.candidates.first?.content.primary, "词11")
        output = press(27, "-", five)
        try expectEqual(output.pageIndex, 1)
        try expectEqual(output.candidates.first?.content.primary, "词6")
        // 方向键仍然是逐条移动，不跟着翻页步长走。
        output = five.handle(KeyInput(key: "down"))
        try expectEqual(output.pageIndex, 1, "↓ 不应跳页")
        try expectEqual(output.selectedIndex, 1, "↓ 仍只移动一条")

        // 每屏 7 条：同样的按键，步长随设置变成 7。
        let seven = InputSession(
            configuration: SessionConfiguration(maxCandidates: 30, pageSize: 7),
            chineseEngine: FixedCandidatesEngine((1...20).map { "词\($0)" }))
        typePinyin(seven)
        try expectEqual(seven.candidates.count, 7)
        output = press(24, "=", seven)
        try expectEqual(output.pageIndex, 1)
        try expectEqual(output.candidates.first?.content.primary, "词8", "步长必须跟随每屏 7 条")
        output = press(24, "=", seven)
        try expectEqual(output.pageIndex, 2)
        try expectEqual(output.candidates.first?.content.primary, "词15")
        try expectEqual(output.candidates.count, 6)
        output = press(24, "=", seven)
        try expectEqual(output.pageIndex, 2, "末页不得越界")
        output = press(27, "-", seven)
        try expectEqual(output.pageIndex, 1)
        try expectEqual(output.candidates.first?.content.primary, "词8")
    },

    TestCase(name: "commit_policies_change_space_return_and_digits") {
        // 空格 / 数字只在多字母合法拼音里服务中文候选，因此统一用 shi。
        func typePinyin(_ session: InputSession) {
            for character in "shi" { _ = session.handle(KeyInput(key: String(character))) }
        }

        var rawSpace = SessionConfiguration(maxCandidates: 20, pageSize: 5)
        rawSpace.spacePolicy = .rawComposition
        let sessionA = InputSession(configuration: rawSpace, chineseEngine: FixedCandidatesEngine(["甲", "乙"]))
        typePinyin(sessionA)
        try expectEqual(sessionA.handle(KeyInput(key: "space")).committedText, "shi")

        var selectOnly = SessionConfiguration(maxCandidates: 20, pageSize: 5)
        selectOnly.digitPolicy = .selectOnly
        let sessionB = InputSession(configuration: selectOnly, chineseEngine: FixedCandidatesEngine(["甲", "乙"]))
        typePinyin(sessionB)
        let selected = sessionB.handle(KeyInput(key: "2"))
        try expect(selected.committedText == nil, "selectOnly must not commit")
        try expectEqual(selected.selectedIndex, 1)
        try expectEqual(sessionB.handle(KeyInput(key: "space")).committedText, "乙")

        var cancelReturn = SessionConfiguration(maxCandidates: 20, pageSize: 5)
        cancelReturn.returnPolicy = .cancel
        let sessionC = InputSession(configuration: cancelReturn, chineseEngine: FixedCandidatesEngine(["甲", "乙"]))
        typePinyin(sessionC)
        let cancelled = sessionC.handle(KeyInput(key: "return"))
        try expect(cancelled.committedText == nil, "cancel must not commit")
        try expectEqual(cancelled.composition, "")
    },

    TestCase(name: "disabled_providers_are_excluded_from_recall") {
        let manager = CandidateManager(providers: [
            StubProvider(identifier: "dict", word: "甲"),
            StubProvider(identifier: "prompt", word: "乙")
        ])
        let request = MatchRequest(sessionID: "s1", input: "x", mode: .chinese)
        let all = manager.query(request).candidates
        try expectEqual(all.count, 2)
        let filtered = manager.query(request, allowedProviders: ["dict"]).candidates
        try expectEqual(filtered.count, 1)
        try expectEqual(filtered.first?.content.primary, "甲")
    },

    TestCase(name: "exact_shortcut_can_autocommit_when_enabled") {
        var config = SessionConfiguration(maxCandidates: 20, pageSize: 5)
        config.autoCommitExactShortcut = true
        let engine = PinyinEngine(lexicon: [
            PinyinLexiconEntry(word: "人工智能转型", reading: "rengongzhinengzhuanxing", abbreviation: "aif", type: .phrase)
        ])
        let session = InputSession(configuration: config, chineseEngine: engine)
        var last = SessionOutput.ignored
        for character in "aif" { last = session.handle(KeyInput(key: String(character))) }
        try expectEqual(last.committedText, "人工智能转型")
    },

    // 插件权限按钮必须只出现在真正需要授权、且已交付的插件上。
    // 规划中 / 无权限插件出现「点击激活授权」就是假交互。
    TestCase(name: "plugin_authorization_targets_only_real_permissions") {
        let byID = Dictionary(uniqueKeysWithValues: DurnBuiltInPlugins.all.map { ($0.id, $0) })
        let needingAuthorization = ["sync", "clipboard", "airTransfer", "voiceInput",
                                    "aiRecorder", "screenshot", "screenRecording",
                                    "aiAssistant"]
        for id in needingAuthorization {
            guard let descriptor = byID[id] else {
                try expect(false, "missing plugin \(id)")
                continue
            }
            try expect(DurnPluginAuthorizationCenter.canAuthorize(descriptor),
                       "\(id) must offer 点击激活授权")
        }
        let notNeeding = ["phraseLibrary", "promptLibrary", "vocabularyLearning",
                          "programmingAssist", "dataImport",
                          "promptExecution", "semanticRecall", "pluginEcosystem", "translation"]
        for id in notNeeding {
            guard let descriptor = byID[id] else {
                try expect(false, "missing plugin \(id)")
                continue
            }
            try expect(!DurnPluginAuthorizationCenter.canAuthorize(descriptor),
                       "\(id) must not offer 点击激活授权")
        }
        try expect(DurnPluginAuthorizationCenter.state(for: .none) == nil,
                   "no-permission plugins must not show an authorization badge")
        try expect(DurnPluginAuthorizationCenter.state(for: .clipboardRead) == .managed,
                   "clipboard authorization is app-managed")
        try expect(DurnPluginAuthorizationCenter.state(for: .agentExecution) == nil,
                   "agent capability must not claim a system authorization state")
    },

    // 「应用设置」只发一条提示：输出字形变化必须合并进去，不能再发第二条把它覆盖掉。
    TestCase(name: "apply_notice_merges_output_script_change") {
        let changed = DurnSettingsWindowController.applyNoticeDetail(
            pageSize: 7, script: .traditional, previousScript: .simplified)
        try expect(changed.contains("每页 7 条"), "必须保留每页候选数")
        try expect(changed.contains("候选与上屏已切换为繁体中文"), "字形变化必须合并进同一条提示")
        try expect(!changed.contains("简体中文 · "), "不得拼出两条提示的痕迹")

        let unchanged = DurnSettingsWindowController.applyNoticeDetail(
            pageSize: 5, script: .simplified, previousScript: .simplified)
        try expectEqual(unchanged, "每页 5 条 · 简体中文",
                        "字形没变时不应声称发生了切换")
    },

    // 终端密码提示识别：只认行尾提示，避免正文里的 password 误触发整轮放行。
    TestCase(name: "password_prompt_detection_covers_terminals") {
        for prompt in ["[sudo] password for yr.z: ",
                       "Password:",
                       "Enter passphrase for key '/Users/a/.ssh/id_ed25519':",
                       "Enter passphrase for \"/Users/yr.z/.ssh/id_ed25519_signing\":",
                       "Verification code:",
                       "密码：",
                       "请输入口令: "] {
            try expect(DurnPasswordInputGuard.looksLikePasswordPrompt(prompt),
                       "应识别为密码提示：\(prompt)")
        }
        for text in ["Password manager opened",
                     "Last login: password policy updated",
                     "user@host% echo password"] {
            try expect(!DurnPasswordInputGuard.looksLikePasswordPrompt(text),
                       "不应误判为密码提示：\(text)")
        }
        try expect(DurnPasswordInputGuard.isTerminal(bundleID: "com.apple.Terminal"),
                   "Terminal 应被识别为终端")
        try expect(DurnPasswordInputGuard.isTerminal(bundleID: "com.googlecode.iterm2"),
                   "iTerm2 应被识别为终端")
        try expect(!DurnPasswordInputGuard.isTerminal(bundleID: "com.tinyspeck.slackmacgap"),
                   "普通应用不能被当成终端")
        try expect(!DurnPasswordInputGuard.isTerminal(bundleID: nil),
                   "未知客户端不能被当成终端")
    },

    // CLI 英文直通判定：原生终端高置信放行；编辑器 / 浏览器必须辅助功能确认；
    // 认不出的宿主一律不放行，保持现有组词行为。
    TestCase(name: "cli_english_passthrough_is_conservative") {
        let guardrail = DurnPasswordInputGuard.self
        // 原生终端：不需要辅助功能也能放行。
        for bundleID in ["com.apple.Terminal", "com.googlecode.iterm2",
                         "dev.warp.Warp-Stable", "com.mitchellh.ghostty"] {
            try expectEqual(guardrail.cliHostKind(bundleID: bundleID), .nativeTerminal,
                            "应识别为原生终端：\(bundleID)")
            try expect(guardrail.shouldPassThroughCLIEnglish(
                bundleID: bundleID, axLooksLikeTerminal: false),
                "原生终端英文态应放行：\(bundleID)")
        }
        // 编辑器：同一个 app 里还有普通编辑器，必须由辅助功能确认焦点是终端。
        for bundleID in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
                         "com.jetbrains.intellij"] {
            try expectEqual(guardrail.cliHostKind(bundleID: bundleID), .editorTerminal,
                            "应识别为编辑器宿主：\(bundleID)")
            try expect(!guardrail.shouldPassThroughCLIEnglish(
                bundleID: bundleID, axLooksLikeTerminal: false),
                "编辑器正文不能被误放行：\(bundleID)")
            try expect(guardrail.shouldPassThroughCLIEnglish(
                bundleID: bundleID, axLooksLikeTerminal: true),
                "焦点确认是集成终端后应放行：\(bundleID)")
        }
        // 浏览器：只认辅助功能确认的网页终端。
        try expectEqual(guardrail.cliHostKind(bundleID: "com.google.Chrome"), .browserTerminal)
        try expect(!guardrail.shouldPassThroughCLIEnglish(
            bundleID: "com.google.Chrome", axLooksLikeTerminal: false),
            "浏览器普通输入框不能被放行")
        try expect(guardrail.shouldPassThroughCLIEnglish(
            bundleID: "com.google.Chrome", axLooksLikeTerminal: true),
            "网页终端确认后应放行")
        // 认不出的宿主：无论辅助功能结果如何都不放行。
        for bundleID in [nil, "com.tinyspeck.slackmacgap", "com.apple.TextEdit"] {
            try expectEqual(guardrail.cliHostKind(bundleID: bundleID), .unknown,
                            "未知宿主必须归为 unknown")
            try expect(!guardrail.shouldPassThroughCLIEnglish(
                bundleID: bundleID, axLooksLikeTerminal: true),
                "未知宿主不能误放行：\(bundleID ?? "nil")")
        }
    },

    // 上屏中的组合串不能被 CLI 直通绕过：这一轮按键（尤其是回车）必须先由会话
    // 完成上屏并消费，否则终端会收到同一次回车，去执行还没写完的命令。
    TestCase(name: "cli_passthrough_never_bypasses_active_composition") {
        let guardrail = DurnPasswordInputGuard.self
        // Trae 与 VS Code 同源，含集成终端，必须按编辑器宿主保守判定。
        try expectEqual(guardrail.cliHostKind(bundleID: "cn.trae.app"), .editorTerminal,
                        "Trae 应识别为编辑器宿主")
        for bundleID in ["com.apple.Terminal", "com.googlecode.iterm2",
                         "dev.warp.Warp-Stable", "com.microsoft.VSCode",
                         "cn.trae.app", "com.google.Chrome"] {
            try expect(!guardrail.shouldPassThroughCLIEnglish(
                bundleID: bundleID, axLooksLikeTerminal: true, compositionIsEmpty: false),
                "组合串未上屏时不得直通：\(bundleID)")
        }
        // 组合串为空时仍按原有宿主判定放行，命令写完后的回车才能正常执行。
        try expect(guardrail.shouldPassThroughCLIEnglish(
            bundleID: "com.apple.Terminal", axLooksLikeTerminal: false,
            compositionIsEmpty: true),
            "组合串为空时原生终端应继续直通")
    },

    TestCase(name: "digit_literal_words_default_empty_and_sanitized") {
        // 出厂必须为空：预置任何拼音词都会让 shuru3 / zhong3 从选词变字面。
        try expectEqual(DurnSettings.default.digitLiteralWords, [])
        try expectEqual(SessionConfiguration.applying(DurnSettings.default).digitLiteralWords, [])

        var value = DurnSettings.default
        value.digitLiteralWords = [" Data ", "make", "DATA", "name1", "na me", "", "name"]
        let fixed = value.normalized()
        try expectEqual(fixed.digitLiteralWords, ["data", "make", "name"],
                        "小写化 / 去重 / 丢弃非纯字母项，并保留录入顺序")

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(decoded.digitLiteralWords, value.digitLiteralWords, "字面词表必须持久化")

        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "digitLiteralWords")
        let legacy = try JSONDecoder().decode(
            DurnSettings.self, from: try JSONSerialization.data(withJSONObject: object))
        try expectEqual(legacy.digitLiteralWords, [], "旧偏好缺键必须保持空表")

        var configured = DurnSettings.default
        configured.digitLiteralWords = ["Data", "make"]
        try expectEqual(SessionConfiguration.applying(configured).digitLiteralWords,
                        ["data", "make"], "会话配置拿到的是归一化后的词表")
    }
])
