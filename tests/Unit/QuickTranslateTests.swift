import Foundation
import AppKit
import DurnInputService
import DurnProtocol

// K-035 建立、K-039 按需求文本改键：锁死四个快捷键路由、Ctrl+A 不破坏行首、
// 设置真实生效、选中/复制双通道，以及「系统翻译失败才允许 LLM 兜底 / 绝不回填原文」的链路契约。

private func qtSnapshot(_ keyCode: UInt16, _ mods: KeyEventModifiers) -> DurnKeyEventSnapshot {
    DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                         charactersIgnoringModifiers: nil, modifiers: mods)
}

private func qtReading(_ text: String, _ channel: String,
                       _ changed: Bool) -> DurnSelectedTextReading {
    DurnSelectedTextReading(text: text, channel: channel, detail: "单测构造",
                            accessibilityTrusted: channel == "axSelection",
                            clipboardGeneration: 9,
                            clipboardChangedSinceBaseline: changed)
}

private func qtTempRoot() -> String {
    let root = NSTemporaryDirectory() + "durn-quick-translate-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    return root
}

let quickTranslateSuite = TestSuite(name: "QuickTranslate", cases: [
    TestCase(name: "router_matches_the_k039_requirement_text") {
        // K-039 需求文本覆盖了 K-035 的 Ctrl+S / Ctrl+1 旧映射。
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(0, .control)),
                        .selection, "Ctrl+A 必须路由到复制翻译")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(1, .command)),
                        .screenshot, "Command+S 必须路由到截屏翻译")
        try expectEqual(DurnQuickTranslateAction.selection.hotKeyLabel, "Ctrl+A")
        try expectEqual(DurnQuickTranslateAction.screenshot.hotKeyLabel, "Command+S")
        try expectEqual(Set(DurnQuickTranslateAction.allCases.map(\.hotKeyID)).count, 2,
                        "两个翻译动作的 Carbon 回调 ID 必须不同")
        // 旧绑定必须真的作废，不能留一条「Ctrl+S 还能触发」的后门。
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(1, .control)), nil,
                        "旧的 Ctrl+S 映射已作废")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(18, .control)), nil,
                        "Ctrl+1 已改给截图动作，翻译路由不能再接")
    },

    TestCase(name: "router_rejects_extra_modifiers_and_plain_keys") {
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(1, [])), nil,
                        "普通 s 不能被吞掉")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(0, [.control, .shift])), nil,
                        "Ctrl+Shift+A 不是本功能热键")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(1, [.command, .shift])), nil,
                        "Command+Shift+S 不是本功能热键")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(1, [.control, .command])), nil,
                        "Ctrl+Command+S 是录屏，不能被两个翻译路由误接")
        try expectEqual(DurnQuickTranslateRouter.action(for: qtSnapshot(2, .control)), nil,
                        "其它 control 组合不能误触发")
        // K-037：Caps Lock 亮灯时四个热键都必须照常工作。
        try expectEqual(DurnHotKeyCatalog.resolve(qtSnapshot(0, [.control, .capsLock])),
                        .copyTranslate)
    },

    TestCase(name: "ctrl_a_passes_through_without_explicit_translation_intent") {
        let policy = DurnQuickTranslatePolicy.self
        try expectEqual(policy.decision(action: .selection, settings: .default,
                                        reading: .empty), .passThrough,
                        "没有文本时必须放行，宿主 Ctrl+A 移到行首不能被吞")
        try expectEqual(policy.decision(action: .selection, settings: .default,
                                        reading: qtReading("Old copy", "clipboard", false)),
                        .passThrough,
                        "剪贴板是旧内容（changeCount 未变）不能算用户刚复制过")
        try expectEqual(policy.decision(action: .selection, settings: .default,
                                        reading: nil), .passThrough,
                        "连 reading 都没有时也必须放行")
    },

    TestCase(name: "ctrl_a_consumes_real_selection_or_fresh_copy") {
        let policy = DurnQuickTranslatePolicy.self
        try expectEqual(policy.decision(action: .selection, settings: .default,
                                        reading: qtReading("Hello", "axSelection", false)),
                        .consumeAndTranslate, "选中文字是最明确的意图")
        try expectEqual(policy.decision(action: .selection, settings: .default,
                                        reading: qtReading("Hello", "clipboard", true)),
                        .consumeAndTranslate, "剪贴板刚变化说明用户确实复制过")
    },

    TestCase(name: "screenshot_hotkey_consumes_even_without_reading") {
        try expectEqual(DurnQuickTranslatePolicy.decision(action: .screenshot,
                                                          settings: .default), .consumeAndTranslate,
                        "Command+S 截图翻译应直接接管")
        var off = DurnQuickTranslateSettings.default
        off.screenshotHotKeyEnabled = false
        try expectEqual(DurnQuickTranslatePolicy.decision(action: .screenshot,
                                                          settings: off), .disabled,
                        "关掉设置后 Command+S 必须真的失效")
    },

    TestCase(name: "settings_really_disable_actions") {
        var settings = DurnQuickTranslateSettings.default
        settings.selectionHotKeyEnabled = false
        try expectEqual(settings.isEnabled(.selection), false)
        try expectEqual(settings.isEnabled(.screenshot), true)
        try expectEqual(DurnQuickTranslatePolicy.decision(
            action: .selection, settings: settings,
            reading: qtReading("Hello", "axSelection", true)), .disabled,
                        "关闭开关后即使有选中文字也不能接管")
    },

    TestCase(name: "settings_store_roundtrips_in_isolated_root") {
        let root = qtTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        var settings = DurnQuickTranslateSettings.default
        settings.globalSelectionHotKeyEnabled = true
        settings.allowLLMForSelection = true
        settings.onlyConsumeWhenTextFound = false
        try expect(DurnQuickTranslateSettingsStore.save(settings, root: root),
                   "设置必须真写盘")
        let loaded = DurnQuickTranslateSettingsStore.load(root: root)
        try expectEqual(loaded, settings, "读回的设置必须与写入完全一致")
        try expect(FileManager.default.fileExists(
            atPath: DurnQuickTranslateSettingsStore.path(root: root)),
                   "设置文件路径必须真实存在")
    },

    TestCase(name: "corrupt_or_missing_settings_fall_back_to_safe_defaults") {
        let root = qtTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "not-json".write(toFile: DurnQuickTranslateSettingsStore.path(root: root),
                            atomically: true, encoding: .utf8)
        let loaded = DurnQuickTranslateSettingsStore.load(root: root)
        try expectEqual(loaded, .default, "坏文件必须回退到安全默认值")
        try expectEqual(loaded.globalSelectionHotKeyEnabled, false,
                        "默认值绝不能全局接管 Ctrl+A / Command+S")
    },

    TestCase(name: "throttle_dedupes_imk_and_carbon_same_keypress") {
        let throttle = DurnQuickTranslateThrottle()
        try expect(throttle.shouldPerform(.selection, now: 100), "首次必须放行")
        try expect(!throttle.shouldPerform(.selection, now: 100.1),
                   "350ms 内同动作重复触发必须被去重")
        try expect(throttle.shouldPerform(.screenshot, now: 100.1),
                   "不同动作不应互相抑制")
        try expect(throttle.shouldPerform(.selection, now: 100.5), "窗口后应重新放行")
        throttle.reset()
        try expect(throttle.shouldPerform(.selection, now: 100.51), "reset 后应立即可用")
    },

    TestCase(name: "selected_text_reader_prefers_ax_then_clipboard") {
        let ax = DurnSelectedTextReader.read(
            trusted: true, selection: { "  Selected text  " }, clipboard: { "Copied" },
            generation: { 9 }, baseline: 8)
        try expectEqual(ax.channel, "axSelection", "授权时应优先读选中文字")
        try expectEqual(ax.text, "  Selected text  ")
        try expect(ax.accessibilityTrusted, "授权状态必须如实")
        try expect(ax.hasExplicitIntent, "选中文字永远算明确意图")

        let clip = DurnSelectedTextReader.read(
            trusted: false, selection: { nil }, clipboard: { "Copied" },
            generation: { 9 }, baseline: 8)
        try expectEqual(clip.channel, "clipboard", "未授权必须退回剪贴板")
        try expectEqual(clip.text, "Copied")
        try expect(!clip.accessibilityTrusted, "未授权不能谎报已授权")
        try expect(clip.hasExplicitIntent, "剪贴板刚变化算明确意图")

        let empty = DurnSelectedTextReader.read(
            trusted: false, selection: { nil }, clipboard: { "" },
            generation: { 9 }, baseline: 8)
        try expectEqual(empty.channel, "none", "没有文本必须如实为 none")
        try expect(!empty.hasText, "不能伪造文本")
        try expect(!empty.hasExplicitIntent, "没有文本不能算有翻译意图")
    },

    TestCase(name: "llm_fallback_only_after_real_system_translation_failure") {
        let ok = DurnTranslationOutcome(channel: "apple", status: "ok",
                                        translated: "你好", detail: "")
        let missing = DurnTranslationOutcome(channel: "apple", status: "languagePackMissing",
                                             detail: "语言包未下载")
        try expect(!DurnQuickTranslateChain.needsLLMFallback(ok, allow: true),
                   "系统翻译成功就不该再走 LLM")
        try expect(DurnQuickTranslateChain.needsLLMFallback(missing, allow: true),
                   "系统翻译真实失败才允许兜底")
        try expect(!DurnQuickTranslateChain.needsLLMFallback(missing, allow: false),
                   "Ctrl+A 默认关闭兜底时绝不偷偷用 LLM")
    },

    TestCase(name: "final_translation_never_falls_back_to_original_text") {
        let missing = DurnTranslationOutcome(channel: "apple", status: "languagePackMissing",
                                             detail: "语言包未下载")
        let failed = DurnTranslationOutcome(channel: "llm", status: "requestFailed",
                                            detail: "超时")
        let empty = DurnQuickTranslateChain.finalTranslation(apple: missing, llm: failed)
        try expectEqual(empty.text, "", "两级都失败必须为空，绝不回填原文")
        try expectEqual(empty.channel, "none")

        let llmOK = DurnTranslationOutcome(channel: "llm", status: "ok",
                                           translated: "早上好", detail: "")
        let viaLLM = DurnQuickTranslateChain.finalTranslation(apple: missing, llm: llmOK)
        try expectEqual(viaLLM.channel, "LLM API", "通道必须如实标注，不能冒充系统翻译")
        try expectEqual(viaLLM.text, "早上好")

        let appleOK = DurnTranslationOutcome(channel: "apple", status: "ok",
                                             translated: "早上好", detail: "")
        let viaApple = DurnQuickTranslateChain.finalTranslation(apple: appleOK, llm: llmOK)
        try expectEqual(viaApple.channel, "系统翻译", "系统翻译优先")
    },

    TestCase(name: "chain_steps_record_every_stage_honestly") {
        let apple = DurnTranslationOutcome(channel: "apple", status: "languagePackMissing",
                                           detail: "未下载")
        let llm = DurnTranslationOutcome(channel: "llm", status: "ok",
                                         translated: "早上好", detail: "真实响应")
        let steps = DurnQuickTranslateChain.steps(action: .screenshot,
                                                  ocrText: "Good morning",
                                                  apple: apple, llm: llm)
        try expectEqual(steps.map(\.stage), ["ocr", "apple", "llm"],
                        "截屏链路必须完整记录三级")
        try expectEqual(steps[0].status, "ok")
        try expectEqual(steps[1].status, "languagePackMissing",
                        "系统翻译失败状态不能被美化成 ok")
        try expectEqual(steps[2].status, "ok")

        let blank = DurnQuickTranslateChain.steps(action: .screenshot, ocrText: "",
                                                  apple: nil, llm: nil)
        try expectEqual(blank.first?.status, "noText", "OCR 空文本必须如实")
    },

    TestCase(name: "llm_safe_summary_never_exposes_api_key") {
        let config = DurnLLMConfig(endpoint: "http://localhost:11434/v1/chat/completions",
                                   model: "qwen3.5", apiKey: "SUPER_SECRET_VALUE")
        try expect(!config.safeSummary.contains("SUPER_SECRET_VALUE"),
                   "摘要里绝不能出现密钥")
        try expect(config.safeSummary.contains("已配置密钥"), "但要如实提示已配置")
        try expect(DurnCaptureConfig.defaultLLMEndpoint.hasSuffix("/v1/chat/completions"),
                   "默认端点必须是 OpenAI 兼容路径")
    },

    TestCase(name: "global_hotkey_default_does_not_hijack_save_or_line_start") {
        let settings = DurnQuickTranslateSettings.default
        try expect(settings.globalHotKeysEnabled, "Ctrl+1 / Ctrl+Command+S 全局注册默认开启")
        try expect(!settings.globalSelectionHotKeyEnabled,
                   "Ctrl+A / Command+S 全局注册默认必须关闭，否则宿主行首与保存被无条件接管")
        try expect(settings.onlyConsumeWhenTextFound,
                   "IMK 通道默认只在有文本时消费 Ctrl+A")
        try expect(!settings.allowLLMForSelection,
                   "Ctrl+A 默认不得拿 LLM 译文冒充系统默认翻译")
        try expect(settings.captureHotKeyEnabled && settings.recordingHotKeyEnabled,
                   "Ctrl+1 截图与 Ctrl+Command+S 录屏默认启用")
    },

    TestCase(name: "legacy_six_key_settings_migrate_without_losing_preferences") {
        let root = qtTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let legacy = """
        {"selectionHotKeyEnabled":false,"screenshotHotKeyEnabled":false,
         "globalHotKeysEnabled":false,"globalSelectionHotKeyEnabled":true,
         "allowLLMForSelection":true,"onlyConsumeWhenTextFound":false}
        """
        try legacy.write(toFile: DurnQuickTranslateSettingsStore.path(root: root),
                         atomically: true, encoding: .utf8)
        let loaded = DurnQuickTranslateSettingsStore.load(root: root)
        try expectEqual(loaded.selectionHotKeyEnabled, false, "旧偏好不能回退默认值")
        try expectEqual(loaded.screenshotHotKeyEnabled, false)
        try expectEqual(loaded.globalSelectionHotKeyEnabled, true)
        try expectEqual(loaded.allowLLMForSelection, true)
        try expectEqual(loaded.onlyConsumeWhenTextFound, false)
        try expect(loaded.captureHotKeyEnabled && loaded.recordingHotKeyEnabled,
                   "缺的两个新键要补上安全默认（启用）")
    }
])
