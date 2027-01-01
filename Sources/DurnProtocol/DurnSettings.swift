import Foundation

// MARK: - 外观模式

/// 外观三态：跟随系统 / 强制浅色 / 强制深色。
/// 输入法进程是独立的 LSUIElement 进程，设置 NSApp.appearance 只影响本进程窗口，
/// 不会改变宿主 App 或系统外观；因此三态可以安全地在设置窗口与候选面板中共存。
public enum DurnAppearanceMode: String, Codable, CaseIterable, Equatable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    public var explanatoryText: String {
        switch self {
        case .system: return "随 macOS 外观切换"
        case .light: return "始终使用浅色"
        case .dark: return "始终使用深色"
        }
    }
}

// MARK: - 设置枚举

/// 空格键上屏策略。默认沿用传统输入法习惯：上屏当前选中候选。
public enum DurnSpacePolicy: String, Codable, CaseIterable, Equatable {
    case selectedCandidate
    case firstCandidate
    case rawComposition

    public var displayName: String {
        switch self {
        case .selectedCandidate: return "上屏当前选中候选"
        case .firstCandidate: return "总是上屏第一个候选"
        case .rawComposition: return "上屏原始输入串"
        }
    }
}

public enum DurnReturnPolicy: String, Codable, CaseIterable, Equatable {
    case rawComposition
    case firstCandidate
    case cancel

    public var displayName: String {
        switch self {
        case .rawComposition: return "上屏原始输入串"
        case .firstCandidate: return "上屏第一个候选"
        case .cancel: return "取消当前组合"
        }
    }
}

public enum DurnDigitPolicy: String, Codable, CaseIterable, Equatable {
    case commit
    case selectOnly

    public var displayName: String {
        switch self {
        case .commit: return "数字键直接上屏"
        case .selectOnly: return "数字键仅移动选中"
        }
    }
}

/// 选中候选后英文扩展的展示方式。
public enum DurnGlossStyle: String, Codable, CaseIterable, Equatable {
    case parentheses
    case plain
    case detailOnly

    public var displayName: String {
        switch self {
        case .parentheses: return "括在括号内 (English)"
        case .plain: return "直接显示英文"
        case .detailOnly: return "只在右侧详情显示"
        }
    }
}

/// 模糊音规则组的默认开关。定义在 DurnProtocol 是为了让设置模型
/// 不依赖 DurnCore；DurnCore 的 FuzzyPinyinRules 读取同一份常量。
public enum DurnFuzzyPinyin {
    public static let defaultEnabledRules: Set<String> = [
        "retroflex", "nasal", "umlaut", "umlaut-context", "zero-initial",
        "contraction", "vowel", "adjacent-key", "typo"
    ]
}

/// 候选窗固定锚点。默认「屏幕中间底部」：横向居中 + 底部保留可配置边距，
/// 不跟随光标 / 宿主窗口移动；`.screenCenter` 供需要真正垂直居中的场景使用。
public enum DurnPanelAnchor: String, Codable, CaseIterable, Equatable {
    case bottomCenter
    case screenCenter

    public var displayName: String {
        switch self {
        case .bottomCenter: return "屏幕中间底部"
        case .screenCenter: return "屏幕正中央"
        }
    }

    public var explanatoryText: String {
        switch self {
        case .bottomCenter: return "横向居中，底部保留默认 123px 边距；不随光标、输入框或扩展容器漂移"
        case .screenCenter: return "横向与纵向都相对屏幕可视区域居中"
        }
    }
}

public enum DurnModeSwitchShortcut: String, Codable, CaseIterable, Equatable {
    // 历史选项 `.shift`（「单击 Shift」）与 `.capsLock` 已移除：
    // Caps Lock 由 K-037 独立生效，Shift+Option+Space 是默认切换键，
    // 再保留「单击 Shift」只会和字面锁的三击左 Shift 手势产生歧义。
    // 旧 settings.json 里的这些值由 decode 的安全回退落到 .optionSpace。
    case optionSpace
    case controlSpace

    public var displayName: String {
        switch self {
        case .optionSpace: return "Shift + Option + Space"
        case .controlSpace: return "Control + Space"
        }
    }
}

public enum DurnDefaultMode: String, Codable, CaseIterable, Equatable {
    case chinese
    case english

    public var displayName: String {
        self == .chinese ? "中文" : "英文"
    }
}

/// 输出字符脚本：选中后是硬约束，候选列表与「上屏文本」都只输出该模式的编码。
/// 简体 / 繁体由系统 ICU 简繁转换实现；英文模式只保留 ASCII 候选。
public enum DurnOutputScript: String, Codable, CaseIterable, Equatable {
    case simplified
    case traditional
    case english

    public var displayName: String {
        switch self {
        case .simplified: return "简体中文"
        case .traditional: return "繁体中文"
        case .english: return "英文"
        }
    }

