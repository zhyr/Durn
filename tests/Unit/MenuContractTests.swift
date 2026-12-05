import AppKit
import Foundation
import InputMethodKit
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

/// K-026「不要假实现」契约测试。
/// 与 MenuLayoutTests 的区别：这里**真的点菜单**、真的写盘、真的跑一遍会话，
/// 断言用户能看到的状态变化，而不只是检查构造出来的 NSMenuItem 长什么样。
private struct IsolatedSettings {
    let suite: String
    let fileURL: URL
    let store: DurnSettingsStore

    init() {
        suite = "com.durn.tests." + UUID().uuidString
        fileURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-settings-\(UUID().uuidString).json", isDirectory: false)
        store = DurnSettingsStore(suiteName: suite, fileURL: fileURL)
    }

    func secondInstance() -> DurnSettingsStore {
        DurnSettingsStore(suiteName: suite, fileURL: fileURL)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
}

private func contractSubmenu(_ title: String, in menu: NSMenu) -> NSMenu? {
    menu.items.first { $0.title == title }?.submenu
}

private func contractEntry(_ title: String, in menu: NSMenu) -> NSMenuItem? {
    for item in menu.items {
        if item.title == title { return item }
        if let sub = item.submenu, let found = contractEntry(title, in: sub) { return found }
    }
    return nil
}

private func leaves(_ menu: NSMenu) -> [NSMenuItem] {
    var result: [NSMenuItem] = []
    for item in menu.items where !item.isSeparatorItem {
        if let sub = item.submenu { result.append(contentsOf: leaves(sub)) } else { result.append(item) }
    }
    return result
}

private func allTitles(_ menu: NSMenu) -> [String] {
    var result: [String] = []
    for item in menu.items where !item.isSeparatorItem {
        result.append(item.title)
        if let sub = item.submenu { result.append(contentsOf: allTitles(sub)) }
    }
    return result
}

private func click(_ item: NSMenuItem) {
    guard let action = item.action else { return }
    // 统一走 IMK 命令路由；生产菜单项 target 为同一命令端点。
    _ = DurnIMKMenuCommandRouter.handle(action, info: [kIMKCommandMenuItemName: item])
}

/// 12 条固定候选，用来精确断言「每页 N 个」渲染出 N 行。
private final class ContractCandidatesEngine: InputEngine {
    let identifier = "test.contract"
    var isAvailable: Bool { true }
    var statusMessage: String { "contract fixture" }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        (1...12).prefix(limit).map { index in
            Candidate(
                candidateID: "cand_contract_\(index)",
                sessionID: request.sessionID,
                type: .text,
                content: CandidateContent(primary: "词\(index)", raw: request.input),
                metadata: CandidateMetadata(source: "test", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .prefix, trigger: request.input, score: 0.9),
                actions: [.insertTextDefault],
                ranking: CandidateRanking(priority: 50)
            )
        }
    }
}

