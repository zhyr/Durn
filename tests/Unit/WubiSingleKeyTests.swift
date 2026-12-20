import Foundation
import DurnCore
import DurnEngines
import DurnPlugins
import DurnProtocol
import DurnSession

// MARK: - 五笔单键简码

let wubiSingleKeySuite = TestSuite(name: "WubiSingleKey", cases: [
    TestCase(name: "wubi98_wins_when_both_schemes_define_a_key") {
        let resolved = DurnWubiSingleKeyTable.resolve("g")
        try expectEqual(resolved?.character, "一")
        try expect(resolved?.scheme == .wubi98, "86/98 冲突时必须取 98")
        try expectEqual(DurnWubiSingleKeyTable.wubi86["g"], "一", "86 表本身也必须完整")
    },

    TestCase(name: "all_first_level_keys_resolve_to_one_character") {
        for key in "abcdefghijklmnopqrstuvwxy" {
            let entries = DurnWubiSingleKeyTable.resolveAll(String(key))
            try expect(!entries.isEmpty, "键 \(key) 必须有简码候选")
            try expectEqual(entries.first?.word.count, 1, "简码必须是单字")
            try expect(entries.first?.scheme == .wubi98, "单键解析必须优先落到 98")
            try expect(entries.allSatisfy { $0.word.count == 1 }, "五笔单键只收单字")
        }
        try expect(DurnWubiSingleKeyTable.resolveAll("z").isEmpty, "z 没有一级简码")
    },

    TestCase(name: "wubi86_codes_expand_single_key_candidates") {
        // Rime 的 wubi86 码表里 a 键同时有「工」「戈」，单键扩展后两条都要出现。
        let entries = DurnWubiSingleKeyTable.resolveAll("a")
        try expectEqual(entries.map(\.word), ["工", "戈"])
        try expect(entries.contains { $0.scheme == .wubi86 && $0.word == "戈" },
                   "86 的字根字必须进入候选")
        // 98 已定义的字不与 86 重复。
        try expectEqual(entries.filter { $0.word == "工" }.count, 1)
    },

    TestCase(name: "provider_emits_only_for_single_letter_input") {
        let provider = DurnWubiSingleKeyProvider()
        let single = provider.match(MatchRequest(sessionID: "test", input: "f"))
        try expectEqual(single.map(\.content.primary), ["地", "土"])
        try expectEqual(single.first?.metadata.source, "wubi.98")
        try expectEqual(single.last?.metadata.source, "wubi.86")
        try expect(single.allSatisfy { $0.type == .word }, "简码候选必须是词类型")
        try expect(provider.match(MatchRequest(sessionID: "test", input: "fg")).isEmpty,
                   "多字母串不属于单键简码")
        try expect(provider.match(MatchRequest(sessionID: "test", input: "1")).isEmpty,
                   "非字母键不参与")
        let upper = provider.match(MatchRequest(sessionID: "test", input: "G"))
        try expectEqual(upper.first?.content.primary, "一", "大写输入同样命中")
    },

    TestCase(name: "single_key_candidate_stays_visible_on_first_page") {
        let manager = CandidateManager(providers: [DurnWubiSingleKeyProvider()])
        let session = InputSession(
            configuration: SessionConfiguration(
                sessionID: "wubi-visible", mode: .chinese, maxCandidates: 30, pageSize: 5,
                enabledProviderIDs: [DurnWubiProviderIDs.singleKey]),
            chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
            candidateManager: manager)
        _ = session.handle(KeyInput(key: "a"))
        let wubi = session.candidates.enumerated().filter { $0.element.metadata.source.hasPrefix("wubi.") }
        try expectEqual(wubi.count, 2, "86/98 两条简码都要出现")
        try expect(wubi.allSatisfy { $0.offset < 5 }, "两条简码都必须落在第一页")
        try expectEqual(wubi.map { $0.element.content.primary }, ["工", "戈"])
    },

    TestCase(name: "native_engine_single_key_wubi_candidate_stays_visible") {
        for key in ["a", "g", "x"] {
            let engine = DurnNativeEngine(
                userFrequencyURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("durn-wubi-\(UUID().uuidString).json"))
            let manager = CandidateManager(providers: [DurnWubiSingleKeyProvider()])
            let session = InputSession(
                configuration: SessionConfiguration(
                    sessionID: "wubi-native-\(key)", mode: .chinese, maxCandidates: 30,
                    pageSize: 5, enabledProviderIDs: [DurnWubiProviderIDs.singleKey]),
                chineseEngine: engine, englishEngine: EnglishEngine(),
                candidateManager: manager)
            _ = session.handle(KeyInput(key: key))
            let wubi = session.candidates.enumerated().filter {
                $0.element.metadata.source.hasPrefix("wubi.")
            }
            try expectEqual(wubi.count, 2, "原生引擎下 '\(key)' 必须产生 86/98 两条简码")
            try expect(wubi.allSatisfy { $0.offset < 5 }, "原生引擎下 '\(key)' 的简码必须落在第一页")
        }
    },

    TestCase(name: "clicked_wubi_candidate_takes_priority") {
        let manager = CandidateManager(providers: [DurnWubiSingleKeyProvider()])
        let session = InputSession(
            configuration: SessionConfiguration(
                sessionID: "wubi-click", mode: .chinese, maxCandidates: 30, pageSize: 9,
                enabledProviderIDs: [DurnWubiProviderIDs.singleKey],
                wubiModeEnabled: true),
            chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
            candidateManager: manager)
        _ = session.handle(KeyInput(key: "a"))
        guard let index = session.candidates.firstIndex(where: { $0.content.primary == "戈" }) else {
            try expect(false, "a 键必须召回「戈」")
            return
        }
        // 用数字键上屏「戈」，让点击调权记录 input=a / word=戈。
        _ = session.handle(KeyInput(key: String(index + 1)))
        _ = session.handle(KeyInput(key: "a"))
        let words = session.candidates.map(\.content.primary)
        guard let ge = words.firstIndex(of: "戈"), let gong = words.firstIndex(of: "工") else {
            try expect(false, "重输 a 后 86/98 简码都必须出现")
            return
        }
        try expect(ge < gong, "点击过的五笔编码必须参与调权并排到同键其它字之前")
    },

    TestCase(name: "single_letter_pinyin_digit_selects_but_v_stays_literal") {
        // a / o / e 本身就是合法单音节：数字必须选词，不能因为列表里有五笔简码就变字面。
        // v 不在普通话音节表里，v1 仍是标识串。
        let manager = CandidateManager(providers: [DurnWubiSingleKeyProvider()])
        let session = InputSession(
            configuration: SessionConfiguration(
                sessionID: "wubi-pinyin", mode: .chinese, maxCandidates: 30, pageSize: 9,
                enabledProviderIDs: [DurnWubiProviderIDs.singleKey]),
            chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
            candidateManager: manager)
        _ = session.handle(KeyInput(key: "a"))
        try expect(!session.candidates.isEmpty, "a 仍应有候选可点选")
        let first = session.candidates.first?.content.primary
        let output = session.handle(KeyInput(key: "1"))
        try expectEqual(output.committedText, first, "a 是合法单字母拼音，数字必须选词")
        _ = session.handle(KeyInput(key: "v"))
        let literal = session.handle(KeyInput(key: "1"))
        try expectEqual(literal.committedText, nil, "v1 不能选词")
        try expectEqual(session.composition, "v1")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "v1")
    },

    TestCase(name: "single_letter_digit_still_selects_in_wubi_mode") {
        let manager = CandidateManager(providers: [DurnWubiSingleKeyProvider()])
        let session = InputSession(
            configuration: SessionConfiguration(
                sessionID: "wubi-mode", mode: .chinese, maxCandidates: 30, pageSize: 9,
                enabledProviderIDs: [DurnWubiProviderIDs.singleKey],
                wubiModeEnabled: true),
            chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
            candidateManager: manager)
        _ = session.handle(KeyInput(key: "a"))
        let first = session.candidates.first?.content.primary
        try expect(first != nil, "a 必须产生候选")
        let output = session.handle(KeyInput(key: "1"))
        try expectEqual(output.committedText, first, "五笔编码态仍然数字选码")
    },

    TestCase(name: "plugin_is_enabled_by_default_and_owns_the_provider") {
        let descriptor = DurnBuiltInPlugins.all.first { $0.id == DurnWubiProviderIDs.pluginID }
        try expect(descriptor != nil, "插件必须登记在真实清单里")
        try expectEqual(descriptor?.defaultEnabled, true)
        try expect(descriptor?.providerIDs == [DurnWubiProviderIDs.singleKey], "插件必须拥有该 Provider")
        try expectEqual(DurnSettings.default.enabledProviders[DurnWubiProviderIDs.singleKey], true,
                        "默认配置必须启用该 Provider")
        try expect(!DurnFeatureID.providers.contains { $0.id == DurnWubiProviderIDs.singleKey },
                   "不在数据源页重复暴露开关")
    }
])