    public var explanatoryText: String {
        switch self {
        case .simplified: return "所有候选统一转为简体字，繁体词条不会以繁体字形上屏"
        case .traditional: return "所有候选统一转为繁体字，简体词条不会以简体字形上屏"
        case .english: return "只输出 ASCII 英文字母、数字与符号，汉字候选不进入列表"
        }
    }

    public var languageTag: String {
        switch self {
        case .simplified: return "zh-CN"
        case .traditional: return "zh-TW"
        case .english: return "en"
        }
    }
}

/// 组合串尚未上屏时按下标点，**上屏哪段文本**的策略。
/// 只决定「候选 / 原始组合串」，不再携带标点宽度 ——
/// 宽度由 `DurnPunctuationWidth` 单独、全局、持久地控制。
public enum DurnPunctuationPolicy: String, Codable, CaseIterable, Equatable {
    case followInputState
    case rawPreferred
    case selectedCandidate

    public var displayName: String {
        switch self {
        case .followInputState: return "跟随输入状态"
        case .rawPreferred: return "网址友好（原样上屏）"
        case .selectedCandidate: return "总是上屏选中候选"
        }
    }

    public var explanatoryText: String {
        switch self {
        case .followInputState: return "合法拼音上屏候选，网址 / 文件名 / 端口保持原样组合串"
        case .rawPreferred: return "组合串原样上屏，适合网址和文件名"
        case .selectedCandidate: return "先上屏当前候选，再插入标点"
        }
    }
}

/// 字符宽度：中文态字母 / 数字 / 符号共用的**单一全局状态**，写入 settings.json。
/// 出厂默认 `.halfWidth`（与英文输入一致的 ASCII 半角）；用户切到 `.fullWidth`
/// 后才使用中文全角形态。偏好设置与 `Shift+Ctrl+.` 读写同一个字段，不存在第二套状态。
public enum DurnPunctuationWidth: String, Codable, Equatable, CaseIterable {
    case halfWidth
    case fullWidth

    public var displayName: String {
        switch self {
        case .halfWidth: return "半角（默认）"
        case .fullWidth: return "全角"
        }
    }

    public var isFullWidth: Bool {
        self == .fullWidth
    }
}

/// 候选面板焦点：左侧主候选列表 / 右侧相关性扩展列表。
public enum CandidateFocus: String, Codable, Equatable {
    case list
    case detail
    /// 第三列 AI 辅助提示词：仅在展开且生成出提示词时可进入。
    case ai
}

/// 中文输入引擎选择。默认使用 Durn 自有的 C++17 内核，
/// 不再依赖系统里安装的 librime / Squirrel 才能输入中文。
/// 中文输入引擎。调度完全由 Durn 内部决定：优先自有 C++17 内核，
/// 词库缺失等异常时自动回落到内置极简全拼兜底，不再向用户暴露选择项。
public enum DurnChineseEngine: String, Codable, CaseIterable, Equatable {
    case native
    case fallback

    public var displayName: String {
        switch self {
        case .native: return "Durn 原生引擎"
        case .fallback: return "内置极简全拼兜底"
        }
    }

    public var explanatoryText: String {
        switch self {
        case .native: return "自有词库 + 音节切分 + 全拼/简拼/自定义缩写 + 短语组合，词库由 Rust 预编译并 mmap 加载，零外部依赖"
        case .fallback: return "仅用于诊断的极小词表，覆盖度有限"
        }
    }
}

/// Provider / 扩展功能标识集中定义，避免 UI 与会话层各写一套字符串。
public enum DurnFeatureID {
    public static let providers: [(id: String, name: String, note: String)] = [
        ("durn.native", "Durn 中文引擎", "默认中文输入引擎"),
        ("pinyin.fallback", "内置全拼", "原生引擎不可用时自动启用"),
        ("english.offline", "离线英文补全", "本地英文词表"),
        ("dictionary.personal", "个人词库", "个人添加的词与读音"),
        ("phrase.personal", "常用短语", "用快捷码展开短语"),
        ("prompt.library", "Prompt 与意图", "按触发词给出候选"),
        ("ai.corpus", "AI 候选语料", "AI 一键优化生成的候选，默认低优先级叠加"),
        ("durn.knowledge", "LLM 预测知识", "经本地治理和版本发布的异步候选知识"),
    ]

    /// 已交付能力不再进入 roadmap：所有列出的插件都带真实实现与入口。
    /// 保留这个列表是为了给后续尚未交付的能力留位置；当前为空，
    /// 因此插件开关直接采用描述符里的 `defaultEnabled`，不会被默认注入的 false 永久压住。
    public static let roadmap: [(id: String, name: String, phase: String)] = []

    public static let syncProviders = ["none", "icloud", "webdav", "https", "s3", "lan"]
}

// MARK: - 快捷键绑定

/// 用户自定义快捷键的唯一持久化格式。
/// `keyCode` 是 Carbon 虚拟键码（与 IMK / Carbon 注册共用同一份）；
/// `modifierBits` 是 `KeyEventModifiers` 的 rawValue，避免 DurnProtocol 反向依赖 UI 层。
public struct DurnShortcutBinding: Codable, Equatable, Hashable {
    public var keyCode: UInt16
    public var modifierBits: Int

