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
            123: "left", 124: "right", 48: "tab"
        ]
        for (keyCode, name) in expected {
            try expectEqual(KeyEventMapper.keyInput(keyCode: keyCode, charactersIgnoringModifiers: "x")?.key, name)
        }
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
    }
])
