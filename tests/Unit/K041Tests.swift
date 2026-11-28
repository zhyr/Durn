import AppKit
import Foundation
import DurnInputService
import DurnProtocol

// K-041 回归：菜单两级结构、功能直达快捷键、以及 accessory 进程窗口呈现。
// 真执行菜单 action / 真窗口截图由 --diagnose-menu-actions 门禁覆盖，这里只做
// 纯逻辑与真实 NSWindow 属性断言，不在单测进程里弹窗。

private func k041Submenu(_ title: String, in menu: NSMenu) -> NSMenu? {
    menu.items.first { $0.title == title }?.submenu
}

private func k041AllItems(_ menu: NSMenu) -> [NSMenuItem] {
    var result: [NSMenuItem] = []
    for item in menu.items where !item.isSeparatorItem {
        result.append(item)
        if let sub = item.submenu { result.append(contentsOf: k041AllItems(sub)) }
    }
    return result
}

let k041Suite = TestSuite(name: "K041", cases: [
    TestCase(name: "all_features_move_under_two_parent_menus") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let plugin = k041Submenu("插件管理…", in: menu)
        let data = k041Submenu("数据与个性化", in: menu)
        try expect(plugin != nil, "插件管理… 必须是父菜单")
        try expect(data != nil, "数据与个性化 必须是父菜单")
        let pluginTitles = (plugin?.items ?? []).map(\.title)
        let dataTitles = (data?.items ?? []).map(\.title)
        for id in DurnFunctionShortcutCatalog.all where id.group == .plugins {
            try expect(pluginTitles.contains(id.title), "插件子菜单缺少 \(id.title)")
        }
        for id in DurnFunctionShortcutCatalog.all where id.group == .data {
            try expect(dataTitles.contains(id.title), "数据子菜单缺少 \(id.title)")
        }
        try expect(dataTitles.contains("恢复默认设置…"), "恢复默认设置… 必须留在数据子菜单")
        // 顶层不再平铺这些功能；每个入口整棵树里只出现一次。
        for id in DurnFunctionShortcutCatalog.all {
            try expect(!menu.items.contains { $0.title == id.title },
                       "\(id.title) 不能再平铺在顶层")
            var seen = 0
            for item in k041AllItems(menu) where item.title == id.title { seen += 1 }
            try expectEqual(seen, 1, "\(id.title) 在菜单树里只能出现一次")
        }
    },

    TestCase(name: "every_function_shortcut_resolves_and_matches_its_menu_item") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let items = k041AllItems(menu)
        try expectEqual(DurnFunctionShortcutCatalog.all.count, 17, "应有 17 条功能直达快捷键")
        for id in DurnFunctionShortcutCatalog.all {
            let snapshot = DurnFunctionShortcutCatalog.snapshot(for: id)
            try expectEqual(DurnFunctionShortcutCatalog.resolve(snapshot), id,
                           "\(id.label) 必须解析到 \(id.rawValue)")
            var caps = snapshot
            caps.modifiers.insert(.capsLock)
            try expectEqual(DurnFunctionShortcutCatalog.resolve(caps), id,
                           "Caps Lock 亮灯不能让 \(id.label) 失效")
            var shift = snapshot
            shift.modifiers.insert(.shift)
            try expect(DurnFunctionShortcutCatalog.resolve(shift) == nil,
                       "多按 Shift 必须拒绝 \(id.label)")
            var command = snapshot
            command.modifiers.insert(.command)
            try expect(DurnFunctionShortcutCatalog.resolve(command) == nil,
                       "多按 Command 必须拒绝 \(id.label)")
            guard let item = items.first(where: { $0.title == id.title }) else {
                try expect(false, "菜单树里找不到 \(id.title)")
                return
            }
            try expect(item.isEnabled, "\(id.title) 必须是可点击项")
            try expectEqual(item.action, id.selector, "\(id.title) 的 action 必须与快捷键同源")
            try expectEqual(item.keyEquivalent, id.character, "\(id.title) 右侧快捷键字符")
            try expect(item.keyEquivalentModifierMask.intersection([.control, .option])
                       == [.control, .option],
                       "\(id.title) 右侧必须显示 Ctrl+Option")
        }
    },

    TestCase(name: "function_shortcuts_never_shadow_k039_action_hotkeys") {
        for id in DurnHotKeyCatalog.all {
            let binding = DurnHotKeyCatalog.binding(id)
            let snapshot = DurnKeyEventSnapshot(keyCode: binding.keyCode,
                                                characters: nil,
                                                charactersIgnoringModifiers: nil,
                                                modifiers: binding.modifiers)
            try expect(DurnFunctionShortcutCatalog.resolve(snapshot) == nil,
                       "\(binding.label) 不能被功能直达快捷键截走")
        }
        let optionS = DurnFunctionShortcutCatalog.snapshot(for: .capture)
        try expectEqual(DurnFunctionShortcutCatalog.resolve(optionS), .capture,
                        "Ctrl+Option+S 必须打开截图 / 翻译 / 录屏")
        try expect(DurnHotKeyCatalog.resolve(optionS) == nil,
                   "功能快捷键不该命中 K-039 四个动作热键")
    },

    TestCase(name: "settings_windows_and_shift_hint_use_screen_center") {
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 855)
        let origin = DurnWindowPresentation.centeredOrigin(
            for: NSSize(width: 720, height: 560), in: visible)
        try expectEqual(origin.x, 360)
        try expectEqual(origin.y, 172.5)
        try expectEqual(DurnInputHintPanel.visibleDuration, 3,
                        "Shift 全/半角提示必须 3 秒后自动消失")
        let hint = DurnInputHintPanel()
        hint.show("全角符号")
        try expect(hint.isVisible, "提示面板必须真实显示")
        if let screen = NSScreen.main?.visibleFrame {
            let expected = DurnWindowPresentation.centeredOrigin(for: hint.frame.size, in: screen)
            try expectEqual(hint.frame.origin.x, expected.x)
            try expectEqual(hint.frame.origin.y, expected.y)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(DurnInputHintPanel.visibleDuration + 0.15))
        try expect(!hint.isVisible, "提示必须在 3 秒后自动隐藏，而不是常驻")
    },

    TestCase(name: "window_presentation_really_disables_hides_on_deactivate") {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        // 显式还原真 bug 的前提：accessory 进程里默认 true 会让窗口被 WindowServer 隐藏。
        window.hidesOnDeactivate = true
        DurnWindowPresentation.prepare(window)
        try expectEqual(window.hidesOnDeactivate, false,
                        "prepare 必须关掉 hidesOnDeactivate，否则实机点开会被隐藏")
        try expect(window.collectionBehavior.contains(.canJoinAllSpaces),
                   "功能窗口必须允许跨 Space 显示")
        try expectEqual(window.isReleasedWhenClosed, false,
                        "单例窗口不能关闭时释放，否则第二次点击会崩")
    }
])