    public init(keyCode: UInt16, modifierBits: Int) {
        self.keyCode = keyCode
        self.modifierBits = modifierBits
    }
}

// MARK: - 设置模型

/// Durn V1.0 全部用户偏好。纯值类型，可 JSON 序列化、可单测、可跨进程共享。
public struct DurnSettings: Codable, Equatable {
    public var schemaVersion: Int

    // 外观
    public var appearanceMode: DurnAppearanceMode
    /// 输入法窗口透明度（0–30，百分比）。默认 0（完全不透明）；
    /// 候选面板固定悬浮在宿主窗口之上，过高透明度会让人看不清上屏位置。
    public var panelTransparency: Double

    // 常规 / 候选窗口
    public var chineseEngine: DurnChineseEngine
    public var pageSize: Int
    public var maxCandidates: Int
    public var pagingEnabled: Bool
    public var candidateFontSize: Double
    public var panelWidth: Double
    /// 候选窗固定锚点：不再按 caretRect 满屏漂移。
    public var panelAnchor: DurnPanelAnchor
    /// 底部保留的像素边距（仅 bottomCenter 生效），默认 123。
    public var panelBottomInset: Double
    public var modeSwitchShortcut: DurnModeSwitchShortcut
    public var defaultMode: DurnDefaultMode

    // 输出脚本与标点
    public var outputScript: DurnOutputScript
    public var punctuationPolicy: DurnPunctuationPolicy
    /// 字符宽度（中文态字母 / 数字 / 符号共用、持久化）。默认 `.halfWidth`。
    public var punctuationWidth: DurnPunctuationWidth

    // 候选内容与扩展
    public var showTypeBadge: Bool
    public var showEnglishGloss: Bool
    public var glossStyle: DurnGlossStyle
    public var showEnglishInDetail: Bool
    /// 英文模式下空格选词后自动补一个空格（回车选词不补），默认开启。
    public var englishAutoSpaceAfterSelection: Bool
    public var learningMode: Bool
    public var horizontalDetail: Bool
    public var autoExpandOnExact: Bool
    /// 第二列「解释扩展」：相关候选前三 + 英文释义。
    /// 默认关闭；开启后 composer 增加右侧扩展列，关闭时只保留第一列候选。
    public var showExplanationColumn: Bool

    // AI 优化第三列（候选列表 / 相关详情之外的第三列）
    /// 默认不显示：当前版本未接入任何远程或本地模型，第三列只承载本地配置骨架，
    /// 不伪造 AI 输出，也不发起网络请求。用户可在菜单或偏好设置里显式开启。
    public var showAIOptimizationColumn: Bool
    public var showAIAssistant: Bool
    public var aiAssistantPrompt: String
    public var translatePrompt: String

    // 上屏策略
    public var spacePolicy: DurnSpacePolicy
    public var returnPolicy: DurnReturnPolicy
    public var digitPolicy: DurnDigitPolicy
    /// 用户自定义的「数字字面词表」：整串命中时后续数字按字面追加（data1 / make2 / name3）。
    /// 用于既是合法拼音、又常被当成标识符前缀的英文串。出厂为空：
    /// shuru / zhong 这类拼音词一旦预置，中文态的数字选词就整体失效。
    public var digitLiteralWords: [String]
    public var autoCommitExactShortcut: Bool

    // 数据源与召回
    public var enabledProviders: [String: Bool]
    public var fuzzyMatchEnabled: Bool
    public var semanticRecallEnabled: Bool

    // 输入习惯学习（Local-first）
    /// 按汉语拼音错误习惯修正拼写（celue → celve → 策略）；只在弱结果时触发。
    public var pinyinCorrectionEnabled: Bool
    /// 连续单字上屏自动粘接成新词，并按本机习惯模型展示 / 重新组词。
    public var continuousBondingEnabled: Bool
    /// 中文输入状态下 Shift+字母键直接插入对应大写 ASCII 字母。
    public var shiftInsertsUppercase: Bool
    /// 中英文混输自动识别：U盘 / prompt / report.md 这类组合串给原样候选。
    public var mixedInputEnabled: Bool
    /// 上下文预测候选：根据最近上屏词预测当前拼音的后续词 / 短语。
    /// 纯本地统计，只追加扩展层候选，不联网、不自动插入文本。
    public var predictiveInputEnabled: Bool
    /// 是否允许把脱敏后的中文词频与上下文统计发给已配置 LLM 做异步知识生产。
    /// 默认 false：未明确授权时绝不上传上屏统计；本地预测不受此开关影响。
    public var predictiveKnowledgeEnabled: Bool
    /// 是否按最近上屏词给本机已发布知识做有界上下文加分。
    /// 独立默认关闭；只在知识生产授权同时开启时生效，本身不触发网络。
    public var predictiveKnowledgeContextScoringEnabled: Bool
    /// 启用的模糊音规则组 ID；空集表示全部关闭，nil 语义由 FuzzyPinyinRules 解析为默认组。
    public var enabledFuzzyPinyinRules: Set<String>

