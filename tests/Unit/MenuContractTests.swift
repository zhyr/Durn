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
    menu.items.first { $0.title == title }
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
    // 生产菜单项不带 target；点击由 IMK 转成 selector + 命令字典交给控制器。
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
                // 实机点击走标准 target/action；target 为空不会触发 doCommand，
                // 用户看到的就是「菜单点了没反应」。
                try expect((item.target as? DurnMenuActions) === DurnMenuActions.shared,
                           "「\(item.title)」 target 必须指向动作单例")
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

    TestCase(name: "external_settings_change_refreshes_menu_on_open") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let aiMenu = contractSubmenu("AI 优化", in: menu)
        let assistant = contractEntry("显示 AI 助手", in: aiMenu ?? NSMenu())
        try expectEqual(assistant?.state, .off)

        // 模拟另一个进程（--settings / defaults / 手工编辑 settings.json）改偏好。
        var external = iso.secondInstance().load()
        external.showAIAssistant = true
        iso.secondInstance().save(external)
        try expectEqual(assistant?.state, .off, "stale checkmark before the menu opens")
        DurnMenuActions.shared.menuNeedsUpdate(menu)
        try expectEqual(assistant?.state, .on,
                        "menuNeedsUpdate must re-read persisted settings")
    },

    TestCase(name: "toggle_actions_write_real_settings_and_refresh_state") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        let menu = DurnMenuActions.makeMenu(settings: iso.store.load(), version: "0.1.0")

        let aiMenu = contractSubmenu("AI 优化", in: menu)
        if let assistant = contractEntry("显示 AI 助手", in: aiMenu ?? NSMenu()),
           let column = contractEntry("默认显示第三列", in: aiMenu ?? NSMenu()) {
            click(assistant)
            let saved = iso.store.load()
            try expectEqual(saved.showAIAssistant, true)
            try expectEqual(saved.showAIOptimizationColumn, true, "assistant implies third column")
            try expectEqual(assistant.state, .on)
            try expectEqual(column.state, .on, "coupled toggle must refresh too")
        } else {
            try expect(false, "AI submenu missing")
        }

        let habitMenu = contractSubmenu("输入习惯", in: menu)
        if let mixed = contractEntry("中英混输自动识别", in: habitMenu ?? NSMenu()) {
            let before = iso.store.load().mixedInputEnabled
            click(mixed)
            try expectEqual(iso.store.load().mixedInputEnabled, !before)
            try expectEqual(mixed.state, before ? .off : .on)
        } else {
            try expect(false, "habit submenu missing")
        }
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
