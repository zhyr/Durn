import Foundation
import DurnProtocol
import DurnEngines
import DurnCore

public enum SessionState: String, Codable, Equatable {
    case idle
    case composing
    case matching
    case presenting
    case expanded
    case confirming
    case committing
    case completed
    case cancelled
    case error
}

public struct SessionOutput: Equatable {
    public var handled: Bool
    public var state: SessionState
    public var mode: InputMode
    public var composition: String
    public var candidates: [Candidate]
    public var selectedIndex: Int
    public var detail: CandidateDetail?
    public var committedText: String?
    public var errorMessage: String?
    /// 当前页序号（从 0 开始）、总页数、本轮候选总数。默认单页，兼容既有调用与断言。
    public var pageIndex: Int
    public var pageCount: Int
    public var totalCandidateCount: Int
    /// 焦点：左侧主列表 / 右侧相关性扩展列表。
    public var focus: CandidateFocus
    /// 右侧相关性排序前三的候选项（不含左侧锚点自身）。
    public var relatedCandidates: [Candidate]
    public var relatedSelectedIndex: Int
    /// 第二列下半部分的 AI 英文翻译（最多 3 条，编号固定 4/5/6）。
    public var englishTranslations: [String]
    /// 当前选中的英文翻译下标；-1 表示焦点在相关候选（1–3）。
    public var englishSelectedIndex: Int
    /// 本轮采用了拼音习惯修正时的提示（例如「celue → celve」）。
    public var correctionHint: String?
    /// 本轮因连续单字上屏而自动粘接成的新词（供日志 / 调试，不含输入内容）。
    public var bondedWord: String?
    /// Shift+Ctrl+- 删除候选后回传被删的词，供控制器提示；普通输入为 nil。
    public var bannedCandidate: String?
    /// 第三列 AI 辅助生成的三类提示词（chatbot / copilot / agent workflow）。
    public var aiPrompts: [DurnGeneratedPrompt]
    /// 第三列当前选中的提示词下标（Tab 进入后 ↑↓ 移动）。
    public var aiPromptSelectedIndex: Int
    /// 第三列选中提示词内部的行滚动偏移（PageUp / PageDown 调整，鼠标滚轮由面板自己处理）。
    public var aiPromptScrollLine: Int
    /// 字面锁是否处于开启状态。控制器据此展示状态标记并安排空闲自动解除。
    public var literalLockActive: Bool

    public init(
        handled: Bool,
        state: SessionState,
        mode: InputMode = .chinese,
        composition: String = "",
        candidates: [Candidate] = [],
        selectedIndex: Int = 0,
        detail: CandidateDetail? = nil,
        committedText: String? = nil,
        errorMessage: String? = nil,
        pageIndex: Int = 0,
        pageCount: Int = 1,
        totalCandidateCount: Int = 0,
        focus: CandidateFocus = .list,
        relatedCandidates: [Candidate] = [],
        relatedSelectedIndex: Int = 0,
        englishTranslations: [String] = [],
        englishSelectedIndex: Int = -1,
        correctionHint: String? = nil,
        bondedWord: String? = nil,
        bannedCandidate: String? = nil,
        aiPrompts: [DurnGeneratedPrompt] = [],
        aiPromptSelectedIndex: Int = 0,
        aiPromptScrollLine: Int = 0,
        literalLockActive: Bool = false
    ) {
        self.handled = handled
        self.state = state
        self.mode = mode
        self.composition = composition
        self.candidates = candidates
        self.selectedIndex = selectedIndex
        self.detail = detail
        self.committedText = committedText
        self.errorMessage = errorMessage
        self.pageIndex = pageIndex
        self.pageCount = pageCount
        self.totalCandidateCount = totalCandidateCount
        self.focus = focus
        self.relatedCandidates = relatedCandidates
        self.relatedSelectedIndex = relatedSelectedIndex
        self.englishTranslations = englishTranslations
        self.englishSelectedIndex = englishSelectedIndex
        self.correctionHint = correctionHint
        self.bondedWord = bondedWord
        self.bannedCandidate = bannedCandidate
        self.aiPrompts = aiPrompts
        self.aiPromptSelectedIndex = aiPromptSelectedIndex
        self.aiPromptScrollLine = aiPromptScrollLine
        self.literalLockActive = literalLockActive
    }

    public static let ignored = SessionOutput(handled: false, state: .idle)
}

public struct SessionConfiguration {
    public var sessionID: String
    public var mode: InputMode
    /// 一轮输入允许保留的全部候选数（分页前的池大小）。
    public var maxCandidates: Int
    /// 每页显示的候选数；默认等于 maxCandidates，保持单页行为。
    public var pageSize: Int
    /// 允许参与召回的 Provider 标识；nil 表示全部启用。
    public var enabledProviderIDs: Set<String>?
    public var spacePolicy: DurnSpacePolicy
    public var returnPolicy: DurnReturnPolicy
    public var digitPolicy: DurnDigitPolicy
    /// 用户自定义的「数字字面词表」（小写 ASCII 整串）。
    /// 整串命中时，后续数字按字面追加而不是当候选序号：把 data / make / name 加进来后，
    /// 普通文本框里 data1 / make2 / name3 就是标识符本身。
    /// 出厂为空——shuru / zhong 这类拼音词不能预置，否则中文数字选词整体失效。
    public var digitLiteralWords: Set<String>
    /// 会话是否切到五笔编码态。只有该状态允许「单字母 + 数字」选五笔简码；
    /// 拼音态下单字母后的数字一律字面（a1 / v5 不能被当序号吃掉）。
    /// 默认 false：产品约定不新增独立五笔输入方案，五笔仅作为候选来源存在。
    public var wubiModeEnabled: Bool
    /// 精确快捷码命中唯一候选时直接上屏（PRD 4.3.2，默认关闭）。
    public var autoCommitExactShortcut: Bool
    /// 精确快捷码命中时自动展开右侧详情（默认关闭）。
    public var autoExpandOnExact: Bool
    /// 第二列「解释扩展」是否参与交互：关闭后不再计算相关候选，
    /// → / Tab / 数字键也不会把焦点移进一个用户看不见的列。
    public var relatedCandidatesEnabled: Bool
    public var fuzzyMatchEnabled: Bool
    /// 输出脚本硬约束：所有候选与上屏文本都归一到该模式。
    public var outputScript: DurnOutputScript
    /// 组合串中间输入标点时的分段提交策略。
    public var punctuationPolicy: DurnPunctuationPolicy
    /// 标点宽度：中文态字母 / 数字 / 符号共用的单一全局状态（来自 settings，持久化）。
    /// `.halfWidth` 是出厂默认；`.fullWidth` 才使用中文全角形态。
    public var punctuationWidth: DurnPunctuationWidth
    /// 按汉语拼音错误习惯修正拼写（celue → celve）。
    public var pinyinCorrectionEnabled: Bool
    /// 连续单字上屏自动粘接成新词并按习惯模型展示。
    public var continuousBondingEnabled: Bool
    /// Shift+字母键直接插入大写 ASCII 字母（中文输入状态下）。
    public var shiftInsertsUppercase: Bool
    /// 中英混输自动识别（U盘 / prompt / report.md）。
    public var mixedInputEnabled: Bool
    /// 英文模式下空格选词后自动补一个空格（回车选词不补）。
    public var englishAutoSpace: Bool
    /// 启用的模糊音组；nil 表示使用 `FuzzyPinyinRules` 默认启用组。
    public var enabledFuzzyPinyinRules: Set<String>?
    /// 组合串最大长度，与 ContinuousInputParameters.maxCompositionLength 同源。
    public var maxCompositionLength: Int
    /// K-038「编程优化」插件：启用后 @ / . / 命令根后的空格保留在组合串里，
    /// 让邮箱、网址、CLI 指令能连续输入并由三个 Provider 补全。
    /// 默认 false —— 插件未启用时所有既有输入语义（标点分段、空格选词、数字选词）完全不变。
    public var textAssistEnabled: Bool
    /// 「边写边译」插件：启用后为前面的中文候选追加一条本机词表英文候选。
    /// 默认 false，未启用时候选池与排序完全不变。
    public var inlineTranslationEnabled: Bool
    /// 上下文预测候选：根据上文（最近上屏词）预测当前拼音可能对应的后续词 / 短语。
    /// 只追加扩展层候选并参与排序，不改变完全匹配、点击层与上屏行为。
    public var predictiveInputEnabled: Bool
    /// 隔离实验：英文模式预测。默认 false，不从用户设置开启。
    public var predictiveEnglishInputEnabled: Bool
    /// 隔离实验：中文模式中的 ASCII 英文片段预测。默认 false，不从用户设置开启。
    public var predictiveMixedInputEnabled: Bool
    /// Phase 5 离线验证开关：把最近上屏词传给知识 Provider 做有界上下文加分。
    /// 默认关闭；只有评测组显式开启，不改变生产候选排序。
    public var predictiveKnowledgeContextScoringEnabled: Bool
    /// 真实 IMK 控制器专用：允许把有效提交投递到本机时序采集器。
    /// 默认 false，回放、评测与普通会话不会写入测试语料。
    public var contextTimelineCollectionEnabled: Bool

    public init(
        sessionID: String = "session_" + UUID().uuidString,
        mode: InputMode = .chinese,
        maxCandidates: Int = 9,
        pageSize: Int = 9,
        enabledProviderIDs: Set<String>? = nil,
        spacePolicy: DurnSpacePolicy = .selectedCandidate,
        returnPolicy: DurnReturnPolicy = .rawComposition,
        digitPolicy: DurnDigitPolicy = .commit,
        digitLiteralWords: Set<String> = [],
        wubiModeEnabled: Bool = false,
        autoCommitExactShortcut: Bool = false,
        autoExpandOnExact: Bool = false,
        relatedCandidatesEnabled: Bool = true,
        fuzzyMatchEnabled: Bool = true,
        outputScript: DurnOutputScript = .simplified,
        punctuationPolicy: DurnPunctuationPolicy = .followInputState,
        punctuationWidth: DurnPunctuationWidth = .halfWidth,
        pinyinCorrectionEnabled: Bool = true,
        continuousBondingEnabled: Bool = true,
        shiftInsertsUppercase: Bool = true,
        mixedInputEnabled: Bool = true,
        englishAutoSpace: Bool = true,
        enabledFuzzyPinyinRules: Set<String>? = nil,
        maxCompositionLength: Int = ContinuousInputParameters.sharedMaxInputLength,
        textAssistEnabled: Bool = false,
        inlineTranslationEnabled: Bool = false,
        predictiveInputEnabled: Bool = true,
        predictiveEnglishInputEnabled: Bool = false,
        predictiveMixedInputEnabled: Bool = false,
        predictiveKnowledgeContextScoringEnabled: Bool = false,
        contextTimelineCollectionEnabled: Bool = false
    ) {
        self.sessionID = sessionID
        self.mode = mode
        self.maxCandidates = maxCandidates
        self.pageSize = pageSize
        self.enabledProviderIDs = enabledProviderIDs
        self.spacePolicy = spacePolicy
        self.returnPolicy = returnPolicy
        self.digitPolicy = digitPolicy
        self.digitLiteralWords = digitLiteralWords
        self.wubiModeEnabled = wubiModeEnabled
        self.autoCommitExactShortcut = autoCommitExactShortcut
        self.autoExpandOnExact = autoExpandOnExact
        self.relatedCandidatesEnabled = relatedCandidatesEnabled
        self.fuzzyMatchEnabled = fuzzyMatchEnabled
        self.outputScript = outputScript
        self.punctuationPolicy = punctuationPolicy
        self.punctuationWidth = punctuationWidth
        self.pinyinCorrectionEnabled = pinyinCorrectionEnabled
        self.continuousBondingEnabled = continuousBondingEnabled
        self.shiftInsertsUppercase = shiftInsertsUppercase
        self.mixedInputEnabled = mixedInputEnabled
        self.englishAutoSpace = englishAutoSpace
        self.enabledFuzzyPinyinRules = enabledFuzzyPinyinRules
        self.maxCompositionLength = maxCompositionLength
        self.textAssistEnabled = textAssistEnabled
        self.inlineTranslationEnabled = inlineTranslationEnabled
        self.predictiveInputEnabled = predictiveInputEnabled
        self.predictiveEnglishInputEnabled = predictiveEnglishInputEnabled
        self.predictiveMixedInputEnabled = predictiveMixedInputEnabled
        self.predictiveKnowledgeContextScoringEnabled = predictiveKnowledgeContextScoringEnabled
        self.contextTimelineCollectionEnabled = contextTimelineCollectionEnabled
    }

    /// 从用户偏好构造会话配置。设置中的 maxCandidates 是分页前的候选池上限。
    /// 输出脚本选「英文」时默认进入英文输入模式，避免汉字候选被过滤后列表为空。
    public static func applying(_ settings: DurnSettings) -> SessionConfiguration {
        var enabledProviderIDs = settings.enabledProviderIDs
        if !settings.predictiveKnowledgeEnabled {
            enabledProviderIDs.remove("durn.knowledge")
        }
        return SessionConfiguration(
            mode: (settings.outputScript == .english || settings.defaultMode == .english) ? .english : .chinese,
            maxCandidates: settings.normalized().maxCandidates,
            pageSize: settings.pagingEnabled ? settings.normalized().pageSize : settings.normalized().maxCandidates,
            enabledProviderIDs: enabledProviderIDs,
            spacePolicy: settings.spacePolicy,
            returnPolicy: settings.returnPolicy,
            digitPolicy: settings.digitPolicy,
            digitLiteralWords: Set(settings.normalized().digitLiteralWords),
            autoCommitExactShortcut: settings.autoCommitExactShortcut,
            autoExpandOnExact: settings.autoExpandOnExact,
            relatedCandidatesEnabled: settings.showExplanationColumn,
            fuzzyMatchEnabled: settings.fuzzyMatchEnabled,
            outputScript: settings.outputScript,
            punctuationPolicy: settings.punctuationPolicy,
            punctuationWidth: settings.punctuationWidth,
            pinyinCorrectionEnabled: settings.pinyinCorrectionEnabled,
            continuousBondingEnabled: settings.continuousBondingEnabled,
            shiftInsertsUppercase: settings.shiftInsertsUppercase,
            mixedInputEnabled: settings.mixedInputEnabled,
            englishAutoSpace: settings.englishAutoSpaceAfterSelection,
            enabledFuzzyPinyinRules: settings.enabledFuzzyPinyinRules,
            maxCompositionLength: ContinuousInputParameters().maxCompositionLength,
            textAssistEnabled: false,
            inlineTranslationEnabled: false,
            predictiveInputEnabled: settings.predictiveInputEnabled,
            predictiveKnowledgeContextScoringEnabled: settings.predictiveKnowledgeEnabled
                && settings.predictiveKnowledgeContextScoringEnabled
        )
    }
}

/// 输入会话：组合文本、候选、分页、选择与上屏的唯一状态源。
/// IMK 控制器与 Replay 测试都只通过本类驱动，保证真实输入与仿真重放走同一条链路。
public final class InputSession {
    public private(set) var configuration: SessionConfiguration
    public private(set) var state: SessionState = .idle
    /// 查询用的组合串：中文模式一律小写，英文模式保留原字符（引擎不区分大小写）。
    public private(set) var composition: String = ""
    /// 用户真实敲出的组合串（保留 Shift 产生的大写字母）。
    /// marked text / 原样上屏 / 标点分段都展示这一份，避免 `U盘` 被写成 `u盘`。
    public private(set) var rawComposition: String = ""
    /// 显式音节边界（隔音符）：相对 `composition` 的字母偏移。
    /// 用户敲 `xi'an` 时组合串仍是扁平 `xian`，这里记录 `[2]`；
    /// 候选召回时只在音节边界上对齐，避免被当成整音节 `xian`（先/县/现）。
    /// 为空表示用户没有敲隔音符，所有既有行为保持不变。
    public private(set) var syllableBreaks: [Int] = []
    /// 当前页候选（UI 直接渲染这一份）。
    public private(set) var candidates: [Candidate] = []
    /// 本轮全部候选（分页前的有序池）。
    public private(set) var allCandidates: [Candidate] = []
    public private(set) var selectedIndex: Int = 0
    public private(set) var pageIndex: Int = 0
    public private(set) var currentRequestID: String?
    /// 右侧相关候选与焦点状态，UI 只渲染这一份，重放测试也读同一份。
    public private(set) var focus: CandidateFocus = .list
    /// 第三列 AI 辅助提示词：由控制器异步生成后回填；空数组表示本版未生成。
    public private(set) var aiPrompts: [DurnGeneratedPrompt] = []
    public private(set) var aiPromptSelectedIndex = 0
    /// 选中提示词的行滚动偏移；换条目 / 重新生成 / 离开第三列时归零。
    public private(set) var aiPromptScrollLine = 0
    public private(set) var relatedCandidates: [Candidate] = []
    public private(set) var relatedSelectedIndex: Int = 0
    /// 第二列下半部分：AI 英文翻译候选（固定编号 4/5/6），由控制器异步回填。
    public private(set) var englishTranslations: [String] = []
    /// 当前选中的英文候选下标；-1 表示焦点仍在相关候选（1–3）。
    public private(set) var englishSelectedIndex: Int = -1
    /// 条件化选词学习：key 是 input|word，只修正该输入串下的排序。
    public private(set) var selectionPolicy: SelectionRankingPolicy
    /// 连续上屏片段、粘接新词与按键时间偏移统计（离线习惯模型）。
    public private(set) var continuousInput: ContinuousInputModel
    /// 本地上下文预测模型（Runtime A）：仅本机统计，不联网、不调用模型。
    public private(set) var contextPrediction: ContextPredictionModel
    /// 交给控制器写回本机文件的拼音修正确认事件（会话层不直接写盘）。
    public private(set) var pendingCorrectionLearnings: [CorrectionLearning] = []
    /// 当前生效的字符宽度：只有中文态 + 显式全角才使用全角形态；
    /// 默认 `.halfWidth` 与英文态都保持 ASCII 半角。
    /// 宽度是 settings 里的单一全局状态，中英 / 简繁切换、设置热重载、
    /// 会话重建都不会改写它；唯一写入口是 `Shift+Ctrl+.` 或偏好设置。
    public var usesFullWidthPunctuation: Bool {
        configuration.mode == .chinese && configuration.punctuationWidth.isFullWidth
    }
    /// 中文引号成对交替：同一个键先出左引号，下一次出右引号。
    private var singleQuoteClosed = false
    private var doubleQuoteClosed = false
    /// Shift+字母刚直通上屏（组合串为空）后置位：紧跟的编程符号 / 数字继续直通，
    /// 保证中文态下 `C++` / `C#` / `C20` 不会被 handlePunctuation 转成全角符号。
    private var lastDirectASCII = false
    /// 标识符内部允许出现的 ASCII 符号（与控制器 `isIdentifierContinuation` 同口径）。
    /// 刚直通大写字幕后紧跟这些符号时保持 ASCII；自然语言标点不在其中。
    private static let identifierContinuationSymbols: Set<Character> =
        ["_", "-", ".", "\\", "/", "@", "#", "$", "%", "^", "&", "*", "+",
         "=", "{", "}", "[", "]", "|", "~", "`"]
    /// `-` / `=` 刚被当成翻页别名用过时记录物理字符。
    /// 下一个按键若是 ASCII 标识符延续（字母 / 数字 / `_` / `/` 等），
    /// 说明用户其实在敲标识串：把这次别名回滚成字面字符，再继续本轮组合。
    private var pendingPagingAlias: String?
    /// 上一次别名是否真的翻动了候选页。它只描述「别名生效」这一事实：
    /// 第 1 页按 `-`、只有一页、或没有候选时都是 false。
    /// 真翻过页后数字在普通文本框里回到候选序号语义（第 2 页按 2 选本页第 2 个），
    /// 在字面优先宿主里仍按字面处理；别名没生效时数字一律回滚成字面。
    private var pendingPagingAliasFlipped = false
    /// 组合串起点前一个字符是否是 ASCII 标识符延续。
    /// 由控制器 / 回放在组合串为空时注入；用于「标识符前文不展开简称」。
    private var compositionPrecededByIdentifier = false
    /// 同一组合串的拼音合法性缓存：纠错召回与候选分层都要用，
    /// 每次按键只切分一次，避免长串重复跑 DP。
    private var illegalPinyinCache: (input: String, illegal: Bool)?
    /// 字面锁：按键直通旁路，不是输入法状态。上锁期间单字符按键按真实字符直通上屏，
    /// 不取词 / 不翻页 / 不纠错 / 不做全角转换；解锁后回到上锁前的模式与宽度。
    public private(set) var isLiteralLockActive = false
    /// 空闲自动解除的门槛：用户忘记在锁里时，下一次输入必须能恢复中文。
    public var literalLockIdleTimeout: TimeInterval = 8
    private var literalLockLastActivity: TimeInterval = 0
    /// 回放 / 单测用的虚拟时钟偏移：模拟用户停顿，不改变生产计时。
    private var literalLockClockOffset: TimeInterval = 0
    /// 连续左 Shift 轻点计数：三次开关字面锁。间隔过长视为新的手势序列。
    private var shiftTapCount = 0
    private var lastShiftTapAt: TimeInterval = 0
    private static let shiftTapInterval: TimeInterval = 0.6
    /// 本轮组合周期内用户是否用上下键 / 数字键 / 鼠标显式选过词。
    /// 决定标点键该上屏「选中候选」还是「原始组合串」。
    private var userExplicitlySelected = false
    /// 本轮组合内是否用上下键移动过但尚未上屏。Esc 的 abandon 信号必须
    /// 独立于 userExplicitlySelected：后者在移动时就会被置 true，复用会把
    /// abandon 永久关掉。
    private var selectionMovedWithoutCommit = false
    /// 本轮组合内用户实际经过的全局候选位次；skip 惩罚只覆盖这里面的候选，
    /// 而不是假定所选位置之前的整页候选都「被看到」。
    private var visitedCandidateRanks: Set<Int> = []
    /// 预览单击的待确认反馈：双击的第一次单击不立即记 select，
    /// 只有随后没有上屏同一候选（用户继续输入 / 移动 / 翻页）时才落账。
    private var pendingPreviewSelect: (input: String, word: String, rank: Int)?
    /// 删除后重输入：本轮组合串是否被退格改过。
    private var compositionEdited = false
    /// 最近一次退格时刻，用于跨「删空后重新输入」的短时确认。
    private var lastEditAt: TimeInterval?
    /// 本轮组合串内的按键时间戳，用于计算连续输入的 offset。
    private var keyTimestamps: [TimeInterval] = []
    /// 上一次字面上屏是否以全角数字结尾（０-９）。只用于把紧随其后的「.」
    /// 映射成全角小数点「．」，不影响其它标点规则。
    private var lastCommitWasDigit = false
    /// 本轮组合周期内「连续上屏」已累计的汉字数：把一次连续上屏限制在一个自然
    /// 句段内（目标 16 汉字收尾，硬上限 24 汉字），避免无限串联。
    private var partialCommitHanzi = 0
    private var currentCorrectionHint: String?
    private var currentBondedWord: String?
    /// 最近一次上屏的预测候选词：用于显式否认（整词撤回 / 同串改选）时回写负反馈。
    private var lastCommittedPredictionWord: String?
    private var lastCommittedPredictionInput: String?
    private var lastCommittedPredictionWasEnglish = false
    /// 英文实验只跟踪本会话内显式上屏的普通英文单词，不读取宿主文本。
    private var recentEnglishPredictionWords: [String] = []
    /// 当前页新出现的预测项；同一项持续可见时不按每次刷新重复计展示。
    private var visiblePredictionIDs: Set<String> = []
    private var predictionModificationRecorded = false
    /// 用户的中文简 / 繁偏好；英文运行时把 outputScript 置为 .english 后仍据此恢复。
    private var preferredChineseOutputScript: DurnOutputScript = .simplified