    // 后续阶段能力（设置骨架，默认关闭）
    public var roadmapFeatures: [String: Bool]
    public var syncProvider: String
    public var syncEndpoint: String
    public var modelProvider: String
    public var modelName: String

    // 用户自定义中英对照表（JSON 文件路径，留空则只用内置词表）
    public var customGlossaryPath: String

    /// 打开偏好设置时自动检查更新。默认关闭：Local-first 原则下，
    /// Durn 不会在用户没有明确同意前发起任何网络请求。
    public var checkUpdatesOnLaunch: Bool

    /// 用户录制/修改过的快捷键。键是稳定动作 ID（hotkey.* / function.* / plugin.*），
    /// 缺省表示沿用目录默认值。真实路由、菜单展示、Carbon 注册都读这一份。
    public var shortcutBindings: [String: DurnShortcutBinding]
    /// 用户显式清除过的动作 ID：默认快捷键也不再生效，必须重新录制。
    public var clearedShortcuts: Set<String>

    public init(
        schemaVersion: Int = 1,
        appearanceMode: DurnAppearanceMode = .system,
        panelTransparency: Double = 0,
        chineseEngine: DurnChineseEngine = .native,
        pageSize: Int = 5,
        maxCandidates: Int = 30,
        pagingEnabled: Bool = true,
        candidateFontSize: Double = 15,
        panelWidth: Double = 260,
        panelAnchor: DurnPanelAnchor = .bottomCenter,
        panelBottomInset: Double = 123,
        modeSwitchShortcut: DurnModeSwitchShortcut = .optionSpace,
        defaultMode: DurnDefaultMode = .chinese,
        outputScript: DurnOutputScript = .simplified,
        punctuationPolicy: DurnPunctuationPolicy = .followInputState,
        punctuationWidth: DurnPunctuationWidth = .halfWidth,
        showTypeBadge: Bool = true,
        showEnglishGloss: Bool = true,
        glossStyle: DurnGlossStyle = .parentheses,
        showEnglishInDetail: Bool = true,
        englishAutoSpaceAfterSelection: Bool = true,
        learningMode: Bool = false,
        horizontalDetail: Bool = true,
        autoExpandOnExact: Bool = false,
        showExplanationColumn: Bool = false,
        showAIOptimizationColumn: Bool = false,
        showAIAssistant: Bool = false,
        aiAssistantPrompt: String = "请改写并优化下面这段文字，保持原意：{text}",
        translatePrompt: String = "把下面这段中文翻译为英文，保持语气：{text}",
        spacePolicy: DurnSpacePolicy = .selectedCandidate,
        returnPolicy: DurnReturnPolicy = .rawComposition,
        digitPolicy: DurnDigitPolicy = .commit,
        digitLiteralWords: [String] = [],
        autoCommitExactShortcut: Bool = false,
        enabledProviders: [String: Bool] = [:],
        fuzzyMatchEnabled: Bool = true,
        semanticRecallEnabled: Bool = false,
        pinyinCorrectionEnabled: Bool = true,
        continuousBondingEnabled: Bool = true,
        shiftInsertsUppercase: Bool = true,
        mixedInputEnabled: Bool = true,
        predictiveInputEnabled: Bool = true,
        predictiveKnowledgeEnabled: Bool = false,
        predictiveKnowledgeContextScoringEnabled: Bool = false,
        enabledFuzzyPinyinRules: Set<String> = DurnFuzzyPinyin.defaultEnabledRules,
        roadmapFeatures: [String: Bool] = [:],
        syncProvider: String = "none",
        syncEndpoint: String = "",
        modelProvider: String = "none",
        modelName: String = "",
        customGlossaryPath: String = "",
        checkUpdatesOnLaunch: Bool = false,
        shortcutBindings: [String: DurnShortcutBinding] = [:],
        clearedShortcuts: Set<String> = []
    ) {
        self.schemaVersion = schemaVersion
        self.appearanceMode = appearanceMode
        self.panelTransparency = panelTransparency
        self.chineseEngine = chineseEngine
        self.pageSize = pageSize
        self.maxCandidates = maxCandidates
        self.pagingEnabled = pagingEnabled
        self.candidateFontSize = candidateFontSize
        self.panelWidth = panelWidth
        self.panelAnchor = panelAnchor
        self.panelBottomInset = panelBottomInset
        self.modeSwitchShortcut = modeSwitchShortcut
        self.defaultMode = defaultMode
        self.outputScript = outputScript
        self.punctuationPolicy = punctuationPolicy
        self.punctuationWidth = punctuationWidth
        self.showTypeBadge = showTypeBadge
        self.showEnglishGloss = showEnglishGloss
        self.glossStyle = glossStyle
        self.showEnglishInDetail = showEnglishInDetail
        self.englishAutoSpaceAfterSelection = englishAutoSpaceAfterSelection
        self.learningMode = learningMode
        self.horizontalDetail = horizontalDetail
        self.autoExpandOnExact = autoExpandOnExact
        self.showExplanationColumn = showExplanationColumn
        self.showAIOptimizationColumn = showAIOptimizationColumn
        self.showAIAssistant = showAIAssistant
        self.aiAssistantPrompt = aiAssistantPrompt
        self.translatePrompt = translatePrompt
        self.spacePolicy = spacePolicy
        self.returnPolicy = returnPolicy
        self.digitPolicy = digitPolicy
        self.digitLiteralWords = digitLiteralWords
        self.autoCommitExactShortcut = autoCommitExactShortcut
        var providers: [String: Bool] = [:]
        for entry in DurnFeatureID.providers { providers[entry.id] = true }
        // K-038：三个文本辅助 Provider 只由「编程优化」插件开关控制，
        // 不进 DurnFeatureID.providers，避免数据源页出现重复配置项。
        // 这里登记为默认启用；插件默认禁用时注册表会 subtract 掉它们。
        for id in DurnTextAssistProviderIDs.all where providers[id] == nil {
            providers[id] = true
        }
        // 五笔单键简码默认启用：只补一条一级简码候选，不改变拼音召回。
        if providers[DurnWubiProviderIDs.singleKey] == nil {
            providers[DurnWubiProviderIDs.singleKey] = true
        }
        providers.merge(enabledProviders) { _, new in new }
        self.enabledProviders = providers
        self.fuzzyMatchEnabled = fuzzyMatchEnabled
        self.semanticRecallEnabled = semanticRecallEnabled
        self.pinyinCorrectionEnabled = pinyinCorrectionEnabled
        self.continuousBondingEnabled = continuousBondingEnabled
        self.shiftInsertsUppercase = shiftInsertsUppercase
        self.mixedInputEnabled = mixedInputEnabled
        self.predictiveInputEnabled = predictiveInputEnabled
        self.predictiveKnowledgeEnabled = predictiveKnowledgeEnabled
        self.predictiveKnowledgeContextScoringEnabled = predictiveKnowledgeContextScoringEnabled
        self.enabledFuzzyPinyinRules = enabledFuzzyPinyinRules
        var roadmap: [String: Bool] = [:]
        for entry in DurnFeatureID.roadmap { roadmap[entry.id] = false }
        roadmap.merge(roadmapFeatures) { _, new in new }
        self.roadmapFeatures = roadmap
        self.syncProvider = syncProvider
        self.syncEndpoint = syncEndpoint
        self.modelProvider = modelProvider
        self.modelName = modelName
        self.customGlossaryPath = customGlossaryPath
        self.checkUpdatesOnLaunch = checkUpdatesOnLaunch
        self.shortcutBindings = shortcutBindings
        self.clearedShortcuts = clearedShortcuts
    }

