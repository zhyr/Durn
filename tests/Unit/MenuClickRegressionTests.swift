import AppKit
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol

// 用户反馈顶部输入法菜单「点子菜单没反应」。本套件锁住真实修复：
// 父项不冒充可点入口、生产菜单统一走命令端点（K-042 契约）、非激活期不吞设置令牌、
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
    TestCase(name: "category_parents_expand_to_real_child_actions") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        // 一级分类父菜单只负责展开；真正的动作在第一层子项，点击不会退化为空容器。
        let parents: [(String, String, String)] = [
            ("AI 优化…", "偏好设置 → 候选与扩展", "openAIOptimizationSettings"),
            ("插件管理…", "偏好设置 → 插件", "openPlugins"),
            ("数据与个性化…", "偏好设置 → 数据管理", "openDataPersonalizationSettings")
        ]
        for (parent, firstChild, selector) in parents {
            guard let entry = menu.items.first(where: { $0.title == parent }) else {
                try expect(false, "\(parent) 必须是顶层父菜单")
                continue
            }
            try expect(entry.submenu != nil, "\(parent) 必须展开成二级菜单")
            guard let child = entry.submenu?.items.first(where: { $0.title == firstChild }) else {
                try expect(false, "\(parent) 缺少偏好设置入口 \(firstChild)")
                continue
            }
            try expect(child.action == NSSelectorFromString(selector),
                       "\(firstChild) 必须绑定真实动作 \(selector)")
        }
        try expect(!menu.items.contains { $0.title == "更多功能" },
                   "不应再有「更多功能」容器菜单")
        // 输入习惯仍是一级直达项。
        guard let habits = menu.items.first(where: { $0.title == "输入习惯…" }) else {
            try expect(false, "输入习惯… 必须留在第一层")
            return
        }
        try expect(habits.action == NSSelectorFromString("openInputHabitSettings"),
                   "输入习惯… 必须是一级直达动作")
    },

    TestCase(name: "production_imk_menu_uses_command_endpoint") {
        guard let controller = DurnInputController(server: nil, delegate: nil, client: nil),
              let menu = controller.menu() else {
            throw AssertionFailure(message: "无法构造真实 IMK 控制器与生产菜单", file: #filePath, line: #line)
        }
        let endpoint = DurnMenuCommandEndpoint.shared
        func verify(_ items: [NSMenuItem]) throws {
            for item in items {
                if let submenu = item.submenu {
                    try verify(submenu.items)
                } else if item.isEnabled, let action = item.action {
                    // K-042 实测契约：生产菜单项 target 必须是命令端点单例，
                    // 实机（含子菜单）点击才会被系统投递并产生事件日志；
                    // 传 IMKInputController 会让子菜单点击静默失效（曾被误改，本用例锁住回归）。
                    try expect((item.target as? DurnMenuCommandEndpoint) === endpoint,
                               "生产菜单「\(item.title)」必须投递到命令端点")
                    try expect(endpoint.responds(to: action),
                               "端点必须声明响应 \(action)")
                    try expect((endpoint.forwardingTarget(for: action) as? DurnMenuActions) === DurnMenuActions.shared,
                               "端点必须把 \(action) 转发到唯一动作真源")
                }
            }
        }
        try verify(menu.items)
    },

    TestCase(name: "in_process_diagnostic_endpoint_forwards_to_action_source") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let endpoint = DurnMenuCommandEndpoint.shared
        for item in menu.items where !item.isSeparatorItem && item.submenu == nil && item.isEnabled {
            try expect((item.target as? DurnMenuCommandEndpoint) === endpoint,
                       "进程内诊断项「\(item.title)」必须使用显式诊断端点")
        }
        try expect(endpoint.responds(to: NSSelectorFromString("openSettings")),
                   "诊断端点必须声明响应动作")
        let forward = endpoint.forwardingTarget(for: NSSelectorFromString("openSettings"))
        try expect((forward as? DurnMenuActions) === DurnMenuActions.shared,
                   "诊断端点必须把动作交给唯一动作真源")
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

    TestCase(name: "menu_delivery_reaches_action_exactly_once") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        guard let reload = find("重新载入用户数据", in: menu.items),
              let action = reload.action else {
            throw AssertionFailure(message: "找不到用于投递验证的「重新载入用户数据」",
                                   file: #filePath, line: #line)
        }
        try expect((reload.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                   "菜单项必须投递到生产同一个命令端点")
        var fired = 0
        let token = NotificationCenter.default.addObserver(
            forName: Notification.Name("com.durn.menu.reloadData"), object: nil, queue: nil) { _ in
            fired += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let sent = DurnIMKMenuCommandRouter.handle(
            action, info: [kIMKCommandMenuItemName: reload])
        try expect(sent, "菜单动作必须送达")
        try expectEqual(fired, 1, "一次菜单点击只能触发一次动作，不能被双通道重复投递")
    }
])
