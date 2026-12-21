import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

let keyEventSuite = TestSuite(name: "KeyEvents", cases: [
    TestCase(name: "maps_letters_to_lowercase_key_input") {
        let input = KeyEventMapper.keyInput(keyCode: 45, charactersIgnoringModifiers: "N")
        try expectEqual(input?.key, "n")
        try expectEqual(input?.eventType, .keyDown)
        try expect(input?.modifiers.isEmpty == true, "plain letter must not carry modifiers")
    },

    TestCase(name: "maps_digits_and_punctuation_for_url_and_filename_input") {
        let digit = KeyEventMapper.keyInput(keyCode: 18, charactersIgnoringModifiers: "1")
        try expectEqual(digit?.key, "1")
        // 组合串中间输入标点必须进入会话，不能再被事件层丢掉。
        try expectEqual(KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: ",")?.key, ",")
        try expectEqual(KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "/")?.key, "/")
        try expectEqual(KeyEventMapper.keyInput(keyCode: 18, charactersIgnoringModifiers: "1",
                                                characters: "!", modifiers: [.shift])?.key, "!")
        try expect(KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "ab") == nil, "multi-character must be ignored")
        try expect(KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: nil) == nil, "nil characters must be ignored")
    },

    TestCase(name: "maps_all_special_keys_used_by_session") {
        let expected: [UInt16: String] = [
            49: "space", 36: "return", 76: "enter", 53: "escape",
            51: "backspace", 117: "delete", 126: "up", 125: "down",
            123: "left", 124: "right", 48: "tab", 115: "home", 119: "end"
        ]
        for (keyCode, name) in expected {
            try expectEqual(KeyEventMapper.keyInput(keyCode: keyCode, charactersIgnoringModifiers: "x")?.key, name)
        }
    },

    TestCase(name: "english_enter_always_commits_raw_composition") {
        // 系统拼音通行行为：英文组合串回车原样上屏，不区分终端与普通输入框。
        try expect(DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "phase"),
                   "普通输入框里 phase 回车必须上「phase」")
        try expect(DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "git"),
                   "终端里也必须原样上屏命令片段")
        // 中文态、非 ASCII、空组合都不适用这条规则。
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .chinese, composition: "nihao"),
                   "中文态回车保持会话语义")
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "你好"),
                   "非 ASCII 组合不走原样英文上屏")
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: ""),
                   "空组合回车必须交还宿主执行")
        // Shift+Enter 是宿主软换行、Command+Enter 是宿主提交快捷键：
        // 输入法不能抢先按「原样英文上屏」消费，否则宿主永远收不到这个组合。
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "phase", modifiers: [.shift]),
                   "Shift+Enter 必须交给宿主换行")
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "phase", modifiers: [.command]),
                   "Command+Enter 必须交给宿主")
        try expect(!DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "phase", modifiers: [.option]),
                   "Option+Enter 必须交给宿主")
        try expect(DurnInputController.shouldCommitRawEnglishComposition(
            mode: .english, composition: "phase", modifiers: []),
                   "无修饰键回车仍按英文原样上屏")
    },

    TestCase(name: "terminal_tab_commits_composition_before_forwarding") {
        try expect(DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: "tab", modifiers: [], composition: "git", isCLIHost: true),
                   "终端组合中 Tab 必须先上屏再交给 shell")
        try expect(!DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: "tab", modifiers: [], composition: "git", isCLIHost: false),
                   "非 CLI 宿主 Tab 仍是候选详情")
        try expect(!DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: "tab", modifiers: [], composition: "", isCLIHost: true),
                   "空组合 Tab 必须直接交给终端补全")
        try expect(!DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: "tab", modifiers: [.shift], composition: "git", isCLIHost: true),
                   "Shift+Tab 保留候选详情入口")
        try expect(!DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: "tab", modifiers: [.control], composition: "git", isCLIHost: true),
                   "Ctrl+Tab 不能被输入法改写")
    },

    TestCase(name: "terminal_space_commit_keeps_chinese_candidate") {
        // 终端类宿主的中文空格上屏：中文候选必须原样上屏，不能因为补分隔符
        // 变成「你好 」或在选中候选前就被当成命令片段原样提交。
        let session = InputSession()
        for character in "nihao" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        let hadComposition = !session.composition.isEmpty
        let output = session.handle(KeyInput(key: "space"))
        try expectEqual(output.committedText, "你好")
        try expect(!DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: "space", modifiers: [], mode: .chinese,
            hadComposition: hadComposition,
            committedText: output.committedText,
            remainingComposition: output.composition,
            isCLIHost: true),
                   "中文候选上屏后不能再补分隔空格")
    },

    TestCase(name: "terminal_space_keeps_ascii_command_literal_until_commit") {
        // 中文态在终端敲 `git commit`：非拼音串里的空格属于命令本身，
        // 会话把整串累积成 `git commit`，由回车一次上屏；空格不再提前提交
        // 半截命令（旧行为是提交 git 再由控制器补空格，多个词时仍会错位）。
        let session = InputSession()
        for character in "git" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        let hadComposition = !session.composition.isEmpty
        let output = session.handle(KeyInput(key: "space"))
        try expectEqual(output.committedText, nil)
        try expectEqual(session.composition, "git ")
        for character in "commit" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        try expectEqual(session.composition, "git commit")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "git commit")
        // 控制器补空格逻辑仍只服务「空格确实提交了 ASCII 片段」的路径
        // （英文态补全、候选上屏）：这里用显式提交结果直接验证谓词本身。
        try expect(DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: "space", modifiers: [], mode: .chinese,
            hadComposition: hadComposition,
            committedText: "git",
            remainingComposition: "",
            isCLIHost: true),
                   "终端命令片段空格上屏后必须补分隔空格")
        // 普通输入框空格仍是纯选词键，不能偷偷改字。
        try expect(!DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: "space", modifiers: [], mode: .chinese,
            hadComposition: hadComposition,
            committedText: "git",
            remainingComposition: "",
            isCLIHost: false),
                   "非 CLI 宿主不补空格")
    },

    TestCase(name: "terminal_space_commit_separator_edge_cases") {
        func should(_ key: String = "space",
                    _ modifiers: Set<KeyModifier> = [],
                    _ mode: InputMode = .chinese,
                    hadComposition: Bool = true,
                    committed: String? = "git",
                    remaining: String = "",
                    cli: Bool = true) -> Bool {
            DurnInputController.shouldAppendSpaceAfterCLICommit(
                key: key, modifiers: modifiers, mode: mode,
                hadComposition: hadComposition, committedText: committed,
                remainingComposition: remaining, isCLIHost: cli)
        }
        try expect(!should(hadComposition: false), "空组合按空格是宿主空格，不补")
        try expect(!should(remaining: "it"), "部分上屏不能提前补空格")
        try expect(!should(committed: "你好"), "中文候选不补空格")
        try expect(!should(committed: "git "), "已有空格不重复补")
        try expect(!should(committed: nil), "没有上屏文本不补")
        try expect(!should("space", [.option]), "Shift+Option+Space 是模式切换")
        try expect(!should("space", [.option, .shift]), "Shift+Option+Space 是模式切换")
        try expect(should("space", [.capsLock]), "Caps Lock 电平不阻断终端分隔空格")
        try expect(!should("space", [], .english), "英文模式由 englishSpaced 负责")
        try expect(!should(cli: false), "非 CLI 宿主不补")
    },

    TestCase(name: "propagates_modifier_flags") {
        let combined: KeyEventModifiers = [.shift, .control, .option, .command, .capsLock]
        let input = KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "a", modifiers: combined)
        try expectEqual(input?.modifiers, Set([.shift, .control, .option, .command, .capsLock]))
    },

    TestCase(name: "shift_option_space_maps_to_session_mode_toggle") {
        let mapped = KeyEventMapper.keyInput(
            keyCode: 49, charactersIgnoringModifiers: " ", modifiers: [.option, .shift])
        guard let input = mapped else {
            throw AssertionFailure(message: "shift+option+space did not map", file: #file, line: #line)
        }
        try expectEqual(input.key, "space")
        let session = InputSession()
        let output = session.handle(input)
        try expect(output.handled, "session must consume shift+option+space")
        try expectEqual(output.mode, .english)
        // 仅 Option+Space 不再切换。
        let plain = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(!plain.handled, "plain option+space must not switch")
        try expectEqual(session.configuration.mode, .english)
    },

    /// 用户 2026-11-28 反馈「he 按 1 没反应 / zi 按 1 没反应」。
    /// 这里锁死事件层的真实路由：候选窗可见时裸数字键必须原样到达会话，
    /// 既不能被 Ctrl+1 等热键吞掉，也不能被 -/= 方向键映射改写。
    TestCase(name: "bare_digit_reaches_session_while_candidates_visible") {
        let snapshot = DurnKeyEventSnapshot(
            keyCode: 18, characters: "1", charactersIgnoringModifiers: "1",
            composition: "he", candidateCount: 5, panelVisible: true
        )
        let mapped = DurnInputController.keyInput(for: snapshot)
        try expectEqual(mapped?.key, "1")
        try expect(mapped?.modifiers.isEmpty == true, "裸 1 不能带任何修饰键")
        try expect(DurnHotKeyCatalog.resolve(snapshot) == nil,
                   "裸 1 不能被 Ctrl+1 等热键命中")
        try expect(DurnFunctionShortcutCatalog.resolve(snapshot) == nil,
                   "裸 1 不能被 Ctrl+Option 功能快捷键命中")

        // 同时验证数字键与空格在真实会话里都能上屏第一列第一项。
        let session = InputSession(chineseEngine: DurnNativeEngine())
        _ = session.handle(KeyInput(key: "h"))
        let output = session.handle(KeyInput(key: "e"))
        guard let first = output.candidates.first?.content.primary else {
            throw AssertionFailure(message: "he must produce candidates", file: #file, line: #line)
        }
        let committed = session.handle(KeyInput(key: "1"))
        try expectEqual(committed.committedText, first)
        try expectEqual(committed.composition, "")
    },

    TestCase(name: "mode_switch_matches_real_key_combinations") {
        // 真实路由：中英切换必须恰好是 Shift+Option+Space。
        let shiftOption = KeyInput(key: "space", modifiers: [.option, .shift])
        try expectEqual(
            DurnInputController.modeSwitchTrigger(for: shiftOption, shortcut: .optionSpace),
            .optionSpace, "Shift+Option+Space 必须切换中英")
        // 只按 Option+Space 不再切换。
        let option = KeyInput(key: "space", modifiers: [.option])
        try expectEqual(
            DurnInputController.modeSwitchTrigger(for: option, shortcut: .optionSpace),
            nil, "仅 Option+Space 不能切换")
        try expectEqual(
            DurnInputController.modeSwitchTrigger(
                for: KeyInput(key: "space", modifiers: [.option, .shift, .command]),
                shortcut: .optionSpace),
            nil, "Command+Shift+Option+Space 不能切换")
        try expectEqual(
            DurnInputController.modeSwitchTrigger(
                for: KeyInput(key: "space", modifiers: [.shift]),
                shortcut: .optionSpace),
            nil, "单独 Shift 不能切换")
        // Control+Space 默认无效，只有显式设置后才生效。
        let control = KeyInput(key: "space", modifiers: [.control])
        try expectEqual(
            DurnInputController.modeSwitchTrigger(for: control, shortcut: .optionSpace),
            nil, "默认 Shift+Option+Space 配置下 Control+Space 不切换")
        try expectEqual(
            DurnInputController.modeSwitchTrigger(for: control, shortcut: .controlSpace),
            .controlSpace, "显式选择 Control+Space 后才切换")
        try expectEqual(
            DurnInputController.modeSwitchTrigger(
                for: KeyInput(key: "a", modifiers: [.option, .shift]), shortcut: .optionSpace),
            nil, "只有空格才是切换键")
    }
])