    public static let `default` = DurnSettings()

    // MARK: - 向前兼容解码

    /// 旧版本 settings.v1 JSON 没有后续新增的键（例如 appearanceMode）。
    /// Swift 合成解码器对非 Optional 属性缺键会直接抛错，导致 load() 回退到默认值、
    /// 用户已有偏好被静默清空。这里逐键 decodeIfPresent，保证任何历史快照都能升级。
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, appearanceMode, panelTransparency, chineseEngine, pageSize, maxCandidates, pagingEnabled
        case candidateFontSize, panelWidth, panelAnchor, panelBottomInset, modeSwitchShortcut, defaultMode
        case outputScript, punctuationPolicy, punctuationWidth
        case showTypeBadge, showEnglishGloss, glossStyle, showEnglishInDetail
        case englishAutoSpaceAfterSelection
        case learningMode, horizontalDetail, autoExpandOnExact, showExplanationColumn
        case showAIOptimizationColumn, showAIAssistant, aiAssistantPrompt, translatePrompt
        case spacePolicy, returnPolicy, digitPolicy, digitLiteralWords, autoCommitExactShortcut
        case enabledProviders, fuzzyMatchEnabled, semanticRecallEnabled, roadmapFeatures
        case pinyinCorrectionEnabled, continuousBondingEnabled
        case shiftInsertsUppercase, mixedInputEnabled, enabledFuzzyPinyinRules
        case predictiveInputEnabled, predictiveKnowledgeEnabled, predictiveKnowledgeContextScoringEnabled
        case syncProvider, syncEndpoint, modelProvider, modelName, customGlossaryPath
        case checkUpdatesOnLaunch, shortcutBindings, clearedShortcuts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            (try container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        /// 枚举字段额外容错：历史 plist 里的非法 rawValue 不应让用户整套偏好回退默认。
        func enumField<E: RawRepresentable>(_ key: CodingKeys, _ fallback: E) throws -> E where E.RawValue == String {
            guard let raw = try container.decodeIfPresent(String.self, forKey: key) else { return fallback }
            return E(rawValue: raw) ?? fallback
        }
        let baseline = DurnSettings.default
        // 旧版本把「宽度」塞在 punctuationPolicy 里（fullWidth / rawPreferred / selectedCandidate
        // 各自隐含一种宽度）。新模型把宽度拆成独立持久字段，这里按用户升级前实际观察到的
        // 行为迁移，避免中文标点突然从半角变全角。
        let legacyPolicyRaw = try container.decodeIfPresent(String.self, forKey: .punctuationPolicy)
        let migrated: (policy: DurnPunctuationPolicy, width: DurnPunctuationWidth)
        switch legacyPolicyRaw {
        case "fullWidth": migrated = (.selectedCandidate, .fullWidth)
        case "rawPreferred": migrated = (.rawPreferred, .halfWidth)
        case "selectedCandidate": migrated = (.selectedCandidate, .halfWidth)
        default: migrated = (baseline.punctuationPolicy, baseline.punctuationWidth)
        }
        let punctuationPolicy = try enumField(.punctuationPolicy, migrated.policy)
        let punctuationWidth = try enumField(.punctuationWidth, migrated.width)
        self.init(
            schemaVersion: try field(.schemaVersion, baseline.schemaVersion),
            appearanceMode: try enumField(.appearanceMode, baseline.appearanceMode),
            panelTransparency: try field(.panelTransparency, baseline.panelTransparency),
            chineseEngine: try enumField(.chineseEngine, baseline.chineseEngine),
            pageSize: try field(.pageSize, baseline.pageSize),
            maxCandidates: try field(.maxCandidates, baseline.maxCandidates),
            pagingEnabled: try field(.pagingEnabled, baseline.pagingEnabled),
            candidateFontSize: try field(.candidateFontSize, baseline.candidateFontSize),
            panelWidth: try field(.panelWidth, baseline.panelWidth),
            panelAnchor: try enumField(.panelAnchor, baseline.panelAnchor),
            panelBottomInset: try field(.panelBottomInset, baseline.panelBottomInset),
            modeSwitchShortcut: try enumField(.modeSwitchShortcut, baseline.modeSwitchShortcut),
            defaultMode: try enumField(.defaultMode, baseline.defaultMode),
            outputScript: try enumField(.outputScript, baseline.outputScript),
            punctuationPolicy: punctuationPolicy,
            punctuationWidth: punctuationWidth,
            showTypeBadge: try field(.showTypeBadge, baseline.showTypeBadge),
            showEnglishGloss: try field(.showEnglishGloss, baseline.showEnglishGloss),
            glossStyle: try enumField(.glossStyle, baseline.glossStyle),
            showEnglishInDetail: try field(.showEnglishInDetail, baseline.showEnglishInDetail),
            englishAutoSpaceAfterSelection: try field(.englishAutoSpaceAfterSelection, baseline.englishAutoSpaceAfterSelection),
            learningMode: try field(.learningMode, baseline.learningMode),
            horizontalDetail: try field(.horizontalDetail, baseline.horizontalDetail),
            autoExpandOnExact: try field(.autoExpandOnExact, baseline.autoExpandOnExact),
            showExplanationColumn: try field(.showExplanationColumn, baseline.showExplanationColumn),
            showAIOptimizationColumn: try field(.showAIOptimizationColumn, baseline.showAIOptimizationColumn),
            showAIAssistant: try field(.showAIAssistant, baseline.showAIAssistant),
            aiAssistantPrompt: try field(.aiAssistantPrompt, baseline.aiAssistantPrompt),
            translatePrompt: try field(.translatePrompt, baseline.translatePrompt),
            spacePolicy: try enumField(.spacePolicy, baseline.spacePolicy),
            returnPolicy: try enumField(.returnPolicy, baseline.returnPolicy),
            digitPolicy: try enumField(.digitPolicy, baseline.digitPolicy),
            digitLiteralWords: try field(.digitLiteralWords, baseline.digitLiteralWords),
            autoCommitExactShortcut: try field(.autoCommitExactShortcut, baseline.autoCommitExactShortcut),
            enabledProviders: try field(.enabledProviders, baseline.enabledProviders),
            fuzzyMatchEnabled: try field(.fuzzyMatchEnabled, baseline.fuzzyMatchEnabled),
            semanticRecallEnabled: try field(.semanticRecallEnabled, baseline.semanticRecallEnabled),
            pinyinCorrectionEnabled: try field(.pinyinCorrectionEnabled, baseline.pinyinCorrectionEnabled),
            continuousBondingEnabled: try field(.continuousBondingEnabled, baseline.continuousBondingEnabled),
            shiftInsertsUppercase: try field(.shiftInsertsUppercase, baseline.shiftInsertsUppercase),
            mixedInputEnabled: try field(.mixedInputEnabled, baseline.mixedInputEnabled),
            predictiveInputEnabled: try field(.predictiveInputEnabled, baseline.predictiveInputEnabled),
            predictiveKnowledgeEnabled: try field(.predictiveKnowledgeEnabled, baseline.predictiveKnowledgeEnabled),
            predictiveKnowledgeContextScoringEnabled: try field(
                .predictiveKnowledgeContextScoringEnabled,
                baseline.predictiveKnowledgeContextScoringEnabled),
            enabledFuzzyPinyinRules: try field(.enabledFuzzyPinyinRules, baseline.enabledFuzzyPinyinRules),
            roadmapFeatures: try field(.roadmapFeatures, baseline.roadmapFeatures),
            syncProvider: try field(.syncProvider, baseline.syncProvider),
            syncEndpoint: try field(.syncEndpoint, baseline.syncEndpoint),
            modelProvider: try field(.modelProvider, baseline.modelProvider),
            modelName: try field(.modelName, baseline.modelName),
            customGlossaryPath: try field(.customGlossaryPath, baseline.customGlossaryPath),
            checkUpdatesOnLaunch: try field(.checkUpdatesOnLaunch, baseline.checkUpdatesOnLaunch),
            shortcutBindings: try field(.shortcutBindings, baseline.shortcutBindings),
            clearedShortcuts: try field(.clearedShortcuts, baseline.clearedShortcuts)
        )
    }

