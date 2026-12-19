import Foundation

public enum KeyModifier: String, Codable, CaseIterable, Hashable {
    case shift, control, option, command, function, capsLock
}

public enum KeyEventType: String, Codable {
    case keyDown = "key_down"
    case keyUp = "key_up"
}

/// 输入法核心只认识的抽象按键。AppKit / Replay 分别负责把 NSEvent、JSON 日志映射为 KeyInput。
public struct KeyInput: Codable, Equatable {
    public var key: String
    public var modifiers: Set<KeyModifier>
    public var eventType: KeyEventType

    public init(key: String, modifiers: Set<KeyModifier> = [], eventType: KeyEventType = .keyDown) {
        self.key = key
        self.modifiers = modifiers
        self.eventType = eventType
    }

    public var isCharacter: Bool {
        key.count == 1 && key.rangeOfCharacter(from: .letters) != nil
    }

    public var isDigit: Bool {
        key.count == 1 && key.rangeOfCharacter(from: .decimalDigits) != nil
    }

    /// 组合串中按下标点的判定：ASCII 可见标点 / 符号（URL、文件名、后缀必需）
    /// 加上常见全角中文标点。字母、数字、空格与特殊键都不属于标点。
    /// 注意 - / = 在事件层有两套语义：候选窗选词态等价于 ↑ / ↓；其余场景
    /// 控制器会在组合串非空时优先按标点处理，保证 my-file.md 这类输入不丢符号。
    public var isPunctuation: Bool {
        guard key.count == 1, let scalar = key.unicodeScalars.first else { return false }
        let value = scalar.value
        let asciiRanges: [ClosedRange<UInt32>] = [
            0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E
        ]
        if asciiRanges.contains(where: { $0.contains(value) }) { return true }
        if 0x3000...0x303F ~= value { return true }
        if 0xFF01...0xFF65 ~= value { return true }
        return false
    }
}

/// 仿真日志重放的单条事件。
public struct ReplayEvent: Codable, Equatable {
    public var eventID: String
    public var sequence: Int
    public var timestampMs: Int
    public var eventType: KeyEventType
    public var key: String
    public var modifiers: [KeyModifier]
    public var inputMode: InputMode
    public var compositionBefore: String?
    public var compositionAfter: String?
    public var expectedCandidates: [String]?
    public var expectedCommit: String?
    public var expectedHandled: Bool?
    public var note: String?

    public init(
        eventID: String,
        sequence: Int,
        timestampMs: Int,
        eventType: KeyEventType = .keyDown,
        key: String,
        modifiers: [KeyModifier] = [],
        inputMode: InputMode = .chinese,
        compositionBefore: String? = nil,
        compositionAfter: String? = nil,
        expectedCandidates: [String]? = nil,
        expectedCommit: String? = nil,
        expectedHandled: Bool? = nil,
        note: String? = nil
    ) {
        self.eventID = eventID
        self.sequence = sequence
        self.timestampMs = timestampMs
        self.eventType = eventType
        self.key = key
        self.modifiers = modifiers
        self.inputMode = inputMode
        self.compositionBefore = compositionBefore
        self.compositionAfter = compositionAfter
        self.expectedCandidates = expectedCandidates
        self.expectedCommit = expectedCommit
        self.expectedHandled = expectedHandled
        self.note = note
    }

    public var keyInput: KeyInput {
        KeyInput(key: key, modifiers: Set(modifiers), eventType: eventType)
    }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case sequence
        case timestampMs = "timestamp_ms"
        case eventType = "event_type"
        case key
        case modifiers
        case inputMode = "input_mode"
        case compositionBefore = "composition_before"
        case compositionAfter = "composition_after"
        case expectedCandidates = "expected_candidates"
        case expectedCommit = "expected_commit"
        case expectedHandled = "expected_handled"
        case note
    }
}

public struct ReplayCase: Codable, Equatable {
    public var caseID: String
    public var description: String
    public var mode: InputMode
    public var dictionary: [ReplayDictionaryEntry]?
    /// 可选：只允许这些 Provider 参与召回，用来隔离被测路径（生产中由插件开关下发）。
    public var enabledProviders: [String]?
    /// 可选：是否启用编程优化语义（命令空格保持字面量等）。
    public var textAssist: Bool?
    /// 可选：覆盖回放宿主 bundle id（例如 com.apple.Terminal），默认是不注入宿主的诊断环境。
    public var hostBundle: String?
    /// 可选：宿主焦点是否在终端输入面（编辑器 / 浏览器集成终端需要显式声明）。
    public var hostIsCLI: Bool?
    /// 可选：覆盖每页候选数，用来回放翻页 / 长列表路径（生产由设置下发）。
    public var pageSize: Int?
    public var events: [ReplayEvent]

    public init(
        caseID: String,
        description: String,
        mode: InputMode = .chinese,
        dictionary: [ReplayDictionaryEntry]? = nil,
        enabledProviders: [String]? = nil,
        textAssist: Bool? = nil,
        hostBundle: String? = nil,
        hostIsCLI: Bool? = nil,
        pageSize: Int? = nil,
        events: [ReplayEvent]
    ) {
        self.caseID = caseID
        self.description = description
        self.mode = mode
        self.dictionary = dictionary
        self.enabledProviders = enabledProviders
        self.textAssist = textAssist
        self.hostBundle = hostBundle
        self.hostIsCLI = hostIsCLI
        self.pageSize = pageSize
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case description, mode, dictionary, events
        case enabledProviders = "enabled_providers"
        case textAssist = "text_assist"
        case hostBundle = "host_bundle"
        case hostIsCLI = "host_is_cli"
        case pageSize = "page_size"
    }
}

public struct ReplayDictionaryEntry: Codable, Equatable {
    public var word: String
    public var reading: String
    public var abbreviation: String?
    public var weight: Double?

    public init(word: String, reading: String, abbreviation: String? = nil, weight: Double? = nil) {
        self.word = word
        self.reading = reading
        self.abbreviation = abbreviation
        self.weight = weight
    }
}
