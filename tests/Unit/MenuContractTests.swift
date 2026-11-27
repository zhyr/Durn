import AppKit
import Foundation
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
    guard let action = item.action, let target = item.target as? NSObject else { return }
    _ = target.perform(action, with: item)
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
                if let action = item.action, let target = item.target as? NSObject {
                    try expect(target.responds(to: action),
                               "「\(item.title)」 target does not implement its action")
                } else {
                    try expect(false, "「\(item.title)」 has no target")
                }
            } else {
                try expect(item.action == nil,
                           "disabled item 「\(item.title)」 must not pretend to be clickable")
            }
        }
        try expect(menu.delegate === DurnMenuActions.shared,
                   "menu must have a delegate to refresh state on every open")
    },

    TestCase(name: "clicking_page_size_7_persists_and_moves_the_checkmark") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        let menu = DurnMenuActions.makeMenu(settings: iso.store.load(), version: "0.1.0")
        guard let countMenu = contractSubmenu("每页候选数", in: menu),
              let seven = contractEntry("7 个", in: countMenu),
              let five = contractEntry("5 个", in: countMenu) else {
            try expect(false, "candidate count submenu missing")
            return
        }
        try expectEqual(seven.state, .off)
        click(seven)

        let persisted = iso.store.load()
        try expectEqual(persisted.pageSize, 7, "menu click must write pageSize=7")
        try expect(persisted.maxCandidates >= 7, "candidate pool must cover a full page")
        try expectEqual(seven.state, .on, "checkmark must move immediately")
        try expectEqual(five.state, .off, "old checkmark must clear immediately")
        // 另一个 store 实例（等价于另一个进程）也必须读到 7。
        try expectEqual(iso.secondInstance().load().pageSize, 7,
                        "settings must be visible across processes")
        // 生产会话配置跟着变，不是只写了个漂亮的偏好值。
        try expectEqual(SessionConfiguration.applying(persisted).pageSize, 7)
        // 文件真源可读、可诊断。
        let data = try Data(contentsOf: iso.fileURL)
        try expect(String(data: data, encoding: .utf8)?.contains("\"pageSize\":7") == true,
                   "settings.json must contain the real pageSize")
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
        let countMenu = contractSubmenu("每页候选数", in: menu)
        try expectEqual(contractEntry("5 个", in: countMenu ?? NSMenu())?.state, .on)

        // 模拟另一个进程（--settings / defaults / 手工编辑 settings.json）改偏好。
        var external = iso.secondInstance().load()
        external.pageSize = 9
        iso.secondInstance().save(external)
        try expectEqual(contractEntry("9 个", in: countMenu ?? NSMenu())?.state, .off,
                        "stale checkmark before the menu opens")
        DurnMenuActions.shared.menuNeedsUpdate(menu)
        try expectEqual(contractEntry("9 个", in: countMenu ?? NSMenu())?.state, .on,
                        "menuNeedsUpdate must re-read persisted settings")
        try expectEqual(contractEntry("5 个", in: countMenu ?? NSMenu())?.state, .off)
    },

    TestCase(name: "toggle_actions_write_real_settings_and_refresh_state") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        DurnMenuActions.setStoreForTesting(iso.store)
        let menu = DurnMenuActions.makeMenu(settings: iso.store.load(), version: "0.1.0")

        let aiMenu = contractSubmenu("AI 优化（第三列）", in: menu)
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

        let modeMenu = contractSubmenu("中 / 英文切换", in: menu)
        if let traditional = contractEntry("繁体中文", in: modeMenu ?? NSMenu()) {
            click(traditional)
            try expectEqual(iso.store.load().outputScript, .traditional)
            try expectEqual(traditional.state, .on)
            try expectEqual(contractEntry("简体中文", in: modeMenu ?? NSMenu())?.state, .off)
        } else {
            try expect(false, "mode submenu missing")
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

    TestCase(name: "settings_window_never_overwrites_a_menu_change") {
        let iso = IsolatedSettings()
        defer { iso.cleanup() }
        var value = DurnSettings.default
        value.pageSize = 7
        iso.store.save(value)

        // 模拟「窗口还显示旧的 5 个」，用户只点了一个外观开关。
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