    /// 所有数值在持久化前统一钳制，避免异常值把候选窗口撑坏。
    public func normalized() -> DurnSettings {
        var value = self
        value.pageSize = min(max(value.pageSize, 1), 10)
        value.maxCandidates = min(max(value.maxCandidates, value.pageSize), 100)
        value.candidateFontSize = min(max(value.candidateFontSize, 11), 24)
        value.panelWidth = min(max(value.panelWidth, 180), 520)
        value.panelBottomInset = min(max(value.panelBottomInset, 0), 400)
        // 透明度上限 30%：再高会看不清候选与上屏位置，也失去面板的可读性。
        value.panelTransparency = min(max(value.panelTransparency, 0), 30)
        // Prompt 是用户可编辑的自由文本，过长会撑坏第三列布局；只截长度不做语义改写。
        value.aiAssistantPrompt = String(value.aiAssistantPrompt.prefix(2000))
        value.translatePrompt = String(value.translatePrompt.prefix(2000))
        // 字面词表只接受小写 ASCII 字母：数字 / 符号进表既没有意义，
        // 还会让 data-1 这类串在匹配时绕开标识符规则。去重并保留用户录入顺序。
        var seenWords: Set<String> = []
        value.digitLiteralWords = value.digitLiteralWords.compactMap { raw in
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !word.isEmpty, word.count <= 24,
                  word.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }),
                  seenWords.insert(word).inserted
            else { return nil }
            return word
        }
        value.digitLiteralWords = Array(value.digitLiteralWords.prefix(200))
        if !DurnFeatureID.syncProviders.contains(value.syncProvider) { value.syncProvider = "none" }
        // K-038：老 settings.json 的 enabledProviders 是完整快照，解码时不会自动补新键。
        // 若不在这里补齐，真机用户启用「编程优化」后三个 Provider 仍会被 allowedProviders
        // 挡在门外（插件开关看起来生效、实际一条候选都不出）。只补缺失键，不覆盖用户显式值。
        for id in DurnTextAssistProviderIDs.all where value.enabledProviders[id] == nil {
            value.enabledProviders[id] = true
        }
        // 老 settings.json 的 enabledProviders 快照可能不含新增的 ai.corpus 键；
        // 补齐缺失键（默认启用），避免升级后 AI 候选被 allowedProviders 挡在门外。
        // 只补缺失键，不覆盖用户显式置 false 的值。
        if value.enabledProviders["ai.corpus"] == nil {
            value.enabledProviders["ai.corpus"] = true
        }
        // 同一条动作既有录制值又在清除集合里时，以录制值为准；避免两个真源打架。
        value.clearedShortcuts.subtract(value.shortcutBindings.keys)
        return value
    }

    public func isProviderEnabled(_ id: String) -> Bool {
        enabledProviders[id] ?? true
    }

    public var enabledProviderIDs: Set<String> {
        Set(enabledProviders.filter { $0.value }.map { $0.key })
    }

    public func isRoadmapEnabled(_ id: String) -> Bool {
        roadmapFeatures[id] ?? false
    }
}

