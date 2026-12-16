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

    TestCase(name: "terminal_space_commit_adds_separator_after_ascii_command") {
        // 用户实测：中文态在终端敲 `git commit`，空格只上屏原串不补空格，
        // 结果粘成 `gitcommit`。终端上屏纯 ASCII 命令片段后必须补回这个词间空格。
        let session = InputSession()
        for character in "git" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        let hadComposition = !session.composition.isEmpty
        let output = session.handle(KeyInput(key: "space"))
        try expectEqual(output.committedText, "git")
        try expect(DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: "space", modifiers: [], mode: .chinese,
            hadComposition: hadComposition,
            committedText: output.committedText,
            remainingComposition: output.composition,
            isCLIHost: true),
                   "终端命令片段空格上屏后必须补分隔空格")
        // 普通输入框空格仍是纯选词键，不能偷偷改字。
        try expect(!DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: "space", modifiers: [], mode: .chinese,
            hadComposition: hadComposition,
            committedText: output.committedText,
            remainingComposition: output.composition,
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
        try expect(!should("space", [.option]), "Option+Space 是模式切换")
        try expect(should("space", [.capsLock]), "Caps Lock 电平不阻断终端分隔空格")
        try expect(!should("space", [], .english), "英文模式由 englishSpaced 负责")
        try expect(!should(cli: false), "非 CLI 宿主不补")
    },

    TestCase(name: "propagates_modifier_flags") {
        let combined: KeyEventModifiers = [.shift, .control, .option, .command, .capsLock]
        let input = KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "a", modifiers: combined)
        try expectEqual(input?.modifiers, Set([.shift, .control, .option, .command, .capsLock]))
    },

    TestCase(name: "option_space_maps_to_session_mode_toggle") {
        let mapped = KeyEventMapper.keyInput(keyCode: 49, charactersIgnoringModifiers: " ", modifiers: [.option])
        guard let input = mapped else {
            throw AssertionFailure(message: "option+space did not map", file: #file, line: #line)
        }
        try expectEqual(input.key, "space")
        let session = InputSession()
        let output = session.handle(input)
        try expect(output.handled, "session must consume option+space")
        try expectEqual(output.mode, .english)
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
    }
])