    public var pageCount: Int {
        let size = max(1, configuration.pageSize)
        return max(1, (allCandidates.count + size - 1) / size)
    }

    /// 候选上屏回调：面板点击、空格/数字/回车选词都经 `commit(_:signal:)` 单一出口，
    /// 上层据此记录命中/学习（例如 ai_corpus 的 hit_count），避免只在鼠标路径计数。
    public var onCandidateCommitted: ((Candidate) -> Void)?

    private let chineseEngine: InputEngine
    private let englishEngine: InputEngine
    private let candidateManager: CandidateManager
    /// 本机禁用候选表：Shift+Ctrl+- 删除后写入，之后同一编码不再召回该词。
    private let candidateBans: CandidateBanStore
    private var lastBannedCandidate: String?
    private var committedCandidateIDs = Set<String>()
    private var latestQuery: (requestID: String, input: String)?

    public init(
        configuration: SessionConfiguration = SessionConfiguration(),
        chineseEngine: InputEngine = PinyinEngine(),
        englishEngine: InputEngine = EnglishEngine(),
        candidateManager: CandidateManager = CandidateManager(),
        selectionPolicy: SelectionRankingPolicy = SelectionRankingPolicy(),
        continuousInput: ContinuousInputModel = ContinuousInputModel(),
        contextPrediction: ContextPredictionModel = ContextPredictionModel(),
        candidateBans: CandidateBanStore = .shared
    ) {
        self.configuration = configuration
        self.chineseEngine = chineseEngine
        self.englishEngine = englishEngine
        self.candidateManager = candidateManager
        self.selectionPolicy = selectionPolicy
        self.continuousInput = continuousInput
        self.contextPrediction = contextPrediction
        self.candidateBans = candidateBans
        self.configuration.mode = configuration.mode
        if configuration.outputScript != .english {
            self.preferredChineseOutputScript = configuration.outputScript
        }
    }

    public func setSelectionPolicy(_ policy: SelectionRankingPolicy) {
        selectionPolicy = policy
    }

    /// 隐式负反馈：上屏后短时间删除 / 改选时，对旧词做弱降权。
    /// 只改本机选词策略；原生引擎的弱化由控制器另行下发。
    public func recordRetraction(input: String, word: String, now: Date = Date()) {
        selectionPolicy.record(.retract, input: input, word: word, rank: 0, now: now)
        // 隐式否认只作用于「刚上屏的预测词」：用户删掉或改选它，说明这次预测错了。
        if lastCommittedPredictionInput == input, let predicted = lastCommittedPredictionWord {
            // 整词撤回与同串改选都是显式拒绝；其他组合的撤回不影响这次预测。
            if lastCommittedPredictionWasEnglish {
                contextPrediction.recordEnglishPredictionRejected(word: predicted)
            } else {
                contextPrediction.recordPredictionRejected(word: predicted)
            }
            lastCommittedPredictionWord = nil
            lastCommittedPredictionInput = nil
            lastCommittedPredictionWasEnglish = false
        }
    }

    public func setContinuousInput(_ model: ContinuousInputModel) {
        continuousInput = model
    }

    public func setContextPrediction(_ model: ContextPredictionModel) {
        contextPrediction = model
    }

    /// 取出待注入个人词库的新词（控制器调用，避免会话层依赖原生引擎实例）。
    public func takeBondInjections() -> [BondInjection] {
        continuousInput.takePendingInjections()
    }

    /// 取出待持久化的拼音修正确认事件。
    public func takeCorrectionLearnings() -> [CorrectionLearning] {
        let items = pendingCorrectionLearnings
        pendingCorrectionLearnings.removeAll()
        return items
    }

    public var currentEngine: InputEngine {
        configuration.mode == .chinese ? chineseEngine : englishEngine
    }

    public var selectedCandidate: Candidate? {
        guard candidates.indices.contains(selectedIndex) else { return nil }
        return candidates[selectedIndex]
    }

    public func apply(_ configuration: SessionConfiguration) {
        if configuration.outputScript != .english {
            preferredChineseOutputScript = configuration.outputScript
        }
        let keepSessionID = self.configuration.sessionID
        var next = configuration
        next.sessionID = keepSessionID
        // 中英模式是**运行时状态**：用户用 Caps Lock 切到英文后，设置热重载、
        // 切换输入框、宿主重新激活都会重新 apply 一次配置；若直接采用
        // `defaultMode`，英文态会被无声打回中文——用户看到的就是「切不了英文」。
        // 用户显式修改「默认输入模式」时由控制器调用 switchToFreshMode 覆盖这里。
        next.mode = self.configuration.mode
        // 英文模式必须继续绑死只输出 ASCII 的硬约束，不能被设置里的简/繁脚本覆盖。
        if next.mode == .english {
            next.outputScript = .english
        } else if next.outputScript == .english {
            // 设置里的「输出英文」只约束英文模式。切回中文时若继续沿用，
            // 归一化会把全部汉字候选过滤掉，表现为「中文模式没有候选」。
            next.outputScript = preferredChineseOutputScript
        }
        // 切换输出脚本时，当前已渲染的候选也必须立即归一，不能等下一轮输入才生效。
        if next.outputScript != self.configuration.outputScript {
            allCandidates = ScriptNormalizer.normalize(allCandidates, script: next.outputScript)
        }
        self.configuration = next
        // 配置热重载（失焦重激活 / 改设置 / 宿主上下文变化）后，空格必须回到「未移动高亮」语义。
        selectionMovedWithoutCommit = false
        applyPage()
    }

    /// 宿主失焦 / 切换输入框时丢弃「高亮已被移动」的意图。
    /// 组合串可能挂起到下一次激活继续输入，但空格语义必须回到未移动状态，
    /// 否则下次聚焦后第一个空格会莫名上屏一个用户早已忘记的高亮候选。
    public func clearSelectionMovement() {
        selectionMovedWithoutCommit = false
    }

    public func setMode(_ mode: InputMode) {
        guard configuration.mode != mode else { return }
        // Shift+Option+Space 与 Caps Lock 共用同一条全新会话链路：清组合、清候选并同步输出脚本。
        _ = switchToFreshMode(mode, chineseOutputScript: preferredChineseOutputScript)
    }

    /// 控制器 / 回放在组合串为空时注入「前一个字符是否 ASCII 标识符延续」。
    /// 只影响非拼音组合串的空格展开：标识符中间打 aif / zhonggup
    /// 不能被简称 / 纠错改写成中文词。合法拼音的中文选词不受影响。
    public func setPrecededByIdentifier(_ value: Bool) {
        compositionPrecededByIdentifier = value
    }

    /// 切换全角 / 半角字符（Shift+Ctrl+.），返回切换后的宽度。
    /// 宽度是中文态共用的单一全局状态：只改变**后续字符**的宽度，不丢弃正在输入的
    /// 组合串与候选，也不改变中英模式与简繁偏好。返回值由控制器写回 settings 持久化，
    /// 偏好设置页读写同一个字段，因此重启、换引擎、重建会话后仍保持用户的选择。
    @discardableResult
    public func togglePunctuationWidth() -> DurnPunctuationWidth {
        let next: DurnPunctuationWidth = configuration.punctuationWidth.isFullWidth
            ? .halfWidth : .fullWidth
        configuration.punctuationWidth = next
        return next
    }

    /// 返回当前会话状态的快照，供控制器把「只改后续行为」的状态切换
    /// （全/半角）重新同步到宿主与候选窗，而不作废本轮组合。
    public func refreshedOutput() -> SessionOutput {
        output(handled: true)
    }

    /// K-037：Caps Lock 中英互切专用的「全新会话」入口。
    /// 与 setMode 的差别是**无条件** reset：即便目标模式与当前相同也丢弃本轮组合、
    /// 候选、右侧焦点、连续粘接链与两个引擎的内部状态；并同步输出脚本硬约束，
    /// 让英文态经 `ScriptNormalizer.normalize(.english)` 过滤掉所有汉字候选。
    /// 中文态恢复用户原本的简 / 繁偏好，不擅自覆盖。
    public func switchToFreshMode(_ target: InputMode,
                                  chineseOutputScript: DurnOutputScript) -> SessionOutput {
        if chineseOutputScript != .english {
            preferredChineseOutputScript = chineseOutputScript
        }
        // 中文态绝不能继承「只输出 ASCII」的英文硬约束：否则切回中文后
        // ScriptNormalizer 会把全部汉字候选过滤掉，用户看到的是「切了没候选」。
        let chineseScript = chineseOutputScript == .english
            ? preferredChineseOutputScript : chineseOutputScript
        reset()
        // 切换后状态必须干净：引号成对交替、以及「上一段以 ASCII 数字 / 分隔符收尾
        // 继续半角」都是**上一输入状态**的记忆，不能带进新模式。否则会出现
        // 「切到中文后第一下引号是右引号」「切到中文后逗号仍是半角」这类
        // 与切换直觉相反、且用户无法解释的结果。
        singleQuoteClosed = false
        doubleQuoteClosed = false
        lastCommitWasDigit = false
        configuration.mode = target
        configuration.outputScript = target == .english ? .english : chineseScript
        // reset() 时 currentEngine 还是旧引擎；改完 mode 再 reset 新引擎，
        // 保证两边都不残留上一次的查询状态。
        currentEngine.reset()
        state = .idle
        return output(handled: true)
    }

    /// 指针选中：只移动选中项并展开右侧详情，绝不自动上屏。
    /// 候选面板单击调用此方法；上屏仍由双击、空格、数字键或详情区按钮显式触发。
    /// 同时把这次点击记为一次弱选词信号，供后续同串输入重排使用。
    public func select(at index: Int) -> SessionOutput {
        guard candidates.indices.contains(index) else { return .ignored }
        selectedIndex = index
        focus = .list
        userExplicitlySelected = true
        state = .expanded
        let candidate = candidates[index]
        // 预览单击只移动光标；真正的 select 反馈延迟到确认「不是双击上屏」后再记。
        // 同一次双击里第一次单击不落账，commit 才是唯一强反馈。
        let rank = globalRank(of: candidate)
        if let pending = pendingPreviewSelect,
           pending.input != composition || pending.word != candidate.content.primary {
            selectionPolicy.record(.select, input: pending.input, word: pending.word,
                                   rank: pending.rank)
        }
        pendingPreviewSelect = (composition, candidate.content.primary, rank)
        // ① 立即重排是可选行为（默认关）：开启时列表会跳动，因此必须把选中项
        //    重新定位，避免用户刚点中的行跑掉。
        if selectionPolicy.parameters.immediateReorder {
            reorderRendered(keeping: candidate.candidateID)
        }
        refreshRelated()
        return output(handled: true)
    }

    /// 把待确认的预览单击落账（用户没有上屏该候选，而是继续操作）。
    private func flushPendingPreviewSelect() {
        guard let pending = pendingPreviewSelect else { return }
        pendingPreviewSelect = nil
        selectionPolicy.record(.select, input: pending.input, word: pending.word,
                               rank: pending.rank)
    }

    /// 上屏前消解预览单击：上屏同一候选时丢弃（双击的第一次单击不记），
    /// 上屏别的候选时把之前的预览单击落账。
    private func resolvePendingPreviewSelect(committing candidate: Candidate) {
        guard let pending = pendingPreviewSelect else { return }
        pendingPreviewSelect = nil
        guard pending.input != composition
            || pending.word != candidate.content.primary else { return }
        selectionPolicy.record(.select, input: pending.input, word: pending.word,
                               rank: pending.rank)
    }

    /// Shift+Ctrl+-：删除当前选中的候选，并写入本机禁用表。
    /// 只改本机用户表，不动内置词库；同一编码后续不再召回该词。
    @discardableResult
    public func deleteSelectedCandidate() -> SessionOutput {
        guard focus == .list,
              !composition.isEmpty,
              candidates.indices.contains(selectedIndex),
              state == .presenting || state == .expanded else { return .ignored }
        flushPendingPreviewSelect()
        let word = candidates[selectedIndex].content.primary
        guard candidateBans.add(code: composition, word: word) else { return .ignored }
        lastBannedCandidate = word
        allCandidates.removeAll { $0.content.primary == word }
        relatedCandidates.removeAll { $0.content.primary == word }
        visitedCandidateRanks.removeAll()
        applyPage(resetSelection: false)
        if candidates.isEmpty {
            state = .composing
            focus = .list
        } else {
            selectedIndex = min(selectedIndex, candidates.count - 1)
            state = .presenting
        }
        return output(handled: true)
    }

    /// 在本轮已渲染的池上应用选词修正，并保持当前选中项可见。
    private func reorderRendered(keeping candidateID: String) {
        guard !allCandidates.isEmpty else { return }
        allCandidates = applyCandidatePolicy(allCandidates)
        let size = max(1, configuration.pageSize)
        if let global = allCandidates.firstIndex(where: { $0.candidateID == candidateID }) {
            pageIndex = min(global / size, max(0, (allCandidates.count - 1) / size))
            applyPage(resetSelection: false)
            selectedIndex = global % size
        } else {
            applyPage(resetSelection: false)
        }
    }

    /// 统一候选策略：个人数据 > 点击调权 > 完全匹配 > 最大子串 > 模糊纠错 > 组合句 > 扩展 > 五笔。
    private func applyCandidatePolicy(_ candidates: [Candidate]) -> [Candidate] {
        // 逐键延迟诊断：内部再分四段（准备 / 提权 / 排序 / 有界重排 / 收尾），
        // 否则「cand.policy 6ms」无法判断该优化哪一块。未开计时时是空操作。
        DurnInputLatencyTrace.mark("policy.begin")
        // 没有学习记录（首次安装 / 回放）时跳过全量映射，避免给每键查询增加固定开销。
        let hasFeedback = !selectionPolicy.records.isEmpty
        // 整串完整命中存在时，读音只覆盖前缀的候选只是辅助回退位（回退链 /
        // 首音节单字池 / 引擎前导段）。它们没有资格以「最大子串匹配」层压过
        // 整串纠错 / 等价候选，否则 shikeerzi→适可而止、lvlinhaohan→绿林好汉
        // 会被十几个前缀单字埋到第二页。这是 C++ hasGenuineFullMatch 规则在
        // 会话合并层（纠错、回退链加入之后）的同一口径推广。
        let hasFullInputMatch = configuration.mode == .chinese
            && candidates.contains { Self.coversFullInput($0, input: self.composition) }
        let auxiliaryIDs: Set<String> = hasFullInputMatch
            ? Set(candidates.lazy.filter { Self.isPrefixOnly($0, input: self.composition) }
                .map(\.candidateID))
            : []
        DurnInputLatencyTrace.mark("policy.prepare")
        // 批量提权先算：它会顺带建好「词 → 记录」倒排索引，后面习惯词的
        // boost / 否定判断就能只查自己的桶，不再整表重扫。
        selectionPolicy.prepareLookupIndex()
        let boosts = selectionPolicy.selectionBoosts(for: candidates, input: composition)
        DurnInputLatencyTrace.mark("policy.boosts")
        // 个人层出口：仅对自动学习的 durn.habit 习惯词生效。被明确否定后
        // 打上 personal-demoted，让 CandidatePolicy 将其降回普通词层；
        // 用户自定义词典、短语库与前缀快捷码仍保持个人置顶。
        let candidates = (hasFeedback || !auxiliaryIDs.isEmpty)
            ? candidates.map { candidate -> Candidate in
                var candidate = candidate
                if auxiliaryIDs.contains(candidate.candidateID) {
                    candidate.metadata.tags = Array(Set(
                        candidate.metadata.tags + ["auxiliary-prefix"])).sorted()
                }
                guard hasFeedback, candidate.metadata.source == "durn.habit",
                      !candidate.metadata.tags.contains("personal-demoted")
                else { return candidate }
                let word = candidate.content.primary
                let ownBoost = selectionPolicy.boost(input: composition, word: word)
                let shouldDemote = selectionPolicy.isDemoted(input: composition, word: word)
                    || (ownBoost <= 0
                        && selectionPolicy.hasStrongAlternative(
                            input: composition, word: word))
                guard shouldDemote else { return candidate }
                // 同时收回习惯词自带的 priority/personalWeight，否则即使离开
                // personal 层，0.9 priority 仍会把被否定的词顶在普通词库词前面。
                candidate.metadata.tags.append("personal-demoted")
                candidate.ranking.priority = 50
                candidate.ranking.personalWeight = 0
                return candidate
            }
            : candidates
        DurnInputLatencyTrace.mark("policy.habits")
        // 点击层同权时用「最近一次确认」排序：单字（wei→为）反复选择才能稳定上位，
        // 不会被历史 maxRank 永久压制。
        let recencies = hasFeedback ? Dictionary(uniqueKeysWithValues: candidates.map {
            ($0.candidateID,
             selectionPolicy.lastConfirmed(input: composition, word: $0.content.primary))
        }) : [:]
        // 只有 commit / 多次显式选择过的词才能从 exact 提升到 clicked；
        // 单击预览只在本层内有界移动（P0-3）。提升还必须通过「静态词频主导」
        // 门禁：低置信异体、以及比本串最高频完全匹配词低一个量级的词不得跨层，
        // 否则点两次「筦键」就会把「关键」挤到第 2 位。
        let bestExactFrequency = CandidatePolicy.bestExactStaticFrequency(
            among: candidates, input: composition)
        let promotedIDs = hasFeedback ? Set(candidates.filter {
            selectionPolicy.isTierPromoted(input: composition, word: $0.content.primary)
                && CandidatePolicy.isPromotionEligible(
                    $0, bestExactFrequency: bestExactFrequency)
        }.map(\.candidateID)) : []
        let illegalComposition: Bool? = candidates.contains {
            $0.match.strategy == .abbreviation
        } ? isIllegalPinyin(composition) : nil
        func tierOf(_ candidate: Candidate) -> CandidateTier {
            CandidatePolicy.tier(
                for: candidate, input: composition,
                selectionBoost: boosts[candidate.candidateID] ?? 0,
                promoted: !promotedIDs.isEmpty
                    && promotedIDs.contains(candidate.candidateID),
                illegalInput: illegalComposition
            )
        }
        let ordered = CandidatePolicy.order(
            candidates, input: composition, boosts: boosts, recencies: recencies,
            promotedIDs: promotedIDs, illegalInput: illegalComposition
        )
        DurnInputLatencyTrace.mark("policy.order")
        guard ordered.count > 1 else { return ordered }

        // 学习反馈只在相同匹配层内微调；最大子串还必须保持相同覆盖率，
        // 避免短读音的历史偏好跨越完整匹配，或有界重排重新变成跨层提权。
        var result: [Candidate] = []
        var start = 0
        while start < ordered.count {
            let tier = tierOf(ordered[start])
            let coverage = tier == .substring
                ? Self.prefixCoverage(of: ordered[start], input: composition) : 0
            var end = start + 1
            while end < ordered.count {
                let nextTier = tierOf(ordered[end])
                let nextCoverage = nextTier == .substring
                    ? Self.prefixCoverage(of: ordered[end], input: composition) : 0
                guard nextTier == tier, nextCoverage == coverage else { break }
                end += 1
            }
            if tier == .clicked {
                // 点击层已由 CandidatePolicy 按 boost + 最近确认时间排好；
                // 再走 reorder 会用引擎原始分把刚被选中的词压回去（wei→为 的根因）。
                result.append(contentsOf: ordered[start..<end])
            } else {
                result.append(contentsOf: selectionPolicy.reorder(
                    Array(ordered[start..<end]), input: composition, precomputedBoosts: boosts
                ))
            }
            start = end
        }
        DurnInputLatencyTrace.mark("policy.reorder")

        let input = composition.lowercased()
        // sh / zh 不是完整音节。没有完整匹配时，先给一个单字锚点，再放多字补全，
        // 避免世界 / 时间这类扩展词把「是」等常用单字彻底挤出首页。
        if input.count == 2, let first = result.first,
           tierOf(first) == .extended,
           let anchorIndex = result.firstIndex(where: { candidate in
               guard candidate.metadata.source == "durn.native",
                     candidate.match.strategy == .prefix,
                     candidate.content.primary.count == 1,
                     let reading = candidate.content.secondary?.lowercased() else { return false }
               return reading.count > input.count && reading.hasPrefix(input)
           }) {
            let anchor = result.remove(at: anchorIndex)
            result.insert(anchor, at: 0)
        }

        // 完整匹配仍占首位；最多一条更长的原生 / 习惯补全紧随其后。
        // 只允许这两类来源，避免个人扩展词或其它 Provider 借补全重新跨层；
        // 负 boost 的补全不得被重新插回 exact 之前（P0-5）。
        if let first = result.first {
            let firstTier = tierOf(first)
            let clickedCount = result.filter { tierOf($0) == .clicked }.count
            let isShortPrefixAnchor = input.count == 2
                && first.metadata.source == "durn.native"
                && first.match.strategy == .prefix
                && first.content.primary.count == 1
            // 多条 clicked 是用户显式调权后的连续序列，自动补全不能插进其中；
            // 首位已经是 clicked（刚上屏的词）时也不插补全，避免未选中的
            // 同音扩展词突然跳到第 2 位（wei 上屏「未」后「微软」抢位）。
            if clickedCount <= 1,
               firstTier == .personal || firstTier == .exact || isShortPrefixAnchor {
                let completions = result.dropFirst().filter { candidate in
                    let source = candidate.metadata.source
                    guard source == "durn.native" || source == "durn.habit",
                          !CandidatePolicy.isComposition(candidate),
                          (boosts[candidate.candidateID] ?? 0) >= 0,
                          let reading = candidate.content.secondary?.lowercased(),
                          reading.count > input.count,
                          reading.hasPrefix(input) else { return false }
                    return true
                }
                let habits = completions.filter { $0.metadata.source == "durn.habit" }
                let native = completions.filter { $0.metadata.source == "durn.native" }
                let promoted = Array((habits + native).prefix(1))
                if !promoted.isEmpty {
                    let ids = Set(promoted.map(\.candidateID))
                    result.removeAll { ids.contains($0.candidateID) }
                    // 完全匹配仍占首位；补全最多 1 条紧随其后。负 boost 的补全
                    // 已在上面过滤掉，不会被重新插回 exact 之前（P0-5）。
                    result.insert(contentsOf: promoted, at: min(1, result.count))
                }
            }
        }
        DurnInputLatencyTrace.mark("policy.tail")
        return result
    }

