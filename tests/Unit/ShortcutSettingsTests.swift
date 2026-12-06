import AppKit
import DurnInputService
import DurnProtocol
import Foundation

private func shortcutSnapshot(_ keyCode: UInt16,
                              _ mods: KeyEventModifiers) -> DurnKeyEventSnapshot {
    DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                         charactersIgnoringModifiers: nil, modifiers: mods)
}

let shortcutSettingsSuite = TestSuite(name: "ShortcutSettings", cases: [
    TestCase(name: "shortcut_overrides_and_clears_persist_in_settings_json") {
        let suite = "com.durn.tests.shortcuts." + UUID().uuidString
        let store = DurnSettingsStore(suiteName: suite)
        var value = DurnSettings.default
        value.shortcutBindings["hotkey.screenshot"] = DurnShortcutBinding(
            keyCode: 12, modifierBits: KeyEventModifiers.option.rawValue)
        value.clearedShortcuts = ["function.sync"]
        try expect(store.save(value), "快捷键设置必须真实写盘")
        let loaded = store.load()
        try expectEqual(loaded.shortcutBindings["hotkey.screenshot"],
                        DurnShortcutBinding(keyCode: 12,
                                            modifierBits: KeyEventModifiers.option.rawValue))
        try expect(loaded.clearedShortcuts.contains("function.sync"),
                   "显式清除必须持久化，不能回落到默认键")
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    },

    TestCase(name: "default_bindings_still_resolve_when_no_override_exists") {
        try expectEqual(DurnFunctionShortcutCatalog.resolve(
            shortcutSnapshot(16, [.control, .option])), .sync)
        try expectEqual(DurnHotKeyCatalog.resolve(
            shortcutSnapshot(18, .control), bindings: .default), .screenshot)
    },

    TestCase(name: "recorded_function_and_hotkey_bindings_take_effect") {
        var settings = DurnSettings.default
        settings.shortcutBindings["function.sync"] = DurnShortcutBinding(
            keyCode: 12, modifierBits: KeyEventModifiers.control.rawValue)
        try expectEqual(DurnFunctionShortcutCatalog.resolve(
            shortcutSnapshot(12, .control), settings: settings), .sync)
        try expectEqual(DurnFunctionShortcutCatalog.resolve(
            shortcutSnapshot(16, [.control, .option]), settings: settings), nil,
            "旧默认键必须立刻失效，不能残留第二套绑定")

        settings.shortcutBindings["hotkey.screenshot"] = DurnShortcutBinding(
            keyCode: 13, modifierBits: KeyEventModifiers.option.rawValue)
        try expectEqual(DurnHotKeyCatalog.resolve(
            shortcutSnapshot(13, .option), bindings: settings), .screenshot)
        try expectEqual(DurnHotKeyCatalog.resolve(
            shortcutSnapshot(18, .control), bindings: settings), nil)
    },

    TestCase(name: "cleared_bindings_really_stop_matching") {
        var settings = DurnSettings.default
        settings.clearedShortcuts = ["function.sync", "hotkey.screenshot"]
        try expectEqual(DurnFunctionShortcutCatalog.resolve(
            shortcutSnapshot(16, [.control, .option]), settings: settings), nil)
        try expectEqual(DurnHotKeyCatalog.resolve(
            shortcutSnapshot(18, .control), bindings: settings), nil)
        try expectEqual(DurnHotKeyCatalog.optionalBinding(.screenshot, settings: settings), nil,
                        "清除后 Carbon 注册必须拿不到绑定")
    },

    TestCase(name: "plugin_shortcuts_are_unset_by_default_and_resolve_after_recording") {
        let item = DurnShortcutCatalog.item(id: "plugin.aiAssistant")
        try expect(item != nil, "插件项必须出现在统一目录里")
        guard let item else { return }
        try expectEqual(item.defaultBinding, nil)
        let snapshot = shortcutSnapshot(11, [.control, .option, .shift])
        try expect(DurnShortcutCatalog.resolvePluginShortcut(
            snapshot, settings: .default)?.id == nil, "默认不应占用插件快捷键")
        var settings = DurnSettings.default
        settings.shortcutBindings[item.id] = DurnShortcutBinding(
            keyCode: 11,
            modifierBits: KeyEventModifiers([.control, .option, .shift]).rawValue)
        try expectEqual(DurnShortcutCatalog.resolvePluginShortcut(
            snapshot, settings: settings)?.id, item.id)
    },

    TestCase(name: "selection_word_shortcut_supports_record_clear_restore_and_conflict") {
        let itemID = "hotkey.composeSelectionWord"
        let snapshot = shortcutSnapshot(24, [.control, .shift])
        try expectEqual(DurnHotKeyCatalog.resolve(snapshot, bindings: .default),
                        .composeSelectionWord, "默认 Shift+Ctrl+= 必须生效")

        var recorded = DurnSettings.default
        recorded.shortcutBindings[itemID] = DurnShortcutBinding(
            keyCode: 23, modifierBits: KeyEventModifiers.control.union(.option).rawValue)
        try expectEqual(DurnHotKeyCatalog.resolve(
            shortcutSnapshot(23, [.control, .option]), bindings: recorded),
            .composeSelectionWord, "录制后的新组合必须接管")
        try expectEqual(DurnHotKeyCatalog.resolve(snapshot, bindings: recorded), nil,
                        "旧默认组合必须立即失效")

        var cleared = DurnSettings.default
        cleared.clearedShortcuts.insert(itemID)
        try expectEqual(DurnHotKeyCatalog.resolve(snapshot, bindings: cleared), nil,
                        "清除后默认组合也不再生效")
        try expectEqual(DurnHotKeyCatalog.optionalBinding(.composeSelectionWord,
                                                         settings: cleared), nil,
                        "清除后 Carbon 注册必须拿不到绑定")

        try expectEqual(DurnHotKeyCatalog.resolve(snapshot, bindings: .default),
                        .composeSelectionWord, "恢复默认后必须重新生效")

        let conflict = DurnShortcutCatalog.conflictingItem(
            for: DurnShortcutBinding(keyCode: 24,
                                     modifierBits: KeyEventModifiers.control.union(.shift).rawValue),
            excluding: "plugin.aiAssistant", settings: .default)
        try expectEqual(conflict?.id, itemID, "录制同一组合必须提示与选中组词冲突")
    },

    TestCase(name: "conflict_detection_names_the_other_owner") {
        let binding = DurnShortcutBinding(keyCode: 18,
                                          modifierBits: KeyEventModifiers.control.rawValue)
        let conflict = DurnShortcutCatalog.conflictingItem(
            for: binding, excluding: "plugin.aiAssistant", settings: .default)
        try expectEqual(conflict?.id, "hotkey.screenshot",
                        "录制 Ctrl+1 必须提示已被截图占用")
        try expect(DurnShortcutCatalog.conflictingItem(
            for: binding, excluding: "hotkey.screenshot", settings: .default)?.id == nil,
            "排除自身后不应再报告冲突")
    },

    TestCase(name: "menu_key_equivalents_follow_recorded_and_cleared_bindings") {
        func flattened(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item -> [NSMenuItem] in
                if let sub = item.submenu { return [item] + flattened(sub) }
                return [item]
            }
        }
        var settings = DurnSettings.default
        settings.shortcutBindings["function.sync"] = DurnShortcutBinding(
            keyCode: 12,
            modifierBits: KeyEventModifiers.control.union(.shift).rawValue)
        settings.shortcutBindings["hotkey.screenshot"] = DurnShortcutBinding(
            keyCode: 13, modifierBits: KeyEventModifiers.option.rawValue)
        let menu = DurnMenuActions.makeMenu(settings: settings)
        let items = flattened(menu)
        let sync = items.first { $0.title == "设备与同步…" }
        try expectEqual(sync?.keyEquivalent, "q")
        try expectEqual(sync?.keyEquivalentModifierMask, [.control, .shift])
        let shot = items.first { $0.title == "截图" }
        try expectEqual(shot?.keyEquivalent, "w")
        try expectEqual(shot?.keyEquivalentModifierMask, [.option])

        settings.clearedShortcuts = ["function.sync", "hotkey.screenshot"]
        let cleared = flattened(DurnMenuActions.makeMenu(settings: settings))
        try expectEqual(cleared.first { $0.title == "设备与同步…" }?.keyEquivalent, "")
        try expectEqual(cleared.first { $0.title == "截图" }?.keyEquivalent, "")
    },

    TestCase(name: "labels_and_caps_lock_normalization_are_stable") {
        try expectEqual(DurnShortcutFormatter.label(for: DurnShortcutBinding(
            keyCode: 0, modifierBits: KeyEventModifiers.control.rawValue)), "Ctrl+A")
        try expectEqual(DurnShortcutFormatter.label(for: DurnShortcutBinding(
            keyCode: 1, modifierBits: KeyEventModifiers.control.union(.command).rawValue)),
            "Ctrl+Command+S")
        let withCaps = KeyEventModifiers(
            rawValue: KeyEventModifiers.control.rawValue
                | KeyEventModifiers.capsLock.rawValue)
        try expect(DurnShortcutFormatter.matches(
            DurnShortcutBinding(keyCode: 18, modifierBits: KeyEventModifiers.control.rawValue),
            shortcutSnapshot(18, withCaps)),
            "Caps Lock 亮灯不能让已录制快捷键失效")
    }
])
