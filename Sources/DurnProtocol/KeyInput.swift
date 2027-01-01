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
    /// 本次 `prevpage` / `nextpage` 若来自 `-` / `=` 别名，记录物理字符。
    /// 会话据此做「先翻页、下一个键若继续标识符则回滚成字面」的判定；
    /// PageUp / PageDown 等真实翻页键为 nil。
    public var pagingAlias: String?

    public init(key: String, modifiers: Set<KeyModifier> = [],
                eventType: KeyEventType = .keyDown,
                pagingAlias: String? = nil) {
        self.key = key
        self.modifiers = modifiers
        self.eventType = eventType
        self.pagingAlias = pagingAlias
    }

    /// 全角 ASCII（U+FF01...U+FF5E）与全角空格归一为半角字符。
    /// 只改字符宽度，不做中文标点语义转换；`。` 等中文标点原样保留。
    /// 事件层与会话层共用这一个入口，避免「全角数字被当成标点交还宿主」
    /// 或「全角字母绕过字母分支直接上屏」两类宽度泄漏。
    public static func halfWidthCharacter(_ text: String) -> String {
        guard text.unicodeScalars.count == 1,
              let scalar = text.unicodeScalars.first else { return text }
        if scalar.value == 0x3000 { return " " }
        guard 0xFF01...0xFF5E ~= scalar.value,
              let half = Unicode.Scalar(scalar.value - 0xFEE0) else { return text }
        return String(Character(half))
    }

    /// 判定前先归一宽度：全角数字 / 字母与半角形式同类，
    /// 不能因为落在 U+FF01...U+FF65 就被 isPunctuation 抢先命中。
    private var normalizedKey: String {
        Self.halfWidthCharacter(key)
    }

    public var isCharacter: Bool {
        let value = normalizedKey
        return value.count == 1 && value.rangeOfCharacter(from: .letters) != nil
    }

    public var isDigit: Bool {
        let value = normalizedKey
        return value.count == 1 && value.rangeOfCharacter(from: .decimalDigits) != nil
    }

    /// 组合串中按下标点的判定：ASCII 可见标点 / 符号（URL、文件名、后缀必需）
    /// 加上常见全角中文标点。字母、数字、空格与特殊键都不属于标点。
    /// 注意 - / = 在事件层有两套语义：候选窗选词态等价于 ↑ / ↓；其余场景
    /// 控制器会在组合串非空时优先按标点处理，保证 my-file.md 这类输入不丢符号。
    public var isPunctuation: Bool {
        let value = normalizedKey
        guard value.count == 1, let scalar = value.unicodeScalars.first else { return false }
        let code = scalar.value
        let asciiRanges: [ClosedRange<UInt32>] = [
            0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E
        ]
        if asciiRanges.contains(where: { $0.contains(code) }) { return true }
        if 0x3000...0x303F ~= code { return true }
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
    /// 断言这些候选**不得出现**在候选列表里（用于「不能被品牌短语顶掉」这类负向回归）。
    public var forbiddenCandidates: [String]?
    public var expectedCommit: String?
    public var expectedHandled: Bool?
    public var note: String?
    /// 可选：`prevpage` / `nextpage` 来自 `-` / `=` 别名时记录物理字符，
    /// 用于回放「翻页后继续敲标识符 → 回滚成字面」的旅程。
    public var pagingAlias: String?
    /// 可选：处理该事件前推进字面锁的空闲时钟（毫秒），用于回放「空闲 8 秒自动解除」。
    public var clockAdvanceMs: Int?
    /// 可选：处理该事件前由控制器语义解除字面锁（失焦 / 切换输入法 / 点菜单）。
    /// 取值 `exit` 时生效；手势与回车 / Esc 走正常按键路径。
    public var literalLock: String?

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
        forbiddenCandidates: [String]? = nil,
        expectedCommit: String? = nil,
        expectedHandled: Bool? = nil,
        note: String? = nil,
        pagingAlias: String? = nil,
        clockAdvanceMs: Int? = nil,
        literalLock: String? = nil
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
        self.forbiddenCandidates = forbiddenCandidates
        self.expectedCommit = expectedCommit
        self.expectedHandled = expectedHandled
        self.note = note
        self.pagingAlias = pagingAlias
        self.clockAdvanceMs = clockAdvanceMs
        self.literalLock = literalLock
    }

    public var keyInput: KeyInput {
        KeyInput(key: key, modifiers: Set(modifiers), eventType: eventType,
                 pagingAlias: pagingAlias)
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
        case forbiddenCandidates = "forbidden_candidates"
        case expectedCommit = "expected_commit"
        case expectedHandled = "expected_handled"
        case note
        case pagingAlias = "paging_alias"
        case clockAdvanceMs = "clock_advance_ms"
        case literalLock = "literal_lock"
    }
}

