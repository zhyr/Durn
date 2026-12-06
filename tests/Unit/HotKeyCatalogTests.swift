import Foundation
import AppKit
import DurnInputService
import DurnProtocol

// K-039 回归：四个快捷键必须逐字对齐需求文本，且严格匹配 / 开关 / 全局注册
// 全部由 DurnHotKeyCatalog 单一真源驱动。任何一处硬编码旧键都会在这里失败。

private func hkSnapshot(_ keyCode: UInt16, _ mods: KeyEventModifiers) -> DurnKeyEventSnapshot {
    DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                         charactersIgnoringModifiers: nil, modifiers: mods)
}

let hotKeyCatalogSuite = TestSuite(name: "HotKeyCatalog", cases: [
    TestCase(name: "four_bindings_match_requirement_text_and_selection_word_is_added") {
        let expected: [(DurnHotKeyID, String, UInt16, KeyEventModifiers)] = [
            (.copyTranslate, "Ctrl+A", 0, .control),
            (.screenshotTranslate, "Command+S", 1, .command),
            (.screenshot, "Ctrl+1", 18, .control),
            (.screenRecording, "Ctrl+Command+S", 1, [.control, .command])
        ]
        for (id, label, keyCode, mods) in expected {
            let binding = DurnHotKeyCatalog.binding(id)
            try expectEqual(binding.label, label, "\(id.rawValue) 键名必须与需求文本一致")
            try expectEqual(binding.keyCode, keyCode, "\(id.rawValue) 键码")
            try expectEqual(binding.modifiers, mods, "\(id.rawValue) 修饰键")
            try expect(DurnHotKeyCatalog.requirementText.contains(label),
                       "需求文本里缺少 \(label)")
        }
        let compose = DurnHotKeyCatalog.binding(.composeSelectionWord)
        try expectEqual(compose.keyCode, 24, "Shift+Ctrl+= 的等号键码")
        try expectEqual(compose.modifiers, [.control, .shift])
        try expectEqual(DurnHotKeyCatalog.all.count, 5, "四个既有动作 + 选中组词")
        try expectEqual(Set(DurnHotKeyCatalog.all.map(\.carbonID)).count, 5,
                        "全部 Carbon 回调 ID 必须互不相同")
    },

    TestCase(name: "resolve_covers_all_five_actions_and_nothing_else") {
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(0, .control)), .copyTranslate)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, .command)), .screenshotTranslate)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(18, .control)), .screenshot)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, [.control, .command])),
                        .screenRecording)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(24, [.control, .shift])),
                        .composeSelectionWord)
        // K-035 的两条旧绑定必须真的失效。
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, .control)), nil,
                        "Ctrl+S 已被需求文本移除")
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(2, .control)), nil)
    },

    TestCase(name: "strict_matching_rejects_extra_modifiers_but_ignores_caps_lock") {
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(0, [.control, .shift])), nil)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, [.command, .option])), nil)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(18, [.control, .command])), nil,
                        "Ctrl+Command+1 不是截图热键")
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(24, [.control])), nil,
                        "少按 Shift 不能命中选中组词")
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(24, [.shift])), nil,
                        "少按 Ctrl 不能命中选中组词")
        // Ctrl+Command+S 与 Command+S 不能互相误命中。
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, [.control, .command])),
                        .screenRecording)
        // K-037：Caps Lock 是中英切换电平开关，亮灯时四个热键仍然必须生效。
        for (id, label, _, mods) in [
            (DurnHotKeyID.copyTranslate, "Ctrl+A", UInt16(0), KeyEventModifiers.control),
            (.screenshotTranslate, "Command+S", 1, .command),
            (.screenshot, "Ctrl+1", 18, .control),
            (.screenRecording, "Ctrl+Command+S", 1, [.control, .command])
        ] as [(DurnHotKeyID, String, UInt16, KeyEventModifiers)] {
            let withCaps = KeyEventModifiers(rawValue: mods.rawValue
                                             | KeyEventModifiers.capsLock.rawValue)
            let keyCode = DurnHotKeyCatalog.binding(id).keyCode
            try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(keyCode, withCaps)), id,
                            "\(label) 在 Caps Lock 亮灯时失效")
        }
    },

    TestCase(name: "eight_switches_really_gate_each_action") {
        var settings = DurnQuickTranslateSettings.default
        settings.captureHotKeyEnabled = false
        settings.recordingHotKeyEnabled = false
        settings.selectionHotKeyEnabled = false
        settings.screenshotHotKeyEnabled = false
        let resolved = DurnHotKeyCatalog.resolve(hkSnapshot(18, .control), settings: settings)
        try expectEqual(resolved, nil, "关掉 Ctrl+1 后 resolve 必须放行")
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(0, .control), settings: settings), nil)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, .command), settings: settings), nil)
        try expectEqual(DurnHotKeyCatalog.resolve(hkSnapshot(1, [.control, .command]),
                                                  settings: settings), nil)
        let enabled = DurnQuickTranslateSettings.default
        for id in DurnHotKeyCatalog.all {
            try expect(DurnHotKeyCatalog.isEnabled(id, settings: enabled),
                       "\(id.rawValue) 默认必须启用")
        }
        try expectEqual(DurnQuickTranslateSettings.default.isEnabled(.selection), true)
        try expectEqual(DurnQuickTranslateSettings.default.isEnabled(.screenshot), true)
    },

    TestCase(name: "global_registration_defaults_protect_save_and_line_start") {
        let settings = DurnQuickTranslateSettings.default
        let global = DurnHotKeyCatalog.all.filter {
            DurnHotKeyCatalog.isGloballyRegistered($0, settings: settings)
        }
        try expectEqual(Set(global), Set([DurnHotKeyID.screenshot, .screenRecording]),
                        "默认只全局注册截图与录屏，绝不无条件接管 Ctrl+A / Command+S")
        var explicit = settings
        explicit.globalSelectionHotKeyEnabled = true
        try expectEqual(DurnHotKeyCatalog.all.filter {
            DurnHotKeyCatalog.isGloballyRegistered($0, settings: explicit)
        }.count, 5, "用户显式知情开启后全部动作都应全局注册")
        var off = settings
        off.globalHotKeysEnabled = false
        try expectEqual(DurnHotKeyCatalog.all.filter {
            DurnHotKeyCatalog.isGloballyRegistered($0, settings: off)
        }.count, 0, "总开关关闭后不能再注册任何全局热键")
    },

    TestCase(name: "carbon_modifier_bits_are_correct") {
        try expectEqual(DurnGlobalHotKeys.carbonModifiers(.control), UInt32(0x1000))
        try expectEqual(DurnGlobalHotKeys.carbonModifiers(.command), UInt32(0x0100))
        try expectEqual(DurnGlobalHotKeys.carbonModifiers([.control, .command]), UInt32(0x1100))
        try expectEqual(DurnGlobalHotKeys.carbonModifiers([.control, .option]), UInt32(0x1800))
        try expectEqual(DurnGlobalHotKeys.carbonModifiers(.capsLock), UInt32(0),
                        "Caps Lock 不参与 Carbon 注册")
    },

    TestCase(name: "action_projection_and_conflict_notes_are_complete") {
        try expectEqual(DurnHotKeyID.copyTranslate.quickTranslateAction, .selection)
        try expectEqual(DurnHotKeyID.screenshotTranslate.quickTranslateAction, .screenshot)
        try expectEqual(DurnHotKeyID.screenshot.quickTranslateAction, nil)
        try expectEqual(DurnHotKeyID.screenRecording.quickTranslateAction, nil)
        try expectEqual(DurnHotKeyID.composeSelectionWord.quickTranslateAction, nil)
        for id in DurnHotKeyCatalog.all {
            try expect(!id.title.isEmpty && !id.conflictNote.isEmpty,
                       "\(id.rawValue) 必须在 UI 里如实披露与宿主快捷键的冲突")
        }
        let lines = DurnHotKeyCatalog.summaryLines(settings: .default)
        try expectEqual(lines.count, 5)
        try expect(lines.allSatisfy { $0.contains("启用") },
                   "全部摘要都要如实标注当前启用状态")
    }
])
