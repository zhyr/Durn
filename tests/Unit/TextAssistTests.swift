import Foundation
import DurnCore
import DurnEngines
import DurnPlugins
import DurnProtocol
import DurnSession

// K-038 回归：三源数据集、插件闸门、字面输入规则、真召回、个性化特征落盘与提权。

private func diagRoot(_ tag: String) -> String {
    NSTemporaryDirectory() + "durn-k038-test-\(tag)-\(UUID().uuidString)"
}

private func makeProviders() -> [CandidateProvider] {
    let catalog = DurnTextAssistCatalog.load()
    return [
        DurnCommandCompletionProvider(catalog: catalog),
        DurnURLCompletionProvider(catalog: catalog),
        DurnEmailCompletionProvider(catalog: catalog)
    ]
}

private func makeSession(_ enabled: Bool) -> InputSession {
    InputSession(
        configuration: SessionConfiguration(
            sessionID: "k038_test", mode: .chinese,
            enabledProviderIDs: enabled ? Set(DurnTextAssistProviderIDs.all) : [],
            textAssistEnabled: enabled),
        chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
        candidateManager: CandidateManager(providers: makeProviders()))
}

private func type(_ session: InputSession, _ keys: [String]) -> SessionOutput {
    var last = SessionOutput.ignored
    for key in keys { last = session.handle(KeyInput(key: key)) }
    return last
}

