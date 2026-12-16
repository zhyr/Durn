import AppKit
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnPlugins
import DurnProtocol

// 用户反馈顶部输入法菜单「点子菜单没反应」。本套件锁住真实修复：
// 系统输入菜单只保留单层精简入口；完整分组由自有 NSMenu 在进程内弹出；
// 非激活期不吞设置令牌；歧义 selector 不猜 payload；同一次点击双投递只执行一次。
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
        // 自有 NSMenu（进程内）保留完整分组；系统输入菜单不再使用这棵树。
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0",
                                            scope: .functionPanel)
        // 一级分类父菜单只负责展开；真正的动作在第一层子项，点击不会退化为空容器。
        let parents: [(String, String, String)] = [
            ("智能优化…", "偏好设置 → 智能与个性化", "openAIOptimizationSettings:"),
            ("插件管理…", "偏好设置 → 插件", "openPlugins:"),
            ("数据与个性化…", "偏好设置 → 数据管理", "openDataPersonalizationSettings:")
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
        try expect(habits.action == NSSelectorFromString("openInputHabitSettings:"),
                   "输入习惯… 必须是一级直达动作")
    },

    TestCase(name: "system_input_menu_is_compact_and_single_level") {
        guard let controller = DurnInputController(server: nil, delegate: nil, client: nil),
              let menu = controller.menu() else {
            throw AssertionFailure(message: "无法构造系统输入菜单", file: #filePath, line: #line)
        }
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        // 一级项就是各分组的正式入口，不再有「功能菜单…」这类山寨转发项。
        // 「语音输入」是「插件」分组唯一的一级直达项：嵌套子菜单的点击不会被
        // TextInputMenuAgent 可靠回投，所以它只能与「插件」相邻地留在这一层。
        try expectEqual(titles, ["偏好设置…", "智能与个性化", "插件", "语音输入", "数据",
                                 "关于启椟 Durn"],
                        "系统输入菜单必须精简为一级分组入口 + 语音输入直达项")
        try expect(menu.items.allSatisfy { $0.submenu == nil },
                   "系统输入菜单不能依赖子菜单：TextInputMenuAgent 不会回投二级项")
        try expect(!titles.contains("功能菜单…"), "不应再有「功能菜单…」转发项")
        // 每个一级项必须绑定偏好设置的对应 tab 导航动作：点击直接打开偏好设置窗口
        // 并定位到该 tab（智能与个性化→智能与个性化、插件→插件、数据→数据管理、关于→关于）。
        let sectionActions: [(String, String)] = [
            ("偏好设置…", "openSettings:"),
            ("智能与个性化", "openAIOptimizationSettings:"),
            ("插件", "openPlugins:"),
            ("数据", "openDataPersonalizationSettings:"),
            ("关于启椟 Durn", "showAbout:"),
        ]
        for (title, selector) in sectionActions {
            guard let item = menu.items.first(where: { $0.title == title }) else {
                throw AssertionFailure(message: "缺少一级入口 \(title)", file: #filePath, line: #line)
            }
            try expect(item.action == NSSelectorFromString(selector),
                       "\(title) 必须绑定 \(selector)")
            try expect((item.target as? DurnInputController) === controller,
                       "\(title) 必须以控制器为 target")
            try expect(class_getInstanceMethod(DurnInputController.self,
                                               NSSelectorFromString(selector)) != nil,
                       "控制器必须原生实现 \(selector)，系统投递才找得到")
        }
    },

    TestCase(name: "production_imk_menu_targets_input_controller") {
        guard let controller = DurnInputController(server: nil, delegate: nil, client: nil),
              let menu = controller.menu() else {
            throw AssertionFailure(message: "无法构造真实 IMK 控制器与生产菜单", file: #filePath, line: #line)
        }
        func verify(_ items: [NSMenuItem]) throws {
            for item in items {
                if let submenu = item.submenu {
                    try verify(submenu.items)
                } else if item.isEnabled, let action = item.action {
                    // 系统跨进程托管输入法菜单时，二级子菜单命令只会回投给当前
                    // IMKInputController；生产菜单 target 必须是控制器本身。
                    // 指向独立端点时进程内 sendAction 仍通过，但实机子菜单会被静默丢弃。
                    try expect((item.target as? DurnInputController) === controller,
                               "生产菜单「\(item.title)」必须以控制器为 target")
                    try expect(NSStringFromSelector(action).hasSuffix(":"),
                               "生产菜单「\(item.title)」selector 必须符合 IMK -(void)action:(id)sender 规范: \(action)")
                    try expect(class_getInstanceMethod(DurnInputController.self, action) != nil,
                               "DurnInputController 必须原生实现菜单方法 \(action)，不能只靠 forwardingTarget")
                    try expect(controller.responds(to: action),
                               "控制器必须声明响应 \(action)")
                    try expect((controller.forwardingTarget(for: action) as? DurnMenuActions) === DurnMenuActions.shared,
                               "控制器必须把 \(action) 转发到唯一动作真源")
                }
            }
        }
        try verify(menu.items)
    },

    TestCase(name: "voice_input_entry_shares_shortcut_action_and_never_goes_silent") {
        // 回归：用户要求系统输入法菜单「插件」分区能直接唤起语音输入。
        // 嵌套子菜单的点击不会被 TextInputMenuAgent 可靠回投，所以入口必须是与
        // 「插件」相邻的一级项，且动作与 Ctrl+Option+V 完全同源。
        let (store, root) = regressionTempStore("voice-entry")
        defer {
            DurnMenuActions.setStoreForTesting(DurnSettingsStore())
            try? FileManager.default.removeItem(atPath: root)
        }
        // 模拟旧偏好把语音输入记成关闭：入口不能因此变成「点了没反应」的死项。
        var disabled = store.load()
        disabled.roadmapFeatures["voiceInput"] = false
        store.save(disabled)
        DurnMenuActions.setStoreForTesting(store)

        guard let controller = DurnInputController(server: nil, delegate: nil, client: nil),
              let menu = controller.menu() else {
            throw AssertionFailure(message: "无法构造系统输入菜单", file: #filePath, line: #line)
        }
        guard let item = menu.items.first(where: { $0.title == "语音输入" }) else {
            throw AssertionFailure(message: "系统输入菜单缺少「语音输入」入口",
                                   file: #filePath, line: #line)
        }
        // 一级 + 无子菜单：这是宿主唯一可靠回投的形态。
        try expect(item.submenu == nil, "语音输入必须是单层一级项，不能挂嵌套子菜单")
        try expect(item.isEnabled, "插件未启用时入口也必须可点，点击会启用并给出反馈")
        // 与快捷键同一动作真源，不另起一套实现。
        try expect(item.action == DurnFunctionShortcutID.voice.selector,
                   "语音输入必须与快捷键共用同一个动作")
        try expect((item.target as? DurnInputController) === controller,
                   "语音输入必须以控制器为 target，系统投递才回得来")
        // 菜单右侧键位与快捷键真源同源（用户清空绑定则不再显示键位）。
        let binding = DurnFunctionShortcutCatalog.binding(for: .voice, settings: DurnSettingsStore().load())
        try expectEqual(item.keyEquivalent,
                        binding.flatMap(DurnShortcutFormatter.menuKeyEquivalent) ?? "",
                        "菜单右侧必须显示语音输入的真实键位")

        var toggles = 0
        let token = NotificationCenter.default.addObserver(
            forName: DurnVoiceInputActions.toggleNotification, object: nil, queue: nil) { _ in
            toggles += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        DurnVoiceInputSession.shared.exitVoiceMode()
        // 先放一条基线提示：上一个用例也可能留下同名提示，直接比较「点前/点后」
        // 会因文案相同而恒真或恒假，这里用一条可区分的基线保证断言有效。
        DurnNoticeCenter.shared.show(DurnNotice(kind: .info, title: "菜单回归基线提示",
                                                source: "menu-regression"))
        let noticeBefore = DurnNoticeCenter.shared.lastNotice

        let sent = DurnIMKMenuCommandRouter.handle(
            item.action, info: [kIMKCommandMenuItemName: item])
        try expect(sent, "语音输入菜单动作必须送达")
        try expectEqual(toggles, 1, "一次点击只能触发一次语音输入切换")
        // 未启用状态下点击必须真的启用插件，而不是静默返回。
        try expect(DurnPluginRegistry(store: store).isEnabled("voiceInput"),
                   "点击语音输入必须真实启用该插件")
        // 没有活动输入上下文时必须有可见提示，绝不能点了既没反应也不报错。
        try expect(!DurnVoiceInputSession.shared.isActive, "测试前提：没有活动输入上下文")
        try expect(DurnNoticeCenter.shared.lastNotice != noticeBefore,
                   "没有输入上下文时必须给出提示")
        try expectEqual(DurnNoticeCenter.shared.lastNotice?.title, "没有可以听写的输入框")
        try expect(DurnNoticeCenter.shared.lastNotice?.kind == .warning,
                   "没有输入上下文时的提示必须是警示级别")
    },

    TestCase(name: "in_process_diagnostic_endpoint_forwards_to_action_source") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0",
                                            scope: .functionPanel)
        let endpoint = DurnMenuCommandEndpoint.shared
        for item in menu.items where !item.isSeparatorItem && item.submenu == nil && item.isEnabled {
            try expect((item.target as? DurnMenuCommandEndpoint) === endpoint,
                       "进程内诊断项「\(item.title)」必须使用显式诊断端点")
        }
        try expect(endpoint.responds(to: NSSelectorFromString("openSettings:")),
                   "诊断端点必须声明响应动作")
        let forward = endpoint.forwardingTarget(for: NSSelectorFromString("openSettings:"))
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
            for: NSSelectorFromString("openSettings:"))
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
    },

    TestCase(name: "payload_required_action_rejected_without_item") {
        // 与 payload-free 白名单相对：setCandidateCount 依赖 representedObject，且多个
        // 候选数选项共用同一 selector，系统不带 NSMenuItem 时反查歧义 → 必须拒绝，
        // 证明分组动作的 payload-free 放行没有误伤这些真正需要 payload 的动作。
        let sent = DurnIMKMenuCommandRouter.handle(NSSelectorFromString("setCandidateCount:"), info: [:])
        try expect(!sent, "依赖 payload 的动作在系统无 item 且歧义时必须拒绝（白名单不得误伤）")
    }
])
