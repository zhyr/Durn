import AppKit
import Foundation
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

private func k041Type(_ session: InputSession, _ text: String) {
    for character in text {
        _ = session.handle(KeyInput(key: String(character)))
    }
}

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
    TestCase(name: "menu_sections_group_entries_under_parents") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        // 一级只保留：偏好设置 / 输入习惯 / 智能优化 / 插件管理 / 数据与个性化 / 关于。
        let topTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        try expectEqual(topTitles, ["偏好设置…", "输入习惯…", "智能优化…", "插件管理…",
                                    "数据与个性化…", "关于启椟 Durn"],
                        "一级菜单必须严格是五类入口 + 关于")
        for title in ["输入习惯…"] {
            guard let item = menu.items.first(where: { $0.title == title }) else {
                try expect(false, "顶层缺少 \(title)")
                continue
            }
            try expect(item.action != nil, "\(title) 必须绑定动作")
        }
        // 每个功能项必须收在自己的二级菜单里，且全树只出现一次。
        let removed: Set<DurnFunctionShortcutID> = [.dictionary, .managePlugins]
        for id in DurnFunctionShortcutCatalog.all where !removed.contains(id) {
            let seen = k041AllItems(menu).filter { $0.title == id.title }.count
            try expectEqual(seen, 1, "\(id.title) 必须在菜单里且只出现一次")
            guard let section = k041Submenu(id.section.parentTitle, in: menu) else {
                try expect(false, "缺少父菜单 \(id.section.parentTitle)")
                continue
            }
            try expect(section.items.contains { $0.title == id.title },
                       "\(id.title) 必须收在「\(id.section.parentTitle)」下一级")
        }
        guard let data = k041Submenu("数据与个性化…", in: menu) else {
            try expect(false, "缺少数据与个性化子菜单")
            return
        }
        try expect(data.items.contains { $0.title == "恢复默认设置…" },
                   "恢复默认设置… 必须在数据与个性化下一级")
        guard let about = k041Submenu("关于启椟 Durn", in: menu) else {
            try expect(false, "缺少关于启椟 Durn 子菜单")
            return
        }
        for title in ["检查更新…", "访问社区", "帮助与反馈", "关于启椟 Durn…"] {
            try expect(about.items.contains { $0.title == title },
                       "\(title) 必须收在关于启椟 Durn 下一级")
        }
        // 配置开关不再进菜单。
        for title in ["显示 AI 助手", "拼音习惯纠错", "模糊音设置…"] {
            try expect(!k041AllItems(menu).contains { $0.title == title },
                       "\(title) 只能在偏好设置里")
        }
    },

    TestCase(name: "every_function_shortcut_resolves_and_matches_its_menu_item") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let items = k041AllItems(menu)
        try expectEqual(DurnFunctionShortcutCatalog.all.count, 16, "应有 16 条功能直达快捷键")
        let removed: Set<DurnFunctionShortcutID> = [.dictionary, .managePlugins]
        for id in DurnFunctionShortcutCatalog.all where !removed.contains(id) {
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
                continue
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
        // 需求文本约定的三个动作只允许出现在菜单里，并且右侧按键必须与文档一致：
        // 截图 Ctrl+1、截图翻译 Command+S、录屏 Ctrl+Command+S。
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        let documented: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("截图", #selector(DurnMenuActions.performScreenshotHotKey(_:)), "1", .control),
            ("截图翻译", #selector(DurnMenuActions.performScreenTranslateHotKey(_:)), "s", .command),
            ("录屏", #selector(DurnMenuActions.performScreenRecordingHotKey(_:)), "s",
             [.control, .command])
        ]
        for (title, action, key, mask) in documented {
            guard let item = k041AllItems(menu).first(where: { $0.title == title }) else {
                try expect(false, "菜单树里找不到「\(title)」")
                continue
            }
            try expectEqual(item.action, action, "「\(title)」必须直接执行真实动作")
            try expectEqual(item.keyEquivalent, key, "「\(title)」右侧按键必须与文档一致")
            try expectEqual(item.keyEquivalentModifierMask
                                .intersection([.control, .command, .option]), mask,
                            "「\(title)」修饰键必须与文档一致")
            try expect(item.isEnabled, "「\(title)」必须可点")
        }
        // 旧实现留下的 Ctrl+Option+S/U/K 不允许再解析成任何动作。
        for keyCode in [UInt16(1), UInt16(32), UInt16(40)] {
            let snapshot = DurnKeyEventSnapshot(
                keyCode: keyCode, characters: nil, charactersIgnoringModifiers: nil,
                modifiers: [.control, .option])
            try expect(DurnFunctionShortcutCatalog.resolve(snapshot) == nil,
                       "Ctrl+Option+\(keyCode) 不得再是截图 / 截图翻译 / 录屏的快捷键")
        }
    },

    TestCase(name: "global_notice_model_has_kind_duration_and_honest_inference") {
        try expectEqual(DurnNotice.Kind.info.defaultDuration, 1.8)
        try expectEqual(DurnNotice.Kind.success.defaultDuration, 2.2)
        try expectEqual(DurnNotice.Kind.warning.defaultDuration, 3.4)
        try expectEqual(DurnNotice.Kind.error.defaultDuration, 4.6)
        // 不确定的文案一律 info；失败/错误不能被推断成成功。
        try expectEqual(DurnNotice.Kind.inferred(from: "保存失败：配置文件不可写"), .error)
        try expectEqual(DurnNotice.Kind.inferred(from: "请先在附近设备列表中选择一台设备"), .warning)
        try expectEqual(DurnNotice.Kind.inferred(from: "已复制 12 个字符到剪贴板"), .success)
        try expectEqual(DurnNotice.Kind.inferred(from: "正在连接本机模型"), .info)
        let notice = DurnNotice(kind: .error, title: "AI 连接失败",
                                detail: "  HTTP 0 · 无法连接  ", source: "ai-config")
        try expectEqual(notice.duration, DurnNotice.Kind.error.defaultDuration)
        try expectEqual(notice.detail, "HTTP 0 · 无法连接", "详情必须去掉首尾空白")
        let blank = DurnNotice(kind: .info, title: "中文输入", detail: "   ", source: "input-mode")
        try expectEqual(blank.detail, nil, "空白详情必须归一为 nil，避免空行")
    },

    TestCase(name: "global_notice_panel_renders_detail_and_uses_composer_anchor") {
        DurnPanelPosition.shared.reset()
        let notice = DurnNotice(kind: .error, title: "AI 连接失败",
                                detail: "HTTP 0 · 无法连接服务", source: "ai-config",
                                duration: 0.4)
        let panel = DurnInputHintPanel()
        panel.show(notice)
        try expect(panel.isVisible, "统一提示必须真实显示")
        try expectEqual(panel.lastNotice, notice)
        try expect(panel.ignoresMouseEvents, "提示窗不得挡住 composer 的点击")
        try expect(!panel.canBecomeKey, "提示窗不能抢焦点")
        if let screen = NSScreen.main?.visibleFrame {
            // 没有可见 composer 时仍回到 composer 默认锚点，而不是屏幕正中。
            try expectEqual(panel.frame.origin.x, screen.midX - panel.frame.size.width / 2)
            try expectEqual(panel.frame.origin.y,
                            screen.minY + DurnInputHintPanel.defaultBottomInset)
        }
        let spoken = panel.accessibilityLabel() ?? ""
        try expect(spoken.contains("AI 连接失败") && spoken.contains("无法连接服务"),
                   "辅助功能标签必须包含标题与详情，读屏用户才能拿到完整信息")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        try expect(!panel.isVisible, "错误提示也必须在自定义时长后自动隐藏")
        try expectEqual(panel.lastNotice, notice, "隐藏后仍保留最近一次提示供诊断核对")

        // 同一面板替换而非堆叠：连续两条提示只有最后一条可见。
        let center = DurnNoticeCenter.shared
        let first = DurnNotice(kind: .info, title: "中文输入", source: "input-mode")
        let second = DurnNotice(kind: .success, title: "AI 配置已保存", source: "ai-config")
        center.show(first, anchor: .bottomCenter, bottomInset: 123)
        center.show(second, anchor: .bottomCenter, bottomInset: 123)
        try expectEqual(center.lastNotice, second)
        try expect(center.isShowing, "共享提示中心必须真实显示最近一条")
        center.hide()
        try expect(!center.isShowing, "hide 必须真正收起共享提示窗")
    },

    TestCase(name: "technical_symbol_enters_literal_run") {
        let session = InputSession()
        k041Type(session, "nihao")
        let at = session.handle(KeyInput(key: "@"))
        try expect(at.handled, "技术符号必须由会话接住")
        try expectEqual(at.committedText, nil, "邮箱 @ 不得提前上屏拼音候选")
        try expectEqual(at.composition, "nihao@", "@ 必须留在组合串里")
        try expectEqual(session.rawComposition, "nihao@")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "nihao@",
                        "回车整串原样上屏")
    },

    TestCase(name: "consecutive_symbols_stay_in_one_literal_run") {
        let session = InputSession()
        var text = ""
        var mid = ""
        for character in "rye@qq.com:8080" {
            mid += session.handle(KeyInput(key: String(character))).committedText ?? ""
        }
        text = mid + (session.handle(KeyInput(key: "return")).committedText ?? "")
        try expectEqual(mid, "", "邮箱 / 端口整串不得中途上屏")
        try expectEqual(text, "rye@qq.com:8080",
                        "回车一次上屏整串，与逐段拼接等价")
        try expectEqual(session.composition, "", "上屏结束后不得残留组合串")
    },

    TestCase(name: "symbol_literal_run_is_committed_by_return") {
        let session = InputSession(configuration: SessionConfiguration(returnPolicy: .firstCandidate))
        k041Type(session, "abc")
        let hash = session.handle(KeyInput(key: "#"))
        try expectEqual(hash.committedText, nil, "符号进入字面串，不依赖回车策略")
        try expectEqual(session.composition, "abc#")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "abc#")
    },

    TestCase(name: "technical_symbol_with_empty_composition_commits_directly") {
        // 默认半角：空组合的 @ 交还宿主；显式全角才由会话直接上屏全角符号。
        let defaultSession = InputSession()
        let passthrough = defaultSession.handle(KeyInput(key: "@"))
        try expect(!passthrough.handled, "默认半角：空组合 @ 交还宿主")
        try expectEqual(passthrough.committedText, nil)

        let chinese = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        let start = chinese.handle(KeyInput(key: "@"))
        try expect(start.handled, "中文态空组合输入 @ 必须由上屏路径接住")
        try expectEqual(start.committedText, "＠", "中文全角状态下空组合直接上屏全角符号")
        try expectEqual(chinese.composition, "", "不得把符号追加进组合串等空格确认")

        let english = InputSession(configuration: SessionConfiguration(mode: .english))
        let englishPassthrough = english.handle(KeyInput(key: "@"))
        try expect(!englishPassthrough.handled, "英文模式空组合的 @ 仍交还宿主，不强制走 composer")
        try expectEqual(english.composition, "")
    },

    TestCase(name: "composer_literal_run_does_not_change_chinese_punctuation") {
        let session = InputSession()
        k041Type(session, "nihao")
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "你好,",
                        "默认半角下普通中文句读仍按原语义分段提交")
    },

    TestCase(name: "zhehang_reaches_zhe_character_with_generous_page") {
        var configuration = SessionConfiguration()
        configuration.pageSize = 80
        configuration.maxCandidates = 80
        let session = InputSession(configuration: configuration,
                                   chineseEngine: DurnNativeEngine())
        k041Type(session, "zhehang")
        let titles = session.candidates.map { $0.content.primary }
        try expect(titles.contains { $0.contains("折") },
                   "zhehang 的候选必须能翻到「折」字；实际候选：\(titles)")
    },

    TestCase(name: "settings_windows_center_and_shift_hint_uses_composer_anchor") {
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 855)
        let origin = DurnWindowPresentation.centeredOrigin(
            for: NSSize(width: 720, height: 560), in: visible)
        try expectEqual(origin.x, 360)
        try expectEqual(origin.y, 172.5)
        try expectEqual(DurnInputHintPanel.visibleDuration, 3,
                        "Shift 全/半角提示必须 3 秒后自动消失")
        let hint = DurnInputHintPanel()
        DurnPanelPosition.shared.reset()
        hint.show("全角符号")
        try expect(hint.isVisible, "提示面板必须真实显示")
        if let screen = NSScreen.main?.visibleFrame {
            // 与 composer 初始位置一致：横向居中 + 底部保留默认 123px，而不是屏幕正中央。
            try expectEqual(hint.frame.origin.x, screen.midX - hint.frame.size.width / 2)
            try expectEqual(hint.frame.origin.y,
                            screen.minY + DurnInputHintPanel.defaultBottomInset)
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
    },

    // 实机回归：偏好设置窗是 .floating，从「插件 → 配置…」打开的配置窗若仍是
    // .normal，WindowServer 按 level 分层，orderFront 只会把它排在偏好设置后面 ——
    // 用户看到的就是「配置窗口总被偏好设置挡住、点不到」。
    TestCase(name: "plugin_config_window_presents_above_floating_preferences") {
        let prefs = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                             styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
        prefs.title = "k041-prefs-probe"
        prefs.level = .floating
        prefs.orderFrontRegardless()
        let config = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 640),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        config.title = "k041-plugin-config-probe"
        config.level = .normal
        defer {
            config.orderOut(nil)
            prefs.orderOut(nil)
        }

        DurnWindowPresentation.present(config)

        try expect(config.level.rawValue >= prefs.level.rawValue,
                   "配置窗 level 必须不低于偏好设置窗，否则永远被 .floating 的偏好设置压住")
        try expect(DurnWindowPresentation.isPresentable(config),
                   "配置窗必须真实呈现（窗口号有效、可见、hidesOnDeactivate 已关闭）")
        if let numbers = NSWindow.windowNumbers(options: []),
           let prefsIndex = numbers.firstIndex(of: NSNumber(value: prefs.windowNumber)),
           let configIndex = numbers.firstIndex(of: NSNumber(value: config.windowNumber)) {
            try expect(configIndex < prefsIndex,
                       "配置窗必须排在偏好设置窗之前（z-order：config=\(configIndex), prefs=\(prefsIndex)）")
        }
    },

    // 复用窗口可能停在上次的位置（换屏 / 分辨率变化后整窗在屏幕外）：
    // present 必须把它拉回可视区，而不是让用户面对一个看不见的窗口。
    TestCase(name: "reused_off_screen_window_is_brought_back_on_screen") {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        try expect(DurnWindowPresentation.needsRecentering(
            frame: NSRect(x: -5000, y: 3000, width: 800, height: 640), in: [visible]),
            "整窗在屏幕外时必须判定为需要重新居中")
        try expect(!DurnWindowPresentation.needsRecentering(
            frame: NSRect(x: 100, y: 100, width: 800, height: 640), in: [visible]),
            "屏幕内的窗口不得被无谓移动")

        guard let screenFrame = NSScreen.main?.visibleFrame else { return }
        let reused = NSWindow(contentRect: NSRect(x: screenFrame.maxX + 4000,
                                                  y: screenFrame.maxY + 4000,
                                                  width: 400, height: 300),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        defer { reused.orderOut(nil) }
        DurnWindowPresentation.present(reused)
        try expect(reused.frame.intersects(screenFrame),
                   "present 后窗口必须回到可视区，实际 frame=\(reused.frame)")
    }
])