let textAssistSuite = TestSuite(name: "TextAssist", cases: [
    TestCase(name: "catalog_loads_base_agus_industry_three_sources") {
        let catalog = DurnTextAssistCatalog.load()
        try expect(catalog.commands.count >= 100, "内置指令集至少 100 条")
        try expect(catalog.sites.count >= 30, "内置网址集至少 30 条")
        try expect(catalog.domains.count >= 20, "内置邮箱后缀至少 20 个")
        let sources = catalog.sourceCounts()
        try expect((sources["base"] ?? 0) > 0, "必须含 base 工具箱来源")
        try expect((sources["agus"] ?? 0) > 0, "必须含 Agus 运维来源")
        try expect((sources["industry"] ?? 0) > 0, "必须含行业最佳实践来源")
        try expect(catalog.scenes.contains("git") && catalog.scenes.contains("ops")
                   && catalog.scenes.contains("k8s"), "按行业/应用场景分层")
        try expect(catalog.commands.contains(where: { $0.command == "git status -sb" }),
                   "base 的 git status -sb 必须真实入表")
        try expect(catalog.commands.contains(where: { $0.command.contains("agus host list") }),
                   "Agus 运维指令必须真实入表")
    },

    TestCase(name: "plugin_descriptor_single_source_and_default_off") {
        let descriptor = DurnBuiltInPlugins.descriptor(id: DurnTextAssistProviderIDs.pluginID)
        try expect(descriptor != nil, "插件必须登记")
        try expectEqual(descriptor?.defaultEnabled, false, "用户要求「选中启用后」，默认必须关闭")
        try expectEqual(descriptor?.availability, .available, "不能是 planned 假开关")
        try expect(Set(descriptor?.providerIDs ?? []) == Set(DurnTextAssistProviderIDs.all),
                   "插件负责的 Provider 必须与唯一常量完全一致")
        try expect(!DurnFeatureID.providers.contains(where: { $0.id == "command.completion" }),
                   "数据源页不得重复暴露同一开关")
    },

    TestCase(name: "old_settings_file_gets_new_provider_keys_on_normalize") {
        var old = DurnSettings()
        old.enabledProviders = ["durn.native": true, "phrase.personal": true]
        try expect(!old.enabledProviderIDs.contains("command.completion"),
                   "模拟旧配置：磁盘快照里没有新 Provider")
        let normalized = old.normalized()
        for id in DurnTextAssistProviderIDs.all {
            try expect(normalized.enabledProviderIDs.contains(id),
                       "老配置必须在归一化时补齐 \(id)，否则插件启用也不出候选")
        }
        try expectEqual(normalized.enabledProviders["phrase.personal"], true,
                        "不能覆盖用户已有的显式开关")
    },

    TestCase(name: "plugin_registry_gate_really_adds_and_removes_providers") {
        let store = DurnSettingsStore(suiteName: "com.durn.k038.unit.\(UUID().uuidString)")
        let registry = DurnPluginRegistry(store: store)
        let off = registry.enabledProviderIDs(from: DurnSettings())
        try expect(DurnTextAssistProviderIDs.all.allSatisfy { !off.contains($0) },
                   "插件默认关闭时三个 Provider 必须退出召回")
        registry.setEnabled(DurnTextAssistProviderIDs.pluginID, true)
        let on = registry.enabledProviderIDs(from: DurnSettings())
        try expect(DurnTextAssistProviderIDs.all.allSatisfy { on.contains($0) },
                   "插件启用后三个 Provider 必须真的进入候选池")
    },

    TestCase(name: "context_classification_email_url_command") {
        let host = DurnHostContextSnapshot()
        try expectEqual(DurnTextAssistPolicy.classify(composition: "rye@", host: host),
                        .email, "local@ 必须是邮箱上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "www.github.com", host: host),
                        .url, "www. 必须是网址上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "git status", host: host),
                        .command, "已知命令根必须是命令上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "nihao", host: host),
                        .none, "普通拼音不得被误判")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "你好", host: host),
                        .none, "汉字组合串不得被误判")
    },

    TestCase(name: "literal_at_dot_and_command_space_rules") {
        try expect(DurnTextAssistPolicy.shouldKeepLiteral(symbol: "@", composition: "rye"),
                   "邮箱第一个 @ 必须保留在组合串")
        try expect(DurnTextAssistPolicy.shouldKeepLiteral(symbol: ".", composition: "rye@gma"),
                   "邮箱域名里的点必须保留")
        try expect(DurnTextAssistPolicy.shouldKeepLiteral(symbol: ".", composition: "www"),
                   "www 后的点必须保留，否则 URL 无法连续输入")
        try expect(DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(composition: "git"),
                   "命令根后的空格必须字面进入")
        try expect(!DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(composition: "nihao"),
                   "普通拼音空格仍是选词键")
        try expect(!DurnTextAssistPolicy.shouldKeepLiteral(symbol: "-", composition: "rye@"),
                   "连字符仍是选词态方向键，不能被吞")
    },

    TestCase(name: "command_root_that_is_also_pinyin_keeps_command_semantics_in_terminal") {
        // du 既是命令根（disk usage）也是合法拼音（读/度/都）。
        // 终端类宿主里必须保持命令语义：命令根不得让位选词，
        // 否则空格会把命令补全片段或中文候选上屏，CLI 无法正常输入。
        let terminal = DurnHostContextSnapshot(
            bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "du", host: terminal),
                        .command, "终端里中文态 du 是命令上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "la", host: terminal),
                        .command, "终端里中文态 la 是命令上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "make", host: terminal),
                        .command, "终端里中文态 make 是命令上下文")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "git", host: terminal),
                        .command, "git 命令语义保持")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "ls", host: terminal),
                        .command, "ls 命令语义保持")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "du", host: terminal,
                                                      mode: .english),
                        .command, "英文态终端里的 du 仍是命令")
        try expect(DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(
            composition: "du", host: terminal), "终端里 du + 空格必须是命令字面空格")
        try expect(DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(
            composition: "git", host: terminal), "终端里 git + 空格仍是命令字面量")

        let previous = DurnTextAssistEnvironment.hostContextProvider
        DurnTextAssistEnvironment.hostContextProvider = { terminal }
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }

        // 默认配置（插件关闭）也必须生效：空格留在组合串，不选词、不上屏补全片段。
        for enabled in [false, true] {
            let session = makeSession(enabled)
            _ = type(session, ["d", "u"])
            let output = session.handle(KeyInput(key: "space"))
            try expectEqual(output.committedText, nil, "du + 空格不得上屏候选（插件 \(enabled)）")
            try expectEqual(session.composition, "du ", "du + 空格必须留在组合串（插件 \(enabled)）")

            // 数字同理：du + 1 是命令参数，不是选第一候选。
            let digitSession = makeSession(enabled)
            _ = type(digitSession, ["d", "u"])
            _ = digitSession.handle(KeyInput(key: "1"))
            try expectEqual(digitSession.composition, "du1", "du + 1 必须留在组合串（插件 \(enabled)）")
        }

        // 非拼音命令根语义不变（git status）。
        let commandSession = makeSession(false)
        _ = type(commandSession, ["g", "i", "t"])
        let commandOutput = commandSession.handle(KeyInput(key: "space"))
        try expectEqual(commandSession.composition, "git ", "git + 空格仍留在组合串里")
        try expectEqual(commandOutput.committedText, nil, "命令空格不得提前上屏")
    },

    TestCase(name: "pinyin_single_char_space_commit_is_not_hijacked_by_command") {
        // 普通输入框：he / zi / du 都是合法拼音，不能被当成命令根 / 命令前缀。
        let chat = DurnHostContextSnapshot(
            bundleIdentifier: "com.tencent.xinWeChat", applicationName: "微信")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "he", host: chat), .none)
        try expectEqual(DurnTextAssistPolicy.classify(composition: "zi", host: chat), .none)
        try expectEqual(DurnTextAssistPolicy.classify(composition: "du", host: chat), .none)
        // 终端里完整命令根仍保留命令语义。
        let terminal = DurnHostContextSnapshot(
            bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal")
        try expectEqual(DurnTextAssistPolicy.classify(composition: "git", host: terminal), .command)
        try expect(DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(
            composition: "git", host: terminal), "终端里命令根后的空格仍是字面字符")

        let previous = DurnTextAssistEnvironment.hostContextProvider
        DurnTextAssistEnvironment.hostContextProvider = { chat }
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }
        let session = makeSession(true)
        _ = type(session, ["h", "e"])
        let output = session.handle(KeyInput(key: "space"))
        try expect(output.committedText?.isEmpty == false, "he + 空格必须上屏单字")
        try expect(session.composition.isEmpty, "上屏后组合串必须清空")
    },

    TestCase(name: "native_engine_he_space_commits_with_programming_assist_on") {
        let chat = DurnHostContextSnapshot(
            bundleIdentifier: "com.tencent.xinWeChat", applicationName: "微信")
        let previous = DurnTextAssistEnvironment.hostContextProvider
        DurnTextAssistEnvironment.hostContextProvider = { chat }
        defer { DurnTextAssistEnvironment.hostContextProvider = previous }
        var configuration = SessionConfiguration(sessionID: "native-he", mode: .chinese)
        configuration.textAssistEnabled = true
        let session = InputSession(
            configuration: configuration,
            chineseEngine: DurnNativeEngine(
                userFrequencyURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("durn-he-\(UUID().uuidString).json")),
            englishEngine: EnglishEngine())
        _ = type(session, ["h", "e"])
        let output = session.handle(KeyInput(key: "space"))
        try expect(output.committedText?.isEmpty == false, "原生引擎下 he + 空格必须上屏")
        try expect(session.composition.isEmpty, "上屏后组合串必须清空")
    },

    TestCase(name: "session_keeps_email_and_url_characters_literal") {
        let on = makeSession(true)
        _ = type(on, ["r", "y", "e", "@", "g", "m", "a", "i", "l", ".", "c"])
        try expect(on.composition.hasPrefix("rye@gmail."), "@ 与域名点必须留在组合串：\(on.composition)")
        let off = makeSession(false)
        var mid = ""
        for character in "rye@gmail.com" {
            mid += off.handle(KeyInput(key: String(character))).committedText ?? ""
        }
        let tail = off.handle(KeyInput(key: "return")).committedText ?? ""
        try expectEqual(mid, "", "插件关闭时符号也必须留在组合串")
        try expectEqual(mid + tail, "rye@gmail.com",
                        "回车一次上屏整串邮箱")
    },

    TestCase(name: "session_command_space_is_literal_only_when_enabled") {
        let on = makeSession(true)
        _ = type(on, ["g", "i", "t"])
        _ = type(on, ["space"])
        try expectEqual(on.composition, "git ", "插件启用时空格进入组合串")
        let off = makeSession(false)
        _ = type(off, ["g", "i", "t"])
        let output = type(off, ["space"])
        // 统一口径：git 不是多字母合法拼音，空格是真实空格，与插件开关无关。
        try expectEqual(off.composition, "git ", "非拼音标识串的空格按字面累积")
        try expect(output.committedText == nil, "非拼音标识串不能被空格提前选词上屏")
    },

    TestCase(name: "command_provider_recalls_curated_base_command_first") {
        // 个性化特征属于本机真实使用数据，不能让「用户最近用过 git push」改写
        // 这条用例要验证的「base 精选命令排序」前提；与相邻个性化用例一样隔离。
        let root = diagRoot("base-command")
        DurnTextAssistEnvironment.isolatedRoot = root
        defer { DurnTextAssistEnvironment.isolatedRoot = nil }
        DurnInputPersonalizationStore.clear(root: root)
        let provider = DurnCommandCompletionProvider()
        let request = MatchRequest(sessionID: "t", input: "git", mode: .chinese)
        let texts = provider.match(request).map(\.commitText)
        try expect(!texts.isEmpty, "git 必须有指令候选")
        try expectEqual(texts.first, "git status -sb", "base 精选命令必须排第一，不能被自补全挤掉")
        try expect(!texts.contains("git"), "不得出现「输入 git 补 git」的无意义自补全")
        for candidate in provider.match(request) {
            try expect(CandidateValidator.isValid(candidate), "候选必须满足 V1.0 协议")
            try expect(candidate.type == .command, "指令候选类型必须是 command")
        }
    },

    TestCase(name: "alias_scene_and_industry_recall") {
        let provider = DurnCommandCompletionProvider()
        let alias = provider.match(MatchRequest(sessionID: "t", input: "gst", mode: .chinese))
            .map(\.commitText)
        try expect(alias.contains("git status -sb"), "缩写码 gst 必须召回完整命令")
        let ops = provider.match(MatchRequest(sessionID: "t", input: "ops", mode: .chinese))
        try expect(ops.contains(where: { $0.commitText.hasPrefix("agus ") }),
                   "按场景 ops 应召回 Agus 运维指令")
        let k8s = provider.match(MatchRequest(sessionID: "t", input: "kubectl get pods", mode: .chinese))
        try expect(k8s.contains(where: { $0.commitText.contains("kubectl get pods") }),
                   "去空格/前缀匹配行业指令")
    },

    TestCase(name: "email_provider_completes_domains_and_validates") {
        let provider = DurnEmailCompletionProvider()
        let all = provider.match(MatchRequest(sessionID: "t", input: "rye@", mode: .chinese))
        try expect(all.map(\.commitText).contains("rye@gmail.com"), "常见后缀 gmail.com")
        try expect(all.map(\.commitText).contains("rye@qq.com"), "国内常见后缀 qq.com")
        let prefix = provider.match(MatchRequest(sessionID: "t", input: "rye@gma", mode: .chinese))
            .map(\.commitText)
        try expect(prefix.contains("rye@gmail.com"), "gma 前缀命中 gmail.com")
        try expect(!prefix.contains("rye@qq.com"), "前缀不匹配的后缀不得出现")
        for candidate in all {
            try expect(CandidateValidator.isValid(candidate), "邮箱候选必须满足协议")
            try expect(candidate.commitText == candidate.content.primary, "选中即整条邮箱上屏")
        }
    },

    TestCase(name: "url_provider_and_address_bar_weighting") {
        let provider = DurnURLCompletionProvider()
        let plain = DurnHostContextSnapshot()
        DurnTextAssistEnvironment.hostContextProvider = { plain }
        let github = provider.match(MatchRequest(sessionID: "t", input: "github", mode: .chinese))
        try expect(github.map(\.commitText).contains("https://github.com"), "github 必须补全完整网址")
        let bar = DurnHostContextSnapshot(bundleIdentifier: "com.apple.Safari",
                                          isBrowser: true, isAddressBar: true,
                                          axTrusted: true, detection: "ax-address-bar")
        DurnTextAssistEnvironment.hostContextProvider = { bar }
        let barResult = provider.match(MatchRequest(sessionID: "t", input: "github", mode: .chinese))
        try expect((barResult.first?.ranking.priority ?? 0) >= (github.first?.ranking.priority ?? 0),
                   "地址栏上下文必须加权")
        DurnTextAssistEnvironment.hostContextProvider = { .unknown }
    },

    TestCase(name: "candidate_manager_gate_filters_when_plugin_disabled") {
        let manager = CandidateManager(providers: makeProviders())
        let request = MatchRequest(sessionID: "t", input: "git", mode: .chinese)
        let enabled = manager.query(request, allowedProviders: Set(DurnTextAssistProviderIDs.all))
        try expect(!enabled.candidates.isEmpty, "启用时必须召回")
        let disabled = manager.query(request, allowedProviders: [])
        try expect(disabled.candidates.isEmpty, "插件关闭时三个 Provider 一条都不能出")
    },

    TestCase(name: "personalization_records_email_domain_with_0600") {
        let root = diagRoot("email")
        DurnTextAssistEnvironment.isolatedRoot = root
        defer { DurnTextAssistEnvironment.isolatedRoot = nil }
        DurnInputPersonalizationStore.clear(root: root)
        let value = DurnInputPersonalizationStore.record("rye@haxitag.com", root: root)
        try expectEqual(value.emailDomains["haxitag.com"], 1, "上屏邮箱必须记住域名")
        try expectEqual(value.emails["rye@haxitag.com"], 1, "完整邮箱也要记住")
        try expectEqual(value.localParts["rye"], 1, "本地部分也要记住")
        let loaded = DurnInputPersonalizationStore.load(root: root)
        try expectEqual(loaded, value, "必须真落盘并可读回")
        let attributes = try FileManager.default.attributesOfItem(
            atPath: DurnInputPersonalizationStore.path(root: root))
        let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        try expectEqual(String(format: "%o", mode & 0o777), "600", "个性化文件必须 0600")
        var unchanged = loaded
        try expect(!unchanged.record("你好世界"), "中文文本不得被当成 email/url/命令特征")
    },

    TestCase(name: "personalized_domain_takes_priority_on_next_query") {
        let root = diagRoot("priority")
        DurnTextAssistEnvironment.isolatedRoot = root
        defer { DurnTextAssistEnvironment.isolatedRoot = nil }
        DurnInputPersonalizationStore.clear(root: root)
        let before = DurnEmailCompletionProvider()
            .match(MatchRequest(sessionID: "t", input: "rye@", mode: .chinese))
            .map(\.commitText)
        try expect(!before.contains("rye@haxitag.com"), "未学过时不该出现私有域名")
        _ = DurnInputPersonalizationStore.record("rye@haxitag.com", root: root)
        let after = DurnEmailCompletionProvider()
            .match(MatchRequest(sessionID: "t", input: "rye@", mode: .chinese))
            .map(\.commitText)
        try expectEqual(after.first, "rye@haxitag.com", "上屏过的完整邮箱下次必须排第一")
        let other = DurnEmailCompletionProvider()
            .match(MatchRequest(sessionID: "t", input: "tom@h", mode: .chinese))
            .map(\.commitText)
        try expect(other.contains("tom@haxitag.com"), "学过的域名要能补全其它本地部分")
    },

    TestCase(name: "personalization_records_commands_and_urls") {
        let root = diagRoot("commands")
        DurnTextAssistEnvironment.isolatedRoot = root
        defer { DurnTextAssistEnvironment.isolatedRoot = nil }
        DurnInputPersonalizationStore.clear(root: root)
        var value = DurnInputPersonalizationStore.record("git status -sb", root: root)
        try expectEqual(value.commands["git status -sb"], 1, "上屏过的完整命令要记住")
        value = DurnInputPersonalizationStore.record("https://haxitag.com/docs", root: root)
        try expectEqual(value.urls["haxitag.com"], 1, "上屏过的网址要记住 host")
        let weighted = DurnCommandCompletionProvider()
            .match(MatchRequest(sessionID: "t", input: "git", mode: .chinese))
            .first { $0.commitText == "git status -sb" }
        try expect((weighted?.ranking.personalWeight ?? 0) > 0.5, "用过的命令权重必须提升")
    },

    TestCase(name: "digits_are_literal_in_url_context") {
        let session = makeSession(true)
        _ = type(session, ["l", "o", "c", "a", "l", "h", "o", "s", "t", ":", "3"])
        try expect(session.composition.hasSuffix(":3"), "端口数字不得被当成选词键：\(session.composition)")
    },

    TestCase(name: "user_tsv_really_extends_builtin_dataset") {
        let root = diagRoot("override")
        let userDir = root + "/text-assist"
        try? FileManager.default.createDirectory(atPath: userDir,
                                                 withIntermediateDirectories: true)
        try "mytool --do-thing\tgit\t我的自定义指令\tindustry\tmt\n"
            .write(toFile: userDir + "/command-completions.tsv", atomically: true, encoding: .utf8)
        DurnTextAssistEnvironment.isolatedRoot = root
        defer { DurnTextAssistEnvironment.isolatedRoot = nil }
        let catalog = DurnTextAssistCatalog.load()
        try expect(catalog.commands.contains(where: { $0.command == "git status -sb" }),
                   "用户扩展不能覆盖掉内置 base 指令")
        try expect(catalog.commands.contains(where: { $0.command == "mytool --do-thing" }),
                   "用户自定义 TSV 必须叠加进数据集")
        let hit = DurnCommandCompletionProvider(catalog: catalog)
            .match(MatchRequest(sessionID: "t", input: "mt", mode: .chinese))
        try expect(hit.map(\.commitText).contains("mytool --do-thing"),
                   "自定义缩写码必须真召回")
    }
])
