import Foundation
import ObjectiveC
import InputMethodKit
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

// K-037 回归：Caps Lock 是电平开关、中英互切、全新会话、宿主 marked text 清空、
// 英文态只输出 ASCII、忽略大写锁定、不影响 K-035 热键。

/// 固定候选引擎：故意混入汉字与 ASCII，用来真验证 .english 归一化过滤汉字。
private final class CapsLockFixedEngine: InputEngine {
    let identifier = "test.capslock"
    let isAvailable = true
    var statusMessage: String { "caps lock test engine" }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        let words = ["你好", "汉字", "hello", "help"]
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_caps_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: "probe"),
                metadata: CandidateMetadata(source: "test.capslock", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .prefix, trigger: request.input,
                                      score: 0.9 - Double(index) * 0.05),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

private func capsState(_ caps: Bool, _ shift: Bool = false,
                       _ other: Bool = false) -> DurnCapsLockFlagState {
    DurnCapsLockFlagState(capsLock: caps, shift: shift, otherFunctionalModifiers: other)
}

private func capsSnapshot(_ characters: String, _ ignoring: String,
                          _ modifiers: KeyEventModifiers,
                          _ mode: InputMode = .english) -> DurnKeyEventSnapshot {
    DurnKeyEventSnapshot(keyCode: 0, characters: characters,
                         charactersIgnoringModifiers: ignoring,
                         modifiers: modifiers, mode: mode)
}

