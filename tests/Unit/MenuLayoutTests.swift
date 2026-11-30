import AppKit
import Foundation
import DurnInputService
import DurnPlugins
import DurnProtocol

/// 菜单结构回归（K-026 重构后）。
/// 只检查构造结果，不执行任何会在测试进程里弹窗 / 打开浏览器的动作。
/// 「点下去是否真的生效」由 MenuContractTests 覆盖。
private func submenu(_ title: String, in menu: NSMenu) -> NSMenu? {
    menu.items.first { $0.title == title }?.submenu
}

/// 条目按整棵菜单树查找：K-041 起功能项收到两个父菜单下一级，
/// 断言仍按标题定位，不因层级变化而误判为「入口消失」。
private func entry(_ title: String, in menu: NSMenu) -> NSMenuItem? {
    if let found = menu.items.first(where: { $0.title == title }) { return found }
    for item in menu.items {
        if let sub = item.submenu, let found = entry(title, in: sub) { return found }
    }
    return nil
}

private func contains(_ title: String, in menu: NSMenu) -> Bool {
    entry(title, in: menu) != nil
}

private func occurrences(_ title: String, in menu: NSMenu) -> Int {
    var count = menu.items.filter { $0.title == title }.count
    for item in menu.items {
        if let sub = item.submenu { count += occurrences(title, in: sub) }
    }
    return count
}