public struct ReplayCase: Codable, Equatable {
    public var caseID: String
    public var description: String
    public var mode: InputMode
    public var dictionary: [ReplayDictionaryEntry]?
    /// 可选：预置常用语（与生产打开「提示词 / 常用语」后播种到 SQLite 的行一致），
    /// 用来回放标题 / 快捷码召回路径。
    public var phrases: [ReplayPhraseEntry]?
    /// 可选：只允许这些 Provider 参与召回，用来隔离被测路径（生产中由插件开关下发）。
    public var enabledProviders: [String]?
    /// 可选：是否启用编程优化语义（命令空格保持字面量等）。
    public var textAssist: Bool?
    /// 可选：覆盖回放宿主 bundle id（例如 com.apple.Terminal），默认是不注入宿主的诊断环境。
    public var hostBundle: String?
    /// 可选：宿主焦点是否在终端输入面（编辑器 / 浏览器集成终端需要显式声明）。
    public var hostIsCLI: Bool?
    /// 可选：浏览器宿主里焦点是否经辅助功能确认在地址栏（生产中由 AX 探测写入）。
    public var hostIsAddressBar: Bool?
    /// 可选：覆盖每页候选数，用来回放翻页 / 长列表路径（生产由设置下发）。
    public var pageSize: Int?
    /// 可选：覆盖字符宽度；缺省为半角（与出厂默认一致）。
    public var punctuationWidth: DurnPunctuationWidth?
    /// 可选：组合串起点前一个字符是否 ASCII 标识符延续（回放上下文探针）。
    public var precededByIdentifier: Bool?
    /// 可选：回放会话是否处于五笔编码态（单字母 + 数字选码只在此时生效）。
    public var wubiModeEnabled: Bool?
    /// 可选：用户自定义数字字面词表（生产由偏好设置下发，整串命中后数字按字面追加）。
    public var digitLiteralWords: [String]?
    public var events: [ReplayEvent]

    public init(
        caseID: String,
        description: String,
        mode: InputMode = .chinese,
        dictionary: [ReplayDictionaryEntry]? = nil,
        phrases: [ReplayPhraseEntry]? = nil,
        enabledProviders: [String]? = nil,
        textAssist: Bool? = nil,
        hostBundle: String? = nil,
        hostIsCLI: Bool? = nil,
        hostIsAddressBar: Bool? = nil,
        pageSize: Int? = nil,
        punctuationWidth: DurnPunctuationWidth? = nil,
        precededByIdentifier: Bool? = nil,
        wubiModeEnabled: Bool? = nil,
        digitLiteralWords: [String]? = nil,
        events: [ReplayEvent]
    ) {
        self.caseID = caseID
        self.description = description
        self.mode = mode
        self.dictionary = dictionary
        self.phrases = phrases
        self.enabledProviders = enabledProviders
        self.textAssist = textAssist
        self.hostBundle = hostBundle
        self.hostIsCLI = hostIsCLI
        self.hostIsAddressBar = hostIsAddressBar
        self.pageSize = pageSize
        self.punctuationWidth = punctuationWidth
        self.precededByIdentifier = precededByIdentifier
        self.wubiModeEnabled = wubiModeEnabled
        self.digitLiteralWords = digitLiteralWords
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case description, mode, dictionary, events, phrases
        case enabledProviders = "enabled_providers"
        case textAssist = "text_assist"
        case hostBundle = "host_bundle"
        case hostIsCLI = "host_is_cli"
        case hostIsAddressBar = "host_is_address_bar"
        case pageSize = "page_size"
        case punctuationWidth = "punctuation_width"
        case precededByIdentifier = "preceded_by_identifier"
        case wubiModeEnabled = "wubi_mode"
        case digitLiteralWords = "digit_literal_words"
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

public struct ReplayPhraseEntry: Codable, Equatable {
    public var title: String
    public var content: String
    public var triggerCode: String?

    public init(title: String, content: String, triggerCode: String? = nil) {
        self.title = title
        self.content = content
        self.triggerCode = triggerCode
    }

    enum CodingKeys: String, CodingKey {
        case title, content
        case triggerCode = "trigger_code"
    }
}