    /// 右侧相关候选：单击只选中，双击 / 空格 / 回车上屏。
    public func selectRelated(at index: Int) -> SessionOutput {
        guard relatedCandidates.indices.contains(index) else { return .ignored }
        focus = .detail
        relatedSelectedIndex = index
        state = .expanded
        return output(handled: true)
    }

    public func commitRelated(at index: Int) -> SessionOutput {
        guard relatedCandidates.indices.contains(index) else { return .ignored }
        return commit(relatedCandidates[index], signal: .relatedCommit)
    }

    /// 控制器回填 AI 英文翻译（最多 3 条，面板固定编号 4/5/6）。
    /// 结果回来时若焦点在第二列，保持用户当前选择；只有整列都空了才退回左侧。
    @discardableResult
    public func setEnglishTranslations(_ texts: [String]) -> SessionOutput {
        let cleaned = Array(texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3))
        guard cleaned != englishTranslations else { return output(handled: true) }
        englishTranslations = cleaned
        if englishSelectedIndex >= cleaned.count {
            englishSelectedIndex = cleaned.isEmpty ? -1 : cleaned.count - 1
        }
        if focus == .detail, relatedCandidates.isEmpty, cleaned.isEmpty {
            focus = .list
            state = candidates.isEmpty ? .composing : .presenting
        }
        return output(handled: true)
    }

    public func clearEnglishTranslations() {
        englishTranslations = []
        englishSelectedIndex = -1
    }

    /// 面板点击英文行：只移动选中，不直接上屏（与相关候选项一致）。
    public func selectEnglish(at index: Int) -> SessionOutput {
        guard englishTranslations.indices.contains(index) else { return .ignored }
        focus = .detail
        englishSelectedIndex = index
        state = .expanded
        return output(handled: true)
    }

    /// 上屏选中的英文翻译：输入中文、输出并上屏英文。
    /// 英文不进入中文连续粘接 / 条件化选词学习，避免污染中文习惯模型。
    public func commitEnglish(at index: Int) -> SessionOutput {
        guard englishTranslations.indices.contains(index) else { return .ignored }
        let text = englishTranslations[index]
        focus = .list
        englishSelectedIndex = -1
        return finishCommit(text, recordWord: nil, boundary: true, learn: false)
    }

    public func reset() {
        resetComposition()
        isLiteralLockActive = false
        literalLockLastActivity = 0
        shiftTapCount = 0
        continuousInput.markBoundary()
        committedCandidateIDs.removeAll()
        currentEngine.reset()
        candidateManager.reset()
        state = .idle
    }

    // MARK: - 字面锁

    /// 进入字面锁：当前组合串原样上屏，之后按键按真实字符直通。
    /// 不修改输入模式与全/半角设置，解锁后自然回到上锁前的状态。
    public func enterLiteralLock() -> SessionOutput {
        let pending = composition.isEmpty ? nil : displayComposition
        resetComposition()
        state = .idle
        isLiteralLockActive = true
        literalLockLastActivity = literalLockNow()
        var result = output(handled: true)
        result.committedText = pending
        return result
    }

    /// 主动退出字面锁（手势 / 失焦 / 菜单 / 切换输入法）。已上屏的字面不回滚。
    public func exitLiteralLock() -> SessionOutput {
        guard isLiteralLockActive else { return output(handled: false) }
        isLiteralLockActive = false
        shiftTapCount = 0
        return output(handled: true)
    }

    /// 空闲超时解除：只有真的超时才退出，否则返回 nil（控制器计时器使用）。
    public func exitLiteralLockIfIdle() -> SessionOutput? {
        guard isLiteralLockActive, literalLockIdleExpired else { return nil }
        return exitLiteralLock()
    }

    /// 回放 / 单测专用：推进字面锁的空闲时钟，模拟用户停顿。
    public func advanceLiteralLockClock(by seconds: TimeInterval) {
        literalLockClockOffset += seconds
    }

    /// 记录一次「干净的左 Shift 轻点」。连续三次（相邻间隔 ≤ 0.6s）开关字面锁。
    /// 控制器在 flagsChanged 里调用；回放用 `lshift` 的 keyUp 事件走同一条路径。
    public func registerLeftShiftTap() -> SessionOutput {
        let now = literalLockNow()
        if now - lastShiftTapAt <= Self.shiftTapInterval {
            shiftTapCount += 1
        } else {
            shiftTapCount = 1
        }
        lastShiftTapAt = now
        guard shiftTapCount >= 3 else { return output(handled: false) }
        shiftTapCount = 0
        return isLiteralLockActive ? exitLiteralLock() : enterLiteralLock()
    }

    private func literalLockNow() -> TimeInterval {
        Date().timeIntervalSinceReferenceDate + literalLockClockOffset
    }

    private var literalLockIdleExpired: Bool {
        literalLockNow() - literalLockLastActivity >= literalLockIdleTimeout
    }

    /// 主按键入口。仅处理输入法语义内的按键，其余返回 handled=false 交给目标应用。
    public func handle(_ key: KeyInput) -> SessionOutput {
        // 回放的左 Shift 轻点：一次 keyUp 代表一次「按下后干净松开」。
        if key.key == "lshift", key.eventType == .keyUp {
            return registerLeftShiftTap()
        }
        guard key.eventType == .keyDown else { return .ignored }
        // 任何真实按键都会中断三击手势链；只有连续轻点 Shift 才能触发。
        if key.key != "lshift" { shiftTapCount = 0 }
        // 事件层可能送来全角字母 / 数字 / 符号（中文键盘布局、宿主注入）。
        // 在进入任何分支前统一归一为半角，避免全角数字被 isPunctuation 误判、
        // 全角字母绕过字母分支后原样上屏。中文全角输出由会话按宽度配置重新映射。
        var key = key
        let normalizedKey = KeyInput.halfWidthCharacter(key.key)
        let keyWasFullWidth = normalizedKey != key.key
        key.key = normalizedKey

        // 字面锁：按键直通旁路。回车 / Esc / 组合快捷键 / 空闲超时是解除条件，
        // 其余单字符按键按真实字符上屏，不进入任何候选语义。
        if isLiteralLockActive { return handleLiteralLockKey(key) }

        // 中英切换：Shift+Option+Space。避开 Control+Space（系统输入源切换）与 Command+Space（Spotlight）。
        // 只按 Option+Space 不再是切换组合。
        if key.key == "space",
           key.modifiers.contains(.option),
           key.modifiers.contains(.shift),
           !key.modifiers.contains(.command),
           !key.modifiers.contains(.control) {
            setMode(configuration.mode == .chinese ? .english : .chinese)
            return output(handled: true)
        }

        if key.modifiers.contains(.command) || key.modifiers.contains(.control) || key.modifiers.contains(.option) {
            return .ignored
        }

        // Shift+Enter 是宿主的换行语义（聊天框软换行、编辑器插入换行），输入法不能吞掉。
        // 必须在焦点列（右侧相关性 / 第三列 AI）与 return 分支之前判定：
        // 那两处都把 return 当「确认选中」，会把 Shift+Enter 一起吃成上屏。
        if (key.key == "return" || key.key == "enter"),
           key.modifiers.contains(.shift) {
            // 返回当前组合状态而不是 `.ignored`：回放 / 诊断需要看到组合串仍在，
            // 控制器据此确认 marked text 未被输入法清掉，再由宿主完成换行。
            return output(handled: false)
        }

        // 翻页别名回滚：`-` / `=` 先按翻页处理，但如果别名没有真的翻动候选页，
        // 且下一个按键明确在继续 ASCII 标识符（字母 / 数字 / `_` / @ / / 等），
        // 说明用户其实在敲 data-id / page-size 这类字面串：把别名补回去，再继续本轮组合。
        // 真翻过页之后数字在普通文本框里回到候选序号语义（第 2 页按 2 选第 2 个候选）；
        // 终端 / 代码编辑器 / 地址栏等字面优先宿主里数字仍是字面（data=1），
        // 其余延续按键与「组合串本身已是字面串」的数字也继续回滚。
        // 空格 / 中文标点 / 方向键不会触发回滚，翻页结果保持。
        if let alias = pendingPagingAlias {
            if key.key == "prevpage" || key.key == "nextpage" {
                pendingPagingAlias = key.pagingAlias
                pendingPagingAliasFlipped = false
            } else {
                pendingPagingAlias = nil
                let flipped = pendingPagingAliasFlipped
                pendingPagingAliasFlipped = false
                if shouldRollbackPagingAlias(key, pageFlipped: flipped) {
                    _ = appendCharacter(alias)
                }
            }
        }

        // Shift 加持的 ASCII 符号一律字面（| ` ~ @ ! # 等）：不取词、不翻页、不进候选。
        // 组合串非空时先把组合串按当前语义上屏，再插入符号；组合串为空时直接插入。
        // 这一层不依赖场景识别，密码 / 命令 / 路径里按 Shift 得到的符号永远不会被改写。
        if key.modifiers.contains(.shift),
           key.key.count == 1,
           let character = key.key.first,
           Self.shiftSymbols.contains(character) {
            return handleShiftSymbol(key.key)
        }

        // Shift+字母：中文输入状态下直接插入对应大写 ASCII 字母。
        // 组合串非空时按「中英混输」处理（大写字母继续参与本轮组合），
        // 组合串为空时立即把大写字母上屏，不产生候选、不占用一轮输入。
        // 这里不按字母分流：主流输入法里 Shift+字母 永远是「临时英文大写」，
        // 选词阶段的右侧扩展列只由 → / Tab 进入，避免同一个键出现两套语义。
        if configuration.shiftInsertsUppercase,
           key.modifiers.contains(.shift),
           key.isCharacter,
           key.key.count == 1,
           let scalar = key.key.unicodeScalars.first,
           (97...122 ~= scalar.value) || (65...90 ~= scalar.value) {
            return handleShiftLetter(key.key)
        }

        // Shift+大写字母刚直通上屏时，紧跟的编程符号 / 数字继续直通：
        // `C` 已由 handleShiftLetter 写进宿主，这里再把 `++` 半角直通，
        // 避免组合串为空时走 handlePunctuation 变成全角 `＋＋`。
        if lastDirectASCII {
            let character = key.key.count == 1 ? Character(key.key) : nil
            let isProgrammingSymbol = character.map(
                DurnTextAssistPolicy.programmingLiteralSymbols.contains) ?? false
            let isIdentifierSymbol = character.map(Self.identifierContinuationSymbols.contains) ?? false
            if composition.isEmpty, isProgrammingSymbol || key.isDigit {
                // 刚直通的 ASCII 字母 / 符号后面紧跟的标识符符号与数字属于同一段
                // 标识符：README.md、~/work、C++、a=1 里的符号一律保持 ASCII。
                // 逗号 / 句号 / 分号这类自然语言标点不在其中：JSONL，再运行
                // 里的逗号仍按中文全角上屏。
                return output(handled: true, committedText: key.key)
            }
            if composition.isEmpty, isIdentifierSymbol {
                // 标识符符号（. / 等）交给宿主直通，保持 ASCII 半角；
                // 输入法不消费，也不改写成全角「。」「／」。
                lastDirectASCII = false
                return .ignored
            }
            lastDirectASCII = false
        }

        // 焦点停在右侧列但该列已无候选（组合变化 / 候选收缩）时先退回左侧：
        // 否则数字键与空格会被「第二列没有第 N 项」静默吞掉，表现为按 1 没反应。
        if focus == .detail, relatedCandidates.isEmpty, englishTranslations.isEmpty {
            focus = .list
            state = candidates.isEmpty ? .composing : .presenting
        }
        // 右侧相关性列表拿到焦点时，方向键 / 数字键 / 空格都作用于右侧三项；
        // 其余按键（字母、标点、退格）先退回左侧，再按正常流程处理。
        if focus == .detail {
            if let handled = handleDetailFocus(key) { return handled }
            focus = .list
        }
        if focus == .ai {
            if aiPrompts.isEmpty {
                focus = .list
            } else if let handled = handleAIFocus(key) {
                return handled
            } else {
                focus = .list
            }
        }

        // → 是右侧扩展列的稳定入口，并且不依赖任何字母键。
        if key.key == "right" {
            return focusDetail()
        }

        switch key.key {
        case "space":
            // 本轮组合里用户用 ↑ / ↓ 移动过高亮：空格提交当前高亮候选。
            // 必须排在下面「非中文候选语境 = 字面空格」之前，否则 tiff / v / aif
            // 这类首候选是 ASCII 的串移动高亮后按空格只会得到字面空格。
            // 没移动过（或已退回第一项）时完全沿用既有判定，字面空格 / 选词不变。
            if selectionMovedWithoutCommit, selectedIndex > 0, !candidates.isEmpty {
                return handleSpace()
            }
            // K-038：命中已知命令根的组合串里空格是命令的真实组成部分
            // （git → git status），不能当作选词键把 `git` 提前上屏。
            // 终端类宿主（Terminal / 集成终端 / WebTerminal）即使插件关闭也保持命令语义；
            // 其它场景（含中文拼音）完全保持原语义。
            if !composition.isEmpty,
               configuration.textAssistEnabled || DurnTextAssistPolicy.isTerminalHost(),
               DurnTextAssistPolicy.shouldKeepSpaceAsLiteral(
                   composition: composition, mode: configuration.mode) {
                return appendCharacter(" ")
            }
            // 统一口径：非中文候选语境（单字母 / 非拼音 / 含数字符号 / ASCII 优先宿主）
            // 的空格是真实空格，随整串一起上屏；也避免字面串被更短的补全改写。
            if configuration.mode == .chinese, !composition.isEmpty, !isChineseSpaceContext {
                return appendCharacter(" ")
            }
            return handleSpace()
        case "return", "enter":
            return handleReturn()
        case "escape":
            return handleEscape()
        case "backspace", "delete":
            return handleBackspace()
        case "up":
            return moveSelection(by: -1)
        case "down":
            return moveSelection(by: 1)
        case "tab":
            // Tab 在候选列之间移动焦点（第一列 → 第二列 → 回到第一列）；
            // ⇧Tab 保留原语义：展开 / 收起候选详情。
            return key.modifiers.contains(.shift) ? expandSelection() : advanceFocusColumn()
        case "left":
            // 组合串存在时吞掉 ←，避免宿主把光标移进 marked text 破坏本轮输入；
            // 右侧焦点下的 ← 已在 handleDetailFocus 里拦截为「返回左侧」。
            return composition.isEmpty ? .ignored : output(handled: true)
        case "home", "end":
            // 长文本光标中间插入时，Home / End 会把宿主光标移进 marked text，
            // 造成组合串与插入点错位；组合期间一律由输入法吞掉。
            return composition.isEmpty ? .ignored : output(handled: true)
        case "pageup", "prevpage":
            return changePage(by: -1, alias: key.pagingAlias)
        case "pagedown", "nextpage":
            return changePage(by: 1, alias: key.pagingAlias)
        default:
            // K-038：邮箱 / 网址 / 命令 / 编程语境里的 @ . : / + # 必须留在组合串里，
            // 由回车整串上屏；否则 handlePunctuation 会把当前段连符号一起提交，
            // 补全链路和字面串都无法工作。默认配置（插件关闭）同样生效。
            if DurnTextAssistPolicy.shouldKeepLiteral(
                symbol: key.key, composition: composition, mode: configuration.mode) {
                return appendCharacter(key.key)
            }
            // 已进入 email / url / command 形态时，数字是域名、端口、参数的组成部分
            // （163.com / localhost:3000 / -n 10），不能再被当成选词数字键。
            // 中文态下合法拼音（du / la）在非终端宿主里不算命令形态，数字仍是选词键；
            // 终端类宿主即使插件关闭也保持命令语义。
            if key.isDigit,
               DurnTextAssistPolicy.classify(
                   composition: composition, mode: configuration.mode) != .none {
                return appendCharacter(key.key)
            }
            // 编程优化（插件启用）已经把符号留进组合串时，后续符号与数字都属于
            // 这一串本身（user@163.com:8080、a/b_c-d?id=1），不能被标点分段提交打断。
            // 普通输入不会再进入字面符号串：符号键一律交给 handlePunctuation，
            // 上屏「当前候选 + 符号」，不再把符号追加进拼音串等空格确认。
            if Self.containsLiteralSymbol(composition),
               key.isPunctuation || key.isDigit {
                return appendCharacter(key.key)
            }
            // 字面优先（2026-12）：- / = 是字符本身，会话层从不把它们当翻页键或
            // 分段提交（haxitag-ai-cms、data-id、data=1、a=b）。事件层的翻页是
            // 控制器在「合法拼音 + 多页 + 面板可见 + 非 ASCII 优先宿主」时另行映射的。
            if key.key == "-" || key.key == "=", !composition.isEmpty {
                return appendCharacter(key.key)
            }
            // 隔音符优先于中文引号：xi'an 是音节分隔，不是左引号。
            if key.key == "'" || key.key == "’",
               let separated = handleSyllableSeparator() {
                return separated
            }
            // 英文态的撇号属于单词本身（don't / it's / we're / I've）。
            // 中文分支会在标点处提交当前段；英文若照做，don't 会被拆成
            // 「don + '」两次上屏，词表候选完全失效。这里把撇号并入组合串，
            // 统一用 ASCII 撇号匹配（弯引号由智能标点产生）。
            if configuration.mode == .english,
               key.key == "'" || key.key == "’",
               !composition.isEmpty,
               !composition.hasSuffix("'"),
               composition.unicodeScalars.allSatisfy({
                   (97...122 ~= $0.value) || $0.value == 39
               }) {
                return appendCharacter("'")
            }
            if key.isPunctuation {
                // 统一口径：只有多字母合法拼音才「取词后再接标点」（zhang → 张。）； 
                // 其它组合串里的标点是字面字符，和数字 / 空格一起累积到整串上屏，
                // 避免 a.b、fn(a,b)、/usr/local/bin/ 被提前改写成汉字。
                if configuration.mode == .chinese, !composition.isEmpty, !isPinyinKeyContext {
                    // 英语单词这类自然语言单元 + 终止标点：整串一次上屏（ok, / hello;）。
                    // 机器串（数字 / 符号 / 命令 / 邮箱 / 网址）继续累积到回车。
                    // 句号不在此列：usr. / a.b / v1.2.3 必须继续累积，也不做词表猜测。
                    if Self.naturalLanguageTerminators.contains(key.key),
                       Self.isNaturalLanguageUnit(composition) {
                        return handlePunctuation(key.key, commitHalfWidth: keyWasFullWidth)
                    }
                    return appendCharacter(key.key)
                }
                return handlePunctuation(key.key, commitHalfWidth: keyWasFullWidth)
            }
            // 数字选词只属于中文候选。英文态的数字必须按字面输入：
            // 密码、端口、版本号里数字被当成选词是「密码反复报错」的直接原因之一。
            // 中文组合中「对不上候选」的数字（0、超出本页候选数）由会话内部消费，
            // 不能漏给宿主：宿主会在 marked text 里插入 ASCII 数字，表现为
            // 「拼音后面莫名多出一个 9」，本轮组合与插入点一起错位。
            if key.isDigit, configuration.mode == .chinese, !composition.isEmpty {
                let number = Int(key.key) ?? 0
                // 字面语境优先于「合法拼音」：data = da + ta、make = ma + ke 本身就是合法拼音，
                // 但在终端 / 编辑器 / 地址栏、标识符前文、或用户字面词表命中时，数字是标识符的一部分。
                // 这条只影响数字键，空格 / 回车 / 标点仍按各自既有口径处理。
                if isDigitLiteralContext { return appendCharacter(key.key) }
                // 数字选词只认三类输入形态（2026-12 口径）：
                //   ① 完整合法拼音（含 a/o/e 单音节）；
                //   ② 合法五笔码（仅显式五笔态）；
                //   ③ 存在整串纠错提示且命中的是整串修正词。
                // 其余一律按字面追加：v1 / fe80 / tiff2 / tiffa7 / hello1 / data1 类。
                // 多字母合法拼音：数字是候选序号；越界序号仍由会话吞掉，
                // 避免漏给宿主污染 marked text。
                if isPinyinSelectionContext { return selectCandidate(number: number) }
                // 五笔态：整串必须是码表里的合法码，且当前候选不是拼音零声母等价改写。
                // v 在码表里是「发」，但单键召回的是 v → yu 的等价候选（与 / 于），
                // 说明用户打的是拼音 ü；v1 必须字面，不能再把「与」当简码上屏。
                if isWubiCodeDigitSelectionContext { return selectCandidate(number: number) }
                // 非法拼音但已给出整串修正：只有整串修正词占数字序号，
                // 前缀回退位（书 / 题）、首音节池、英文补全（Tiffany）都不占；
                // 越界序号与 0 仍按现行口径吞键，不下发给宿主。
                if isCorrectionDigitSelectionContext {
                    guard number >= 1, number <= candidates.count else {
                        return output(handled: true)
                    }
                    guard Self.isWholeInputCorrectionTarget(candidates[number - 1]) else {
                        return appendCharacter(key.key)
                    }
                    // 纠错通道不做部分上屏：tif → 体、nih → 尼 上屏后不能残留 f / h。
                    return selectCandidate(number: number, allowPartialCommit: false)
                }
                return appendCharacter(key.key)
            }
            // 英文态已有组合串时，数字直接补进串里，保证字符顺序，
            // 也让密码 / 端口 / 版本号原样上屏。
            if key.isDigit, configuration.mode == .english, !composition.isEmpty {
                return appendCharacter(key.key)
            }
            if key.isDigit, composition.isEmpty {
                // 中文态的数字也一律半角：与英文字母一致，密码 / 端口 / 版本号
                // 在任何输入状态下都输入相同的 ASCII 字符，不再出现「１２３」。
                return finishCommit(key.key, recordWord: nil, boundary: true)
            }
            if key.isCharacter {
                return appendCharacter(key.key)
            }
            return .ignored
        }
    }

    // MARK: - 右侧相关性列表

    private func handleDetailFocus(_ key: KeyInput) -> SessionOutput? {
        switch key.key {
        case "left", "escape":
            return leaveDetail()
        case "up":
            return moveDetailSelection(by: -1)
        case "down":
            return moveDetailSelection(by: 1)
        case "right":
            return output(handled: true)
        case "tab":
            // Tab 在列之间循环：第二列 → 第三列（有 AI 提示词时）→ 第一列。
            return advanceFocusColumn()
        case "space", "return", "enter":
            return commitSelectedDetail()
        default:
            if key.isDigit {
                let number = Int(key.key) ?? 0
                if number >= 1, number <= relatedCandidates.count {
                    return commitRelated(at: number - 1)
                }
                // 英文翻译固定编号 4/5/6：相关候选不足 3 条时也不改编号，避免序号跳动。
                if number >= 4, englishTranslations.indices.contains(number - 4) {
                    return commitEnglish(at: number - 4)
                }
                return output(handled: true)
            }
            return nil
        }
    }

    private func focusDetail() -> SessionOutput {
        guard !relatedCandidates.isEmpty || !englishTranslations.isEmpty else {
            // 第二列完全为空时：组合中吞掉按键避免 → 移动宿主光标；空组合则交还宿主。
            return composition.isEmpty ? .ignored : output(handled: true)
        }
        focus = .detail
        relatedSelectedIndex = 0
        englishSelectedIndex = relatedCandidates.isEmpty ? 0 : -1
        state = .expanded
        return output(handled: true)
    }

    /// Tab 的列焦点推进：第一列 → 第二列（有相关候选时）→ 第三列（有 AI 提示词时）→ 第一列。
    /// 没有对应列时跳过，不吞掉按键。
    private func advanceFocusColumn() -> SessionOutput {
        switch focus {
        case .detail:
            return aiPrompts.isEmpty ? leaveDetail() : focusAI()
        case .ai:
            return leaveAI()
        case .list:
            if !relatedCandidates.isEmpty || !englishTranslations.isEmpty { return focusDetail() }
            return aiPrompts.isEmpty ? expandSelection() : focusAI()
        }
    }

    private func leaveDetail() -> SessionOutput {
        focus = .list
        relatedSelectedIndex = 0
        englishSelectedIndex = -1
        state = candidates.isEmpty ? .composing : .presenting
        return output(handled: true)
    }

    // MARK: - 第三列 AI 辅助提示词

    /// 控制器生成完三类提示词后回填。只在第三列展开且用户打开 AI 辅助时才会被调用。
    @discardableResult
    public func setAIPrompts(_ prompts: [DurnGeneratedPrompt]) -> SessionOutput {
        aiPrompts = prompts
        if aiPromptSelectedIndex >= prompts.count { aiPromptSelectedIndex = 0 }
        aiPromptScrollLine = 0
        if focus == .ai, prompts.isEmpty { focus = .list }
        return output(handled: true)
    }

    /// 组合结束 / 关闭 AI 列时清空，避免上屏后残留上一轮的提示词。
    public func clearAIPrompts() {
        aiPrompts = []
        aiPromptSelectedIndex = 0
        aiPromptScrollLine = 0
        if focus == .ai { focus = .list }
    }

    private func focusAI() -> SessionOutput {
        guard !aiPrompts.isEmpty else {
            return composition.isEmpty ? .ignored : output(handled: true)
        }
        focus = .ai
        aiPromptSelectedIndex = min(aiPromptSelectedIndex, aiPrompts.count - 1)
        aiPromptScrollLine = 0
        state = .expanded
        return output(handled: true)
    }

    private func leaveAI() -> SessionOutput {
        focus = .list
        aiPromptSelectedIndex = 0
        aiPromptScrollLine = 0
        state = candidates.isEmpty ? .composing : .presenting
        return output(handled: true)
    }

    private func moveAIPrompt(by delta: Int) -> SessionOutput {
        guard !aiPrompts.isEmpty else { return leaveAI() }
        aiPromptSelectedIndex = min(max(aiPromptSelectedIndex + delta, 0), aiPrompts.count - 1)
        // 换一条提示词从第一行开始看，避免沿用上一条的滚动位置。
        aiPromptScrollLine = 0
        return output(handled: true)
    }

    /// PageUp / PageDown 只滚动当前条目内部的内容，不改选中项、不离开第三列。
    /// 上限按折行估算；面板渲染时再按真实内容高度夹紧，鼠标滚轮走 NSScrollView。
    private func scrollAIPrompt(by delta: Int) -> SessionOutput {
        guard aiPrompts.indices.contains(aiPromptSelectedIndex) else {
            return output(handled: true)
        }
        let text = aiPrompts[aiPromptSelectedIndex].text
        let lines = DurnPromptTextLayout.estimatedLineCount(text)
        let maxOffset = max(0, lines - 3)
        aiPromptScrollLine = min(max(aiPromptScrollLine + delta, 0), maxOffset)
        return output(handled: true)
    }

    private func commitSelectedAIPrompt() -> SessionOutput {
        guard aiPrompts.indices.contains(aiPromptSelectedIndex) else { return leaveAI() }
        let text = aiPrompts[aiPromptSelectedIndex].text
        focus = .list
        aiPromptSelectedIndex = 0
        aiPromptScrollLine = 0
        return finishCommit(text, recordWord: nil, boundary: false)
    }

    private func handleAIFocus(_ key: KeyInput) -> SessionOutput? {
        switch key.key {
        case "tab":
            return advanceFocusColumn()
        case "up":
            return moveAIPrompt(by: -1)
        case "down":
            return moveAIPrompt(by: 1)
        case "left", "escape":
            return leaveAI()
        case "pageup", "prevpage":
            return scrollAIPrompt(by: -1)
        case "pagedown", "nextpage":
            return scrollAIPrompt(by: 1)
        case "space", "return", "enter":
            return commitSelectedAIPrompt()
        default:
            return nil
        }
    }

    private func moveRelatedSelection(by delta: Int) -> SessionOutput {
        guard !relatedCandidates.isEmpty else { return leaveDetail() }
        relatedSelectedIndex = min(max(relatedSelectedIndex + delta, 0), relatedCandidates.count - 1)
        return output(handled: true)
    }

    /// 第二列的统一游标：相关候选 1–3，英文翻译 4–6。
    /// 用固定编号而不是「相关候选数 + 1」，保证英文序号永远是 4/5/6。
    private func moveDetailSelection(by delta: Int) -> SessionOutput {
        let relatedCount = relatedCandidates.count
        let englishCount = englishTranslations.count
        guard relatedCount > 0 || englishCount > 0 else { return leaveDetail() }
        let cursors = Array(0..<relatedCount) + (0..<englishCount).map { 3 + $0 }
        let current: Int
        if englishSelectedIndex >= 0, englishTranslations.indices.contains(englishSelectedIndex) {
            current = 3 + englishSelectedIndex
        } else if relatedCandidates.indices.contains(relatedSelectedIndex) {
            current = relatedSelectedIndex
        } else {
            current = cursors[0]
        }
        let position = cursors.firstIndex(of: current) ?? 0
        let target = cursors[min(max(position + delta, 0), cursors.count - 1)]
        if target >= 3, englishTranslations.indices.contains(target - 3) {
            englishSelectedIndex = target - 3
        } else {
            englishSelectedIndex = -1
            relatedSelectedIndex = target
        }
        return output(handled: true)
    }

    private func commitSelectedDetail() -> SessionOutput {
        if englishTranslations.indices.contains(englishSelectedIndex) {
            return commitEnglish(at: englishSelectedIndex)
        }
        return commitSelectedRelated()
    }

    private func commitSelectedRelated() -> SessionOutput {
        guard relatedCandidates.indices.contains(relatedSelectedIndex) else { return leaveDetail() }
        return commitRelated(at: relatedSelectedIndex)
    }

    /// 以左侧选中项为锚，从本轮全部候选里取「同音不同字」前三。
    /// 传入当前组合串与当前页，第二列优先展示同读音的其他写法，
    /// 已经出现在第一列当前页的词只作为补充位。
    private func refreshRelated() {
        guard configuration.relatedCandidatesEnabled else {
            // 用户在偏好设置里关闭了第二列：不计算相关候选，避免不可见焦点。
            relatedCandidates = []
            relatedSelectedIndex = 0
            englishTranslations = []
            englishSelectedIndex = -1
            if focus == .detail {
                focus = .list
                state = candidates.isEmpty ? .composing : .presenting
            }
            return
        }
        guard let anchor = selectedCandidate else {
            relatedCandidates = []
            relatedSelectedIndex = 0
            return
        }
        relatedCandidates = RelatedCandidateSelector.top(
            3, anchor: anchor, from: allCandidates,
            input: composition, visible: candidates
        )
        relatedSelectedIndex = min(relatedSelectedIndex, max(0, relatedCandidates.count - 1))
    }

    /// 异步候选结果回填。request_id 与当前输入不一致时丢弃，避免旧结果覆盖新输入。
    @discardableResult
    public func applyAsyncResult(_ result: CandidateResult) -> Bool {
        guard let latest = latestQuery,
              latest.requestID == result.requestID,
              latest.input == composition,
              state == .presenting || state == .matching,
              !composition.isEmpty else {
            return false
        }
        let existing = Set(allCandidates.map { "\($0.type.rawValue)|\($0.content.primary)" })
        let normalized = ScriptNormalizer.normalize(result.candidates, script: configuration.outputScript)
        for candidate in normalized where CandidateValidator.isValid(candidate) {
            let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
            if !existing.contains(key) {
                allCandidates.append(candidate)
            }
        }
        allCandidates = Array(applyCandidatePolicy(allCandidates)
            .prefix(configuration.maxCandidates))
        applyPage(resetSelection: false)
        if state == .matching {
            state = candidates.isEmpty ? .composing : .presenting
        }
        return true
    }

    // MARK: - Key handling

    /// 字面锁内的按键：单字符直通，其余键交还宿主（退格 / 方向键 / Tab 照常工作）。
    /// 回车提交并结束锁，Esc 直接退出（已上屏的字面不回滚），组合快捷键解除锁后按原语义处理。
    private func handleLiteralLockKey(_ key: KeyInput) -> SessionOutput {
        // 空闲超时：先解锁，再按正常中文语义处理这一次按键。
        if literalLockIdleExpired {
            _ = exitLiteralLock()
            return handle(key)
        }
        if key.key == "return" || key.key == "enter" {
            _ = exitLiteralLock()
            // 返回带锁状态的未处理事件：控制器据此同步提示，再把回车交还宿主。
            return output(handled: false)
        }
        if key.key == "escape" {
            _ = exitLiteralLock()
            return output(handled: true)
        }
        if !key.modifiers.isDisjoint(with: [.command, .control, .option]) {
            _ = exitLiteralLock()
            return handle(key)
        }
        // 非字符键（退格 / 方向 / Tab / 分页）不取词、不翻页，原样交给宿主。
        guard key.key.count == 1 else {
            literalLockLastActivity = literalLockNow()
            return output(handled: false)
        }
        literalLockLastActivity = literalLockNow()
        state = .idle
        return output(handled: true, committedText: key.key)
    }

    /// Shift+符号：先按当前语义上屏组合串，再拼接真实符号，一次提交。
    /// 合法拼音取当前候选，字面串 / 非拼音串原样上屏。
    /// 两个例外必须先于「候选 + 符号」判定：
    /// ① 邮箱 / 网址 / 命令 / 编程串里的 @ # $ 等符号与不按 Shift 时是同一语义，
    ///    继续留在组合串里累积（wang + Shift+@ 不能先变成「网」）；
    /// ② 全角态下 Shift 输入的自然语言标点（！？：（）等）按全角输出，
    ///    机器符号（@ # $ 等）保持 ASCII，避免邮箱 / 代码被全角化。
    private func handleShiftSymbol(_ symbol: String) -> SessionOutput {
        // Shift 只是物理键位，不改变符号语义：与不按 Shift 的符号路径共用
        // `shouldKeepLiteral` 这一份真源，避免两套判定各说一套。
        if !userExplicitlySelected,
           DurnTextAssistPolicy.shouldKeepLiteral(
               symbol: symbol, composition: composition, mode: configuration.mode) {
            return appendCharacter(symbol)
        }
        var prefix = ""
        if !composition.isEmpty {
            let original = ScriptNormalizer.normalizedText(
                displayComposition, script: configuration.outputScript)
            if isPinyinKeyContext {
                prefix = selectedCandidate?.content.primary ?? original
            } else {
                prefix = original
            }
        }
        let mapped = mappedShiftSymbol(symbol)
        resetComposition()
        state = .idle
        // 直通上屏的 ASCII 符号与 Shift+字母同义：下一键的符号 / 数字属于同一段
        // 标识符（~/work、data-id、C++），不能被全角标点规则改写。
        if prefix.isEmpty, ScriptNormalizer.isASCII(mapped) { lastDirectASCII = true }
        return output(handled: true, committedText: prefix + mapped)
    }

    /// Shift 符号的宽度判定：只有「全角态 + 中文语境 + 自然语言标点」才转全角。
    /// 机器符号（@ # $ % ^ & * _ + { } | ~）永远 ASCII，
    /// 否则 P@ssw0rd-123、邮箱、URL 会被全角符号污染。
    private func mappedShiftSymbol(_ symbol: String) -> String {
        guard usesFullWidthPunctuation,
              symbol.count == 1,
              let character = symbol.first,
              Self.naturalShiftSymbols.contains(character),
              isFullWidthShiftSymbolContext
        else { return symbol }
        return fullWidthPunctuation(symbol)
    }

    /// 全角 Shift 符号的语境：合法拼音组合串，或空组合串且刚落的是真实中文输入。
    /// 标识符前文（`foo|`）、刚直通的大写 ASCII（`C`）都保持半角，保证代码串不变。
    private var isFullWidthShiftSymbolContext: Bool {
        if isPinyinKeyContext { return true }
        if !composition.isEmpty { return false }
        return !lastDirectASCII && !compositionPrecededByIdentifier
    }

    /// Shift+字母：组合为空时直接上屏大写字母；组合非空时作为混输片段加入。
    private func handleShiftLetter(_ letter: String) -> SessionOutput {
        let uppercased = letter.uppercased()
        if composition.isEmpty {
            state = .idle
            lastDirectASCII = true
            return output(handled: true, committedText: uppercased)
        }
        return appendCharacter(letter, typed: uppercased)
    }

    // MARK: - 显式音节边界（隔音符）

    /// 当前组合串按用户敲的隔音符切出的音节段；没有隔音符 / 无效时返回 nil。
    /// `xi'an` → ["xi", "an"]，用于候选召回与首音节池。
    private var explicitSyllableSegments: [String]? {
        // 绝大多数输入没有隔音符：先短路，避免每键多做一次全串扫描。
        guard !syllableBreaks.isEmpty else { return nil }
        return PinyinSyllables.explicitSegments(composition, boundaries: syllableBreaks)
    }

    /// marked text / 面板展示的组合串：在分隔位置插入 `'`。
    /// 查询与学习始终用扁平 `composition`，展示才体现用户敲的边界。
    private var displayComposition: String {
        guard !syllableBreaks.isEmpty else {
            return rawComposition.isEmpty ? composition : rawComposition
        }
        let base = rawComposition.count == composition.count ? rawComposition : composition
        let characters = Array(base)
        var text = ""
        text.reserveCapacity(characters.count + syllableBreaks.count)
        for (index, character) in characters.enumerated() {
            if syllableBreaks.contains(index) { text.append("'") }
            text.append(character)
        }
        // 隔音符敲在串尾时（xi' 还在等下一个音节）也要展示出来。
        if syllableBreaks.contains(characters.count) { text.append("'") }
        return text
    }

    /// `'` / `’` 在纯拼音组合中作为隔音符（xi'an = xi + an），而不是中文引号。
    /// 只有「组合串本身是合法完整拼音」时才拦截：`im` / `prompt` 这类非拼音串
    /// 上的 `'` 仍按标点处理，避免吞掉用户真正想输入的引号。
    private func handleSyllableSeparator() -> SessionOutput? {
        guard configuration.mode == .chinese,
              !composition.isEmpty,
              composition.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }),
              PinyinSyllables.isValidSequence(composition) else { return nil }
        // 同一位置重复按隔音符没有新语义，吞掉即可，避免拼出 xi''an。
        guard syllableBreaks.last != composition.count else { return output(handled: true) }
        syllableBreaks.append(composition.count)
        // 组合串不变，但候选必须按新的音节边界重新召回。
        if let auto = requestCandidates() { return auto }
        return output(handled: true)
    }

    /// 可留在「字面符号串」里的符号：邮箱、路径、代码里的高频字符。
    /// 邮箱 / 网址 / 命令 / 编程语境下符号会进入组合串（默认配置也生效）；
    /// 一旦组合串里含有其中任意一个，后续单字符标点与数字都保留在组合串里，
    /// 由回车整串原样上屏。普通中文句读仍走「候选 + 符号」的分段提交。
    /// `-` / `=` 也在此列：标识串里的连字符与等号（haxitag-ai-cms、a=b）
    /// 一旦进入组合串，就必须整串保留，不能被后续标点分段。
    public static let literalSymbols: Set<Character> = [
        "@", "#", "$", "%", "^", "&", "*", "+", "/", "\\", "|", "~", "_", "-", "="
    ]

    public static func containsLiteralSymbol(_ text: String) -> Bool {
        text.contains { literalSymbols.contains($0) }
    }

    /// 需要 Shift 才能输入的 ASCII 符号。这一类键在任何输入阶段都按字面字符上屏：
    /// 既不充当候选序号 / 翻页键，也不做全角转换（`P@ssw0rd-123`、`|grep root`）。
    public static let shiftSymbols: Set<Character> = [
        "!", "@", "#", "$", "%", "^", "&", "*", "(", ")", "_", "+",
        "{", "}", "|", ":", "\"", "<", ">", "?", "~"
    ]

    /// Shift 符号里的「自然语言标点」：全角态下按全角输出（！？：（）“”《》）。
    /// 其余 Shift 符号是机器符号（`shiftSymbols` - `literalSymbols`），
    /// 永远保持 ASCII，邮箱 / URL / 代码串不因全角设置被改写。
    public static let naturalShiftSymbols: Set<Character> = [
        "!", "?", ":", "(", ")", "\"", "<", ">"
    ]

    /// 空格是否应按「字面串原样上屏」处理。
    /// 只覆盖已经确定的字面形态：组合串里已有字面符号，或分类器明确判成邮箱 / 网址。
    /// 命令上下文不在此列：命令根后的空格是命令分隔符，由上面的字面空格分支负责，
    /// 非终端宿主里 `du` / `make` 这类合法拼音命令仍让位选词。
    static func isLiteralCommitContext(_ composition: String, mode: InputMode) -> Bool {
        if containsLiteralSymbol(composition) { return true }
        let context = DurnTextAssistPolicy.classify(
            composition: composition, mode: mode)
        return context == .email || context == .url
    }

    /// 自然语言单元的终止性标点：英文单词后按 `,` / `;` 说明这一句已经结束。
    /// Shift 的 `?` / `!` 会先走 handleShiftSymbol 直接上屏；把它们也列进来，
    /// 是为了覆盖全角键盘布局 / 宿主注入的无 Shift 变体。
    static let naturalLanguageTerminators: Set<String> = [",", ";", "?", "!"]

    /// 英语单词这类自然语言单元：纯 ASCII 字母、不带数字 / 符号、不是合法拼音，
    /// 且分类器没判成命令 / 邮箱 / 网址。数字与任何符号都视为机器串
    /// （v2ex / fe80 / v1.2.3 / data-id / P@ssw0rd-123 继续累积到回车）。
    /// 合法拼音在调用处已由 `isPinyinKeyContext` 提前分流，这里不重复判断。
    static func isNaturalLanguageUnit(_ composition: String) -> Bool {
        guard composition.count >= 2, ScriptNormalizer.isASCII(composition) else { return false }
        guard composition.unicodeScalars.allSatisfy({
            (65...90 ~= $0.value) || (97...122 ~= $0.value)
        }) else { return false }
        return DurnTextAssistPolicy.classify(
            composition: composition, mode: .chinese) == .none
    }

    /// 翻页别名的下一个键是否该回滚成字面。
    /// 前提仍是「下一个键在继续 ASCII 标识符」；真翻过页的数字按宿主分流：
    /// 普通文本框里回到候选序号语义（第 2 页按 2 选第 2 个候选），
    /// 终端 / 代码编辑器 / 浏览器地址栏这些本来就要求字面符号的宿主里仍是字面，
    /// 保证 `data=1` 这类写法不被改写成中文候选。
    /// 组合串本身已是字面串（含数字 / 符号）时数字同样是字面字符。
    private func shouldRollbackPagingAlias(_ key: KeyInput, pageFlipped: Bool) -> Bool {
        guard Self.isLiteralContinuationKey(key) else { return false }
        guard pageFlipped, key.isDigit else { return true }
        if DurnTextAssistPolicy.prefersLiteralSymbols() { return true }
        return Self.containsLiteralSymbol(composition)
    }

    /// 翻页别名的下一个键是否明确在继续 ASCII 标识符。
    /// 字母 / 数字 / `_` / `@` / `/` / `-` / `=` 等纯 ASCII 符号会触发回滚；
    /// 空格、回车、数字选词以外的中文标点（`. , ? ! ; : ' " ( ) < >`）不触发，
    /// 保证 `zhang` 翻页后按 `.` 仍然是「张.」而不是字面句点。
    static func isLiteralContinuationKey(_ key: KeyInput) -> Bool {
        guard key.eventType == .keyDown, key.key.count == 1 else { return false }
        let character = key.key.first!
        if character.isLetter || character.isNumber { return true }
        return "_-\\/@#$%^&*+={}[]|~`".contains(character)
    }

    /// 整串是「多字母的合法拼音序列」：只有这种组合串里数字 / 标点才服务中文候选。
    /// 单字母（a / v）、含数字或符号（v1 / fe80 / fn( / user@host）、
    /// 非拼音标识串（www / npm / usr / data-id）一律字面优先。
    /// 数字选词另见 `isPinyinDigitContext`：a / o / e 这类单音节必须能用数字选词，
    /// 但标点仍走字面，避免 a.b / {"a":1} 被拆成候选 + 中文标点。
    private var isPinyinKeyContext: Bool {
        guard configuration.mode == .chinese,
              composition.count >= 2,
              ScriptNormalizer.isASCII(composition),
              composition.unicodeScalars.allSatisfy({ 97...122 ~= $0.value })
        else { return false }
        return PinyinSyllables.isValidSequence(composition)
    }

    /// 数字选词与空格选词共用的拼音语境：在多字母合法拼音之外，额外允许
    /// a / o / e 这类本身就是完整普通话音节的单字母。v / f / z 不在音节表里，
    /// v1 仍是字面；标点走 `isPinyinKeyContext`，保持 a.b / {"a":1} 字面。
    private var isPinyinSelectionContext: Bool {
        if isPinyinKeyContext { return true }
        guard configuration.mode == .chinese,
              composition.count == 1,
              ScriptNormalizer.isASCII(composition),
              composition.unicodeScalars.allSatisfy({ 97...122 ~= $0.value })
        else { return false }
        return PinyinSyllables.isValidSequence(composition)
    }

    /// 非法拼音已给出修正候选时，数字键跟随普通文本框的中文选词口径。
    /// 必须同时满足：空格此刻会选中文、底部已有修正 / 等价提示、组合串至少 3 个字母。
    /// 两字母近键（`fe` → `de`）即使在回退引擎上给出提示，数字仍保持字面，避免 `fe80` 被截断。
    /// `www` 这类无提示简称、单字母 `v`、以及终端字面宿主都不进入这条路径。
    private var isCorrectionDigitSelectionContext: Bool {
        guard composition.count >= 3 else { return false }
        guard let hint = currentCorrectionHint, !hint.isEmpty else { return false }
        guard !isPinyinSelectionContext else { return false }
        return isChineseSpaceContext
    }

    /// 数字字面语境（2026-12 口径一）：数字属于 ASCII 标识符，而不是候选序号。
    /// 三个来源：组合串前文是 ASCII 标识符、宿主是终端 / 编辑器 / 浏览器地址栏、
    /// 整串命中用户在偏好设置里维护的字面词表（data / make / name）。
    /// 出厂词表为空，所以普通文本框里的 shuru3 / zhong3 仍按候选序号选词。
    private var isDigitLiteralContext: Bool {
        if compositionPrecededByIdentifier { return true }
        if DurnTextAssistPolicy.prefersLiteralSymbols() { return true }
        return configuration.digitLiteralWords.contains(composition.lowercased())
    }

    /// 数字键命中的候选是否为「针对整个输入串」的修正词。
    /// 纠错通道的序号只属于这类候选：前缀回退（shu / 题）、首音节单字池、
    /// 拼音等价（v → 与）与英文前缀补全（Tiffany）一律不占数字序号，
    /// 否则同一串的「第 7 项」在不同候选排序下会变成完全不同的字。
    static func isWholeInputCorrectionTarget(_ candidate: Candidate) -> Bool {
        let tags = candidate.metadata.tags
        guard tags.contains("pinyin-correction") || tags.contains("near-key-correction") else {
            return false
        }
        if tags.contains("prefix-backoff") || tags.contains("auxiliary-prefix")
            || tags.contains("first-syllable-pool") || tags.contains("pinyin-equivalent") {
            return false
        }
        // 读音必须存在：整串修正一定带修正后的读音（tifa / huiche / zhongguo）。
        guard let reading = candidate.content.secondary, !reading.isEmpty else { return false }
        return true
    }

    /// 五笔编码态下的单键数字选码。
    /// 只在整串是码表里的合法码、且当前候选来自编码通路时成立：
    /// `v` 虽然也是合法一级简码（发），但单键召回的是 v → yu 的拼音等价候选，
    /// 此时数字必须按字面累积（v1），不能把「与」当简码上屏。
    private var isWubiCodeDigitSelectionContext: Bool {
        guard configuration.wubiModeEnabled,
              composition.count == 1,
              !candidates.isEmpty,
              ScriptNormalizer.isASCII(composition),
              composition.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }),
              !DurnWubiSingleKeyTable.resolveAll(composition).isEmpty,
              let first = candidates.first
        else { return false }
        let tags = first.metadata.tags
        return !tags.contains("pinyin-equivalent") && !tags.contains("orthography-zero-initial")
    }

    /// 空格是否仍按「中文选词」处理。
    /// 合法拼音在任何宿主里都可以选词（终端里正常打中文不受影响）；
    /// 普通文本框额外保留简称 / 近键纠错候选（aif → 人工智能转型、zhonggup → 中国），
    /// 终端 / 编辑器 / 地址栏里非拼音串必须是字面空格，否则 www / npm 会被简称吃掉。
    private var isChineseSpaceContext: Bool {
        if isPinyinSelectionContext { return true }
        guard configuration.mode == .chinese,
              composition.count >= 2,
              ScriptNormalizer.isASCII(composition),
              composition.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }),
              // 前文是 ASCII 标识符时，aif / zhonggup 属于下一段代码或变量名，
              // 简称与纠错都不能借空格改写它；合法拼音已在上面提前返回。
              !compositionPrecededByIdentifier,
              !DurnTextAssistPolicy.prefersLiteralSymbols(),
              let first = candidates.first?.content.primary
        else { return false }
        // 首选仍是 ASCII 原串（usr / main / sudo）说明没有中文可上，保持字面。
        return !ScriptNormalizer.isASCII(first)
    }

    /// - typed: 用户真实敲出的字符（可带大小写）；nil 时按输入模式推导。
    private func appendCharacter(_ character: String, typed: String? = nil) -> SessionOutput {
        if composition.count >= max(16, configuration.maxCompositionLength) {
            return .ignored
        }
        if composition.isEmpty {
            // 新的组合周期开始，清除上一轮的提交幂等标记与显式选词标记。
            committedCandidateIDs.removeAll()
            userExplicitlySelected = false
            visitedCandidateRanks.removeAll()
            currentCorrectionHint = nil
            currentBondedWord = nil
            keyTimestamps.removeAll()
            syllableBreaks.removeAll()
        }
        // 任何字符追加都让上一轮「高亮已被移动」的意图作废：
        // 候选会随新组合串重排，陈旧的高亮不能再决定空格上屏哪一项。
        selectionMovedWithoutCommit = false
        // 连续输入 offset：记录本轮组合串内每次按键的时间戳。
        keyTimestamps.append(Date().timeIntervalSinceReferenceDate)
        // 中文拼音必须归一为小写；英文模式保留 Shift / CapsLock 产生的大小写，
        // 否则「Hello」「NASA」永远只能以小写上屏。英文引擎自己会做不区分大小写的匹配。
        // 已经进入字面串（含数字 / 符号）时同样保留真实大小写：
        // a1B2c3# 这类口令不能因为中文态而丢掉大写 B。
        let literalTyping = composition.unicodeScalars.contains { !(97...122 ~= $0.value) }
        let queryCharacter = configuration.mode == .chinese ? character.lowercased() : character
        let typedCharacter = typed
            ?? (configuration.mode == .chinese && !literalTyping
                ? character.lowercased() : character)
        composition += queryCharacter
        rawComposition += typedCharacter
        // 显式音节边界只对纯字母拼音有效；混入数字 / 符号后语义不再成立。
        if !queryCharacter.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }) {
            syllableBreaks.removeAll()
        }
        // 候选列表会随组合串变化重建，旧的位次映射不再有效。
        visitedCandidateRanks.removeAll()
        if let auto = requestCandidates() { return auto }
        return output(handled: true)
    }

    /// 组合串中间输入标点 / 符号：把当前段提交（候选或原串）+ 标点，一次 insertText 完成，
    /// 然后本轮组合结束，用户可以继续输入下一段（www → . → baidu → . → com）。
    /// 技术符号（@ # + …）走同一条路径：按下即上屏「当前候选 + 符号」，
    /// 不再把符号追加进拼音串等空格确认。
    /// 组合为空时不拦截标点，保持宿主应用原本的标点输入行为。
    /// - commitHalfWidth: 按键原本就是全角标点。默认半角模式下不能直接交还宿主，
    ///   否则宿主会按原始 NSEvent 再插入全角字符；这里由会话主动上屏 ASCII 半角。
    private func handlePunctuation(_ symbol: String, commitHalfWidth: Bool = false) -> SessionOutput {
        if composition.isEmpty {
            // 默认半角：普通 ASCII 标点交还宿主，保持宿主自身行为；
            // 全角输入则主动换成半角上屏，避免宿主把全角原样插入。
            guard usesFullWidthPunctuation else {
                guard commitHalfWidth else { return .ignored }
                state = .idle
                return output(handled: true, committedText: symbol)
            }
            let mapped = Self.numericDotLiteral(
                symbol, afterDigit: lastCommitWasDigit)
                ?? fullWidthPunctuation(symbol)
            guard mapped != symbol else { return .ignored }
            state = .idle
            return output(handled: true, committedText: mapped)
        }
        let validChinese = configuration.mode == .chinese
            && PinyinSyllables.segmentation(composition) != nil
        let original = ScriptNormalizer.normalizedText(rawComposition, script: configuration.outputScript)
        let rawPrefix = (userExplicitlySelected ? selectedCandidate?.content.primary : nil) ?? original
        let prefix: String
        switch configuration.punctuationPolicy {
        case .rawPreferred:
            prefix = rawPrefix
        case .followInputState:
            prefix = validChinese ? (selectedCandidate?.content.primary ?? original) : rawPrefix
        case .selectedCandidate:
            prefix = selectedCandidate?.content.primary ?? original
        }
        // 英文模式是硬约束：任何情况下都不能借标点键把汉字带出去。
        let safePrefix = configuration.outputScript == .english && !ScriptNormalizer.isASCII(prefix)
            ? rawComposition : prefix
        // 非拼音 ASCII 组合串里的**标识符符号**（. / - _ 等）必须保持 ASCII：
        // README.md → README.md、~/work → ~/work。逗号/问号这类自然语言标点
        // 不走这条规则，英文单词后的逗号仍按设置映射为全角「ok，」。
        let asciiLiteralComposition = configuration.mode == .chinese
            && !validChinese
            && ScriptNormalizer.isASCII(original)
            && !original.isEmpty
            && symbol.count == 1
            && Self.identifierContinuationSymbols.contains(Character(symbol))
        let mapped: String
        if asciiLiteralComposition {
            mapped = symbol
        } else if usesFullWidthPunctuation {
            mapped = Self.numericDotLiteral(
                symbol, afterDigit: lastCommitWasDigit)
                ?? fullWidthPunctuation(symbol)
        } else {
            mapped = symbol
        }
        return finishCommit(safePrefix + mapped, recordWord: safePrefix, boundary: true)
    }

    /// 边写边译使用的本机词表：只有插件启用、真正需要翻译时才初始化，
    /// 不影响常规输入路径的首帧耗时。
    private static let inlineTranslationGlossary = EnglishGlossary()

    /// 数字后的「.」保持半角：全角态下 3.14 / 2026.12 仍输出 ASCII 小数点，
    /// 不能被映射成全角「．」或句号「。」。纯标点与中文候选后的句号仍走全角。
    private static func numericDotLiteral(_ symbol: String,
                                          afterDigit: Bool) -> String? {
        if afterDigit, symbol == "." { return "." }
        return nil
    }

    private func fullWidthPunctuation(_ symbol: String) -> String {
        switch symbol {
        case "'":
            let text = singleQuoteClosed ? "’" : "‘"
            singleQuoteClosed.toggle()
            return text
        case "\"":
            let text = doubleQuoteClosed ? "”" : "“"
            doubleQuoteClosed.toggle()
            return text
        default:
            return Self.fullWidthPunctuationTable[symbol] ?? symbol
        }
    }

    private static let fullWidthPunctuationTable: [String: String] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ":": "：", ";": "；",
        "(": "（", ")": "）", "[": "【", "]": "】", "<": "《", ">": "》",
        "\\": "、", "\"": "“", "'": "‘", "_": "——", "-": "－",
        "`": "·", "~": "～", "@": "＠", "#": "＃", "$": "＄", "%": "％",
        "^": "＾", "&": "＆", "*": "＊", "+": "＋", "=": "＝", "/": "／",
        "|": "｜", "{": "｛", "}": "｝"
    ]

    private func handleSpace() -> SessionOutput {
        switch configuration.spacePolicy {
        case .rawComposition:
            guard !composition.isEmpty else { return .ignored }
            return englishSpaced(commitRaw(displayComposition))
        case .firstCandidate:
            if let first = candidates.first { return englishSpaced(commit(first)) }
            if !composition.isEmpty { return englishSpaced(commitRaw(displayComposition)) }
            return .ignored
        case .selectedCandidate:
            if let candidate = selectedCandidate { return englishSpaced(commit(candidate)) }
            if !composition.isEmpty { return englishSpaced(commitRaw(displayComposition)) }
            return .ignored
        }
    }

    /// 英文模式空格选词后自动补一个空格（hallelujah 行为，可在偏好设置关闭）。
    /// 空格键在任何上屏路径上都要留下一个空格：候选上屏、原串兜底上屏都一样，
    /// 否则英文组合串没有候选时按空格会「吞掉空格」，与 Gboard / 系统输入法不一致。
    /// 回车选词不走这里，保持「回车 = 只上屏、不补空格」。
    private func englishSpaced(_ result: SessionOutput) -> SessionOutput {
        guard configuration.mode == .english, configuration.englishAutoSpace,
              let text = result.committedText, !text.isEmpty, !text.hasSuffix(" ")
        else { return result }
        var copy = result
        copy.committedText = text + " "
        return copy
    }

    private func handleReturn() -> SessionOutput {
        guard !composition.isEmpty else { return .ignored }
        // composer 里已经是字面串（邮箱 / 网址 / 代码）时，回车必须整串原样上屏，
        // 不跟随 returnPolicy 变成「选第一个候选」，否则 www. 会少一个点。
        if Self.isLiteralCommitContext(composition, mode: configuration.mode) {
            return commitRaw(displayComposition)
        }
        switch configuration.returnPolicy {
        case .rawComposition:
            // 英文模式回车的预期是「上屏当前候选」（与空格一致，但不自动补空格）；
            // 没有候选时才退回原样上屏。中文模式保持原始串语义不变。
            if configuration.mode == .english, let candidate = selectedCandidate {
                return commit(candidate)
            }
            return commitRaw(displayComposition)
        case .firstCandidate:
            if let first = candidates.first { return commit(first) }
            return commitRaw(displayComposition)
        case .cancel:
            resetComposition()
            state = .cancelled
            let result = output(handled: true)
            state = .idle
            return result
        }
    }

    private func handleEscape() -> SessionOutput {
        if state == .expanded {
            state = .presenting
            return output(handled: true)
        }
        guard !composition.isEmpty || !candidates.isEmpty else { return .ignored }
        flushPendingPreviewSelect()
        // ③ 负反馈：只有在候选里移动过、再放弃本轮组合时，才对首位候选记一次弱降权。
        //    用户直接按 Esc 只是取消本轮输入（切应用 / 放弃打字），没有任何「不想要这个词」
        //    的语义；旧逻辑在这里降权首选词，重新输入同一前缀时候选顺序会默默改变
        //    （replay: hel → 空格本应继续 hello，Esc 后却变成 help），属于错误学习。
        if selectionMovedWithoutCommit, selectedIndex > 0,
           let first = candidates.first, !composition.isEmpty {
            selectionPolicy.record(.abandon, input: composition, word: first.content.primary, rank: 0)
        }
        continuousInput.markBoundary()
        resetComposition()
        state = .cancelled
        let result = output(handled: true)
        state = .idle
        return result
    }

    private func handleBackspace() -> SessionOutput {
        guard !composition.isEmpty else { return .ignored }
        // 串尾的隔音符在展示上占一个字符，退格应先删它，而不是删掉前一个字母。
        if syllableBreaks.last == composition.count {
            syllableBreaks.removeLast()
            return output(handled: true)
        }
        flushPendingPreviewSelect()
        if !compositionEdited && !predictionModificationRecorded {
            let visible = Set(candidates.filter { CandidatePolicy.isContextPrediction($0) }
                .map(\.content.primary))
            if !visible.isEmpty {
                contextPrediction.recordPredictionModified(words: visible)
                predictionModificationRecorded = true
            }
        }
        composition.removeLast()
        if !rawComposition.isEmpty { rawComposition.removeLast() }
        // 删掉最后一个字母后，位于串尾的分隔位置随之失效；更前面的边界保留。
        syllableBreaks.removeAll { $0 >= composition.count }
        // 删除后重输入是一次更强的确认信号：同一词被改写后再上屏应加权更多。
        compositionEdited = true
        lastEditAt = Date().timeIntervalSinceReferenceDate
        // 组合串变了，上一轮的显式选词不再有效，标点键应重新按「未选词」处理。
        userExplicitlySelected = false
        selectionMovedWithoutCommit = false
        visitedCandidateRanks.removeAll()
        if composition.isEmpty {
            resetComposition()
            state = .idle
            return output(handled: true)
        }
        if let auto = requestCandidates() { return auto }
        return output(handled: true)
    }

    /// 上下键跨页连续移动：到页首/页尾时自动翻到相邻页，符合 PRD 4.1「支持键盘上下选择」。
    /// 组合串存在但没有候选（例如英文符号串、异步结果尚未回来）时，方向键必须被吞掉：
    /// 交还宿主只会把光标移进 marked text，组合串与插入点随之错位。
    private func moveSelection(by delta: Int) -> SessionOutput {
        guard !candidates.isEmpty else {
            return composition.isEmpty ? .ignored : output(handled: true)
        }
        flushPendingPreviewSelect()
        let previousRank = candidates.indices.contains(selectedIndex)
            ? globalRank(of: candidates[selectedIndex]) : nil
        let target = selectedIndex + delta
        if target < 0 {
            if pageIndex > 0 {
                pageIndex -= 1
                applyPage(resetSelection: false)
                selectedIndex = max(0, candidates.count - 1)
            } else {
                selectedIndex = 0
            }
        } else if target >= candidates.count {
            if pageIndex < pageCount - 1 {
                pageIndex += 1
                applyPage(resetSelection: false)
                selectedIndex = 0
            } else {
                selectedIndex = candidates.count - 1
            }
        } else {
            selectedIndex = target
        }
        userExplicitlySelected = true
        selectionMovedWithoutCommit = true
        if let previousRank { visitedCandidateRanks.insert(previousRank) }
        if candidates.indices.contains(selectedIndex) {
            visitedCandidateRanks.insert(globalRank(of: candidates[selectedIndex]))
        }
        focus = .list
        refreshRelated()
        state = .presenting
        return output(handled: true)
    }

    private func changePage(by delta: Int, alias: String? = nil) -> SessionOutput {
        // 先记下别名：即使已经翻到边界（第 1 页按 `-` 是无效果空操作），
        // 下一个键若继续标识符也要能回滚成字面。是否「真的翻动了页」单独记录，
        // 只有它才允许数字回到候选序号语义。
        pendingPagingAlias = alias
        pendingPagingAliasFlipped = false
        guard allCandidates.count > 0 else {
            // 组合期间即使还没有候选，翻页键也不能漏给宿主去滚动文档。
            return composition.isEmpty ? .ignored : output(handled: true)
        }
        flushPendingPreviewSelect()
        let next = pageIndex + delta
        guard next >= 0, next < pageCount else {
            // 边界处消费按键，不让翻页键泄漏到目标应用。
            return output(handled: true)
        }
        pageIndex = next
        pendingPagingAliasFlipped = true
        // 翻页后高亮归零，上一页的移动意图不能再决定空格上屏哪一项。
        selectionMovedWithoutCommit = false
        applyPage()
        state = .presenting
        return output(handled: true)
    }

    private func expandSelection() -> SessionOutput {
        guard selectedCandidate != nil else {
            // 组合串还在但候选未就绪时，Tab / ⇧Tab 交给宿主会切换焦点、破坏 marked text。
            return composition.isEmpty ? .ignored : output(handled: true)
        }
        // Tab 在展开/收起之间切换；详情由 output() 依据当前状态附带。
        state = state == .expanded ? .presenting : .expanded
        return output(handled: true)
    }

    private func selectCandidate(number: Int, allowPartialCommit: Bool = true) -> SessionOutput {
        // 组合中按下没有对应候选的数字：主流输入法一律「吞掉、什么都不发生」。
        // 这里必须返回 handled，不能 .ignored —— 交还宿主会把数字插进 marked text。
        guard number >= 1, number <= candidates.count else { return output(handled: true) }
        if configuration.digitPolicy == .selectOnly {
            selectedIndex = number - 1
            userExplicitlySelected = true
            focus = .list
            flushPendingPreviewSelect()
            let candidate = candidates[number - 1]
            selectionPolicy.record(.select, input: composition, word: candidate.content.primary,
                                   rank: globalRank(of: candidate))
            if selectionPolicy.parameters.immediateReorder {
                reorderRendered(keeping: candidate.candidateID)
            }
            refreshRelated()
            state = .presenting
            return output(handled: true)
        }
        return commit(candidates[number - 1], signal: .commit,
                      allowPartialCommit: allowPartialCommit)
    }

    // MARK: - Commit

    public func commit(_ candidate: Candidate) -> SessionOutput {
        commit(candidate, signal: .commit)
    }

    private func commit(_ candidate: Candidate, signal: SelectionRankingPolicy.Signal,
                        allowPartialCommit: Bool = true) -> SessionOutput {
        // 幂等保护：同一组合代次内同一个 candidate 不得重复上屏。
        if committedCandidateIDs.contains(candidate.candidateID) {
            return output(handled: true)
        }
        committedCandidateIDs.insert(candidate.candidateID)
        // 单一上屏出口回调：含整词与连续上屏（partial commit）两种路径。
        onCandidateCommitted?(candidate)
        // 预测候选被采纳：只提升该词后续的置信度，不改变任何候选层级。
        if candidate.metadata.source == "durn.predict.english" {
            contextPrediction.recordEnglishPredictionAccepted(word: candidate.content.primary)
            lastCommittedPredictionWord = candidate.content.primary
            lastCommittedPredictionInput = composition
            lastCommittedPredictionWasEnglish = true
        } else if candidate.metadata.source == "durn.predict" {
            contextPrediction.recordPredictionAccepted(word: candidate.content.primary)
            lastCommittedPredictionWord = candidate.content.primary
            lastCommittedPredictionInput = composition
            lastCommittedPredictionWasEnglish = false
        } else {
            if lastCommittedPredictionInput == composition, let predicted = lastCommittedPredictionWord {
                if lastCommittedPredictionWasEnglish {
                    contextPrediction.recordEnglishPredictionRejected(word: predicted)
                } else {
                    contextPrediction.recordPredictionRejected(word: predicted)
                }
            }
            lastCommittedPredictionWord = nil
            lastCommittedPredictionInput = nil
            lastCommittedPredictionWasEnglish = false
        }
        // 双击上屏：第一次单击的预览反馈不落账；上屏别的候选时才保留上次预览。
        resolvePendingPreviewSelect(committing: candidate)
        let rank = globalRank(of: candidate)
        // ③ 负反馈：用户越过排在前面的候选选了后面这项，说明前面的不是他要的。
        //    只惩罚同一页、位于所选位置之前、且用户实际移动经过的最多 3 项；
        //    直接点选 / 数字键跳选不经过前面的候选，不能臆测用户看过并否掉了它们。
        //    右侧相关列上屏不惩罚左侧，避免「看右列同音词」被误当成「否掉左列首选」。
        if signal == .commit, rank > 0, selectionPolicy.parameters.skipWeight < 0 {
            let size = max(1, configuration.pageSize)
            let pageStart = (rank / size) * size
            let end = min(rank, pageStart + 3)
            if pageStart < end {
                for index in pageStart..<end
                where allCandidates.indices.contains(index)
                    && visitedCandidateRanks.contains(index) {
                    let skipped = allCandidates[index]
                    selectionPolicy.record(.skip, input: composition, word: skipped.content.primary,
                                           rank: index)
                    if skipped.metadata.source == "durn.predict" {
                        contextPrediction.recordPredictionSkipped(word: skipped.content.primary)
                    }
                }
            }
        }
        // 连续上屏：当候选读音是当前组合串的真前缀（短于整串）时，只消费该前缀、
        // 保留残余拼音并重新请求候选，使左侧列表第一候选可逐词连续上屏。
        // 这修复了「长拼音非整词 → 候选为空 → 无法逐词上屏」的算法缺陷。
        if allowPartialCommit, let consumed = partialCommitConsumedReading(for: candidate) {
            return finishPartialCommit(candidate, consumedReading: consumed, rank: rank, signal: signal)
        }
        // 上屏是最强的排序反馈：必须在 resetComposition() 清空组合串之前记录。
        selectionPolicy.record(signal, input: composition, word: candidate.content.primary,
                               rank: rank)
        // 拼音习惯修正确认：把「原始串 → 修正串」交给控制器写本机计数，
        // 会话层与单测都不直接写用户目录。
        if candidate.metadata.tags.contains("pinyin-correction")
            || candidate.metadata.tags.contains("pinyin-equivalent"),
           let corrected = candidate.content.raw, !corrected.isEmpty, corrected != composition {
            pendingCorrectionLearnings.append(CorrectionLearning(raw: composition, corrected: corrected))
        }
        state = .committing
        // K-033：上屏走 Candidate.commitText 单一真源。提示词候选要插入模板全文，
        // 而不是候选栏里显示的名称；点击调权 / 拼音纠正仍按 primary / raw 原语义工作。
        return finishCommit(
            candidate.commitText,
            reading: candidate.content.secondary ?? candidate.match.matchedTerms.first)
    }

    private func globalRank(of candidate: Candidate) -> Int {
        allCandidates.firstIndex(where: { $0.candidateID == candidate.candidateID })
            ?? candidates.firstIndex(where: { $0.candidateID == candidate.candidateID })
            ?? 0
    }

    private func commitRaw(_ text: String) -> SessionOutput {
        state = .committing
        return finishCommit(text)
    }

    private func finishCommit(
        _ text: String,
        recordWord: String? = nil,
        reading: String? = nil,
        boundary: Bool = false,
        learn: Bool = true
    ) -> SessionOutput {
        // 输出脚本是硬约束：即使是从 Provider / 原始串 / 详情动作来的文本也统一归一。
        // reading 用于多音字保护：已归一的「显著 / 乾隆」再次提交时不能被 ICU 二次简化。
        let normalized = ScriptNormalizer.normalizedText(
            text, script: configuration.outputScript, reading: reading)
        // 全角/半角只决定标点宽度：字母、数字与完整英文单词始终按 ASCII 原样上屏。
        // 数字后的「.」仍映射为全角小数点「．」，保证 3.14 可读回数字形式。
        let committed = normalized
        // 「数字后的小数点保持半角」只对单个数字键成立：整串字面量
        // （v0.1.41 / README2 等）上屏后紧跟的「.」是句子标点，不能继续当小数点。
        lastCommitWasDigit = committed.count == 1 && committed.first.map {
            ("0"..."9").contains($0)
        } ?? false
        let now = Date()
        let edited = compositionEdited
            || (now.timeIntervalSinceReferenceDate - (lastEditAt ?? 0) < 5)
        // 「连续输入的 offset」：本轮组合串内相邻按键的平均时间偏移（毫秒）。
        var keyOffsetMs: Double? = nil
        if keyTimestamps.count >= 2 {
            var total = 0.0
            for index in 1..<keyTimestamps.count {
                total += (keyTimestamps[index] - keyTimestamps[index - 1]) * 1_000
            }
            keyOffsetMs = total / Double(keyTimestamps.count - 1)
        }
        // 连续输入粘接：只记录用户显式上屏的中文片段，跨轮次形成新词。
        var previousWords = Array(continuousInput.segments.suffix(2).map(\.word))
        if learn, configuration.continuousBondingEnabled, configuration.mode == .chinese,
           configuration.outputScript != .english, !composition.isEmpty {
            let canonical = ScriptNormalizer.normalizedText(
                recordWord ?? text, script: .simplified, reading: reading)
            let proposals = continuousInput.recordCommit(
                word: canonical, reading: composition,
                editedBeforeCommit: edited, keyOffsetMs: keyOffsetMs,
                now: now, boundary: boundary
            )
            // 长停顿 / 标点会让习惯模型自动断句；预测沿用同一断句结果，
            // 避免把「隔了很久的上一句」当成当前上下文。
            if continuousInput.segments.last?.word == canonical {
                previousWords = Array(continuousInput.segments.dropLast().suffix(2).map(\.word))
            }
            if let longest = proposals.max(by: { $0.word.count < $1.word.count }) {
                currentBondedWord = longest.word
            }
        }
        // 上下文预测学习：与连续组词共用同一次显式上屏，但互不依赖。
        // 只接受「纯拼音组合串 + 含汉字的上屏词」，标点、英文、原样兜底都不会进入模型。
        if learn, configuration.mode == .chinese,
           configuration.outputScript != .english,
           let reading = ContextPredictionModel.normalizedReading(composition) {
            let canonical = ScriptNormalizer.normalizedText(
                recordWord ?? text, script: .simplified, reading: reading)
            if configuration.predictiveInputEnabled {
                contextPrediction.recordCommit(
                    word: canonical, reading: reading, previousWords: previousWords, now: now)
            }
            if configuration.contextTimelineCollectionEnabled {
                ContextTimelineStore.shared.record(
                    word: canonical, reading: reading, timestamp: now,
                    sessionID: configuration.sessionID)
            }
        }
        // 英文 / 混输实验：只学习字面上屏的普通 ASCII 单词；默认两个开关都关闭。
        let englishExperimentEnabled = configuration.mode == .english
            ? configuration.predictiveEnglishInputEnabled
            : configuration.mode == .chinese && configuration.mixedInputEnabled
                && configuration.predictiveMixedInputEnabled
        if learn, englishExperimentEnabled,
           let reading = ContextPredictionModel.normalizedReading(composition),
           ContextPredictionModel.normalizedReading(recordWord ?? text) == reading {
            let previousEnglish = Array(recentEnglishPredictionWords.suffix(2))
            contextPrediction.recordEnglishCommit(
                word: recordWord ?? text, reading: reading,
                previousWords: previousEnglish, now: now)
            recentEnglishPredictionWords.append(reading)
            recentEnglishPredictionWords = Array(recentEnglishPredictionWords.suffix(2))
        }
        // committedCandidateIDs 保留到下一轮输入开始，保证同一候选的连续提交请求不会重复上屏。
        resetComposition()
        state = .idle
        return output(handled: true, committedText: committed)
    }

    // MARK: - 连续逐词上屏（partial commit）

    /// 候选读音是当前组合串的真前缀时返回该前缀，否则 nil。
    /// 仅在中文模式、读音为纯小写拼音、且严格短于组合串时触发，避免 provider/raw 候选误消费。
    /// 同时受自然句段硬上限约束：单次连续上屏不得超过 24 汉字。
    private func partialCommitConsumedReading(for candidate: Candidate) -> String? {
        guard configuration.mode == .chinese else { return nil }
        guard partialCommitHanzi < NaturalSegment.hardHanzi else { return nil }
        guard let reading = candidate.content.secondary, !reading.isEmpty else { return nil }
        guard reading.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return nil }
        guard reading.count < composition.count else { return nil }
        guard composition.hasPrefix(reading) else { return nil }
        let remainder = composition.dropFirst(reading.count)
        guard let first = remainder.first, first.isASCII, first.isLowercase else { return nil }
        let wordHanzi = Self.hanziCount(of: candidate.content.primary)
        // 回退链的「原样前缀」是纯字母占位位：允许按前缀部分上屏，残余继续组词。
        let isRawBackoff = candidate.metadata.tags.contains("prefix-backoff")
        guard wordHanzi > 0 || isRawBackoff,
              partialCommitHanzi + wordHanzi <= NaturalSegment.hardHanzi else { return nil }
        return reading
    }

    /// 只消费被选中前缀，保留残余组合串；达到自然句段长度时自动整句收尾。
    ///
    /// 一个自然句段按 7~16 汉字设计（目标 16，硬上限 24，见 `NaturalSegment`）：
    /// 累计达到目标长度后，把剩余拼音按第一候选连续转换并结束本轮组合，
    /// 不再需要用户逐次按键；超过硬上限时切到下一句段继续，既不丢字也不无限串联。
    private func finishPartialCommit(
        _ candidate: Candidate,
        consumedReading: String,
        rank: Int,
        signal: SelectionRankingPolicy.Signal
    ) -> SessionOutput {
        let now = Date()
        // 选词反馈在改写组合串之前记录（与 finishCommit 同语义）。
        selectionPolicy.record(signal, input: consumedReading, word: candidate.content.primary, rank: rank)
        var committed = performPartialCommit(candidate, consumedReading: consumedReading, now: now)

        if composition.isEmpty {
            resetComposition()
            state = .idle
            return output(handled: true, committedText: committed)
        }
        // 尚未达到一个自然句段的长度：保留残余，等用户继续上屏。
        if partialCommitHanzi < NaturalSegment.targetHanzi {
            _ = requestCandidates()
            return output(handled: true, committedText: committed)
        }

        // 达到自然句段长度：自动整句收尾，把剩余拼音按第一候选连续转换（受硬上限约束）。
        var guardCount = 0
        while !composition.isEmpty,
              partialCommitHanzi < NaturalSegment.hardHanzi,
              guardCount < 32 {
            guardCount += 1
            if let auto = requestCandidates() {
                // 残余恰好命中唯一缩写等自动上屏路径：并入本次上屏文本后结束。
                committed += auto.committedText ?? ""
                return output(handled: true, committedText: committed)
            }
            guard let next = candidates.first,
                  Self.hanziCount(of: next.content.primary) > 0,
                  let reading = partialCommitConsumedReading(for: next) else { break }
            committed += performPartialCommit(next, consumedReading: reading, now: now)
        }
        // 句段结束：残余为空即整句收尾；否则在硬上限处切到下一句段。
        continuousInput.markBoundary()
        if composition.isEmpty {
            resetComposition()
            state = .idle
        } else {
            partialCommitHanzi = 0
            _ = requestCandidates()
        }
        return output(handled: true, committedText: committed)
    }

    /// 消费候选前缀并返回上屏文本；不改动 state / candidates。
    @discardableResult
    private func performPartialCommit(
        _ candidate: Candidate,
        consumedReading: String,
        now: Date
    ) -> String {
        let word = candidate.content.primary
        let reading = candidate.content.secondary ?? candidate.match.matchedTerms.first
        let committed = ScriptNormalizer.normalizedText(
            candidate.commitText, script: configuration.outputScript, reading: reading)
        // 连续输入粘接：用被消费的前缀读音记录，下一轮用剩余串继续粘接。
        // 纯字母的「原样前缀」不是中文词，不进习惯词库。
        let previousWords = Array(continuousInput.segments.suffix(2).map(\.word))
        if configuration.continuousBondingEnabled, configuration.mode == .chinese,
           configuration.outputScript != .english, Self.hanziCount(of: word) > 0 {
            let canonical = ScriptNormalizer.normalizedText(
                word, script: .simplified, reading: reading)
            let proposals = continuousInput.recordCommit(
                word: canonical, reading: consumedReading,
                editedBeforeCommit: compositionEdited, keyOffsetMs: nil, now: now, boundary: false
            )
            if let longest = proposals.max(by: { $0.word.count < $1.word.count }) {
                currentBondedWord = longest.word
            }
        }
        // 上下文预测：部分上屏同样是一次显式确认，按被消费的前缀读音学习。
        if configuration.mode == .chinese,
           configuration.outputScript != .english,
           Self.hanziCount(of: word) > 0,
           let normalized = ContextPredictionModel.normalizedReading(consumedReading) {
            let canonical = ScriptNormalizer.normalizedText(
                word, script: .simplified, reading: reading)
            if configuration.predictiveInputEnabled {
                contextPrediction.recordCommit(
                    word: canonical, reading: normalized, previousWords: previousWords, now: now)
            }
            if configuration.contextTimelineCollectionEnabled {
                ContextTimelineStore.shared.record(
                    word: canonical, reading: normalized, timestamp: now,
                    sessionID: configuration.sessionID)
            }
        }
        // 只消费前缀：组合串与原始串同步去掉相同长度的前缀，保留残余继续输入。
        let dropCount = consumedReading.count
        composition = String(composition.dropFirst(dropCount))
        rawComposition = String(rawComposition.dropFirst(dropCount))
        // 已消费前缀上的隔音符一并失效，残余部分的边界整体左移。
        syllableBreaks = syllableBreaks.compactMap { $0 > dropCount ? $0 - dropCount : nil }
        partialCommitHanzi += Self.hanziCount(of: word)
        compositionEdited = true
        // 部分上屏已经产生学习反馈；残余组合必须重新召回，不能复用上屏前缓存。
        engineQueryCache.removeAll(keepingCapacity: true)
        invalidateProviderCache()
        lastEditAt = now.timeIntervalSinceReferenceDate
        keyTimestamps.removeAll()
        return committed
    }

    /// 自然句段长度（汉字）：目标长度触发整句收尾，硬上限保证单段不超过一个自然句。
    /// 最短句段 7 汉字由「只在达到目标长度时收尾」天然满足。
    private enum NaturalSegment {
        static let targetHanzi = 16
        static let hardHanzi = 24
    }

    private static func hanziCount(of text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            let value = scalar.value
            let isHanzi = (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
            return count + (isHanzi ? 1 : 0)
        }
    }

    // MARK: - 拼音习惯纠错 / 离线习惯候选

    private func isIllegalPinyin(_ input: String) -> Bool {
        if let cached = illegalPinyinCache, cached.input == input {
            return cached.illegal
        }
        let illegal = PinyinSyllables.segmentation(input) == nil
        illegalPinyinCache = (input, illegal)
        return illegal
    }

    /// 用汉语拼音错误习惯生成修正读音，再查一次引擎。只有「原串没有高置信度精确
    /// 词条」时才触发，避免 `ni hao` 这类正常前缀每键都多跑几次查询。
    private func correctionCandidates(
        for input: String,
        raw: String,
        existing: [Candidate]
    ) -> (candidates: [Candidate], hint: String?) {
        guard configuration.pinyinCorrectionEnabled,
              configuration.mode == .chinese, configuration.outputScript != .english,
              // 零声母等价允许 1~2 字符（ve→yue、in→yin、u→wu）；
              // 短串只走正字法等价，不跑 typo/相邻键等纠错规则。
              input.count >= 1, input.count <= max(16, configuration.maxCompositionLength),
              input.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else {
            return ([], nil)
        }
        // 拼音合法性门控：只有整串不可切分时才做邻键/漏字/换位/多打元音
        // 这类「猜测式纠错」。合法串（nihai / zhonggu / wome）保持原有的
        // 完整词保护、正字法等价与模糊音行为不变。
        let illegalPinyin = isIllegalPinyin(input)
        // 原串已有完整词或精确缩写时，只允许严格正字法等价继续召回。
        // liou 可组成「力偶」，但不能因此阻断 liu→「流」；相反，nengguanxitong
        // 已完整命中「能管系统」时，不应再生成 nengguangxitong 的猜测式纠错。
        let hasCompleteOriginal = existing.contains { candidate in
            // DP 组合句是拼接产物，不是词典里的完整原词；它不能阻断近键修正。
            // 合法拼音保持旧口径，避免影响正常组词。
            if CandidatePolicy.isComposition(candidate) { return !illegalPinyin }
            // 英文完整词必须保护：不能把 node / gauge / lending 改成中文。
            if candidate.metadata.source == "english.offline",
               candidate.match.strategy == .exact { return true }
            if candidate.match.strategy == .abbreviation {
                // 只有用户显式维护的简称 / 快捷码才算完整编码；引擎自动生成
                // 的普通简拼（hsha → 忽闪忽暗）不能把近键修正挡掉。
                // 合法拼音仍按旧口径：任意精确缩写都算完整原词。
                return CandidatePolicy.isExplicitShorthand(candidate) || !illegalPinyin
            }
            guard candidate.match.score >= 0.50,
                  candidate.match.strategy == .exact || candidate.match.strategy == .engine,
                  !CandidatePolicy.isRawFallback(candidate, input: input),
                  let reading = candidate.content.secondary?.lowercased() else { return false }
            return reading == input.lowercased()
        }
        // 近键修正（末位优先、同排左右、整串命中）：严格限定在非法整串，
        // 且没有完整原词 / 精确缩写、不是大写混输、前文不是代码标识符。
        var nearKey: [Candidate] = []
        if illegalPinyin, !hasCompleteOriginal,
           !MixedInputDetector.containsUppercase(raw),
           !compositionPrecededByIdentifier {
            nearKey = nearKeyCorrectionCandidates(for: input)
        }
        let active = FuzzyPinyinRules.resolved(configuration.enabledFuzzyPinyinRules)
        let corrections: [PinyinCorrection]
        // 近键已有整串命中时，只保留严格正字法等价（celue≡celve 这类），
        // 不再跑漏字 / 换位 / 多打元音的猜测式纠错：后者的查询量是近键的
        // 数倍，且会与近键结果争抢层级；没有近键时保持原行为。
        if !nearKey.isEmpty || hasCompleteOriginal || input.count < 3 {
            corrections = PinyinOrthography.variants(for: input, enabled: active).map {
                PinyinCorrection(input: $0.standard, rule: $0.rule,
                                 confidence: $0.confidence, note: $0.note)
            }
        } else {
            corrections = PinyinHabitCorrector.corrections(
                for: input, limit: 4, habitCounts: PinyinHabitStore.snapshot(),
                enabled: configuration.enabledFuzzyPinyinRules,
                guessRulesEnabled: illegalPinyin
            )
        }
        if corrections.isEmpty {
            return (nearKey, nearKeyHint(input: input, candidates: nearKey))
        }
        for correction in corrections {
            let request = MatchRequest(sessionID: configuration.sessionID,
                                       input: correction.input, mode: configuration.mode,
                                       outputScript: configuration.outputScript)
            // 修正读音要和原串走同一批数据源：个人词库 / Provider 里的词条
            // 也必须能被纠错命中，不能只查内置引擎。
            var hits = cachedEngineCandidates(for: request, limit: 6)
            hits.append(contentsOf: cachedProviderCandidates(request, limit: 6))
            var mapped: [Candidate] = []
            var hasEquivalent = false
            for hit in hits {
                let hitReading = hit.content.secondary?.lowercased()
                let fullReadingHit = hitReading == correction.input.lowercased()
                let exactAbbreviation = hit.match.strategy == .abbreviation
                guard fullReadingHit || exactAbbreviation else { continue }
                guard hit.match.strategy == .exact || hit.match.strategy == .engine
                        || exactAbbreviation else { continue }
                // 原生 DP 组句的完整命中分通常只有 0.55~0.65；覆盖率已经由
                // fullReadingHit 保证，不能再沿用短词 exact 的 0.80 门槛。
                guard hit.match.score >= (fullReadingHit ? 0.50 : 0.80) else { continue }
                // 正字法等价：只有底层音韵键完全相同才算，例如 celue≡celve、
                // jv≡ju、liou≡liu；celvexing→策略性 只是前缀扩展，不算等价。
                // 音韵键刻意不折叠 zh/z、n/l 等近似音，避免把纠错冒充等价。
                let equivalent = PinyinOrthography.isEquivalenceRule(correction.rule)
                    && PinyinOrthography.areEquivalent(
                        hit.content.secondary ?? correction.input, input)
                var candidate = hit
                candidate.candidateID = hit.candidateID + "_corrected_\(correction.input)"
                candidate.content.raw = correction.input
                candidate.metadata.description = equivalent
                    ? "拼音等价：\(input) ≡ \(correction.input)"
                    : "拼音习惯修正：\(input) → \(correction.input)"
                candidate.metadata.tags = Array(Set(candidate.metadata.tags
                    + (equivalent ? ["pinyin-equivalent", correction.rule]
                                  : ["pinyin-correction", correction.rule]))).sorted()
                candidate.match = CandidateMatch(
                    strategy: .engine, trigger: input,
                    score: equivalent
                        ? max(0.90, min(0.99, hit.match.score))
                        : min(0.84, hit.match.score * correction.confidence),
                    confidence: equivalent ? "high" : "medium",
                    matchedTerms: [correction.input]
                )
                // 等价读音就是同一个完整词，保留原词频与个人权重；guess 式纠错
                // 才使用固定的低优先级，避免把词库原始权重清零后反而排不过原串。
                candidate.ranking = equivalent
                    ? CandidateRanking(
                        priority: max(88, hit.ranking.priority),
                        personalWeight: hit.ranking.personalWeight,
                        usageWeight: hit.ranking.usageWeight)
                    : CandidateRanking(priority: 66, personalWeight: 0.2, usageWeight: 0)
                hasEquivalent = hasEquivalent || equivalent
                mapped.append(candidate)
            }
            if !mapped.isEmpty {
                let hint = hasEquivalent
                    ? "拼音等价 \(input) ≡ \(correction.input)"
                    : "拼音修正 \(input) → \(correction.input)"
                // 近键修正排在通用纠错之前：去重时优先保留可提前分层的近键候选。
                return (nearKey + mapped, hint)
            }
        }
        return (nearKey, nearKeyHint(input: input, candidates: nearKey))
    }

    /// 近键修正候选：同排左右邻键、末位优先、最多 8 个变体；只查原生引擎，
    /// 只接受「读音 == 变体」的整串命中，不递归前缀回退。
    private func nearKeyCorrectionCandidates(for input: String) -> [Candidate] {
        var mapped: [Candidate] = []
        var seenWords = Set<String>()
        for (variantIndex, variant) in PinyinHabitCorrector
            .nearKeyVariants(for: input, max: 8).enumerated() {
            let request = MatchRequest(sessionID: configuration.sessionID,
                                       input: variant, mode: configuration.mode,
                                       outputScript: configuration.outputScript)
            for (hitIndex, hit) in cachedEngineCandidates(for: request, limit: 4).enumerated() {
                guard hit.content.secondary?.lowercased() == variant,
                      hit.content.primary.containsChineseCharacter,
                      !CandidatePolicy.isRawFallback(hit, input: variant),
                      hit.match.strategy == .exact || hit.match.strategy == .engine,
                      hit.match.score >= 0.50,
                      !seenWords.contains(hit.content.primary) else { continue }
                seenWords.insert(hit.content.primary)
                var candidate = hit
                candidate.candidateID = hit.candidateID + "_nearkey_\(variant)"
                candidate.content.raw = variant
                candidate.metadata.description = "近键修正：\(input) → \(variant)"
                candidate.metadata.tags = Array(Set(hit.metadata.tags
                    + ["pinyin-correction", "near-key-correction", "near-key"])).sorted()
                candidate.match = CandidateMatch(
                    strategy: .engine, trigger: input,
                    score: min(0.84, hit.match.score),
                    confidence: "medium", matchedTerms: [variant]
                )
                // 保留引擎静态词频与引擎次序；近键层排序由 CandidatePolicy
                // 的 .nearKey 分支单独处理，不能把词频截断成统一分数。
                candidate.ranking = CandidateRanking(
                    priority: 76, personalWeight: 0.10, usageWeight: 0,
                    staticFrequency: hit.ranking.staticFrequency,
                    engineRank: hit.ranking.engineRank,
                    nearKeyOrder: variantIndex * 1000 + hitIndex)
                mapped.append(candidate)
            }
        }
        // 先按词频稳定排序一次，保证 hint / 首候选与最终策略一致；
        // 真正的最终顺序仍由 CandidatePolicy 的 .nearKey 分支决定。
        mapped.sort {
            let left = $0.ranking.staticFrequency ?? 0
            let right = $1.ranking.staticFrequency ?? 0
            if left != right { return left > right }
            return ($0.ranking.nearKeyOrder ?? Int.max)
                < ($1.ranking.nearKeyOrder ?? Int.max)
        }
        return mapped
    }

    private func nearKeyHint(input: String, candidates: [Candidate]) -> String? {
        guard let variant = candidates.first?.content.raw, !variant.isEmpty else { return nil }
        return "近键修正 \(input) → \(variant)"
    }

    /// 连续输入粘接产生的新词：按用户已确认的习惯展示，不调用模型、不联网。
    ///
    /// 排序原则（2026-11-28 用户反馈）：第一列是「以输入拼音开头」的候选按先后扩展，
    /// 读音精确等于输入串的习惯词才配排在词库词之前；读音只是把输入串当**前缀**的
    /// 扩展词（he → 和子 / zi → 字子 / disan → 第三类列从）只能作为首位后的补全位，
    /// 绝不能因为「学过一次」就把 `he` 的第一位顶成 `和子`、`zi` 的第一位顶成 `字子`。
    private func habitCandidates(for input: String) -> [Candidate] {
        guard configuration.continuousBondingEnabled,
              configuration.mode == .chinese, configuration.outputScript != .english,
              input.count >= 2 else { return [] }
        return continuousInput.suggestions(for: input, limit: 3).map { suggestion in
            let exact = suggestion.reading == input
            return Candidate(
                candidateID: "cand_habit_\(suggestion.reading)_\(suggestion.word)",
                sessionID: configuration.sessionID,
                type: suggestion.word.count > 3 ? .phrase : .word,
                content: CandidateContent(primary: suggestion.word,
                                          secondary: suggestion.reading, raw: input),
                metadata: CandidateMetadata(
                    title: suggestion.word,
                    description: "按连续输入习惯组词 · 已确认 \(suggestion.confirmations) 次",
                    source: "durn.habit", tags: ["continuous-bond"], languages: ["zh-CN"]
                ),
                match: CandidateMatch(
                    strategy: .engine, trigger: input,
                    // 精确读音才给高分；前缀扩展词只拿一个低分，交给词库词排在前面。
                    score: exact
                        ? min(0.95, 0.82 + suggestion.score * 0.13)
                        : min(0.60, 0.42 + suggestion.score * 0.18),
                    confidence: exact ? "high" : "low", matchedTerms: [suggestion.reading]
                ),
                ranking: CandidateRanking(
                    priority: exact ? 90 : 58,
                    personalWeight: exact ? 0.6 : 0.15,
                    usageWeight: 0
                )
            )
        }
    }

    /// 上下文预测候选：最近上屏词 + 当前拼音前缀 → 可能的后续词 / 短语。
    /// 仅在中文模式、开启预测、输入为纯拼音时召回；全部落在扩展层（CandidatePolicy 门禁），
    /// 不参与 partial commit，也不会自动上屏。
    private func contextPredictionCandidates(for input: String) -> [Candidate] {
        guard configuration.predictiveInputEnabled,
              configuration.mode == .chinese,
              configuration.outputScript != .english,
              input.count >= 2,
              input.count <= 64,
              input.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 })
        else { return [] }
        let contextWords = Array(continuousInput.segments.suffix(2).map(\.word))
        guard !contextWords.isEmpty else { return [] }
        let previous = contextWords.last ?? ""
        return contextPrediction
            .observableSuggestions(prefix: input, after: contextWords, limit: 3)
            .map { suggestion in
                let high = suggestion.confidence >= 0.62
                return Candidate(
                    candidateID: "cand_predict_\(suggestion.reading)_\(suggestion.word)",
                    sessionID: configuration.sessionID,
                    type: suggestion.word.count > 3 ? .phrase : .word,
                    content: CandidateContent(
                        primary: suggestion.word,
                        secondary: suggestion.reading,
                        raw: input),
                    metadata: CandidateMetadata(
                        title: suggestion.word,
                        description: "根据上文「\(previous)」预测\(suggestion.isContextConditioned ? " · 上下文相关" : "")",
                        source: "durn.predict",
                        tags: ["prediction", high ? "prediction-high" : "prediction-low"],
                        languages: ["zh-CN"]
                    ),
                    match: CandidateMatch(
                        strategy: .engine, trigger: input,
                        score: suggestion.confidence,
                        confidence: high ? "high" : "medium",
                        matchedTerms: [suggestion.reading]
                    ),
                    ranking: CandidateRanking(
                        priority: high ? 56 : 48,
                        personalWeight: 0.1,
                        usageWeight: 0
                    )
                )
            }
    }

    /// 英文与中文模式中的 ASCII 英文片段共用本地 bigram；两个实验开关默认关闭。
    private func englishContextPredictionCandidates(for input: String) -> [Candidate] {
        let enabled = configuration.mode == .english
            ? configuration.predictiveEnglishInputEnabled
            : configuration.mode == .chinese && configuration.mixedInputEnabled
                && configuration.predictiveMixedInputEnabled
        guard enabled,
              input.count >= 2, input.count <= 64,
              input.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }),
              !recentEnglishPredictionWords.isEmpty
        else { return [] }
        let contextWords = Array(recentEnglishPredictionWords.suffix(2))
        let previous = contextWords.last ?? ""
        return contextPrediction
            .observableEnglishSuggestions(prefix: input, after: contextWords, limit: 3)
            .map { suggestion in
                let high = suggestion.confidence >= 0.62
                return Candidate(
                    candidateID: "cand_predict_en_\(suggestion.reading)_\(suggestion.word)",
                    sessionID: configuration.sessionID,
                    type: .word,
                    content: CandidateContent(
                        primary: suggestion.word,
                        secondary: suggestion.reading,
                        raw: input),
                    metadata: CandidateMetadata(
                        title: suggestion.word,
                        description: "Predicted after \(previous)",
                        source: "durn.predict.english",
                        tags: ["prediction", high ? "prediction-high" : "prediction-low"],
                        languages: ["en"]
                    ),
                    match: CandidateMatch(
                        strategy: .engine, trigger: input,
                        score: suggestion.confidence,
                        confidence: high ? "high" : "medium",
                        matchedTerms: [suggestion.reading]
                    ),
                    ranking: CandidateRanking(
                        priority: high ? 56 : 48,
                        personalWeight: 0.1,
                        usageWeight: 0
                    )
                )
            }
    }

    /// 回退链最多逐层缩短的层数：10 字母的串覆盖到 yue / yu 层足够组词，
    /// 更长串只保留最近 12 层，避免每键触发几十次词库查询。
    private static let maxBackoffDepth = 12

    /// 回退链的「原样前缀」占位位：该前缀没有词条时给出纯字母候选，
    /// 选中后只上屏这段前缀，残余字母继续组词（部分上屏）。
    private static func backoffRawCandidate(prefix: String, sessionID: String) -> Candidate {
        Candidate(
            candidateID: "cand_backoff_\(prefix)",
            sessionID: sessionID,
            type: .word,
            content: CandidateContent(primary: prefix, secondary: prefix, raw: prefix),
            metadata: CandidateMetadata(
                title: prefix,
                description: "只上屏 \(prefix)，剩余字母继续组词",
                source: "durn.backoff",
                tags: ["prefix-backoff"],
                languages: ["en", "zh-CN"]
            ),
            match: CandidateMatch(
                strategy: .engine, trigger: prefix,
                score: 0.30, confidence: "low", matchedTerms: [prefix]
            ),
            ranking: CandidateRanking(priority: 18, personalWeight: 0, usageWeight: 0)
        )
    }

    /// 当前候选是否覆盖整串输入（整词完全匹配 / 整串近键 / 拼音等价或习惯纠错 /
    /// 整串模糊纠错）。组合句与拼音原样兜底不算「真实完整命中」。
    private static func coversFullInput(_ candidate: Candidate, input: String) -> Bool {
        let text = input.lowercased()
        if CandidatePolicy.isComposition(candidate) { return false }
        if CandidatePolicy.isRawFallback(candidate, input: text) { return false }
        let tags = candidate.metadata.tags
        if tags.contains("pinyin-correction") || tags.contains("pinyin-equivalent")
            || tags.contains("near-key-correction") { return true }
        // 引擎的模糊音 / 正字法等价召回永远针对整串生成，读音可能因纠错多一个 h。
        if candidate.match.strategy == .fuzzy { return true }
        guard let reading = candidate.content.secondary?.lowercased(), !reading.isEmpty else {
            return false
        }
        return reading == text
    }

    /// 读音只覆盖输入前缀（短于整串）的候选：回退链 / 首音节池 / 引擎前导段。
    private static func isPrefixOnly(_ candidate: Candidate, input: String) -> Bool {
        let text = input.lowercased()
        guard let reading = candidate.content.secondary?.lowercased(), !reading.isEmpty else {
            return false
        }
        return reading.count < text.count && text.hasPrefix(reading)
    }

    /// 候选读音与输入串从第 0 位开始连续相同的字符数。
    /// 纠错候选是「猜出来的读音」，不参与最长前缀排序，避免抢占正常词条。
    private static func prefixCoverage(of candidate: Candidate, input: String) -> Int {
        let tags = candidate.metadata.tags
        if tags.contains("pinyin-correction") || tags.contains("raw-fallback") { return 0 }
        let reading = (candidate.content.secondary ?? candidate.match.matchedTerms.first ?? "")
            .lowercased()
        let text = input.lowercased()
        guard !reading.isEmpty, !text.isEmpty else { return 0 }
        // 只有真正从第 0 位对齐的才算前缀匹配：
        // 读音是输入的已输入前缀，或读音在输入基础上继续扩展。
        if text.hasPrefix(reading) { return reading.count }
        if reading.hasPrefix(text) { return text.count }
        return 0
    }

    // MARK: - Query

    /// 返回非 nil 表示「精确快捷码自动上屏」已产生提交结果。
    private func requestCandidates() -> SessionOutput? {
        DurnInputLatencyTrace.mark("cand.enter")
        // 用户继续输入（而不是上屏刚单击的候选）：这次单击是真实选择，落账。
        flushPendingPreviewSelect()
        // 显式隔音符只在切分有效时下发给引擎（数组随组合串变化可能暂时失效）。
        let explicitSegments = explicitSyllableSegments
        let request = MatchRequest(
            sessionID: configuration.sessionID,
            input: composition,
            mode: configuration.mode,
            outputScript: configuration.outputScript,
            contextWords: configuration.predictiveKnowledgeContextScoringEnabled
                ? Array(continuousInput.segments.suffix(2).map(\.word)) : [],
            syllableBoundaries: explicitSegments == nil ? [] : syllableBreaks
        )
        currentRequestID = request.requestID
        latestQuery = (request.requestID, composition)
        state = .matching
        // 字面符号串不再召回拼音 / 英文候选，只保留唯一的「原样上屏」位：
        // 否则引擎对含符号的串通常零候选，面板会整块隐藏，composer 也就消失了。
        if configuration.mode == .chinese,
           InputSession.containsLiteralSymbol(composition) {
            allCandidates = [MixedInputDetector.candidate(
                raw: rawComposition, query: composition,
                sessionID: configuration.sessionID)]
            currentCorrectionHint = nil
            applyPage()
            state = .presenting
            return nil
        }
        pageIndex = 0
        currentCorrectionHint = nil

        var results = cachedEngineCandidates(for: request, limit: configuration.maxCandidates)
        DurnInputLatencyTrace.mark("cand.engine")
        results.append(contentsOf: cachedProviderCandidates(
            request, limit: configuration.maxCandidates))
        DurnInputLatencyTrace.mark("cand.providers")
        // 拼音习惯纠错与原串的离线习惯词：两者都只在中文模式下参与召回。
        // 显式隔音符下跳过纠错：纠错规则针对扁平串重新猜测音节切分，
        // 与用户已经声明的边界冲突（xian → xiang 之类会重新引入整音节候选）。
        let correction: (candidates: [Candidate], hint: String?)
        if explicitSegments == nil {
            correction = correctionCandidates(
                for: composition, raw: rawComposition, existing: results)
        } else {
            correction = ([], nil)
        }
        results.append(contentsOf: correction.candidates)
        currentCorrectionHint = correction.hint
        results.append(contentsOf: habitCandidates(for: composition))
        DurnInputLatencyTrace.mark("cand.correction")
        // 上下文预测：根据最近上屏词预测当前拼音对应的后续词 / 短语。
        // 只追加扩展层候选；同词候选只做有界的上下文可信度加成，不改变其层级。
        var predictions = contextPredictionCandidates(for: composition)
        predictions.append(contentsOf: englishContextPredictionCandidates(for: composition))
        if !predictions.isEmpty {
            let existingWords = Set(results.map { $0.content.primary })
            let predictedWords = Set(predictions.map { $0.content.primary })
            for index in results.indices where predictedWords.contains(results[index].content.primary) {
                if !results[index].metadata.tags.contains("context-expected") {
                    results[index].metadata.tags = Array(Set(
                        results[index].metadata.tags + ["context-expected"])).sorted()
                }
                results[index].ranking.usageWeight = min(
                    0.30, results[index].ranking.usageWeight + 0.10)
                results[index].match.score = min(1.0, results[index].match.score + 0.02)
            }
            results.append(contentsOf: predictions.filter {
                !existingWords.contains($0.content.primary)
            })
        }
        // 中英混输：只在中文模式追加「原样上屏」兜底位，与词库里的 U盘 / prompt
        DurnInputLatencyTrace.mark("cand.predict")
        // 共存，由用户显式选择。英文模式由 EnglishEngine 做前缀补全，追加原样位
        // 会把 `hel` 顶到 `hello` 前面（K-025），因此这里必须限定中文模式。
        if configuration.mixedInputEnabled,
           configuration.mode == .chinese,
           MixedInputDetector.shouldOfferRawCandidate(raw: rawComposition, query: composition) {
            results.append(MixedInputDetector.candidate(
                raw: rawComposition, query: composition, sessionID: configuration.sessionID
            ))
        }

        // 最大子串回退链：从右向左逐字符缩短组合串，每层取该前缀的最佳候选词；
        // 该前缀没有词条时放一个「原样前缀」占位位。例：yueliduban →
        // yueliduba / yuelidub / yuelid … / 阅粒(yueli) / 阅(yue)。
        // 选中任意一层只上屏对应前缀，残余字母留在组合串里继续组词，
        // 用户不删一个字母就能翻页重新组配出目标词（阅粒 + 读伴）。
        // 显式隔音符下禁用：逐字符缩短会切进用户划定的音节内部（xi'an → xia）。
        if configuration.mode == .chinese, configuration.outputScript != .english,
           explicitSegments == nil,
           composition.count >= 4 {
            var length = composition.count - 1
            let stop = max(1, composition.count - Self.maxBackoffDepth)
            while length >= stop {
                let prefix = String(composition.prefix(length))
                let request = MatchRequest(
                    sessionID: configuration.sessionID, input: prefix,
                    mode: configuration.mode,
                    outputScript: configuration.outputScript)
                var hits = cachedEngineCandidates(for: request, limit: 6)
                hits.append(contentsOf: cachedProviderCandidates(request, limit: 6))
                let matched = hits.filter {
                    InputSession.prefixCoverage(of: $0, input: composition) == length
                        // 回退链只接受真正的词：DP 组合句和引擎模糊纠错不能冒充
                        // 「某层有词」，否则低质组句会把真正的短词挤出回退链（P0-2）。
                        && !CandidatePolicy.isComposition($0)
                        && $0.match.strategy != .fuzzy
                        && $0.match.strategy != .engine
                }
                // 每层最多取前 3 个词条：yue 层只有「月」时「阅」也能翻到。
                let best = RankingEngine().rank(matched).prefix(3)
                if best.isEmpty {
                    results.append(Self.backoffRawCandidate(
                        prefix: prefix, sessionID: configuration.sessionID))
                } else {
                    for hit in best {
                        var candidate = hit
                        candidate.metadata.tags = Array(Set(candidate.metadata.tags
                            + ["prefix-backoff"])).sorted()
                        results.append(candidate)
                    }
                }
                length -= 1
            }
        }

        // 首音节单字池：回退链每层只取排名前 3，`折` / `哲` / `遮` 这类
        DurnInputLatencyTrace.mark("cand.backoff")
        // 排第 4 及以后的同音字会被永久隐藏（zhehang 翻两页也找不到「折」）。
        // 这里按真实音节切分取首音节，请求足量候选后补齐全部单字，作为通用兜底；
        // 有界（最多 12 个）且放在候选池末尾，不影响第一页的正常组词排序。
        // 显式隔音符下首音节是用户划定的第一段（xi'an → xi），不是扁平串的首音节。
        if configuration.mode == .chinese, configuration.outputScript != .english,
           let firstSyllable = explicitSegments?.first
               ?? PinyinSyllables.segmentation(composition)?.first,
           firstSyllable.count < composition.count {
            let syllableRequest = MatchRequest(
                sessionID: configuration.sessionID, input: firstSyllable,
                mode: configuration.mode,
                outputScript: configuration.outputScript)
            var syllableHits = cachedEngineCandidates(for: syllableRequest, limit: 64)
            syllableHits.append(contentsOf: cachedProviderCandidates(
                syllableRequest, limit: 64))
            var seen = Set(results.map { "\($0.type.rawValue)|\($0.content.primary)" })
            var added = 0
            for candidate in RankingEngine().rank(syllableHits) {
                guard candidate.content.primary.count == 1,
                      InputSession.prefixCoverage(of: candidate, input: composition)
                        == firstSyllable.count else { continue }
                let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
                guard seen.insert(key).inserted else { continue }
                var tagged = candidate
                tagged.metadata.tags = Array(Set(tagged.metadata.tags
                    + ["first-syllable-pool"])).sorted()
                results.append(tagged)
                added += 1
                if added >= 12 { break }
            }
        }

        if !configuration.fuzzyMatchEnabled {
            DurnInputLatencyTrace.mark("cand.syllable")
            results.removeAll { $0.match.strategy == .fuzzy }
        }

        // 「边写边译」：为前几条中文候选追加本机词表英文候选。
        // 只在插件启用时执行；未启用时零开销、候选完全不变。
        if configuration.inlineTranslationEnabled,
           configuration.mode == .chinese,
           configuration.outputScript != .english {
            results.append(contentsOf: DurnInlineTranslation.candidates(
                for: results,
                sessionID: configuration.sessionID,
                glossary: Self.inlineTranslationGlossary))
        }

        // 用户主动删除的候选：按「编码 + 词」精确过滤。
        // 必须放在去重与排序之前，否则被删的词仍会从合并池里冒回来。
        if !candidateBans.isEmpty {
            results.removeAll {
                candidateBans.contains(code: composition, word: $0.content.primary)
            }
        }

        // 同一候选只保留最高排序位置；五笔简码与拼音同字时保留带 wubi 标记的那条，
        // 否则「五笔简码」会被拼音候选去重掉，用户永远看不到它。
        var indexByKey: [String: Int] = [:]
        var merged: [Candidate] = []
        for candidate in results {
            let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
            if let index = indexByKey[key] {
                let existing = merged[index]
                let existingEquivalent = existing.metadata.tags.contains("pinyin-equivalent")
                let newEquivalent = candidate.metadata.tags.contains("pinyin-equivalent")
                // 近键修正必须保留显式标签，否则引擎先到的同名候选会吞掉它，
                // 排序层就看不到「非法串下整串命中的纠错」。
                let existingNearKey = existing.metadata.tags.contains("near-key-correction")
                let newNearKey = candidate.metadata.tags.contains("near-key-correction")
                if newNearKey && !existingNearKey {
                    merged[index] = candidate
                } else if newEquivalent && !existingEquivalent {
                    merged[index] = candidate
                } else if candidate.metadata.source == "durn.habit",
                          existing.metadata.source != "durn.habit" {
                    // 同词的原生召回先到时，不能吞掉习惯来源；否则扩展位会退化为
                    // 普通词频排序，用户刚确认的「点击调权」被「点击调」插队。
                    merged[index] = candidate
                } else if candidate.metadata.source.hasPrefix("wubi."),
                          !existing.metadata.source.hasPrefix("wubi.") {
                    merged[index] = candidate
                }
                continue
            }
            indexByKey[key] = merged.count
            merged.append(candidate)
        }
        let ranked = RankingEngine().rank(merged)
        // 输出脚本归一化（简 / 繁 / 英）→ 统一候选策略（个人数据 / 点击 / 完全匹配 /
        // 最大子串 / 模糊纠错 / 扩展 / 五笔）→ 截断。
        let normalized = ScriptNormalizer.normalize(ranked, script: configuration.outputScript)
        DurnInputLatencyTrace.mark("cand.rank")
        let matched = applyCandidatePolicy(normalized)
        DurnInputLatencyTrace.mark("cand.policy")
        // 五笔单键简码：单字母输入时把所有「未被点击提权」的简码候选固定到
        // 第一页末尾，保证 86/98 两套方案的字都可见；被用户点击调权过的那条
        // 已经处于点击层（优先级高于完全匹配），不再移动。
        var ordered = matched
        // DP 组合句：首屏最多保留 1 条（top1 整句），其余移到候选池末尾。
        // 组合句是拼接猜测，不能像词典真词一样占满首屏。
        if ordered.count > 1 {
            let page = max(1, configuration.pageSize)
            var kept: [Candidate] = []
            var deferred: [Candidate] = []
            var compositionsInFirstPage = 0
            for candidate in ordered {
                if CandidatePolicy.isComposition(candidate), kept.count < page {
                    compositionsInFirstPage += 1
                    if compositionsInFirstPage > 1 {
                        deferred.append(candidate)
                        continue
                    }
                }
                kept.append(candidate)
            }
            ordered = kept + deferred
        }
        if composition.count == 1, configuration.pageSize > 1 {
            let movable = ordered.filter {
                $0.metadata.source.hasPrefix("wubi.")
                    && selectionPolicy.selectionBoost(for: $0, input: composition) <= 0
            }
            if !movable.isEmpty {
                let ids = Set(movable.map(\.candidateID))
                ordered.removeAll { ids.contains($0.candidateID) }
                // 最多占两格；小页面（page_size ≤ 3）只保留一条，避免把正常候选挤光。
                let reserved = max(1, min(2, configuration.pageSize - 2))
                let visible = Array(movable.prefix(reserved))
                let index = max(0, min(ordered.count, configuration.pageSize - visible.count))
                ordered.insert(contentsOf: visible, at: index)
            }
        }
        // 回退链（含原样前缀位）不参与 maxCandidates 截断：长串组词要靠翻页
        // 翻到「阅粒 / 阅 / 原样前缀」这些层，截掉就等于功能失效。
        // top1 组合句始终保留，避免被回退链和 maxCandidates 一起挤掉。
        let topComposition = ordered.first(where: { CandidatePolicy.isComposition($0) })
        var normalCount = 0
        var filtered = ordered.filter { candidate in
            if candidate.metadata.tags.contains("prefix-backoff") { return true }
            if candidate.candidateID == topComposition?.candidateID { return true }
            normalCount += 1
            return normalCount <= configuration.maxCandidates
        }
        // 模糊音纠错排在扩展词之前，但长串回退链仍可能把它挤出窗口：
        // 在最后一个可翻页席位保留一条，保证「可召回」。
        if let fuzzy = ordered.first(where: { CandidatePolicy.isFuzzy($0) }),
           !filtered.contains(where: { $0.candidateID == fuzzy.candidateID }) {
            if filtered.count >= configuration.maxCandidates, !filtered.isEmpty {
                filtered[filtered.count - 1] = fuzzy
            } else {
                filtered.append(fuzzy)
            }
        }
        // 纠错可能因回退链候选过多落到第二页；把它固定在第一页最后一格，
        // 既保持最低优先级，又保证用户不需要翻页才能看到纠错结果。
        if let position = filtered.firstIndex(where: { CandidatePolicy.isFuzzy($0) }),
           position >= max(1, configuration.pageSize) {
            let fuzzy = filtered.remove(at: position)
            filtered.insert(fuzzy, at: min(max(1, configuration.pageSize) - 1, filtered.count))
        }
        // top1 组合句若被多字词/回退链挤出首屏，固定到第一页最后一格：
        // 保证「最多 1 条组合」同时「保留 top1 整句」。
        if let composition = topComposition,
           let position = filtered.firstIndex(where: { $0.candidateID == composition.candidateID }),
           position >= max(1, configuration.pageSize) {
            let candidate = filtered.remove(at: position)
            filtered.insert(candidate, at: min(max(1, configuration.pageSize) - 1, filtered.count))
        }
        allCandidates = filtered
        DurnInputLatencyTrace.mark("cand.filter")
        applyPage()
        DurnInputLatencyTrace.mark("cand.done")
        state = candidates.isEmpty ? .composing : .presenting

        // 兜底位（中英混输原样上屏 / 拼音原样位）不是真实召回结果，
        // 不能让「唯一精确缩写」的判定因为多了一条兜底候选而失效。
        let decisive = allCandidates.filter { !$0.metadata.tags.contains("raw-fallback") }
        if configuration.autoCommitExactShortcut,
           decisive.count == 1,
           let exact = decisive.first,
           exact.match.strategy == .abbreviation,
           exact.match.score >= 0.95 {
            state = .committing
            return finishCommit(
                exact.content.primary,
                reading: exact.content.secondary ?? exact.match.matchedTerms.first)
        }
        if configuration.autoExpandOnExact,
           allCandidates.contains(where: { $0.match.strategy == .abbreviation && $0.match.score >= 0.95 }) {
            state = .expanded
        }
        return nil
    }

    private func applyPage(resetSelection: Bool = true) {
        let size = max(1, configuration.pageSize)
        let pages = max(1, (allCandidates.count + size - 1) / size)
        pageIndex = min(max(pageIndex, 0), pages - 1)
        let start = pageIndex * size
        let end = min(start + size, allCandidates.count)
        candidates = start < end ? Array(allCandidates[start..<end]) : []
        let visible = Set(candidates.filter { CandidatePolicy.isContextPrediction($0) }
            .map(\.candidateID))
        for candidate in candidates
        where CandidatePolicy.isContextPrediction(candidate)
            && !visiblePredictionIDs.contains(candidate.candidateID) {
            if candidate.metadata.source == "durn.predict.english" {
                contextPrediction.recordEnglishPredictionShown(word: candidate.content.primary)
            } else {
                contextPrediction.recordPredictionShown(word: candidate.content.primary)
            }
        }
        visiblePredictionIDs = visible
        if resetSelection { selectedIndex = 0 }
        refreshRelated()
        DurnInputLatencyTrace.mark("page.related")
    }

    /// 同一次组合内，逐键回退链会反复查询已经算过的前缀与首音节。
    /// 缓存键包含引擎、输入、limit 和模式；组合提交或重置时清空，
    /// 因此不会跨上屏复用学习前的排序，也不会改变候选内容。
    private var engineQueryCache: [String: [Candidate]] = [:]

    private func cachedEngineCandidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        // 显式音节边界必须进缓存键：xi'an 与 xian 是同一个扁平串、不同召回语义。
        let key = "\(currentEngine.identifier)|\(request.mode.rawValue)|\(request.input)"
            + "|\(request.syllableBoundaries.map(String.init).joined(separator: ","))|\(limit)"
        if let cached = engineQueryCache[key] { return cached }
        let hits = currentEngine.candidates(for: request, limit: limit)
        if engineQueryCache.count >= 128 {
            engineQueryCache.removeAll(keepingCapacity: true)
        }
        engineQueryCache[key] = hits
        return hits
    }

    /// 同一次组合内，回退链与首音节池会反复查询相同前缀的 Provider。
    /// 现在优先读缓存；未命中用同组最长前缀先顶上并异步刷新，避免每个按键同步查 SQLite。
    private let providerCache = DurnProviderResultCache()
    private let providerRefreshLock = NSLock()
    private var providerRefreshInFlight: Set<String> = []
    /// 部分上屏 / 配置变化后旧异步结果必须作废，不能把上一轮候选写回缓存。
    private var providerCacheGeneration = 0

    private func providerGroup(limit: Int, contextWords: [String] = []) -> String {
        let providers = configuration.enabledProviderIDs?
            .sorted().joined(separator: ",") ?? "*"
        let base = "\(configuration.mode.rawValue)|\(limit)|\(providers)"
        guard configuration.predictiveKnowledgeContextScoringEnabled else { return base }
        return base + "|context=" + contextWords.suffix(2).joined(separator: "\u{1F}")
    }

    /// 带缓存的 Provider 召回；只在一次组合周期内复用，不跨上屏。
    private func cachedProviderCandidates(_ request: MatchRequest, limit: Int) -> [Candidate] {
        let group = providerGroup(limit: limit, contextWords: request.contextWords)
        if let cached = providerCache.cached(group: group, input: request.input) {
            return cached
        }
        if let stale = providerCache.staleExact(group: group, input: request.input) {
            // 同一前缀的旧结果过期：先返回旧候选保持流畅，后台用当前数据刷新。
            scheduleProviderRefresh(request, limit: limit, group: group)
            return stale
        }
        // 冷缓存必须同步召回一次，否则首次输入会丢候选（AI 语料 / 个人词库会像丢功能）。
        // 命中缓存或已有同前缀旧结果后，后续查询全部走「缓存 + 异步刷新」。
        let hits = candidateManager.query(
            request, limit: limit,
            allowedProviders: configuration.enabledProviderIDs
        ).candidates
        providerCache.store(hits, group: group, input: request.input)
        return hits
    }

    private func scheduleProviderRefresh(_ request: MatchRequest,
                                         limit: Int,
                                         group: String) {
        let key = group + "|" + request.input
        providerRefreshLock.lock()
        let shouldStart = !providerRefreshInFlight.contains(key)
        if shouldStart { providerRefreshInFlight.insert(key) }
        providerRefreshLock.unlock()
        guard shouldStart else { return }
        let manager = candidateManager
        let allowed = configuration.enabledProviderIDs
        let cache = providerCache
        let input = request.input
        let generation = providerCacheGeneration
        Task.detached(priority: .utility) { [weak self] in
            let hits = manager.query(request, limit: limit,
                                     allowedProviders: allowed).candidates
            guard let self else { return }
            guard self.providerRefreshIsCurrent(generation) else { return }
            cache.store(hits, group: group, input: input)
            self.finishProviderRefresh(key)
        }
    }

    private func providerRefreshIsCurrent(_ generation: Int) -> Bool {
        providerRefreshLock.lock()
        defer { providerRefreshLock.unlock() }
        return generation == providerCacheGeneration
    }

    private func invalidateProviderCache() {
        providerCache.clear()
        providerRefreshLock.lock()
        providerCacheGeneration &+= 1
        providerRefreshInFlight.removeAll()
        providerRefreshLock.unlock()
    }

    private func finishProviderRefresh(_ key: String) {
        providerRefreshLock.lock()
        providerRefreshInFlight.remove(key)
        providerRefreshLock.unlock()
    }

    private func resetComposition() {
        composition = ""
        rawComposition = ""
        lastDirectASCII = false
        pendingPagingAlias = nil
        pendingPagingAliasFlipped = false
        syllableBreaks.removeAll()
        engineQueryCache.removeAll(keepingCapacity: true)
        // 跨组合保留 Provider 缓存（键含输入，不会串词），只清理过期项。
        providerCache.prune()
        candidates = []
        allCandidates = []
        selectedIndex = 0
        pageIndex = 0
        currentRequestID = nil
        latestQuery = nil
        focus = .list
        relatedCandidates = []
        relatedSelectedIndex = 0
        // 一轮输入结束：第二列英文翻译与第三列 AI 提示词都不能残留到下一轮。
        englishTranslations = []
        englishSelectedIndex = -1
        aiPrompts = []
        aiPromptSelectedIndex = 0
        aiPromptScrollLine = 0
        userExplicitlySelected = false
        selectionMovedWithoutCommit = false
        visitedCandidateRanks.removeAll()
        compositionEdited = false
        // 组合被重置（上屏 / 切换上下文 / 外部重置）时丢弃未落账的预览单击，
        // 避免下一轮输入把上一个组合的单击记到新组合上。
        pendingPreviewSelect = nil
        keyTimestamps.removeAll()
        partialCommitHanzi = 0
        visiblePredictionIDs.removeAll()
        predictionModificationRecorded = false
    }

    private func output(handled: Bool, committedText: String? = nil) -> SessionOutput {
        let result = SessionOutput(
            handled: handled,
            state: state,
            mode: configuration.mode,
            // 面板 / marked text 展示真实大小写；查询与学习仍用 composition。
            // 显式隔音符按用户敲的位置还原成 `xi'an`，其余情况沿用原始串。
            composition: displayComposition,
            candidates: candidates,
            selectedIndex: selectedIndex,
            detail: state == .expanded ? selectedCandidate.map(detail(for:)) : nil,
            committedText: committedText,
            pageIndex: pageIndex,
            pageCount: pageCount,
            totalCandidateCount: allCandidates.count,
            focus: focus,
            relatedCandidates: relatedCandidates,
            relatedSelectedIndex: relatedSelectedIndex,
            englishTranslations: englishTranslations,
            englishSelectedIndex: englishSelectedIndex,
            correctionHint: currentCorrectionHint,
            bondedWord: currentBondedWord,
            bannedCandidate: lastBannedCandidate,
            aiPrompts: aiPrompts,
            aiPromptSelectedIndex: aiPromptSelectedIndex,
            aiPromptScrollLine: aiPromptScrollLine,
            literalLockActive: isLiteralLockActive
        )
        lastBannedCandidate = nil
        return result
    }

    /// 引擎候选没有登记在 CandidateManager 中，展开时回退为候选自身携带的详情。
    private func detail(for candidate: Candidate) -> CandidateDetail {
        candidateManager.expand(candidateID: candidate.candidateID)
            ?? CandidateDetail(candidate: candidate, availableActions: candidate.actions)
    }
}