let menuContractSuite = TestSuite(name: "MenuContract", cases: [
    TestCase(name: "menu_tree_has_no_duplicate_titles") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let titles = allTitles(menu)
        try expectEqual(Set(titles).count, titles.count,
                        "duplicate menu titles: \(titles.filter { t in titles.filter { $0 == t }.count > 1 })")
    },

    TestCase(name: "every_enabled_menu_item_has_a_real_action") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        for item in leaves(menu) {
            if item.isEnabled {
                try expect(item.action != nil, "enabled item 「\(item.title)」 has no action")
                // 本用例直接构造诊断菜单树（未传 target），应使用进程内端点；
                // 生产控制器菜单的 target 契约由 MenuClickRegression 锁定。
                try expect((item.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                           "「\(item.title)」 target 必须指向进程内诊断端点")
            } else {
                try expect(item.action == nil,
                           "disabled item 「\(item.title)」 must not pretend to be clickable")
            }
        }
        try expect(menu.delegate === DurnMenuActions.shared,
                   "menu must have a delegate to refresh state on every open")
    },

    TestCase(name: "preferences_only_settings_are_not_repeated_in_the_menu") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        for title in ["中 / 英文切换", "每页候选数", "外观"] {
            try expect(contractSubmenu(title, in: menu) == nil,
                       "「\(title)」只能在偏好设置里配置，菜单不得重复暴露")
        }
        try expect(contractEntry("偏好设置…", in: menu) != nil, "偏好设置入口必须保留")
    },

    TestCase(name: "page_size_really_changes_the_number_of_visible_rows") {
        for size in [5, 7, 9] {
            var settings = DurnSettings.default
            settings.pageSize = size
            settings.pagingEnabled = true
            settings.maxCandidates = max(settings.maxCandidates, size)
            let session = InputSession(
                configuration: SessionConfiguration.applying(settings),
                chineseEngine: ContractCandidatesEngine()
            )
            let output = session.handle(KeyInput(key: "a"))
            try expectEqual(output.candidates.count, size,
                            "pageSize \(size) must render \(size) rows")
            try expectEqual(output.totalCandidateCount, 12,
                            "candidate pool must stay intact when page size changes")
        }
    },

    TestCase(name: "menu_refresh_keeps_sectioned_tree_and_delegate") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        defer { DurnMenuActions.setStoreForTesting(DurnSettingsStore()) }
        let menu = DurnMenuActions.makeMenu(settings: iso.store.load(), version: "0.1.0")
        try expect(menu.delegate === DurnMenuActions.shared,
                   "menuNeedsUpdate 必须挂在真实动作单例上")
        // 外部改偏好后重新弹出菜单：分类父菜单必须保持，不能退回平铺。
        var external = iso.secondInstance().load()
        external.pageSize = 8
        iso.secondInstance().save(external)
        DurnMenuActions.shared.menuNeedsUpdate(menu)
        for parent in ["AI 优化…", "插件管理…", "数据与个性化…", "关于启椟 Durn"] {
            try expect(contractSubmenu(parent, in: menu) != nil,
                       "刷新后「\(parent)」子菜单不能丢")
        }
        try expect(contractEntry("偏好设置…", in: menu) != nil, "刷新后入口不能丢")
    },

    TestCase(name: "configuration_toggles_are_only_in_preferences") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        defer { DurnMenuActions.setStoreForTesting(DurnSettingsStore()) }
        let menu = DurnMenuActions.makeMenu(settings: iso.store.load(), version: "0.1.0")

        // 配置开关不再进菜单：点菜单项只做导航或打开独立窗口。
        for title in ["显示 AI 助手", "默认显示第三列", "中英混输自动识别",
                      "拼音习惯纠错", "Shift+字母直接输入大写字母", "连续输入自动组词"] {
            try expect(contractEntry(title, in: menu) == nil, "「\(title)」只能在偏好设置里")
        }
        // 输入习惯的配置入口必须直达偏好设置，而不是再放一堆开关。
        guard let habits = contractEntry("输入习惯…", in: menu) else {
            try expect(false, "缺少输入习惯配置入口")
            return
        }
        try expect(habits.action == NSSelectorFromString("openInputHabitSettings:"),
                   "输入习惯… 必须打开偏好设置对应页")
        try expect(habits.submenu == nil, "配置入口不能退化成子菜单容器")
    },

    TestCase(name: "change_token_tracks_out_of_band_edits") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        var value = DurnSettings.default
        value.pageSize = 7
        iso.store.save(value)
        let token = iso.store.changeToken()
        try expect(token.hasPrefix("f:"), "production store must use the file token")

        var edited = iso.secondInstance().load()
        edited.aiAssistantPrompt = String(repeating: "改", count: 300)
        edited.pageSize = 8
        iso.secondInstance().save(edited)
        try expect(iso.store.changeToken() != token,
                   "controller polling must detect an out-of-band settings change")
        try expectEqual(iso.store.load().pageSize, 8)
    },

    TestCase(name: "settings_window_never_overwrites_a_concurrent_page_size_change") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        var value = DurnSettings.default
        value.pageSize = 7
        iso.store.save(value)

        // 模拟「窗口还显示旧的 5 个」，用户只动了另一个控件。
        let stalePopup = NSControl(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let themeControl = NSControl(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let writers: [(NSControl, (inout DurnSettings) -> Void)] = [
            (stalePopup, { $0.pageSize = 5 }),
            (themeControl, { $0.appearanceMode = .dark })
        ]
        let merged = DurnSettingsWindowController.mergedSettings(
            from: iso.store, sender: themeControl, writers: writers)
        try expectEqual(merged.pageSize, 7,
                        "editing an unrelated control must not revert the menu's pageSize=7")
        try expectEqual(merged.appearanceMode, .dark)

        // 真正操作「每页候选数」下拉框时仍然必须生效。
        let changed = DurnSettingsWindowController.mergedSettings(
            from: iso.store, sender: stalePopup, writers: writers)
        try expectEqual(changed.pageSize, 5)
    }
])