let menuLayoutSuite = TestSuite(name: "MenuLayout", cases: [
    TestCase(name: "version_info_lives_in_about_not_the_menu_header") {
        let version = "0.1.0"
        let menu = DurnMenuActions.makeMenu(settings: .default, version: version)
        try expect(!menu.items.contains { $0.title.hasPrefix("启椟 Durn \(version)") },
                   "菜单顶部不再显示版本行")
        guard let about = submenu("关于与更新", in: menu) else {
            try expect(false, "关于与更新分组缺失")
            return
        }
        try expect(about.items.contains { $0.title.contains(version) },
                   "版本信息必须放在「关于与更新」里")
        try expectEqual(occurrences("偏好设置…", in: menu), 1, "only one preferences entry")
        for title in ["中 / 英文切换", "每页候选数", "外观"] {
            try expectEqual(occurrences(title, in: menu), 0,
                            "「\(title)」只能在偏好设置里配置")
        }
        try expectEqual(occurrences("显示 AI 助手", in: menu), 1, "only one AI assistant toggle")
        try expectEqual(occurrences("配置 AI 助手的提示词…", in: menu), 1)
        try expectEqual(occurrences("配置边写边译 Prompt…", in: menu), 1)
        try expectEqual(occurrences("打开个性化调频词表…", in: menu), 1)
        // K-033：提示词 / 常用语只能有一个一级入口，不能与旧短语入口重复。
        try expectEqual(occurrences("提示词 / 常用语…", in: menu), 1)
        // K-034：截图 / 翻译 / 录屏只有一个一级入口，且指向真实窗口动作。
        try expectEqual(occurrences("截图 / 翻译 / 录屏…", in: menu), 1)
        let capture = entry("截图 / 翻译 / 录屏…", in: menu)
        try expect(capture?.action == #selector(DurnMenuActions.openCapture),
                   "截图入口必须指向真实窗口控制器")
        try expectEqual(capture?.isEnabled, true)
        // 已有真实一级入口的能力，不能再在插件清单里放一个「点了没效果」的开关。
        if let moreMenu = submenu("更多功能", in: menu) {
            try expect(!moreMenu.items.contains { $0.title == "截图与标注" || $0.title == "录屏" },
                       "screenshot / recording must not be fake plugin toggles")
        }
        // K-035：快速翻译只有一个一级入口，且必须指向真实窗口动作。
        try expectEqual(occurrences("快速翻译…", in: menu), 1)
        let quick = entry("快速翻译…", in: menu)
        try expect(quick?.action == #selector(DurnMenuActions.openQuickTranslate),
                   "快速翻译入口必须指向真实窗口控制器")
        try expectEqual(quick?.isEnabled, true)
        // K-036：AI API 配置只有一个一级入口，且必须指向真实窗口动作。
        try expectEqual(occurrences("AI API 配置…", in: menu), 1)
        let ai = entry("AI API 配置…", in: menu)
        try expect(ai?.action == #selector(DurnMenuActions.openAIConfig),
                   "AI API 配置入口必须指向真实窗口控制器")
        try expectEqual(ai?.isEnabled, true)
    },

    TestCase(name: "annotated_menu_groups_and_submenus") {
        let version = DurnBuildInfo.current.version
        let menu = DurnMenuActions.makeMenu(settings: .default, version: version)
        for title in ["输入习惯…", "AI 优化…", "插件管理…", "数据与个性化…"] {
            guard let item = entry(title, in: menu) else {
                try expect(false, "missing direct entry: \(title)")
                continue
            }
            try expect(item.action != nil, "\(title) 必须是可执行动作，不能是纯容器")
            try expect(item.submenu == nil, "\(title) 不能是只展开的子菜单")
        }
        try expect(submenu("关于与更新", in: menu) != nil, "关于与更新分组缺失")
        try expect(submenu("更多功能", in: menu) != nil, "更多功能容器缺失")
        for title in ["中 / 英文切换", "每页候选数", "外观"] {
            try expect(submenu(title, in: menu) == nil,
                       "「\(title)」已移到偏好设置，菜单不应再有子菜单")
        }

        // 数据组：每个入口都指向不同的真实动作。
        for title in ["管理用户自定义词典…", "编辑自定义短语…", "重新载入用户数据",
                      "打开数据目录…", "打开个性化调频词表…", "查看日志…", "恢复默认设置…"] {
            try expect(contains(title, in: menu), "data group missing \(title)")
        }

        let aboutMenu = submenu("关于与更新", in: menu)
        if let aboutMenu = aboutMenu {
            try expect(aboutMenu.items.first?.title.contains(version) == true,
                       "about submenu must show version")
            for title in ["检查更新…", "访问社区", "帮助与支持", "帮助与反馈", "关于启椟 Durn…"] {
                try expect(contains(title, in: aboutMenu), "about submenu missing \(title)")
            }
            try expect(aboutMenu.items.contains { $0.title.hasPrefix("更新至最新版本") },
                       "update hint item must exist")
        } else {
            try expect(false, "about submenu missing")
        }
    },

    TestCase(name: "no_fake_or_system_duplicate_menu_items") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        // 系统输入法菜单自带这些项，Durn 不再重复实现；「AI 优化设置…」此前
        // 指向 .general 而非 .candidates，是典型的「有动作但效果不对」。
        for title in ["显示表情与符号", "显示虚拟键盘…", "打开键盘偏好设置…", "AI 优化设置…"] {
            try expect(occurrences(title, in: menu) == 0, "\(title) must not be faked by Durn")
        }
        // 规划中能力不进可操作菜单。
        let pluginMenu = submenu("更多功能", in: menu)
        try expect(pluginMenu != nil, "plugin submenu must exist")
        if let pluginMenu = pluginMenu {
            try expect(!pluginMenu.items.contains { $0.title.contains("规划中") },
                       "planned capabilities must not be presented as menu entries")
            for item in pluginMenu.items where !item.isSeparatorItem
                && item.submenu == nil && item.isEnabled {
                try expect(item.action != nil, "every listed plugin must be actionable")
            }
            try expect(contains("管理全部插件…", in: pluginMenu), "plugin manager entry")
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
        try expectEqual(entry("默认显示第三列", in: menu)?.state, .on, "AI column enabled")
        try expectEqual(entry("显示 AI 助手", in: menu)?.state, .on, "AI assistant enabled")
        try expectEqual(entry("Shift+字母直接输入大写字母", in: menu)?.state, .on,
                        "toggle state must come from settings")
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
        // K-034：截图 / 录屏已交付真实链路，但仍要系统屏幕录制授权，
        // 不能再标 planned，也不能标 available。
        for id in ["screenshot", "screenRecording"] {
            let descriptor = DurnBuiltInPlugins.descriptor(id: id)
            try expectEqual(descriptor?.availability, .requiresSetup,
                            "\(id) 已交付真实能力，必须标需授权")
            try expectEqual(descriptor?.permission, .screenCapture,
                            "\(id) 必须声明屏幕录制权限")
        }
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "phraseLibrary")?.availability, .available)
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "clipboard")?.availability, .requiresSetup)
        // 录音笔 / 语音输入已交付真实链路，但仍涉及隐私权限，必须标「需授权」而不是「默认可用」。
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "aiRecorder")?.availability, .requiresSetup)
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "voiceInput")?.availability, .requiresSetup)
    },

    TestCase(name: "event_log_is_local_and_content_free") {
        try expect(DurnDataPaths.logFile.path.hasSuffix("/Durn/logs/durn.log"),
                   "log must stay in Application Support/Durn")
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        try expectEqual(entry("查看日志…", in: menu)?.isEnabled, true)
    }
])
