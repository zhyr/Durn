import AppKit
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol

// P0-1 / P0-2 / P1-1 / P1-2 / P1-3 回归：
// 用户反馈顶部输入法菜单「点子菜单没反应」。本套件锁住五个真实修复：
// 父项不冒充可点入口、生产/诊断共用命令端点、非激活期不吞设置令牌、
// 歧义 selector 不猜 payload、同一次点击双投递只执行一次。
private func regressionTempStore(_ tag: String) -> (DurnSettingsStore, String) {
    let root = NSTemporaryDirectory() + "durn-menu-click-\(tag)-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    let store = DurnSettingsStore(
        suiteName: "com.durn.tests.menuclick.\(UUID().uuidString)",
        fileURL: URL(fileURLWithPath: root + "/settings.json"))
    return (store, root)
}

let menuClickRegressionSuite = TestSuite(name: "MenuClickRegression", cases: [
    TestCase(name: "parent_entries_are_direct_actions_not_containers") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let expected: [(String, String)] = [
            ("输入习惯…", "openInputHabitSettings"),
            ("AI 优化…", "openAIOptimizationSettings"),
            ("插件管理…", "openPlugins"),
            ("数据与个性化…", "openDataPersonalizationSettings")
        ]
        for (title, selector) in expected {
            guard let item = menu.items.first(where: { $0.title == title }) else {
                try expect(false, "\(title) 必须是顶层入口")
                continue
            }
            try expect(item.submenu == nil, "\(title) 不能是只展开的子菜单")
            try expect(item.action == NSSelectorFromString(selector),
                       "\(title) 必须绑定真实动作 \(selector)")
        }
        try expect(menu.items.contains { $0.title == "更多功能" && $0.submenu != nil },
                   "开关与工具必须留在「更多功能」容器里")
    },

    TestCase(name: "production_and_diagnostics_share_one_command_endpoint") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let endpoint = DurnMenuCommandEndpoint.shared
        for item in menu.items where !item.isSeparatorItem && item.submenu == nil {
            try expect((item.target as? DurnMenuCommandEndpoint) === endpoint,
                       "「\(item.title)」必须使用生产同一个命令端点")
        }
        try expect(endpoint.responds(to: NSSelectorFromString("openSettings")),
                   "命令端点必须声明响应动作，否则 AppKit 会丢弃点击")
        let forward = endpoint.forwardingTarget(for: NSSelectorFromString("openSettings"))
        try expect((forward as? DurnMenuActions) === DurnMenuActions.shared,
                   "命令端点必须把动作交给唯一动作真源")
    },

    TestCase(name: "inactive_context_does_not_consume_settings_token") {
        try expect(DurnSettingsTokenPolicy.shouldConsume(
            token: "new", current: "old", isInputContextActive: true),
            "激活态必须消费新令牌并应用")
        try expect(!DurnSettingsTokenPolicy.shouldConsume(
            token: "new", current: "old", isInputContextActive: false),
            "非激活态不能吞掉令牌，否则激活后设置永不生效")
        try expect(!DurnSettingsTokenPolicy.shouldConsume(
            token: "old", current: "old", isInputContextActive: true),
            "令牌没变时不应重复 apply")
    },

    TestCase(name: "ambiguous_selector_never_guesses_first_fuzzy_rule") {
        let fuzzy = DurnIMKMenuCommandRouter.menuItem(
            for: NSSelectorFromString("toggleFuzzyRule:"))
        try expect(fuzzy == nil,
                   "多个模糊音共用 selector，缺 payload 时必须拒绝而不是错改第一组")
        let preferences = DurnIMKMenuCommandRouter.menuItem(
            for: NSSelectorFromString("openSettings"))
        try expect(preferences?.title == "偏好设置…",
                   "唯一 selector 仍可按菜单树精确反查")
    },

    TestCase(name: "duplicate_delivery_toggles_once") {
        let (store, root) = regressionTempStore("dedupe")
        defer { try? FileManager.default.removeItem(atPath: root) }
        DurnMenuActions.setStoreForTesting(store)
        defer { DurnMenuActions.setStoreForTesting(DurnSettingsStore()) }

        let menu = DurnMenuActions.makeMenu(settings: store.load())
        guard let item = menu.items
                .first(where: { $0.title == "更多功能" })?.submenu?.items
                .first(where: { $0.title == "声母 n/l 模糊" }),
              let action = item.action else {
            throw AssertionFailure(message: "找不到用于幂等验证的模糊音项",
                                   file: #filePath, line: #line)
        }
        let before = FuzzyPinyinRules.resolved(store.load().enabledFuzzyPinyinRules)
            .contains("initial-nl")
        for _ in 0..<2 {
            try expect(DurnIMKMenuCommandRouter.handle(
                action, info: [kIMKCommandMenuItemName: item]), "菜单动作必须送达")
        }
        let after = FuzzyPinyinRules.resolved(store.load().enabledFuzzyPinyinRules)
            .contains("initial-nl")
        try expectEqual(after, !before,
                        "同一点击双投递只能翻一次，不能被两条路径互相抵消")
    }
])
