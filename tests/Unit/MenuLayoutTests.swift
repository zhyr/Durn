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
    TestCase(name: "menu_has_five_category_entries_and_no_duplicates") {
        let version = "0.1.0"
        let menu = DurnMenuActions.makeMenu(settings: .default, version: version)
        // 一级：偏好设置 / 输入习惯 + 三个分类父菜单 + 关于；功能项收在二级。
        let top = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        try expectEqual(top, ["偏好设置…", "输入习惯…", "智能优化…", "插件管理…",
                              "数据与个性化…", "关于启椟 Durn"],
                        "一级菜单结构必须与用户确认的分类一致")
        for title in ["智能优化…", "插件管理…", "数据与个性化…", "关于启椟 Durn"] {
            guard let item = menu.items.first(where: { $0.title == title }) else {
                try expect(false, "顶层缺少父菜单：\(title)")
                continue
            }
            try expect(item.submenu != nil, "\(title) 必须是子菜单容器")
        }
        let about = submenu("关于启椟 Durn", in: menu)
        try expect((about?.items ?? []).contains { $0.title.contains(version) && !$0.isEnabled },
                   "版本信息作为只读行放在关于子菜单里")
        try expectEqual(occurrences("偏好设置…", in: menu), 1, "only one preferences entry")
        // 配置类开关不再出现在菜单，统一在偏好设置里改。
        for title in ["显示 AI 助手", "默认显示第三列", "拼音习惯纠错", "模糊音设置…"] {
            try expectEqual(occurrences(title, in: menu), 0,
                            "「\(title)」只能在偏好设置里配置")
        }
        for title in ["中 / 英文切换", "每页候选数", "外观"] {
            try expectEqual(occurrences(title, in: menu), 0,
                            "「\(title)」只能在偏好设置里配置")
        }
    },

    TestCase(name: "independent_windows_are_direct_top_level_entries") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let windows: [(String, Selector)] = [
            ("截图", #selector(DurnMenuActions.performScreenshotHotKey(_:))),
            ("截图翻译", #selector(DurnMenuActions.performScreenTranslateHotKey(_:))),
            ("录屏", #selector(DurnMenuActions.performScreenRecordingHotKey(_:))),
            ("快速翻译…", #selector(DurnMenuActions.openQuickTranslate(_:))),
            ("AI API 配置…", #selector(DurnMenuActions.openAIConfig(_:))),
            ("剪贴板历史…", #selector(DurnMenuActions.openClipboardHistory(_:))),
            ("隔空传送…", NSSelectorFromString("openAirTransfer:"))
        ]
        for (title, selector) in windows {
            guard let item = entry(title, in: menu) else {
                try expect(false, "缺少独立窗口入口：\(title)")
                continue
            }
            try expect(item.action == selector, "\(title) 必须指向真实窗口动作")
            try expect(item.isEnabled, "\(title) 必须可点")
        }
        // 已有独立窗口的能力，不能再在菜单里放同名假开关。
        for title in ["截图与标注", "隔空传送"] {
            try expectEqual(occurrences(title, in: menu), 0, "\(title) 不应再有假开关")
        }
        for title in ["显示表情与符号", "显示虚拟键盘…", "打开键盘偏好设置…"] {
            try expectEqual(occurrences(title, in: menu), 0, "\(title) 必须由 macOS 提供")
        }
    },

    TestCase(name: "data_and_plugin_entries_are_direct") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        for title in ["编辑自定义短语…", "打开数据目录…", "打开个性化调频词表…",
                      "查看日志…", "恢复默认设置…", "提示词 / 常用语…",
                      "语音输入", "录音笔笔记…"] {
            try expect(contains(title, in: menu), "缺少直达入口：\(title)")
        }
        for title in ["检查更新…", "访问社区", "帮助与反馈", "关于启椟 Durn…"] {
            try expect(contains(title, in: menu), "关于与更新缺少平铺入口：\(title)")
        }
        // 管理词典 / 管理插件走偏好设置对应 tab，不在菜单里重复一次。
        for title in ["管理用户自定义词典…", "管理全部插件…"] {
            try expectEqual(occurrences(title, in: menu), 0, "\(title) 应只在偏好设置里")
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

    TestCase(name: "english_translation_parser_strips_model_numbering") {
        let answer = "1. Hello there\n2) How are you\n- Hi\nhello there"
        let parsed = DurnInputController.parseEnglishTranslations(answer)
        try expectEqual(parsed, ["Hello there", "How are you", "Hi"], "去编号、去重、最多三条")
        try expectEqual(DurnInputController.parseEnglishTranslations(""), [])
        try expectEqual(CandidatePanelAppearance.applying(.default).englishTranslations.isEmpty, true)
    },

    TestCase(name: "explanation_column_defaults_off_and_maps_to_appearance") {
        let legacy = """
        {"schemaVersion":1,"pageSize":6}
        """
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: Data(legacy.utf8))
        try expectEqual(decoded.showExplanationColumn, false, "旧设置缺键时解释扩展列必须默认关闭")
        try expectEqual(CandidatePanelAppearance.applying(.default).showExplanationColumn, false,
                       "默认配置下候选窗只有第一列")
        try expectEqual(CandidatePanelAppearance().showExplanationColumn, false,
                       "面板默认外观也不能打开第二列")
        let on = DurnSettings(showExplanationColumn: true)
        try expectEqual(CandidatePanelAppearance.applying(on).showExplanationColumn, true,
                       "用户显式开启后第二列必须参与面板布局")
        let off = DurnSettings(showExplanationColumn: false)
        try expectEqual(CandidatePanelAppearance.applying(off).showExplanationColumn, false,
                       "关闭后第二列不得参与面板布局")
        // 用户已保存的显式 true 不能被新默认值覆盖。
        let saved = """
        {"schemaVersion":1,"pageSize":6,"showExplanationColumn":true,"showAIOptimizationColumn":true}
        """
        let savedDecoded = try JSONDecoder().decode(DurnSettings.self, from: Data(saved.utf8))
        try expectEqual(savedDecoded.showExplanationColumn, true, "已保存的第二列开关必须保留")
        try expectEqual(savedDecoded.showAIOptimizationColumn, true, "已保存的第三列开关必须保留")
        try expectEqual(CandidatePanelAppearance.applying(.default).showAIOptimizationColumn, false,
                       "默认配置下第三列也不打开")
    },

    TestCase(name: "ai_column_title_shows_real_local_or_cloud_target") {
        let local = DurnAIConfiguration(vendor: "ollama", model: "qwen3.5")
        try expectEqual(local.displayTarget, "AI localhost：qwen3.5",
                        "本地模型必须显示 localhost 与模型 Id")
        let cloud = DurnAIConfiguration(vendor: "deepseek", model: "deepseek-chat")
        try expectEqual(cloud.displayTarget, "AI DeepSeek：deepseek-chat",
                        "云端模型必须显示服务商与模型 Id")
        let custom = DurnAIConfiguration(vendor: "custom",
                                         apiBase: "https://api.example.com/v1",
                                         model: "m1")
        try expectEqual(custom.displayTarget, "AI api.example.com：m1",
                        "自定义地址回退显示真实 host")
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