// MARK: - 存储

/// Local-first：设置的唯一真源是 `~/Library/Application Support/Durn/settings.json`。
///
/// 2026-11-26 K-026 修正。此前只写 `UserDefaults(suiteName:)`：
///  ① 偏好域由 cfprefsd 托管，别的进程（含 `--settings` 独立进程）写入后，
///     正在输入的 IMK 进程可能读不到，表现就是「菜单里选了 7 个但完全没变」；
///  ② 只发 `NotificationCenter.default`（进程内），跨进程改设置时 IMK 收不到；
///  ③ 用户无法用 `cat` 直接看到设置到底存没存，出问题只能猜。
/// 现在：原子写 JSON 文件 → 同时镜像一份到旧偏好域（兼容 `defaults read` 诊断）
/// → 进程内 + 跨进程双广播 → 控制器可用 `changeToken()` 做低成本兜底轮询。
/// 旧版本只写过 UserDefaults 的用户，首次初始化时自动迁移，不会丢偏好。
public final class DurnSettingsStore {
    public static let suiteName = "com.durn.inputmethod.durn"
    public static let storageKey = "settings.v1"
    public static let didChangeNotification = Notification.Name("com.durn.settings.didChange")
    /// 跨进程广播名。`DistributedNotificationCenter` 只传通知名，不传任何输入内容或偏好值。
    public static let distributedDidChangeNotification =
        Notification.Name("com.durn.settings.didChange.distributed")

