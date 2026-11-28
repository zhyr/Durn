import Foundation
import DurnCore
import DurnPlugins
import DurnProtocol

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
            let resolved = DurnWubiSingleKeyTable.resolve(String(key))
            try expect(resolved != nil, "键 \(key) 必须有一级简码")
            try expectEqual(resolved?.character.count, 1, "简码必须是单字")
            try expect(resolved?.scheme == .wubi98, "单键解析必须落到 98")
        }
        try expect(DurnWubiSingleKeyTable.resolve("z") == nil, "z 没有一级简码")
    },

    TestCase(name: "provider_emits_only_for_single_letter_input") {
        let provider = DurnWubiSingleKeyProvider()
        let single = provider.match(MatchRequest(sessionID: "test", input: "f"))
        try expectEqual(single.count, 1)
        try expectEqual(single.first?.content.primary, "地")
        try expectEqual(single.first?.metadata.source, "wubi.98")
        try expect(single.first?.type == .word, "简码候选必须是词类型")
        try expect(provider.match(MatchRequest(sessionID: "test", input: "fg")).isEmpty,
                   "多字母串不属于单键简码")
        try expect(provider.match(MatchRequest(sessionID: "test", input: "1")).isEmpty,
                   "非字母键不参与")
        let upper = provider.match(MatchRequest(sessionID: "test", input: "G"))
        try expectEqual(upper.first?.content.primary, "一", "大写输入同样命中")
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