/// Provider 召回缓存：按键热路径优先读缓存；未命中时用「同一组合的较短前缀」
/// 结果先顶上，并异步刷新当前前缀，避免每次按键同步查 SQLite。
/// 线程安全：缓存只存值类型数组，读写都在锁内。
public final class DurnProviderResultCache {
    private struct Entry {
        let hits: [Candidate]
        let storedAt: Date
    }

    private var groups: [String: [String: Entry]] = [:]
    private let lock = NSLock()
    private let ttl: TimeInterval
    private let maxEntries: Int

    public init(ttl: TimeInterval = 20, maxEntries: Int = 512) {
        self.ttl = ttl
        self.maxEntries = maxEntries
    }

    public func cached(group: String, input: String) -> [Candidate]? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = groups[group]?[input], isFresh(entry) else { return nil }
        return entry.hits
    }

    /// 同一输入键的过期旧结果；用于 stale-while-revalidate：先返回，再异步刷新。
    public func staleExact(group: String, input: String) -> [Candidate]? {
        lock.lock(); defer { lock.unlock() }
        return groups[group]?[input]?.hits
    }

    public func store(_ hits: [Candidate], group: String, input: String) {
        lock.lock(); defer { lock.unlock() }
        var entries = groups[group] ?? [:]
        entries[input] = Entry(hits: hits, storedAt: Date())
        groups[group] = entries
        let total = groups.values.reduce(0) { $0 + $1.count }
        guard total > maxEntries else { return }
        let oldest = groups.flatMap { group, entries in
            entries.map { (group, $0.key, $0.value.storedAt) }
        }.sorted { $0.2 < $1.2 }
        for item in oldest.prefix(total - maxEntries) {
            groups[item.0]?.removeValue(forKey: item.1)
        }
    }

    public func prune() {
        lock.lock(); defer { lock.unlock() }
        let snapshot = groups
        groups.removeAll(keepingCapacity: true)
        for (group, entries) in snapshot {
            let fresh = entries.filter { isFresh($0.value) }
            if !fresh.isEmpty { groups[group] = fresh }
        }
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        groups.removeAll(keepingCapacity: true)
    }

    private func isFresh(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.storedAt) <= ttl
    }
}