let capsLockSuite = TestSuite(name: "CapsLock", cases: [
    TestCase(name: "both_caps_lock_edges_trigger_a_switch") {
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(true),
                                                  shiftShortcutEnabled: false), .capsLock,
                        "按第一下（灯亮）必须切")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(true),
                                                  current: capsState(false),
                                                  shiftShortcutEnabled: false), .capsLock,
                        "按第二下（灯灭）也必须切，旧实现只认上升沿")
        try expect(DurnCapsLockPolicy.isEdge(previous: true, current: true) == false,
                   "电平未变化不算边沿")
    },

    TestCase(name: "duplicate_flags_changed_delivery_is_ignored") {
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(true),
                                                  current: capsState(true),
                                                  shiftShortcutEnabled: true), .none,
                        "系统重复投递同一电平不能误切")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(false),
                                                  shiftShortcutEnabled: false), .none,
                        "空闲帧不能触发")
    },

    TestCase(name: "shift_shortcut_requires_explicit_setting_and_clean_modifiers") {
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(false, true),
                                                  shiftShortcutEnabled: true), .shiftShortcut,
                        "显式开启「单击 Shift」时才生效")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(false, true),
                                                  shiftShortcutEnabled: false), .none,
                        "默认不能接管单击 Shift")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(false, true, true),
                                                  shiftShortcutEnabled: true), .none,
                        "Control/Option/Command 同时按下不能算单击 Shift")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false, true),
                                                  current: capsState(false),
                                                  shiftShortcutEnabled: true), .none,
                        "松手不能再次切换")
    },

    TestCase(name: "shift_shortcut_still_works_while_caps_lock_is_lit") {
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(true),
                                                  current: capsState(true, true),
                                                  shiftShortcutEnabled: true), .shiftShortcut,
                        "Caps Lock 灯亮不能让单击 Shift 失效（旧实现的真实 bug）")
    },

    TestCase(name: "caps_lock_edge_wins_over_simultaneous_shift") {
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(true, true),
                                                  shiftShortcutEnabled: true), .capsLock,
                        "一次物理按键只能切一次，不能 caps + shift 切两回")
    },

    TestCase(name: "shift_release_no_longer_toggles_punctuation") {
        // 用户反馈：松开 Shift 切全/半角太容易误触，已改为 Shift+Ctrl+. 复合键。
        // flagsChanged 策略必须不再产生任何标点切换动作。
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false, true),
                                                  current: capsState(false),
                                                  shiftShortcutEnabled: false), .none,
                        "松开 Shift 不能再切全/半角")
        try expectEqual(DurnCapsLockPolicy.decide(previous: capsState(false),
                                                  current: capsState(false, true),
                                                  shiftShortcutEnabled: false), .none,
                        "按下 Shift 同样不能切全/半角")
    },

    TestCase(name: "target_mode_toggles_both_ways") {
        try expectEqual(DurnCapsLockPolicy.targetMode(current: .chinese), .english)
        try expectEqual(DurnCapsLockPolicy.targetMode(current: .english), .chinese)
        try expectEqual(DurnCapsLockPolicy.outputScript(for: .english,
                                                        chineseScript: .simplified), .english)
        try expectEqual(DurnCapsLockPolicy.outputScript(for: .chinese,
                                                        chineseScript: .traditional), .traditional,
                        "回中文要恢复用户原本的繁体偏好")
    },

    TestCase(name: "caps_lock_characters_are_normalized_to_lowercase") {
        let normalized = DurnCapsLockPolicy.normalizedCharacters(
            characters: "A", ignoringModifiers: "a", modifiers: [.capsLock])
        try expectEqual(normalized.characters, "a", "灯亮不能产生全大写副作用")
        try expect(!normalized.modifiers.contains(.capsLock),
                   "KeyInput 里不应再带 capsLock 位")
        let shifted = DurnCapsLockPolicy.normalizedCharacters(
            characters: "A", ignoringModifiers: "a", modifiers: [.capsLock, .shift])
        try expectEqual(shifted.characters, "A", "Shift 是用户主动按的，仍出大写")
        let plain = DurnCapsLockPolicy.normalizedCharacters(
            characters: "A", ignoringModifiers: "a", modifiers: [.shift])
        try expectEqual(plain.characters, "A", "不带 capsLock 的普通 Shift 不受影响")
    },

    TestCase(name: "controller_event_layer_ignores_caps_lock_case") {
        let caps = DurnInputController.keyInput(for: capsSnapshot("A", "a", [.capsLock]))
        try expectEqual(caps?.key, "a", "英文态灯亮时的字母必须按正常大小写输入")
        try expect(!(caps?.modifiers.contains(.capsLock) ?? true),
                   "事件层必须抹掉 capsLock 修饰位")
        let shift = DurnInputController.keyInput(for: capsSnapshot("A", "a", [.shift]))
        try expectEqual(shift?.key, "A", "Shift 仍出大写")
    },

    TestCase(name: "punctuation_survives_caps_lock_normalization") {
        let dot = DurnKeyEventSnapshot(keyCode: 47, characters: ".",
                                       charactersIgnoringModifiers: ".",
                                       modifiers: [.capsLock], composition: "hel",
                                       mode: .english)
        let mapped = DurnInputController.keyInput(for: dot)
        try expectEqual(mapped?.key, ".", "Caps Lock 不能破坏网址 / 文件名里的标点")
    },

    TestCase(name: "fresh_mode_clears_dirty_composition_and_candidates") {
        let engine = CapsLockFixedEngine()
        let session = InputSession(chineseEngine: engine, englishEngine: engine)
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        try expect(!session.composition.isEmpty, "先造出真实的脏组合串")
        try expect(!session.candidates.isEmpty, "先造出真实的候选列表")
        let output = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        try expectEqual(session.composition, "", "组合串必须清空")
        try expectEqual(session.rawComposition, "", "原始组合串必须清空")
        try expect(session.candidates.isEmpty, "候选列表必须清空")
        try expect(output.candidates.isEmpty, "输出里的候选也必须为空")
        try expectEqual(output.state, .idle, "会话必须回到 idle")
        try expectEqual(session.focus, .list, "右侧焦点必须退回左侧")
        try expect(session.relatedCandidates.isEmpty, "右侧相关候选必须清空")
        try expectEqual(session.configuration.mode, .english)
        try expectEqual(session.configuration.outputScript, .english,
                        "英文态必须接上只输出 ASCII 的硬约束")
    },

    TestCase(name: "second_switch_returns_to_chinese_and_restores_user_script") {
        let engine = CapsLockFixedEngine()
        let session = InputSession(chineseEngine: engine, englishEngine: engine)
        _ = session.switchToFreshMode(.english, chineseOutputScript: .traditional)
        let second = session.switchToFreshMode(.chinese, chineseOutputScript: .traditional)
        try expectEqual(second.mode, .chinese)
        try expectEqual(session.configuration.outputScript, .traditional,
                        "不能擅自把用户的繁体偏好改成简体")
        try expectEqual(session.composition, "")
    },

    TestCase(name: "fresh_mode_clears_previous_punctuation_memory") {
        // 全角状态下切换中英：英文态保持 ASCII，切回中文后必须立刻恢复全角，
        // 不能沿用「上一段是 ASCII 分隔符 → 标点保持半角」的记忆。
        let session = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth),
            chineseEngine: CapsLockFixedEngine())
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        for character in "abc" { _ = session.handle(KeyInput(key: String(character))) }
        try expectEqual(session.handle(KeyInput(key: ".")).committedText, "abc.")
        _ = session.switchToFreshMode(.chinese, chineseOutputScript: .simplified)
        try expectEqual(session.handle(KeyInput(key: ",")).committedText, "，",
                        "切换后第一次标点必须是中文全角")
    },

    TestCase(name: "fresh_mode_restarts_quote_pairing") {
        // 引号成对交替属于上一输入状态的记忆：切换中英后第一下引号必须重新是左引号，
        // 否则用户会得到一个孤立的右引号。
        let session = InputSession(
            configuration: SessionConfiguration(punctuationWidth: .fullWidth))
        try expectEqual(session.handle(KeyInput(key: "\"")).committedText, "“")
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        _ = session.switchToFreshMode(.chinese, chineseOutputScript: .simplified)
        try expectEqual(session.handle(KeyInput(key: "\"")).committedText, "“",
                        "切换后必须重新从左引号开始")
        try expectEqual(session.handle(KeyInput(key: "\"")).committedText, "”",
                        "同一模式内仍按成对交替")
    },

    TestCase(name: "fresh_mode_keeps_punctuation_width") {
        // 宽度是持久化的中文态状态，跨模式切换必须原样保留。
        let session = InputSession()
        try expectEqual(session.togglePunctuationWidth(), .fullWidth)
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        try expectEqual(session.configuration.punctuationWidth, .fullWidth,
                        "切中英不能把用户选的全/半角状态清掉")
        _ = session.switchToFreshMode(.chinese, chineseOutputScript: .simplified)
        try expectEqual(session.configuration.punctuationWidth, .fullWidth,
                        "切回中文也不能把显式宽度改回默认半角")
    },

    TestCase(name: "chinese_mode_never_inherits_english_output_hard_constraint") {
        // 设置「输出脚本 = 英文」时切回中文：中文态不能继续沿用 .english，
        // 否则 ScriptNormalizer 会把全部汉字候选过滤掉（用户看到「中文没候选」）。
        let engine = CapsLockFixedEngine()
        let session = InputSession(chineseEngine: engine, englishEngine: engine)
        _ = session.switchToFreshMode(.english, chineseOutputScript: .english)
        try expectEqual(session.configuration.outputScript, .english)
        let back = session.switchToFreshMode(.chinese, chineseOutputScript: .english)
        try expectEqual(back.mode, .chinese)
        try expectEqual(session.configuration.outputScript, .simplified,
                        "中文态必须回落到用户的中文简繁偏好（默认简体）")
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        let texts = session.candidates.map(\.content.primary)
        try expect(texts.contains("你好"), "中文态必须真实召回汉字候选，实际 \(texts)")

        // 热重载配置（apply）同样不能把设置里的 .english 灌进中文态。
        var configuration = SessionConfiguration(sessionID: "s", mode: .chinese)
        configuration.outputScript = .english
        session.apply(configuration)
        try expectEqual(session.configuration.outputScript, .simplified)
    },

    TestCase(name: "english_mode_filters_all_chinese_candidates") {
        let engine = CapsLockFixedEngine()
        let session = InputSession(chineseEngine: engine, englishEngine: engine)
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        for character in "hel" { _ = session.handle(KeyInput(key: String(character))) }
        let texts = session.candidates.map(\.content.primary)
        try expect(!texts.isEmpty, "英文态仍应给出真实英文候选")
        try expect(texts.allSatisfy { ScriptNormalizer.isASCII($0) },
                   "英文态不能漏出任何汉字候选")
        try expect(!texts.contains("你好") && !texts.contains("汉字"),
                   "固定中文候选必须被 ScriptNormalizer 过滤")
        let committed = session.handle(KeyInput(key: "return")).committedText ?? ""
        try expect(ScriptNormalizer.isASCII(committed), "上屏文本也必须是纯 ASCII")
    },

    TestCase(name: "host_sync_really_clears_marked_text") {
        let output = SessionOutput(handled: true, state: .idle, mode: .english)
        var marked = "<not-called>"
        var inserted = ""
        let written = DurnCapsLockHostSync.apply(output,
                                                 setMarkedText: { marked = $0 },
                                                 insertText: { inserted = $0 })
        try expectEqual(written, "", "返回的 marked text 必须是空串")
        try expectEqual(marked, "", "宿主 setMarkedText 必须被真调用且写入空串")
        try expectEqual(inserted, "", "切换模式不能顺手插入任何文本")
    },

    TestCase(name: "host_sync_still_commits_real_text_on_normal_path") {
        let output = SessionOutput(handled: true, state: .idle,
                                   composition: "abc", committedText: "abc")
        var marked = "<not-called>"
        var inserted = ""
        _ = DurnCapsLockHostSync.apply(output,
                                       setMarkedText: { marked = $0 },
                                       insertText: { inserted = $0 })
        try expectEqual(marked, "", "上屏前先清 marked text")
        try expectEqual(inserted, "abc", "复用同一函数不能破坏正常上屏链路")
    },

    TestCase(name: "k039_four_hot_keys_survive_caps_lock_lit") {
        // K-039：Caps Lock 是中英切换电平开关，亮灯时四个动作都必须照常命中。
        let cases: [(UInt16, KeyEventModifiers, DurnHotKeyID)] = [
            (0, [.control, .capsLock], .copyTranslate),
            (1, [.command, .capsLock], .screenshotTranslate),
            (18, [.control, .capsLock], .screenshot),
            (1, [.control, .command, .capsLock], .screenRecording),
            (24, [.control, .shift, .capsLock], .composeSelectionWord)
        ]
        for (keyCode, mods, expected) in cases {
            let snapshot = DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                                                charactersIgnoringModifiers: nil,
                                                modifiers: mods, mode: .english)
            try expectEqual(DurnHotKeyCatalog.resolve(snapshot), expected,
                            "英文态灯亮时 \(expected.rawValue) 不能失效")
        }
        let withShift = DurnKeyEventSnapshot(keyCode: 18, characters: "1",
                                             charactersIgnoringModifiers: "1",
                                             modifiers: [.control, .capsLock, .shift])
        try expectEqual(DurnHotKeyCatalog.resolve(withShift), nil,
                        "Shift 仍必须被严格排除")
    },

    TestCase(name: "imk_recognized_events_include_flags_changed") {
        // 实机故障根因回归：IMK 只转发 recognizedEvents 声明过的事件；
        // 默认只有 keyDown 时 Caps Lock 的 flagsChanged 根本到不了 handleFlagsChanged。
        let mask = DurnInputController.recognizedEventMask
        try expect(mask.contains(.flagsChanged),
                   "必须订阅 flagsChanged，否则 Caps Lock 中英切换永远不触发")
        try expect(mask.contains(.keyDown), "普通按键必须继续走 IMK 处理")
        // recognizedEvents 是 NSObject 分类上的方法，Swift 里写 override 可能只声明新方法。
        // 必须在 ObjC 派发层确认 IMP 真的被替换，否则运行时仍按 keyDown-only 分发。
        let selector = NSSelectorFromString("recognizedEvents:")
        let base = class_getMethodImplementation(IMKInputController.self, selector)
        let actual = class_getMethodImplementation(DurnInputController.self, selector)
        try expect(actual != base, "recognizedEvents 的 Swift 实现必须真正挂到 ObjC 派发表")
    },

    TestCase(name: "settings_apply_does_not_reset_runtime_english_mode") {
        let engine = CapsLockFixedEngine()
        let session = InputSession(chineseEngine: engine, englishEngine: engine)
        _ = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        // 模拟设置热重载 / 切换输入框后的重新 apply：默认偏好仍是中文。
        session.apply(SessionConfiguration.applying(DurnSettings.default))
        try expectEqual(session.configuration.mode, .english,
                        "热重载不能把用户刚切出的英文态打回中文")
        try expectEqual(session.configuration.outputScript, .english,
                        "英文态必须继续带只输出 ASCII 的硬约束")
        for character in "hel" { _ = session.handle(KeyInput(key: String(character))) }
        let texts = session.candidates.map(\.content.primary)
        try expect(!texts.isEmpty && texts.allSatisfy { ScriptNormalizer.isASCII($0) },
                   "热重载后英文态不能漏出汉字候选")
    },

    TestCase(name: "caps_lock_shortcut_option_removed_from_settings") {
        try expect(!DurnModeSwitchShortcut.allCases.contains { $0.rawValue == "capsLock" },
                   "旧设置项会与独立生效的 Caps Lock 形成重复且无效的开关")
        try expectEqual(DurnSettings.default.modeSwitchShortcut, .optionSpace,
                        "附加快捷键默认仍是 Option+Space")
    },

    TestCase(name: "legacy_settings_json_with_caps_lock_falls_back_safely") {
        guard let data = try? JSONEncoder().encode(DurnSettings.default),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AssertionFailure(message: "无法构造历史 settings 快照", file: #file, line: #line)
        }
        object["modeSwitchShortcut"] = "capsLock"
        object["pageSize"] = 7
        guard let legacy = try? JSONSerialization.data(withJSONObject: object),
              let decoded = try? JSONDecoder().decode(DurnSettings.self, from: legacy) else {
            throw AssertionFailure(message: "历史快照解码失败", file: #file, line: #line)
        }
        try expectEqual(decoded.modeSwitchShortcut, .optionSpace,
                        "旧值安全回退，而 Caps Lock 本身依然独立生效")
        try expectEqual(decoded.pageSize, 7, "不能因为一个非法枚举值把整套偏好清空")
    }
])
