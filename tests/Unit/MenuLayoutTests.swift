import AppKit
import Foundation
import DurnInputService
import DurnPlugins
import DurnProtocol

/// 菜单标注图 1–5 的结构回归：分组、子菜单、勾选状态、第三列配置与日志入口。
/// 只检查构造结果，不执行任何会在测试进程里弹窗 / 打开浏览器的动作。
private func submenu(_ title: String, in menu: NSMenu) -> NSMenu? {
    menu.items.first { $0.title == title }?.submenu
}

private func entry(_ title: String, in menu: NSMenu) -> NSMenuItem? {
    menu.items.first { $0.title == title }
}

private func contains(_ title: String, in menu: NSMenu) -> Bool {
    menu.items.contains { $0.title == title }
}

let menuLayoutSuite = TestSuite(name: "MenuLayout", cases: [
    TestCase(name: "annotated_menu_groups_and_submenus") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        try expectEqual(menu.items.first?.title, "启椟 Durn 0.1.0", "① 顶部版本标题")

        // ① 标题子菜单：偏好设置 / 候选数量 / AI 优化默认显示 / 两个 Prompt 配置
        let header = submenu("启椟 Durn 0.1.0", in: menu)
        try expect(header != nil, "version header must carry the quick-access submenu")
        if let header = header {
            for title in ["偏好设置…", "每页候选数", "默认显示 AI 优化（第三列）",
                          "显示 AI 助手", "配置 AI 助手的提示词…", "配置边写边译 Prompt…"] {
                try expect(contains(title, in: header), "header submenu missing \(title)")
            }
            try expect(submenu("每页候选数", in: header)?.items.count == 10,
                       "candidate count submenu should offer 1...10")
        }

        // ② 插件管理：8 个可点选项，规划中禁用，末尾有管理全部插件
        let pluginMenu = submenu("插件管理…", in: menu)
        try expect(pluginMenu != nil, "② plugin management must be a submenu")
        if let pluginMenu = pluginMenu {
            for title in ["语音录入（规划中）", "AI 录音笔（规划中）", "隔空传送",
                          "剪切板同步", "AI 提示词", "常用语",
                          "截图（规划中）", "录屏（规划中）", "管理全部插件…"] {
                try expect(contains(title, in: pluginMenu), "plugin submenu missing \(title)")
            }
            try expectEqual(entry("语音录入（规划中）", in: pluginMenu)?.isEnabled, false,
                            "planned capability must stay disabled")
            try expectEqual(entry("常用语", in: pluginMenu)?.isEnabled, true,
                            "available plugin must be clickable")
        }

        // ③ 中 / 英文切换：简繁英 + 英文标点 / 全角
        let modeMenu = submenu("中 / 英文切换", in: menu)
        try expect(modeMenu != nil, "③ output mode must be a submenu")
        if let modeMenu = modeMenu {
            for title in ["简体中文", "繁体中文", "英文", "使用英文标点符号", "使用全角输入"] {
                try expect(contains(title, in: modeMenu), "mode submenu missing \(title)")
            }
            try expectEqual(entry("简体中文", in: modeMenu)?.state, .on, "default output script")
        }

        // ④ 数据组：新增用户词典管理与日志
        for title in ["管理用户自定义词典…", "重新载入用户数据", "打开数据目录…",
                      "查看日志…", "恢复默认设置…"] {
            try expect(contains(title, in: menu), "data group missing \(title)")
        }

        // ⑤ 关于子菜单：版本 / 社区 / 更新检测 / 更新提示
        let aboutMenu = submenu("关于启椟 Durn", in: menu)
        try expect(aboutMenu != nil, "⑤ about must be a submenu")
        if let aboutMenu = aboutMenu {
            try expect(aboutMenu.items.first?.title.contains("0.1.0") == true,
                       "about submenu must show version")
            for title in ["检查更新…", "访问社区", "帮助与支持", "帮助与反馈", "关于启椟 Durn…"] {
                try expect(contains(title, in: aboutMenu), "about submenu missing \(title)")
            }
            try expect(aboutMenu.items.contains { $0.title.hasPrefix("更新至最新版本") },
                       "update hint item must exist")
        }

        // 底部系统相关组（截图布局）
        for title in ["编辑自定义短语…", "显示表情与符号", "显示虚拟键盘…", "打开键盘偏好设置…"] {
            try expect(contains(title, in: menu), "system group missing \(title)")
        }
    },

    TestCase(name: "menu_reflects_current_settings") {
        let settings = DurnSettings(
            pageSize: 7,
            outputScript: .traditional,
            punctuationPolicy: .fullWidth,
            showAIOptimizationColumn: true,
            showAIAssistant: true
        )
        let menu = DurnMenuActions.makeMenu(settings: settings, version: "0.2.0")
        if let countMenu = submenu("每页候选数", in: menu) {
            try expectEqual(entry("7 个", in: countMenu)?.state, .on, "page size checkmark")
        } else {
            try expect(false, "candidate count submenu missing")
        }
        if let modeMenu = submenu("中 / 英文切换", in: menu) {
            try expectEqual(entry("繁体中文", in: modeMenu)?.state, .on, "traditional script")
            try expectEqual(entry("使用全角输入", in: modeMenu)?.state, .on, "full-width punctuation")
            try expectEqual(entry("使用英文标点符号", in: modeMenu)?.state, .off, "mutually exclusive")
        } else {
            try expect(false, "mode submenu missing")
        }
        if let aiMenu = submenu("AI 优化（第三列）", in: menu) {
            try expectEqual(entry("默认显示第三列", in: aiMenu)?.state, .on, "AI column enabled")
            try expectEqual(entry("显示 AI 助手", in: aiMenu)?.state, .on, "AI assistant enabled")
        } else {
            try expect(false, "AI column submenu missing")
        }
    },

    TestCase(name: "legacy_settings_decode_keeps_ai_column_off") {
        let legacy = """
        {"schemaVersion":1,"pageSize":6,"outputScript":"simplified","punctuationPolicy":"rawPreferred"}
        """
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: Data(legacy.utf8))
        try expectEqual(decoded.pageSize, 6)
        try expectEqual(decoded.outputScript, .simplified)
        try expectEqual(decoded.showAIOptimizationColumn, false, "third column must default to hidden")
        try expectEqual(decoded.showAIAssistant, false)
        try expect(!decoded.aiAssistantPrompt.isEmpty && !decoded.translatePrompt.isEmpty,
                   "local prompt templates must be available")
    },

    TestCase(name: "ai_prompt_roundtrip_and_length_clamp") {
        var settings = DurnSettings(showAIOptimizationColumn: true, showAIAssistant: true,
                                    aiAssistantPrompt: String(repeating: "优", count: 2500),
                                    translatePrompt: "翻译：{text}")
        settings = settings.normalized()
        try expectEqual(settings.aiAssistantPrompt.count, 2000)
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(decoded.showAIOptimizationColumn, true)
        try expectEqual(decoded.showAIAssistant, true)
        try expectEqual(decoded.translatePrompt, "翻译：{text}")
    },

    TestCase(name: "candidate_appearance_carries_third_column") {
        let settings = DurnSettings(showAIOptimizationColumn: true, showAIAssistant: true,
                                    aiAssistantPrompt: "改写：{text}", translatePrompt: "翻译：{text}")
        let appearance = CandidatePanelAppearance.applying(settings)
        try expectEqual(appearance.showAIOptimizationColumn, true)
        try expectEqual(appearance.showAIAssistant, true)
        try expectEqual(appearance.aiAssistantPrompt, "改写：{text}")
        try expectEqual(appearance.translatePrompt, "翻译：{text}")
        try expectEqual(CandidatePanelAppearance.applying(.default).showAIOptimizationColumn, false,
                        "third column hidden by default")
    },

    TestCase(name: "update_hint_codable_roundtrip") {
        let hint = DurnUpdateHint(version: "0.2.0", buildNumber: "42", pageURL: "https://example.com/release")
        let decoded = try JSONDecoder().decode(DurnUpdateHint.self, from: JSONEncoder().encode(hint))
        try expectEqual(decoded, hint)
    },

    TestCase(name: "plugin_descriptors_for_menu_are_honest") {
        for id in ["voiceInput", "aiRecorder", "screenshot", "screenRecording"] {
            try expectEqual(DurnBuiltInPlugins.descriptor(id: id)?.availability, .planned,
                            "\(id) must stay marked as planned")
        }
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "phraseLibrary")?.availability, .available)
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "clipboard")?.availability, .requiresSetup)
    },

    TestCase(name: "event_log_is_local_and_content_free") {
        try expect(DurnDataPaths.logFile.path.hasSuffix("/Durn/logs/durn.log"),
                   "log must stay in Application Support/Durn")
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        try expectEqual(entry("查看日志…", in: menu)?.isEnabled, true)
    }
])