    public static var settingsFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/settings.json", isDirectory: false)
    }

    /// K-040：UI 里展示的真实保存路径。此前窗口状态栏与关于页都写成了
    /// `~/Library/Preferences/com.durn.inputmethod.durn.plist`，但那个偏好域只是
    /// 兼容镜像（cfprefsd 可能显示为空），用户去查 plist 就会误以为「配置没保存」。
    /// 所有界面文案只能从这一个常量取，禁止再手写 .plist 路径。
    public static var settingsFileDisplayPath: String {
        let path = settingsFileURL.path
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private let defaults: UserDefaults
    /// 生产域用文件；测试用例传入随机 suiteName 时自动退回纯 UserDefaults，避免污染真机偏好。
    private let fileURL: URL?

    public init(suiteName: String = DurnSettingsStore.suiteName, fileURL: URL? = nil) {
        // 生产 suite 与 bundle id 相同；直接再创建同名 suite 会触发 AppKit 警告。
        // 这里使用应用自己的 standard 域，诊断/测试传入的其他隔离 suite 不受影响。
        if suiteName == DurnSettingsStore.suiteName, Bundle.main.bundleIdentifier == suiteName {
            self.defaults = .standard
        } else {
            self.defaults = UserDefaults(suiteName: suiteName) ?? .standard
        }
        self.fileURL = fileURL ?? (suiteName == DurnSettingsStore.suiteName
                                   ? DurnSettingsStore.settingsFileURL : nil)
        migrateLegacyIfNeeded()
    }

    /// 只做一次：旧偏好域里有 JSON、新文件还没有时，原样搬过去。
    private func migrateLegacyIfNeeded() {
        guard let fileURL, !FileManager.default.fileExists(atPath: fileURL.path),
              let legacy = defaults.data(forKey: DurnSettingsStore.storageKey) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? legacy.write(to: fileURL, options: .atomic)
    }

    public func load() -> DurnSettings {
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(DurnSettings.self, from: data) {
            return decoded.normalized()
        }
        // 回退：文件损坏 / 尚未迁移时仍能从旧偏好域读回，绝不静默清空用户偏好。
        guard let data = defaults.data(forKey: DurnSettingsStore.storageKey),
              let decoded = try? JSONDecoder().decode(DurnSettings.self, from: data) else {
            return .default
        }
        return decoded.normalized()
    }

    @discardableResult
    public func save(_ settings: DurnSettings) -> Bool {
        let normalized = settings.normalized()
        do {
            let data = try JSONEncoder().encode(normalized)
            if let fileURL {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            }
            defaults.set(data, forKey: DurnSettingsStore.storageKey)
            defaults.synchronize()
            broadcast()
            return true
        } catch {
            // 配置写入失败不能仍然发“已变更”通知；同时进入统一日志供生产取证。
            NSLog("[durn] settings save failed: %@", error.localizedDescription)
            return false
        }
    }

    public func reset() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        defaults.removeObject(forKey: DurnSettingsStore.storageKey)
        defaults.synchronize()
        broadcast()
    }

    /// 低成本变更令牌：只 stat 文件，不解析 JSON。控制器每次按键比对一次，
    /// 即使通知被系统丢掉、或用户用 `defaults` / 文本编辑器直接改了设置，也能生效。
    public func changeToken() -> String {
        if let fileURL,
           let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let modified = attributes[.modificationDate] as? Date {
            return "f:\(Int(modified.timeIntervalSince1970 * 1_000_000)):\(attributes[.size] ?? 0)"
        }
        if let data = defaults.data(forKey: DurnSettingsStore.storageKey) {
            return "d:\(data.count):\(data.hashValue)"
        }
        return "default"
    }

    private func broadcast() {
        NotificationCenter.default.post(name: DurnSettingsStore.didChangeNotification, object: nil)
        // 独立 `--settings` 进程 / 偏好设置窗口改了偏好时，正在输入的 IMK 进程也要重载。
        DistributedNotificationCenter.default().postNotificationName(
            DurnSettingsStore.distributedDidChangeNotification,
            object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    /// 用户自定义中英对照表路径：未配置时落在 Application Support/Durn/glossary.json。
    public func customGlossaryURL(_ settings: DurnSettings) -> URL {
        if !settings.customGlossaryPath.isEmpty {
            return URL(fileURLWithPath: (settings.customGlossaryPath as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/glossary.json", isDirectory: false)
    }
}
