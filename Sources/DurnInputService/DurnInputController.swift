import AppKit
import InputMethodKit
import Carbon.HIToolbox
import DurnCore
import DurnEngines
import DurnPlugins
import DurnProtocol
import DurnRuntime
import DurnSession
import DurnStorage

/// 设置里关闭某个引擎时使用的空实现，保证主链路不依赖可选类型分支。
private final class DisabledEngine: InputEngine {
    let identifier = "disabled"
    var isAvailable: Bool { false }
    var statusMessage: String { "已在偏好设置中关闭" }
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] { [] }
}

/// 第二列英文翻译的异步状态见 DurnEnglishTranslation.swift：
/// 面板只读同一份状态，系统翻译优先、AI 仅补充，且每一级都有硬超时。

/// 中英切换按键的真实判定结果。控制器路由与单测共用这一份，
/// 避免「设置项文案」与「实际 modifierFlags / keyCode 匹配」各说一套。
public enum DurnModeSwitchTrigger: String, Equatable {
    case optionSpace
    case controlSpace
}

/// InputMethodKit 控制器。
/// 所有输入语义来自 InputSession，候选面板只负责渲染，保证与 Replay 重放共用同一链路。
/// 设置、数据层与右侧英文扩展在这里接线，UI 不自行保存状态。
@objc(DurnInputController)
public final class DurnInputController: IMKInputController {
    private let settingsStore = DurnSettingsStore()
    private let pluginRegistry = DurnPluginRegistry()
    private var settings: DurnSettings
    private var session: InputSession
    private var nativeEngine: DurnNativeEngine?
    private var runtime: DurnRuntime?
    private var glossary: EnglishGlossary
    /// 自定义词表（路径 + mtime + size）令牌：未变化时设置热重载不重复解析 / 合并。
    private var glossaryToken: String = ""
    private let panel = CandidatePanel()
    private let dispatcher = ActionDispatcher()
    /// 当前宿主可信插入点。瞬时取不到时沿用上一次可信位置，避免面板跳回固定锚点。
    private var caretAnchor = DurnCaretAnchorState()
    /// 只在插入点查询结果发生切换时写一条本地日志，避免每次按键刷盘。
    private var lastCaretAnchorOutcome: DurnCaretAnchorState.Update?
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    /// 前台 App 切换观察者注册在 NSWorkspace 通知中心，必须按同一个中心注销。
    private var workspaceObservers: [NSObjectProtocol] = []
    /// 当前输入上下文是否处于激活态。异步回填（AI 第三列）只能在这里为 true 时重画面板。
    private var isInputContextActive = false
    /// 进程内所有控制器：IMK 按输入上下文实例化，Electron / WebView 又常漏发
    /// deactivateServer。只有全局视角才能判断「未上屏的组合串属于谁」并收起孤儿候选窗。
    private struct WeakController { weak var value: DurnInputController? }
    private static var liveControllers: [WeakController] = []
    /// 最近一次激活的输入上下文。用弱引用保存，宿主销毁上下文时不延长它的生命周期。
    private weak var lastClientObject: AnyObject?
    private var lastClientID: String?
    private var lastHostBundle: String?
    /// 最近一次组合串变化的时间：多个控制器都持有组合串时，接管最新鲜的那一轮。
    private var lastCompositionAt: CFAbsoluteTime = 0
    /// 会话上屏回调的基础层（AI 命中学习）。接管会话时要连同控制器层一起重新绑定，
    /// 避免把旧控制器的回调带进新上下文或重复计数。
    private var commitHandlerBase: ((Candidate) -> Void)?
    private var lastFlags: NSEvent.ModifierFlags = []
    /// Shift+字母 / Shift+Command 等组合不算「左 Shift 轻点」，不参与字面锁手势。
    private var shiftChordUsed = false
    /// 密码输入保护：终端 TTY 提示 / 辅助功能密码框识别到后，本轮按键全部放行。
    private var passwordPassthrough = false
    private var lastPasswordProbe: TimeInterval = 0
    /// CLI 英文直通：已知终端 / 集成终端里，英文态按键原样交给宿主，不组词。
    /// 与密码放行分开记状态：密码是「整轮粘住直到回车」，CLI 是逐键判定、切中文立即失效。
    private var cliPassthroughActive = false
    private var lastCLIAXProbe: TimeInterval = 0
    private var cachedAXLooksLikeTerminal = false
    /// K-037：Caps Lock 是电平开关，单独记状态才能同时识别开→关与关→开两个边沿，
    /// 并避免系统重复投递同一状态的 flagsChanged 造成误切。
    private var lastCapsLockState: DurnCapsLockFlagState = .idle
    /// 组合串起点前一个字符是否是 ASCII 标识符延续。只在组合串为空时探测一次，
    /// 组合期间沿用，用于判断 `-` / `=` 该翻页还是该字面。
    private var compositionPrecededByIdentifier = false
    /// 字面锁状态镜像：只在状态切换时更新提示窗与空闲计时器。
    private var lastLiteralLockActive = false
    private var literalLockIdleTimer: DispatchWorkItem?
    private var lastSavedSelectionPolicy: SelectionRankingPolicy?
    private var lastSavedContinuousModel: ContinuousInputModel?
    /// 上下文预测模型快照：内容变化才落盘，避免每个键都 encode。
    private var lastSavedContextPredictionModel: ContextPredictionModel?
    /// 新词注入队列：注入个人词条会让内核索引标脏，下一次查询要重建全部索引
    /// （本机实测约 200ms）。必须把注入 + 重建一起挪到空闲期，不能压在下一次按键前。
    private var pendingBondInjections: [BondInjection] = []
    private var bondInjectionFlush: DispatchWorkItem?
    /// 隐式负反馈：上屏后短时间删除 / 改选的检测状态机。
    private var correctionTracker = ImplicitCorrectionTracker()
    /// 偏好文件变更令牌的兜底轮询：通知被系统丢掉、或用户直接改 settings.json 时仍能生效。
    private var settingsToken: String = ""
    /// 第三列 AI 优化的真实状态；请求在后台进行，结果回来才重画面板。
    private var aiOptimizationState: DurnAIOptimizationState = .idle
    /// 当前请求的键（选中词 | 同音短语）。键不变就不重复请求。
    private var aiRequestKey: String?
    private var aiTask: Task<Void, Never>?
    private var aiCache: [String: DurnAIOptimizationState] = [:]
    /// AI 辅助提示词的请求键与任务：上下文或输入变化才重新生成。
    private var aiPromptKey: String?
    private var aiPromptTask: Task<Void, Never>?
    /// 最近一次渲染出去的会话输出，AI 结果回填时据此重画同一个面板。
    private var lastShownOutput: SessionOutput?
    /// 第二列下半部分：英文翻译（固定编号 4 起）。只在解释扩展列开启时请求。
    private var englishTranslationState: DurnEnglishTranslationState = .idle
    private var englishTranslationTask: Task<Void, Never>?
    private var englishTranslationKey: String?
    private var englishTranslationSource: DurnEnglishTranslationSource = .none
    private var englishTranslationCache: [String: DurnEnglishTranslationResult] = [:]

    public override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        let initStart = CFAbsoluteTimeGetCurrent()
        let store = DurnSettingsStore()
        let loaded = store.load()
        let runtimeStart = CFAbsoluteTimeGetCurrent()
        let runtime = DurnRuntime.shared
        // 插件运行时状态中心必须尽早实例化，才能监听插件禁用并真正停止运行时。
        _ = DurnPluginRuntimeCenter.shared
        let runtimeMs = (CFAbsoluteTimeGetCurrent() - runtimeStart) * 1000
        let glossary = DurnInputController.makeGlossary(store: store, settings: loaded)

        let sessionStart = CFAbsoluteTimeGetCurrent()
        let built = DurnInputController.makeSession(settings: loaded, runtime: runtime, plugins: pluginRegistry)
        let sessionMs = (CFAbsoluteTimeGetCurrent() - sessionStart) * 1000
        self.settings = loaded
        self.runtime = runtime
        self.glossary = glossary
        self.glossaryToken = DurnInputController.glossaryChangeToken(store: store, settings: loaded)
        self.session = built.session
        self.nativeEngine = built.native
        self.settingsToken = settingsStore.changeToken()
        super.init(server: server, delegate: delegate, client: inputClient)
        // 个人词频学习挂在会话的唯一上屏出口：空格/数字/回车、面板点击与详情动作
        // 都经 commit(_:signal:) 触发，避免只有鼠标路径被计数。
        commitHandlerBase = session.onCandidateCommitted
        bindCommitHandler()
        Self.register(self)
        wirePanel()
        wireNotifications()
        let totalMs = (CFAbsoluteTimeGetCurrent() - initStart) * 1000
        FileHandle.standardError.write(
            "[durn-startup] controller init runtime=\(Int(runtimeMs))ms session=\(Int(sessionMs))ms total=\(Int(totalMs))ms\n".data(using: .utf8) ?? Data()
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 诊断专用：候选窗当前是否可见（不参与生产逻辑）。
    public var isPanelVisibleForDiagnostics: Bool { panel.isVisible }

    /// 诊断 / 回放注入点：`IMKInputController.init(server:delegate:client:)` 只接受
    /// IMKServer 真实创建的 client 代理对象，无窗口回放无法在 init 里传替身
    /// （会抛 "unexpected client proxy"）。这里让控制器在回放时返回同一个替身，
    /// 生产路径始终返回 IMK 提供的真实 client，行为不变。
    public var replayClientOverride: (any IMKTextInput & NSObjectProtocol)?

    public override func client() -> (any IMKTextInput & NSObjectProtocol)! {
        if let replayClientOverride { return replayClientOverride }
        return super.client()
    }

    /// 诊断专用：当前未上屏的组合串（不参与生产逻辑）。
    public var compositionForDiagnostics: String { session.composition }

    /// 诊断专用：当前输入模式（中文 / 英文 / 五笔），用于回放断言模式切换。
    public var modeForDiagnostics: InputMode { session.configuration.mode }

    /// 诊断专用：当前候选列表（用于固定语料评测记录首选命中）。
    /// 只读快照，不参与任何生产逻辑。
    public var candidatesForDiagnostics: [Candidate] { session.candidates }

    /// 诊断专用：候选页数 / 当前页 / 翻页（固定语料评测要像人一样翻页找词）。
    public var candidatePageCountForDiagnostics: Int { session.pageCount }
    public var candidatePageIndexForDiagnostics: Int { session.pageIndex }

    @discardableResult
    public func changeCandidatePageForDiagnostics(by delta: Int) -> Int {
        guard delta != 0, let textClient = client() else { return session.pageIndex }
        let key = delta > 0 ? "nextpage" : "prevpage"
        for _ in 0..<abs(delta) {
            let before = session.pageIndex
            let output = session.handle(KeyInput(key: key))
            if output.handled { apply(output, to: textClient) }
            if session.pageIndex == before { break }
        }
        return session.pageIndex
    }

    deinit {
        Self.liveControllers.removeAll { $0.value == nil || $0.value === self }
        nativeEngine?.deactivate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    // MARK: - 组装

    private static func makeGlossary(store: DurnSettingsStore, settings: DurnSettings) -> EnglishGlossary {
        // 10MB 随包词表不能在控制器 init / 输入法切换时同步解析：后台排队预解析，
        // 第一次真正查词时若尚未完成才同步等待。
        EnglishGlossary.preload()
        // 英文前缀索引同样后台预构建：首次英文按键不再承担 21 万词条排序成本。
        EnglishEngine.preloadVocabulary(
            lexicon: EnglishGlossary.sharedEnglishLexicon,
            frequency: EnglishGlossary.sharedEnglishFrequency
        )
        let glossary = EnglishGlossary()
        if let custom = try? EnglishGlossary.loadCustom(from: store.customGlossaryURL(settings)) {
            glossary.merge(custom)
        }
        return glossary
    }

    private static func applyKnowledgeContextScoring(
        settings: DurnSettings,
        runtime: DurnRuntime?
    ) {
        let enabled = settings.predictiveKnowledgeEnabled
            && settings.predictiveKnowledgeContextScoringEnabled
        runtime?.knowledgeProvider.setContextScoringEnabled(
            enabled,
            entries: enabled ? runtime?.candidateKnowledge.currentEntries() ?? [] : [])
    }

    /// 组装会话。默认中文引擎是 Durn 自有 C++17 内核；Rime 仅作为可选兼容项。
    /// 返回原生引擎引用是为了在用户上屏时写回词频学习结果。
    private static func makeSession(
        settings: DurnSettings,
        runtime: DurnRuntime?,
        plugins: DurnPluginRegistry
    ) -> (session: InputSession, native: DurnNativeEngine?) {
        // 中文引擎由 Durn 自己调度：优先原生内核（共享句柄，避免每个客户端控制器
        // 重复加载词库），内核不可用时自动回落到内置极简全拼兜底。用户不再选择引擎。
        let fallback: InputEngine = PinyinEngine()
        let engineStart = CFAbsoluteTimeGetCurrent()
        let engine = DurnNativeEngine.shared
        let engineMs = (CFAbsoluteTimeGetCurrent() - engineStart) * 1000
        if engineMs > 50 {
            FileHandle.standardError.write(
                "[durn-startup] engine first-access=\(Int(engineMs))ms (cold load)\n".data(using: .utf8) ?? Data()
            )
        }
        engine.replaceUserEntries(
            personalDictionaryEntries(runtime: runtime, settings: settings) + personalFrequencyEntries()
        )
        // 注入个人词条会把内核静态索引标脏：重建被推迟到「下一个真实查询」，
        // 也就是用户的第一键（本机实测约 210ms，落在 cand.engine 段）。
        // 这里在会话组装期（切换输入法时，用户还没按键）跑一次最短查询把重建消化掉。
        let warmStart = CFAbsoluteTimeGetCurrent()
        engine.prewarmQueryIndex()
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000
        if warmMs > 50 {
            FileHandle.standardError.write(
                "[durn-startup] index prewarm=\(Int(warmMs))ms (after user entry injection)\n"
                    .data(using: .utf8) ?? Data()
            )
        }
        var native: DurnNativeEngine?
        let chinese: InputEngine
        if engine.isAvailable {
            native = engine
            chinese = engine
        } else {
            // 词库缺失等异常情况下仍保证中文可输入，不让用户卡在无候选状态。
            native = nil
            chinese = fallback
        }
        let english: InputEngine = settings.isProviderEnabled("english.offline")
            ? EnglishEngine(lexicon: EnglishGlossary.sharedEnglishLexicon,
                            frequency: EnglishGlossary.sharedEnglishFrequency,
                            canonical: EnglishGlossary.sharedEnglishCanonical) : DisabledEngine()
        var configuration = SessionConfiguration.applying(settings)
        // 只有真实 IMK 会话允许投递时序；是否实际落盘仍由采集脚本的本机 enabled 文件决定。
        configuration.contextTimelineCollectionEnabled = true
        // 插件开关真正参与召回：被关闭插件负责的 Provider 不进入候选池。
        configuration.enabledProviderIDs = plugins.enabledProviderIDs(from: settings)
        if !settings.predictiveKnowledgeEnabled {
            configuration.enabledProviderIDs?.remove("durn.knowledge")
        }
        // K-038：只有显式启用了「编程优化」才改变 @ / . / 命令空格的输入语义。
        configuration.textAssistEnabled = plugins.isEnabled("programmingAssist")
        // 「边写边译」：启用后由本机词表为中文候选追加英文候选。
        configuration.inlineTranslationEnabled = plugins.isEnabled("translation")
        let policy = SelectionRankingStore.load()
        // ② C++ 全局词频只是弱先验，缩放由条件化选词策略统一下发；禁用时置 0。
        native?.setLearnScale(policy.parameters.globalLearnEnabled ? policy.parameters.globalLearnScale : 0)
        let session = InputSession(
            configuration: configuration,
            chineseEngine: chinese,
            englishEngine: english,
            candidateManager: runtime?.candidateManager ?? CandidateManager(),
            selectionPolicy: policy,
            continuousInput: ContinuousInputStore.load(),
            contextPrediction: ContextPredictionStore.load()
        )
        // AI 候选上屏即记命中（hit_count+1）：走会话单一上屏出口，键盘选词与面板点击都覆盖。
        // reading 用候选自带的存储读音并小写，与 provider 查询口径一致；下次在 extended 层内有界上浮。
        // 写库放到后台队列：避免 SQLite busy_timeout(3s) 在极端并发下卡住 IMK 主线程的上屏；
        // DurnDatabase 内部有递归锁且 FULLMUTEX，跨线程写入安全。
        session.onCandidateCommitted = { candidate in
            guard let reading = candidate.content.secondary?.lowercased() else { return }
            let word = candidate.content.primary
            switch candidate.metadata.source {
            case "ai.corpus":
                DispatchQueue.global(qos: .utility).async {
                    runtime?.aiCorpus.recordHit(reading: reading, word: word)
                }
            case "durn.knowledge":
                DispatchQueue.global(qos: .utility).async {
                    runtime?.candidateKnowledge.recordHit(reading: reading, text: word)
                }
            default:
                return
            }
        }
        applyKnowledgeContextScoring(settings: settings, runtime: runtime)
        return (session, native)
    }

    /// 把本地 SQLite 里的个人词库 / 自定义缩写交给共享原生引擎，
    /// 这样「用户自己定义的词」与内置词库走同一套切分、排序和上屏链路。
    private static func personalDictionaryEntries(
        runtime: DurnRuntime?,
        settings: DurnSettings
    ) -> [(word: String, reading: String, abbrev: String?, frequency: UInt32, type: Int32)] {
        guard settings.isProviderEnabled("dictionary.personal"),
              let runtime = runtime,
              let rows = try? runtime.dictionaryRepository.all(),
              !rows.isEmpty else { return [] }
        return rows.map { row in
            (row.word, row.reading, row.abbreviation,
             UInt32(max(1, min(row.frequency + 500, 100_000))), 1)
        }
    }

    /// 个性化调频词表：随包副本 + 用户本机表，运行期直接注入原生引擎。
    /// 编译期同一份 TSV 已被 durn-dictc 合并为 tier0 词条，两条路径结果一致；
    /// 这里保证用户改了本机表之后无需重新编译 DDB 也能立刻生效。
    private static func personalFrequencyEntries()
        -> [(word: String, reading: String, abbrev: String?, frequency: UInt32, type: Int32)] {
        PersonalFrequency.loadEntries().map { entry in
            (word: entry.word, reading: entry.reading, abbrev: entry.abbreviation,
             frequency: entry.frequency, type: entry.type)
        }
    }

    private func wirePanel() {
        // 单击只选中（右侧展开英文与详情），双击才上屏。
        panel.onSelect = { [weak self] index in self?.selectCandidate(at: index) }
        panel.onCommit = { [weak self] index in self?.commitCandidate(at: index) }
        panel.onPageChange = { [weak self] delta in self?.changePage(by: delta) }
        panel.onAction = { [weak self] action, index in self?.perform(action: action, at: index) }
        panel.onRelatedSelect = { [weak self] index in self?.selectRelated(at: index) }
        panel.onRelatedCommit = { [weak self] index in self?.commitRelated(at: index) }
        panel.onEnglishSelect = { [weak self] index in self?.selectEnglish(at: index) }
        panel.onEnglishCommit = { [weak self] index in self?.commitEnglish(at: index) }
        // 面板三处齿轮统一进入「智能与个性化」页：AI 助手提示词与边写边译 Prompt 都在这里。
        panel.onOpenSettings = {
            DurnSettingsWindowController.shared.show(tab: .candidates)
        }
    }

    private func wireNotifications() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: DurnSettingsStore.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadSettings()
        })
        // --settings 独立进程 / 偏好设置窗口改了偏好时，进程内通知到不了 IMK 进程。
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: DurnSettingsStore.distributedDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadSettings()
        })
        // 单独记录，关闭会话时必须在同一个中心里注销。
        distributedObservers.append(observers.removeLast())
        observers.append(center.addObserver(forName: DurnMenuActions.toggleModeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isInputContextActive else { return }
            self.switchToFreshMode(client: self.client(), source: "menu")
        })
        observers.append(center.addObserver(forName: DurnMenuActions.reloadDataNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadRuntime()
        })
        // 偏好设置可能运行在独立进程：个人词库 / 短语写盘后只有分布式通知能到这里。
        // 收到后重建会话，makeSession 会把新词条重新注入共享原生引擎。
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: DurnMenuActions.dataDidChangeDistributedNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadRuntime()
        })
        observers.append(center.addObserver(forName: DurnMenuActions.showAboutNotification, object: nil, queue: .main) { _ in
            DurnSettingsWindowController.shared.show(tab: .about)
        })
        // 录音笔「发送」：只把用户确认过的文本上屏到当前输入框，
        // 不执行 Prompt / Agent，也不发起网络请求。
        observers.append(center.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let text = note.userInfo?[DurnRecorderActions.textKey] as? String,
                  !text.isEmpty,
                  let textClient = self.client() else { return }
            textClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            DurnEventLog.record("recorder text inserted")
        })
        observers.append(center.addObserver(forName: AppearanceManager.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // 系统外观变化或用户切换主题时，已显示的候选面板必须重设 CGColor 快照。
            self?.panel.refreshTheme()
        })
        // 听写：快捷键 / 菜单 / 悬浮条按钮都只发同一个 toggle，真正行为在控制器里。
        observers.append(center.addObserver(forName: DurnVoiceInputActions.toggleNotification, object: nil, queue: .main) { [weak self] _ in
            self?.toggleVoiceMode()
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.exitNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelVoiceMode(notifyUser: true)
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.finishNotification, object: nil, queue: .main) { [weak self] _ in
            self?.requestVoiceFinish()
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.stateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshVoicePresentation()
        })
        // 实时转译 → 宿主 marked text；确认文本 → 一次 insertText。两条链路分开，
        // 保证「还没确认」和「已经上屏」永远不会互相覆盖。
        observers.append(center.addObserver(forName: DurnVoiceInputActions.previewNotification, object: nil, queue: .main) { [weak self] note in
            guard let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String else { return }
            self?.applyVoicePreview(text)
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.insertNotification, object: nil, queue: .main) { [weak self] note in
            guard let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String else { return }
            self?.insertVoiceText(text)
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.finishedNotification, object: nil, queue: .main) { [weak self] note in
            self?.presentVoiceResult(note)
        })
        panel.onVoiceFinish = { [weak self] in self?.requestVoiceFinish() }
        panel.onVoiceCancel = { [weak self] in self?.cancelVoiceMode(notifyUser: true) }
        // 宿主失焦兜底：IMK 的 deactivateServer 在 Electron / 部分 Web 宿主里并不可靠，
        // 只靠它收起面板会留下永远置顶的孤儿 composer。前台 App 一旦不是当前输入宿主，
        // 就直接硬收起——这正是用户要求的「激活位置不是输入容器时自动收起」。
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let hostBundle = self.client()?.bundleIdentifier() else { return }
            if app.bundleIdentifier != hostBundle {
                // 只在真有面板可见时留一条日志，避免每次切 App 都写盘。
                if self.panel.isVisible {
                    DurnEventLog.record("host app changed; composer dismissed")
                }
                self.dismissComposer()
                // 不在这里清空可信光标：用户可能马上切回同一宿主继续输入。
                // 真正换了应用时，下一次 update 会按 hostKey 自动丢弃旧光标。
            }
        })
        // 系统级输入源切换信号：部分宿主（Electron / WebView）不会准时回调
        // deactivateServer。用户一旦切到别的输入法，composer 必须立即收起，
        // 否则就会以 .popUpMenu 层级一直悬在屏幕上——用户看到的「输入法卡死」。
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self,
                  let current = DurnInputController.currentInputSourceID(),
                  current != Bundle.main.bundleIdentifier else { return }
            if self.panel.isVisible {
                DurnEventLog.record("input source switched; composer dismissed")
            }
            // 切到别的输入法 = 这段组合不再归属 Durn，必须连同宿主 marked text 一起收干净；
            // 不能只 reset session 把残影留在输入框里（下一个输入法的空格会插进残影）。
            self.releaseComposer()
            self.caretAnchor.reset()
            self.lastCaretAnchorOutcome = nil
        })
    }

    /// 当前系统输入源 ID。传统单模式输入法的输入源 ID 等于 bundle ID。
    private static func currentInputSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    // MARK: - 听写（⌃⌥V）

    private var voiceSession: DurnVoiceInputSession { .shared }
    /// 当前写进宿主的预览串，用来避免同一内容重复 setMarkedText 造成闪烁。
    private var voiceMarkedText = ""
    private var lastVoicePreviewAt = Date.distantPast
    /// 本次听写的失败原因在收尾时读一次；退出会话会把它清空。
    private var voiceFailureSnapshot: DurnVoiceFailure?
    /// 本次听写绑定的宿主身份：预览与上屏都必须回到当初开始听写的那个输入框，
    /// 绝不能在切字段 / 切应用后写到别的字段里。
    private var voiceClientIdentifier: String?
    private var voiceHostBundle: String?
    /// 开始听写时的输入框弱引用：宿主在听写期间重建 client 时仍能写回同一字段。
    private weak var voiceClientObject: AnyObject?
    /// 听写进行中被消费的按键：识别收尾后按原顺序补做，避免「停止后立刻打字」吞键。
    private var voiceDeferredEvents: [NSEvent] = []
    private var isReplayingVoiceEvents = false
    /// 本进程内当前拥有听写会话的控制器。IMK 按输入上下文实例化控制器，
    /// 通知是进程级广播：只有拥有者可以写预览 / 上屏 / 收尾，否则会重复上屏或写错字段。
    private static weak var voiceOwner: DurnInputController?

    /// 听写时普通候选窗要让位：真正显示的是贴着光标的悬浮条。
    /// AI 异步回填必须一起取消，否则结果回来会把已经隐藏的面板重新 show 出来。
    private func hidePanelUnlessVoice() {
        cancelAIOptimization()
        aiPromptTask?.cancel()
        aiPromptTask = nil
        aiPromptKey = nil
        session.clearAIPrompts()
        lastShownOutput = nil
        guard !voiceSession.isActive else { return }
        panel.hidePanel()
    }

    /// 硬收起：输入上下文失活 / 切换输入法 / 宿主 App 切走时唯一收口。
    /// 候选窗、听写悬浮条、AI 请求与「最近一次输出」全部作废，
    /// 保证任何异步路径都不能再把面板重新显示出来（旧实现的面板复活 bug）。
    private func dismissComposer(exitVoice: Bool = true) {
        cancelAIOptimization()
        aiPromptTask?.cancel()
        aiPromptTask = nil
        aiPromptKey = nil
        session.clearAIPrompts()
        lastShownOutput = nil
        if exitVoice, voiceSession.isActive { cancelVoiceMode(notifyUser: false, replayDeferred: false) }
        panel.hidePanel()
    }

    /// ⌃⌥V / 菜单「语音输入」：第一次按立刻开始听，正在听时再按 = 结束并上屏。
    private func toggleVoiceMode() {
        if voiceSession.isActive {
            requestVoiceFinish()
            return
        }
        // 没有活动输入上下文时没有可写入的光标；可见提示由菜单入口统一给出。
        guard isInputContextActive, let textClient = client() else {
            DurnEventLog.record("voice input skipped: no active input context")
            return
        }
        // 进入听写前把还没上屏的组合串按原样落定，避免它被 marked text 覆盖后消失。
        commitPendingComposition(to: textClient)
        voiceMarkedText = ""
        voiceFailureSnapshot = nil
        voiceDeferredEvents.removeAll()
        voiceClientIdentifier = textClient.uniqueClientIdentifierString()
        voiceHostBundle = textClient.bundleIdentifier()
        voiceClientObject = textClient
        Self.voiceOwner = self
        voiceSession.enter()
        voiceSession.startRecording()
        // 启动阶段可能同步失败（没有识别能力 / 没有麦克风权限），
        // 此时 finished 通知已经收口并给出提示，这里不再画悬浮条。
        guard voiceSession.isActive else { return }
        panel.showDictationHUD(voiceSession.hudState,
                               appearance: voicePanelAppearance(),
                               caretRect: caretAnchor.rect)
        DurnEventLog.record("voice dictation started")
    }

    private func requestVoiceFinish() {
        guard voiceSession.isActive else { return }
        // 先切到「正在变成文字」，让用户知道按键生效了，而不是等几秒没反应。
        panel.updateDictationHUD(voiceSession.hudState)
        Task { @MainActor [weak self] in
            await self?.voiceSession.finish()
        }
    }

    /// 取消听写：丢掉还没上屏的预览，已经上屏的文字保持不动。
    /// - Parameter replayDeferred: 取消后是否补做听写期间被消费的按键。
    ///   上下文已经切走时必须是 false：那些按键不属于新字段。
    private func cancelVoiceMode(notifyUser: Bool, replayDeferred: Bool = true) {
        guard voiceSession.isActive else { return }
        // 预览必须先还给宿主：很多宿主（Chromium / Electron）在输入上下文失活时
        // 会把 marked text 当普通文本提交，残影会变成真实文字留在输入框里。
        if let textClient = client() as? IMKTextInput { clearVoiceMarkedText(textClient) }
        panel.hideDictationHUD()
        voiceSession.exitVoiceMode()
        panel.hidePanel()
        voiceMarkedText = ""
        voiceFailureSnapshot = nil
        if Self.voiceOwner === self { Self.voiceOwner = nil }
        if replayDeferred {
            replayDeferredVoiceEvents()
        } else {
            voiceDeferredEvents.removeAll()
        }
        voiceClientIdentifier = nil
        voiceHostBundle = nil
        voiceClientObject = nil
        DurnEventLog.record("voice dictation cancelled")
        if notifyUser {
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: .info,
                title: DurnVoiceCopy.cancelledTitle,
                detail: DurnVoiceCopy.cancelledDetail,
                source: "voice-input"))
        }
    }

    /// 状态变化只刷新悬浮条；任何失败都在 finished 通知里统一收口。
    private func refreshVoicePresentation() {
        if let owner = Self.voiceOwner, owner !== self { return }
        guard voiceSession.isActive, panel.isDictationHUDActive else { return }
        let state = voiceSession.hudState
        // 上屏完成后的 idle 只差一步收起，不要把标题改回「正在听写」再闪一下。
        guard state.phase != .idle else { return }
        panel.updateDictationHUD(state)
    }

    /// 诊断 / 回放注入点：前台应用 bundle。生产始终读 `NSWorkspace`。
    public var frontmostBundleProvider: (() -> String?)?

    private var frontmostBundle: String? {
        frontmostBundleProvider?() ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    /// 当前宿主是否仍是「开始听写时的那个应用」。
    /// 不能拿 IMK 的 `uniqueClientIdentifierString` 做等值判断：Chromium / Electron
    /// 在焦点或 marked text 变化时会换一个字符串，等值判断会把正常上屏全部丢掉。
    /// 稳定判据只有「前台应用还是不是同一个」。
    private func voiceContextMatches(_ textClient: IMKTextInput) -> Bool {
        if let bundle = voiceHostBundle, !bundle.isEmpty,
           let front = frontmostBundle,
           !front.isEmpty, front != bundle {
            return false
        }
        if let identifier = voiceClientIdentifier, !identifier.isEmpty,
           let current = textClient.uniqueClientIdentifierString(),
           current != identifier {
            DurnEventLog.record("voice insert target identifier changed; same app, continue")
        }
        return true
    }

    /// 上屏目标：优先当前 client，宿主重建上下文时退回开始听写时捕获的输入框。
    private func voiceTargetClient() -> IMKTextInput? {
        (client() as? IMKTextInput) ?? (voiceClientObject as? IMKTextInput)
    }

    /// 诊断：听写预览（只在悬浮条里显示）。
    public var voicePreviewForDiagnostics: String { voiceSession.previewTextForDiagnostics }

    /// 预览：只更新悬浮条，**绝不写进宿主 marked text**。
    /// 宿主在焦点变化 / 点击悬浮条时会把 marked text 当成真实文本提交，
    /// 随后最终 insertText 再写一次，就是用户看到的「重复上屏」。
    private func applyVoicePreview(_ text: String) {
        _ = text
    }

    private func clearVoiceMarkedText(_ textClient: IMKTextInput) {
        guard !voiceMarkedText.isEmpty else { return }
        voiceMarkedText = ""
        textClient.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// 确认文本：清掉预览后在光标处插入一次（⌘Z 一步撤销，不会和后续识别互相覆盖）。
    private func insertVoiceText(_ text: String) {
        guard Self.voiceOwner === self else { return }
        guard !text.isEmpty else { return }
        guard let textClient = voiceTargetClient() else {
            // 没有可写入的输入框时把文字留在剪贴板，绝不静默丢内容。
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            _ = pasteboard.setString(text, forType: .string)
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: .warning,
                title: "没有可以直接写入的输入框",
                detail: "文字已复制到剪贴板（\(text.count) 个字）",
                source: "voice-input"))
            return
        }
        // 焦点已经换到别的应用：宁可不上屏，也绝不写错地方。
        // 识别文本已经存进录音笔，用户不会丢内容。
        guard voiceContextMatches(textClient) else {
            clearVoiceMarkedText(textClient)
            DurnEventLog.record("voice insert skipped: host app changed")
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: .warning,
                title: "这次听写没有写入新的应用",
                detail: "识别到的内容已保存在录音笔，可手动粘贴到需要的位置",
                source: "voice-input"))
            return
        }
        // 悬浮条 / 宿主重建可能让输入上下文短暂失活，但前台应用没变时仍写回同一个输入框，
        // 否则用户会遇到「明明在输入框里，语音结果什么都没进去」。
        if !isInputContextActive {
            DurnEventLog.record("voice insert while context inactive; writing to captured client")
        }
        clearVoiceMarkedText(textClient)
        textClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        DurnEventLog.record("voice dictation inserted")
    }

    /// 一次听写的统一收尾：收起悬浮条、退出会话、给出结果提示。
    private func presentVoiceResult(_ note: Notification) {
        // 通知是进程级广播：别的控制器（别的输入框）不能替拥有者收尾，
        // 否则会把用户刚开的新一轮听写直接关掉。拥有者已释放时允许收尾，避免悬浮条卡死。
        if let owner = Self.voiceOwner, owner !== self { return }
        let count = note.userInfo?[DurnVoiceInputActions.insertedCountKey] as? Int ?? 0
        let failure = voiceSession.failure ?? voiceFailureSnapshot
        voiceFailureSnapshot = failure
        panel.hideDictationHUD()
        if voiceSession.isActive { voiceSession.exitVoiceMode() }
        panel.hidePanel()
        voiceMarkedText = ""
        if Self.voiceOwner === self { Self.voiceOwner = nil }
        // 听写期间被消费的按键在语音文本之后按原顺序补做：语音先说、键盘后打。
        replayDeferredVoiceEvents()
        voiceClientIdentifier = nil
        voiceHostBundle = nil
        voiceClientObject = nil

        if count > 0 {
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: .success,
                title: DurnVoiceCopy.insertedTitle(count),
                detail: DurnVoiceCopy.insertedDetail,
                source: "voice-input"))
            return
        }
        guard let failure else { return }
        let discoveredInstall = failure.remedy == .copyInstallCommand
        let detail = discoveredInstall
            ? failure.detail + " · 安装命令已复制到剪贴板"
            : failure.detail
        let kind: DurnNotice.Kind = failure.title == DurnVoiceCopy.emptyResultTitle
            ? .info : .warning
        DurnNoticeCenter.shared.show(DurnNotice(
            kind: kind,
            title: failure.title,
            detail: detail,
            source: "voice-input"))
    }

    /// 听写期间按下的普通按键：不能吞、也不能插到还没上屏的语音前面。
    /// 收尾后按原顺序重新走一遍真实按键路由，中文候选 / 字面串 / 空格语义都不变。
    private func replayDeferredVoiceEvents() {
        guard !voiceDeferredEvents.isEmpty, !isReplayingVoiceEvents else { return }
        let pending = voiceDeferredEvents
        voiceDeferredEvents.removeAll()
        guard let textClient = voiceTargetClient(), voiceContextMatches(textClient) else {
            if !pending.isEmpty {
                DurnEventLog.record("voice deferred keys dropped: host app changed")
            }
            return
        }
        isReplayingVoiceEvents = true
        for event in pending {
            _ = handleImpl(event, client: textClient)
        }
        isReplayingVoiceEvents = false
        DurnEventLog.record("voice deferred keys replayed count=\(pending.count)")
    }

    /// 进入听写前把当前的组合串按屏幕上已有的字符落定，避免被 marked text 顶掉。
    /// 必须用 `rawComposition`（用户真实敲出的字符）：`composition` 是归一化读音，
    /// 会把 `fooBar` / `getUserID` 这类手打标识符写成全小写，违反「手打标识符原样保留」。
    private func commitPendingComposition(to textClient: IMKTextInput) {
        let pending = session.rawComposition.isEmpty ? session.composition : session.rawComposition
        guard !pending.isEmpty else { return }
        textClient.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        textClient.insertText(pending, replacementRange: NSRange(location: NSNotFound, length: 0))
        session.reset()
    }

    private func voicePanelAppearance() -> CandidatePanelAppearance {
        CandidatePanelAppearance.applying(
            settings, outputPageIndex: 0, outputPageCount: 1, total: 0)
    }

    private func reloadSettings() {
        // 一次 save 会同时投递进程内通知与跨进程通知；同一控制器会在同一轮收到两次。
        // 旧实现每次都重读磁盘并重建词表，实机日志出现过单秒 115 条
        // 「settings reloaded in session」的重复风暴。令牌没变就直接忽略。
        let token = settingsStore.changeToken()
        // P1-1：非激活的输入会话不能「吃掉」令牌。旧实现先写 settingsToken 再判激活，
        // 在 Finder 等无输入上下文场景改设置后，activateServer 看到 token 相同直接跳过，
        // 用户看到的就是「勾选变了但候选没变」。保留旧令牌，等激活时真正 apply。
        guard DurnSettingsTokenPolicy.shouldConsume(
            token: token, current: settingsToken, isInputContextActive: isInputContextActive) else { return }
        settingsToken = token
        applySettings(settingsStore.load(), hidePanel: true)
    }

    /// 偏好应用唯一入口：切换引擎必须重建会话，其余只需重算 SessionConfiguration。
    /// `session.apply` 会重新切片 `applyPage()`，所以 pageSize 改动当轮就能改变可见行数。
    private func applySettings(_ loaded: DurnSettings, hidePanel: Bool) {
        // 用户在偏好设置里主动改了锚点，就放弃自定义拖拽位置，回到新的默认锚点。
        if loaded.panelAnchor != settings.panelAnchor { DurnPanelPosition.shared.reset() }
        let previousEngine = settings.chineseEngine
        // 只有用户**显式改了**「默认输入模式 / 输出脚本」时才允许覆盖运行时中英状态；
        // 普通设置热重载（改字号、改每页数）绝不能把用户刚切的英文态打回中文。
        let previousRequestedMode = SessionConfiguration.applying(settings).mode
        settings = loaded
        let requestedMode = SessionConfiguration.applying(settings).mode
        if previousEngine != loaded.chineseEngine {
            rebuildSession()
        } else {
            var configuration = SessionConfiguration.applying(settings)
            configuration.contextTimelineCollectionEnabled = true
            configuration.enabledProviderIDs = pluginRegistry.enabledProviderIDs(from: settings)
            if !settings.predictiveKnowledgeEnabled {
                configuration.enabledProviderIDs?.remove("durn.knowledge")
            }
            configuration.textAssistEnabled = pluginRegistry.isEnabled("programmingAssist")
            configuration.inlineTranslationEnabled = pluginRegistry.isEnabled("translation")
            Self.applyKnowledgeContextScoring(settings: settings, runtime: runtime)
            session.apply(configuration)
            if requestedMode != previousRequestedMode {
                _ = session.switchToFreshMode(requestedMode,
                                              chineseOutputScript: settings.outputScript)
            }
        }
        let glossaryTokenNow = DurnInputController.glossaryChangeToken(
            store: settingsStore, settings: settings)
        if glossaryTokenNow != glossaryToken {
            glossary = DurnInputController.makeGlossary(store: settingsStore, settings: settings)
            glossaryToken = glossaryTokenNow
        }
        if hidePanel { hidePanelUnlessVoice() }
        DurnEventLog.record("settings reloaded in session")
    }

    /// 自定义词表文件的变更令牌（路径 + mtime + size）。
    /// 词表最大 10MB，普通设置热重载（字号 / 每页数）没必要重读合并；
    /// 只有用户真的改了词表或切换路径时才重建。
    private static func glossaryChangeToken(store: DurnSettingsStore, settings: DurnSettings) -> String {
        let url = store.customGlossaryURL(settings)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return "\(url.path)|\(modified)|\(size)"
    }

    /// 通知不可靠时的兜底：每次按键只做一次 stat，令牌变化才真正读盘 + 重载。
    private func syncSettingsIfNeeded() {
        let token = settingsStore.changeToken()
        // P1-1：与 reloadSettings 同一口径——非激活期不消费令牌。
        guard DurnSettingsTokenPolicy.shouldConsume(
            token: token, current: settingsToken, isInputContextActive: isInputContextActive) else { return }
        settingsToken = token
        // 组合中不清空输入，只重算配置；下一次按键会按新的 pageSize 重新渲染。
        applySettings(settingsStore.load(), hidePanel: session.composition.isEmpty)
    }

    /// Shift+Ctrl+. 的宽度选择写回 settings（与设置页 / 菜单同一个字段）。
    /// 不落盘时，换中文引擎重建会话或重启输入法会静默回到默认半角。
    private func persistPunctuationWidth(_ width: DurnPunctuationWidth) {
        var updated = settingsStore.load()
        guard updated.punctuationWidth != width else { return }
        updated.punctuationWidth = width
        guard settingsStore.save(updated) else { return }
        settingsToken = settingsStore.changeToken()
        applySettings(updated, hidePanel: false)
        DurnEventLog.record("punctuation width persisted -> \(width.rawValue)")
    }

    private func rebuildSession() {
        // 重建只是刷新引擎与词库，用户当前的中英状态属于运行时状态，必须延续。
        let runtimeMode = session.configuration.mode
        nativeEngine?.deactivate()
        let built = DurnInputController.makeSession(settings: settings, runtime: runtime, plugins: pluginRegistry)
        session = built.session
        nativeEngine = built.native
        // 重建会话必须重新包上控制器层上屏回调，否则个人词频学习会随设置热重载丢失。
        commitHandlerBase = session.onCandidateCommitted
        bindCommitHandler()
        if runtimeMode != session.configuration.mode {
            _ = session.switchToFreshMode(runtimeMode, chineseOutputScript: settings.outputScript)
        }
        hidePanelUnlessVoice()
    }

    private func reloadRuntime() {
        runtime = DurnRuntime.reloadShared()
        rebuildSession()
    }

    // MARK: - 菜单栏

    /// IMKServer 会把这里返回的菜单挂到系统输入法菜单下。
    /// 不实现时 macOS 只弹出空菜单，视觉上就是一块没有内容的空白面板。
    public override func menu() -> NSMenu! {
        // 每次弹出都从磁盘真源重读：不能用 init 时的旧快照，否则
        // 「菜单里选了 7 个」之后勾选还停在 5。
        // P1-1：这里只刷新菜单展示用的 settings，绝不顺手消费 changeToken；
        // 菜单弹出不是设置生效，token 必须留给 activateServer / syncSettingsIfNeeded。
        settings = settingsStore.load()
        // 点菜单属于「用户主动离开当前输入流程」：字面锁在这里直接解除，
        // 避免用户以为已经回到中文、下次打字却仍是字面直通。
        if session.isLiteralLockActive { _ = session.exitLiteralLock() }
        lastLiteralLockActive = false
        literalLockIdleTimer?.cancel()
        literalLockIdleTimer = nil
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        // 系统输入法菜单由 TextInputMenuAgent 跨进程托管，只可靠回投一级项；
        // 因此交给系统的菜单必须保持单层，一级项就是偏好设置的正式页面导航入口。
        // 点击「智能与个性化 / 插件 / 数据 / 关于」时直接打开偏好设置窗口并定位到
        // 对应 tab，不弹任何游离的自有菜单，也不依赖系统宿主回投二级子菜单。
        // 「语音输入」是这一层唯一的直达动作：它必须与快捷键同源，又不能放进
        // 「插件」的二级子菜单，因此作为紧邻「插件」的一级项出现。
        DurnMenuActions.shared.noteMenuOwner(self)
        let menu = DurnMenuActions.makeMenu(
            settings: settings, version: version, target: self, scope: .systemInput)
        // 锚定菜单动作扩展所在的目标文件：静态链接形态下仅靠 selector 字符串引用不到它，
        // 整份 ObjC 方法元数据会被 dead-strip，系统投递的点击就找不到原生 action。
        _ = Self.menuActionsLinked
        // 层级只在构建现场按真实菜单树记录；系统投递回来的 NSMenuItem 可能已脱离
        // 菜单树，不能再靠 tag 推断层级，也不能为了日志修改菜单项状态。
        let info = DurnBuildInfo.current
        let actionItems = menu.items.filter {
            !$0.isSeparatorItem && $0.isEnabled && $0.action != nil
        }.count
        DurnEventLog.record(
            "menu build controller=\(String(describing: ObjectIdentifier(self))) "
            + "version=\(info.version) build=\(info.buildNumber) commit=\(info.gitCommit) "
            + "rootItems=\(menu.items.count) actionItems=\(actionItems)")
        func logMenu(_ current: NSMenu, level: Int) {
            for (index, item) in current.items.enumerated() where !item.isSeparatorItem {
                let action = item.action.map(NSStringFromSelector) ?? "nil"
                let target = item.target.map { String(describing: type(of: $0)) } ?? "nil"
                DurnEventLog.record(
                    "menu build item level=\(level) index=\(index) title=\"\(item.title)\" "
                    + "action=\(action) target=\(target) enabled=\(item.isEnabled) "
                    + "submenu=\(item.submenu != nil)")
                if let submenu = item.submenu {
                    logMenu(submenu, level: level + 1)
                }
            }
        }
        logMenu(menu, level: 1)
        return menu
    }

    /// `retargetActionableItems` 把消息引到控制器后，控制器本身并不实现这些动作；
    /// 这里统一转发给唯一真源，并把**原始 NSMenuItem**（含 representedObject）
    /// 原样传下去，payload 解析与直接点菜单完全一致。
    public override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let aSelector, DurnMenuActions.shared.responds(to: aSelector) {
            // 真实一级点击走 target/action 时不会经过 doCommand；这条日志是
            // 「动作已找到并交给 DurnMenuActions」的证据，与 IMK 路由日志互补。
            DurnEventLog.record(
                "menu dispatch target-action selector=\(NSStringFromSelector(aSelector)) "
                + "target=DurnInputController receiver=DurnMenuActions")
            return DurnMenuActions.shared
        }
        return super.forwardingTarget(for: aSelector)
    }

    /// IMKInputController 头文件明确要求「输入法自己为每个菜单项提供 action」，
    /// 系统在投递前会先 `respondsToSelector:` 判断控制器是否实现；而
    /// `respondsToSelector:` **不会**查询 forwardingTarget。不在这里声明，
    /// 系统就认为没人响应，点击被静默丢弃——这正是实机日志里只有
    /// `(InputMethodKit) Menu`、没有任何动作记录的根因。
    /// 声明后系统才会把点击交给本控制器，再由 forwardingTarget 送到动作真源。
    public override func responds(to aSelector: Selector!) -> Bool {
        if let aSelector, DurnMenuActions.shared.responds(to: aSelector) {
            return true
        }
        return super.responds(to: aSelector)
    }

    /// IMK 菜单点击的真实入口（Apple: `doCommandBySelector:commandDictionary:`）。
    /// 系统不会直接给 NSMenuItem.target 发消息，而是把点击转成 selector + 命令字典；
    /// 父类默认实现只在 self 上找 selector，Durn 的动作真源却是
    /// `DurnMenuActions.shared`。不在这里转发，实机点任何菜单项都静默失效，
    /// 而诊断里的 sendAction 会误报全绿。
    public override func doCommand(by selector: Selector!, command infoDictionary: [AnyHashable : Any]!) {
        let item = infoDictionary?[kIMKCommandMenuItemName] as? NSMenuItem
        DurnEventLog.record(
            "menu dispatch doCommand-enter "
            + DurnMenuEventContext.describe(item: item, selector: selector, route: "imk-doCommand"))
        if DurnIMKMenuCommandRouter.handle(selector, info: infoDictionary) { return }
        DurnEventLog.record(
            "menu dispatch doCommand-unhandled "
            + DurnMenuEventContext.describe(item: item, selector: selector, route: "imk-doCommand-unhandled"))
        super.doCommand(by: selector, command: infoDictionary)
    }

    // MARK: - Lifecycle

    public override func activateServer(_ sender: Any!) {
        // 输入源切换（Option+空格 / 菜单）会高频 activate/deactivate。
        // 旧实现每次激活都重读 settings.json、重算 configuration、stat 词表，
        // 造成切换顿挫；令牌没变时只重置输入状态，不再做无谓重建。
        isInputContextActive = true
        // 新输入上下文开始 = 上一轮听写的宿主身份已经失效。
        // 即使宿主漏发 deactivateServer（Electron / WebView 常见），
        // 这里也要取消旧听写：迟到的识别结果只会在原字段被清掉，绝不再写。
        if voiceSession.isActive, let owner = Self.voiceOwner, owner !== self {
            owner.cancelVoiceMode(notifyUser: false, replayDeferred: false)
        }
        let token = settingsStore.changeToken()
        if token != settingsToken {
            settingsToken = token
            applySettings(settingsStore.load(), hidePanel: false)
        }
        let textClient = sender as? IMKTextInput
        // 激活不等于「从空开始」：同一宿主重新聚焦 / 宿主重建输入上下文时，
        // 组合串和 marked text 可能都还在。能接续就接续，接不了才收干净重来。
        let restored = prepareActivation(client: textClient)
        resetAIState()
        passwordPassthrough = false
        cliPassthroughActive = false
        // 切换宿主时不能沿用上一个应用的光标；同一宿主重新聚焦则保留上一次可信位置，
        // 等第一次按键拿到新矩形后自然覆盖。
        caretAnchor.beginContext(hostKey: caretHostKey(for: textClient))
        lastCaretAnchorOutcome = nil
        // Durn 激活时 Caps Lock 可能已经是亮的；把它作为电平基线记下来，
        // 否则系统紧接着投递的一次 flagsChanged 会被误判成「刚按下」而切错模式。
        let currentFlags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        lastFlags = currentFlags
        lastCapsLockState = DurnCapsLockFlagState(
            capsLock: currentFlags.contains(.capsLock),
            shift: currentFlags.contains(.shift),
            otherFunctionalModifiers: !currentFlags.subtracting(
                [.shift, .capsLock, .function, .numericPad]).isEmpty)
        lastClientObject = textClient
        lastClientID = textClient?.uniqueClientIdentifierString()
        lastHostBundle = textClient?.bundleIdentifier()
        if let restored, let textClient {
            // 把组合串与候选窗重新贴回宿主：否则会话有组合、界面没有，
            // 用户按空格时宿主会把它当普通空格插进文本框。
            apply(restored, to: textClient)
        } else {
            hidePanelUnlessVoice()
        }
        super.activateServer(sender)
    }

    public override func deactivateServer(_ sender: Any!) {
        // 先标记失活：AI 回填等异步路径随后会看到 false，不会在 deactivate 之后再 showPanel。
        isInputContextActive = false
        // 失焦 / 切换输入框 / 切换输入法都解除字面锁：不能把用户留在锁里，
        // 否则下一次聚焦后打字不出中文。已上屏的字面不回滚。
        if session.isLiteralLockActive { _ = session.exitLiteralLock() }
        // 高亮移动意图不跨输入框存活：组合串可以挂起到下一次激活，
        // 但空格不能再上屏一个用户早已忘记的高亮候选。
        session.clearSelectionMovement()
        lastLiteralLockActive = false
        literalLockIdleTimer?.cancel()
        literalLockIdleTimer = nil
        // 宿主失活后不会再替我们保留 marked text：Chromium（Chrome 地址栏 / 页面输入框）
        // 会在输入上下文失活时把 marked text 当普通文本提交，留下未上屏的拼音；
        // 地址栏因此被写入半截拼音，下一次输入又接在脏文本后面。
        // 所以失活时必须清掉宿主里的 marked text；会话里的组合串仍可挂起，
        // 交给下一次 activate 的 prepareActivation 判断接续（同上下文）还是收干净。
        // 不在这里 session.reset()：Electron 漏发 deactivate 的场景仍靠会话接管兜底。
        lastClientObject = sender as? IMKTextInput
        if let textClient = sender as? IMKTextInput, !session.composition.isEmpty {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
        passwordPassthrough = false
        // CLI 直通是逐键状态，失活后必须归零，避免下次激活的第一个键被误放行。
        cliPassthroughActive = false
        cachedAXLooksLikeTerminal = false
        lastCLIAXProbe = 0
        // 切走时释放这一轮输入占用的异步 AI 请求、缓存与提示窗，
        // 避免下一个输入状态继承旧候选、旧任务或残留 toast。
        resetAIState()
        // 不在这里立即丢弃可信光标：deactivate → activate 常发生在同一宿主内换输入框，
        // 若第一帧取矩形失败，保留上一次位置比跳回屏幕中部更稳。真正跨应用时
        // activateServer / update 会按 hostKey 清空；输入源切走 / 宿主退出另有 reset。
        lastCaretAnchorOutcome = nil
        DurnNoticeCenter.shared.hide()
        dismissComposer()
        // 习惯模型与选词策略改为后台合并写盘：失活时同步落盘一次，
        // 保证切换输入源 / 宿主退出时最后一次学习结果不丢。
        bondInjectionFlush?.cancel()
        flushBondInjections()
        ContinuousInputStore.flush()
        ContextTimelineStore.shared.flush()
        SelectionRankingStore.flush()
        ContextPredictionStore.flush()
        // Runtime B 只在输入会话结束（空闲）后启动；内部有增量阈值、任务互斥和失败退避。
        // 未明确授权时不会读取统计或发起网络请求。
        if settings.predictiveKnowledgeEnabled {
            CandidateKnowledgeProducer.shared?.start(
                model: ContextPredictionStore.load(), trigger: .idle) { [weak self] result in
                    guard let self, case .success = result else { return }
                    Self.applyKnowledgeContextScoring(
                        settings: self.settingsStore.load(), runtime: self.runtime)
                }
        }
        super.deactivateServer(sender)
    }

    // MARK: - Composer ownership（跨 controller 的单一组合串所有权）

    private static func register(_ controller: DurnInputController) {
        liveControllers.removeAll { $0.value == nil }
        liveControllers.append(WeakController(value: controller))
    }

    private func bindCommitHandler() {
        let base = commitHandlerBase
        session.onCandidateCommitted = { [weak self] candidate in
            base?(candidate)
            self?.handleCommittedCandidate(candidate)
        }
    }

    /// 宿主里是否还有我们写进去、尚未上屏的 marked text。
    private func hostPendingMarkedText(_ client: IMKTextInput) -> String? {
        let range = client.markedRange()
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return client.attributedSubstring(from: range)?.string
    }

    /// 这次激活能否接续已有组合串。不依赖应用白名单，用两条宿主事实判定：
    /// 同一个宿主 bundle，并且（宿主里仍是这段 marked text 或输入上下文标识相同）。
    private func prepareActivation(client: IMKTextInput?) -> SessionOutput? {
        let clientID = client?.uniqueClientIdentifierString()
        let hostBundle = client?.bundleIdentifier()
        let hostMarked = client.flatMap(hostPendingMarkedText)

        // Electron / WebView 漏发 deactivateServer 时，组合串在别的 controller 里。
        let pending = Self.liveControllers.compactMap(\.value)
            .filter { $0 !== self && !$0.session.composition.isEmpty }
        let owner = pending.max { $0.lastCompositionAt < $1.lastCompositionAt }
        if let owner {
            let sameHost = !(owner.lastHostBundle ?? "").isEmpty
                && owner.lastHostBundle == hostBundle
            let sameContext = hostMarked == owner.session.composition
                || (owner.lastClientID != nil && owner.lastClientID == clientID)
            if sameHost, sameContext {
                adoptComposer(from: owner)
                return session.refreshedOutput()
            }
            // 不同宿主 / 不同输入框：半个词不能搬过去，但旧候选窗与旧 marked text
            // 必须在这里收干净，否则就是「候选窗还在、空格却落到新上下文」的孤儿状态。
            owner.releaseComposer()
        }

        // 同一 controller 被重新激活（窗口重新聚焦 / 宿主重建上下文但没走 deactivate）。
        if !session.composition.isEmpty, !voiceSession.isActive {
            let sameContext = hostMarked == session.composition
                || (lastClientID != nil && lastClientID == clientID)
            if sameContext { return session.refreshedOutput() }
        }

        // 接不上：把本 controller 可能残留的 marked text 一并清掉再回到空状态。
        releaseComposer(deactivate: false)
        return nil
    }

    /// 把旧 controller 的组合串连同会话一起接管过来，实现「同一编辑状态跨上下文续写」。
    /// 会话与上屏回调成对交换，旧 controller 拿到干净会话继续服务它自己的输入框。
    private func adoptComposer(from owner: DurnInputController) {
        let baseSelf = commitHandlerBase
        let baseOwner = owner.commitHandlerBase
        let inherited = owner.session
        owner.session = session
        session = inherited
        commitHandlerBase = baseOwner
        owner.commitHandlerBase = baseSelf
        owner.releaseComposer(clearHostMarkedText: false)
        bindCommitHandler()
        owner.bindCommitHandler()
        lastCompositionAt = owner.lastCompositionAt
    }

    /// 收干净一轮组合：清宿主 marked text、清会话、收候选窗与异步资源。
    /// `deactivate` 只在组合串被别的上下文接走 / 丢弃时置 true，避免旧 controller 再抢焦点。
    private func releaseComposer(clearHostMarkedText: Bool = true, deactivate: Bool = true) {
        let hadComposition = !session.composition.isEmpty
        if clearHostMarkedText, hadComposition,
           let client: IMKTextInput = (lastClientObject as? IMKTextInput) ?? (self.client() as? IMKTextInput) {
            client.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
        session.reset()
        resetAIState()
        lastShownOutput = nil
        panel.hidePanel()
        if deactivate { isInputContextActive = false }
    }

    /// 清空所有与本轮组合串绑定的异步资源；纯内存操作，不触碰词库与磁盘。
    private func resetAIState() {
        aiTask?.cancel()
        aiTask = nil
        aiRequestKey = nil
        aiOptimizationState = .idle
        englishTranslationTask?.cancel()
        englishTranslationTask = nil
        englishTranslationKey = nil
        englishTranslationState = .idle
        session.clearEnglishTranslations()
        lastShownOutput = nil
    }

    public override func inputControllerWillClose() {
        isInputContextActive = false
        caretAnchor.reset()
        lastCaretAnchorOutcome = nil
        dismissComposer()
        bondInjectionFlush?.cancel()
        flushBondInjections()
        ContinuousInputStore.flush()
        ContextTimelineStore.shared.flush()
        SelectionRankingStore.flush()
        ContextPredictionStore.flush()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        distributedObservers.removeAll()
        workspaceObservers.removeAll()
        super.inputControllerWillClose()
    }

    public override func commitComposition(_ sender: Any!) {
        // 系统在「切换输入源 / 宿主失焦」时调用。此前这里 handle(space) 会把首个候选
        // 强制上屏，用户尚未选词就被插入文本。正确做法是不主动插入任何内容：
        // marked text 的归宿由宿主应用决定，这里只重置会话并隐藏面板。
        session.reset()
        // 只重置组合，不退出语音会话：commitComposition 也会在用户点击宿主输入框
        // 其它位置时触发，此时语音 composer 仍属于同一个输入上下文。
        dismissComposer(exitVoice: false)
    }

    // MARK: - Key handling

    /// IMK 只会把 `recognizedEvents` 声明过的事件类型转发给 `handle(_:client:)`。
    /// 父类默认只声明 NSKeyDownMask —— 这正是「Caps Lock 切中英完全不工作」的根因：
    /// flagsChanged 从未到达控制器，handleFlagsChanged 里的策略再正确也不可能触发。
    /// 这里显式补上 flagsChanged，并保留 keyDown；不声明 keyUp / 鼠标事件。
    /// 判定与诊断共用这一个常量，避免「诊断测的是策略、生产根本没收到事件」的假绿。
    public static let recognizedEventMask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
    /// 左 Shift 的物理键码：字面锁手势只认左 Shift，右 Shift 保持原语义。
    static let leftShiftKeyCode: UInt16 = 56

    public override func recognizedEvents(_ sender: Any!) -> Int {
        Int(DurnInputController.recognizedEventMask.rawValue)
    }

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        // 端到端逐键计时只在本进程显式开启时生效；关闭时只多一次 Bool 判断。
        guard DurnInputLatencyTrace.isEnabled else { return handleImpl(event, client: sender) }
        DurnInputLatencyTrace.startKey()
        let handled = handleImpl(event, client: sender)
        DurnInputLatencyTrace.annotate("handled", handled ? "1" : "0")
        DurnInputLatencyTrace.finishKey()
        return handled
    }

    private func handleImpl(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event else { return false }
        // 密码框 / 安全输入（系统密码、终端 sudo、1Password 等）：
        // 一切按键原样交还系统，不弹候选、不切换模式、不学习、不记录。
        // 这是「替换系统默认输入法」的底线行为，与 ABC 输入法一致。
        if IsSecureEventInputEnabled(), !DurnInputLatencyTrace.isHarness {
            DurnInputLatencyTrace.annotate("early", "secure")
            if !session.composition.isEmpty { session.reset() }
            shiftChordUsed = false
            // 与失活同一条硬收起路径：安全输入期间任何异步 AI 回填都不能把面板画回来。
            dismissComposer()
            DurnNoticeCenter.shared.hide()
            return false
        }
        // 统一宿主放行判定：密码提示与 CLI 英文直通合并在一处，避免两套规则互相抢按键。
        // 字面锁期间不做 CLI 直通：按键必须经过会话，空闲计时才会被真实活动刷新。
        if !session.isLiteralLockActive, shouldPassThroughToHost(event, client: sender) {
            DurnInputLatencyTrace.annotate("early", "passthrough")
            return false
        }
        // 英文态组合串是纯 ASCII 时（密码、命令、邮箱、普通英文词），回车原样上屏。
        // 这是系统拼音的通行行为：输入 phase 按回车就上「phase」，不区分终端还是普通输入框。
        // 这次回车必须被输入法消费：组合串还没上屏就把它交还宿主，终端会先执行
        // 尚未写完的命令行，再把词插到新提示符后面（命令被“没写完就执行”）。
        // 只有组合串为空时，回车才代表用户真的要提交 / 执行。
        if (event.keyCode == 36 || event.keyCode == 76),
           event.type == .keyDown,
           DurnInputController.shouldCommitRawEnglishComposition(
               mode: session.configuration.mode,
               composition: session.composition,
               modifiers: event.modifierFlags) {
            let text = session.composition
            if let textClient = sender as? IMKTextInput {
                commitLiteral(text, to: textClient)
            } else {
                session.reset()
            }
            dismissComposer()
            DurnNoticeCenter.shared.hide()
            return true
        }
        if event.type == .flagsChanged {
            DurnInputLatencyTrace.annotate("early", "flags")
            return handleFlagsChanged(event, client: sender)
        }
        guard event.type == .keyDown else {
            DurnInputLatencyTrace.annotate("early", "notKeyDown")
            return false
        }
        if event.modifierFlags.contains(.shift), lastCapsLockState.shift {
            shiftChordUsed = true
        }
        guard let textClient = sender as? IMKTextInput else {
            DurnInputLatencyTrace.annotate("early", "noTextClient")
            return false
        }
        // 组合串起点前一个字符是中文还是 ASCII：只在组合串为空时探测一次。
        // 这是「上下文」而非「应用身份」——同一个 Vim / VS Code 里，
        // 前面是 `let ` / 缩进 / 行首时靠翻页后回滚兜底，前面是 ASCII 标识符时直接字面。
        if session.composition.isEmpty, !session.isLiteralLockActive {
            compositionPrecededByIdentifier = DurnInputController.precededByIdentifier(sender)
            session.setPrecededByIdentifier(compositionPrecededByIdentifier)
        }
        // 跨进程 / 通知丢失 / 用户直接改 JSON 的兜底：每次按键一次 stat，令牌变了才读盘。
        syncSettingsIfNeeded()
        DurnInputLatencyTrace.mark("settings.sync")
        let quickSnapshot = eventSnapshot(for: event)
        // K-039：四个动作（Ctrl+A / Command+S / Ctrl+1 / Ctrl+Command+S）
        // 必须在「control / command 一律放行」之前判定。分发器真读设置：
        // 关掉的动作直接放行；Ctrl+A 没有明确翻译意图也放行给宿主行首。
        // 键码与修饰键只认 DurnHotKeyCatalog，避免界面文案与实际绑定不一致。
        if let hotKey = DurnHotKeyCatalog.resolve(quickSnapshot, bindings: settings) {
            return DurnHotKeyDispatcher.perform(hotKey, source: .imk)
        }
        // K-041：功能直达快捷键同样必须在「control / command 一律放行」之前判定。
        // 绑定优先读用户在「快捷键」页录制并保存的值；菜单项与这里共用同一个 selector。
        if let shortcut = DurnFunctionShortcutCatalog.resolve(quickSnapshot, settings: settings) {
            _ = DurnFunctionShortcutDispatcher.perform(shortcut)
            return true
        }
        // 插件项默认不占用按键，只有用户显式录制后才参与匹配；命中后执行真实菜单动作。
        if let plugin = DurnShortcutCatalog.resolvePluginShortcut(quickSnapshot,
                                                                  settings: settings) {
            _ = DurnShortcutCatalog.perform(plugin)
            return true
        }
        // 输入法复合键：Shift+Ctrl+. 切全/半角、Shift+Ctrl+- 删除选中候选。
        // 必须在「control / command 一律放行」之前判定，否则会漏给宿主。
        if let chord = KeyEventMapper.chord(keyCode: event.keyCode,
                                            modifiers: quickSnapshot.modifiers) {
            return handleChord(chord, client: textClient)
        }
        guard var input = DurnInputController.keyInput(for: quickSnapshot) else { return false }
        // 听写进行中：Esc 取消、回车结束并上屏，其余按键不参与组词，
        // 否则会插到还没确认的听写文字里，造成「上屏文本和新结果互相覆盖」。
        if voiceSession.isActive {
            if input.key == "escape" {
                cancelVoiceMode(notifyUser: true)
                return true
            }
            if input.key == "return" || input.key == "enter" {
                requestVoiceFinish()
                return true
            }
            if voiceSession.isRecording || voiceSession.isStopping,
               !input.modifiers.contains(.command) {
                // 不能静默吞键：先按原顺序存起来，语音上屏后立刻补做，
                // 用户「停止后马上接着打字」不会丢字、也不会插到语音前面。
                if !isReplayingVoiceEvents, voiceDeferredEvents.count < 128 {
                    voiceDeferredEvents.append(event)
                }
                return true
            }
        }

        // 中英切换：Shift+Option+Space（严格三键）或用户显式设置的 Control+Space。
        // 只按 Option+Space 不再是切换组合，避免与符号 / 大写输入争抢。
        if let trigger = Self.modeSwitchTrigger(
            for: input, shortcut: settings.modeSwitchShortcut) {
            switchToFreshMode(
                client: sender,
                source: trigger == .controlSpace ? "control space" : "shift option space")
            return true
        }
        if input.modifiers.contains(.command) || input.modifiers.contains(.control) {
            return false
        }
        DurnInputLatencyTrace.mark("route")

        // 隐式负反馈：组合串为空时的退格才会落到宿主，才是「删除刚上屏的词」。
        // 只观察，不改变按键路由：事件仍原样交给宿主处理。
        if input.key == "backspace", input.modifiers.isEmpty, session.composition.isEmpty {
            let now = Date().timeIntervalSinceReferenceDate
            if let rejected = correctionTracker.observeBackspace(
                textBeforeCursor: textBeforeCursor(textClient), now: now) {
                recordImplicitRejection(rejected)
            }
        }

        // 终端里组合中按 Tab：先把组合串原样上屏，再把 Tab 原样交给 shell 触发补全。
        // 非 CLI 宿主保持现状（Tab = 候选详情 / 焦点），终端补全不被候选窗占用。
        if input.key == "tab",
           !session.composition.isEmpty,
           DurnInputController.shouldCommitCompositionBeforeTerminalTab(
            key: input.key,
            modifiers: input.modifiers,
            composition: session.composition,
            isCLIHost: isCLIHost(
                client: textClient, now: Date().timeIntervalSinceReferenceDate)) {
            commitLiteral(session.rawComposition.isEmpty
                              ? session.composition : session.rawComposition,
                          to: textClient)
            return false
        }

        // CLI（终端 / 集成终端 / 网页终端）里空格不只是选词键，也是命令词分隔符。
        // 中文态下命令片段（git / ls / 英文词）整段上屏后会话不会补空格，
        // 旧行为是 `git` + 空格 + `commit` 粘成 `gitcommit`，CLI「先上屏、再回车执行」
        // 直接失效。这里只对确认的 CLI 宿主、纯 ASCII 整段上屏补一个分隔空格；
        // 中文候选（含汉字）和部分上屏都保持原样。
        let compositionBeforeSpace = session.composition
        let wantsCLISpace = input.key == "space"
            && input.modifiers.isDisjoint(with: [.shift, .control, .option, .command])
            && session.configuration.mode == .chinese && !compositionBeforeSpace.isEmpty
        let cliSpaceHost = wantsCLISpace
            && isCLIHost(client: textClient, now: Date().timeIntervalSinceReferenceDate)
        let output = session.handle(input)
        DurnInputLatencyTrace.mark("session")
        guard output.handled else {
            // 锁内回车 / 退格 / Tab 会交还宿主，但锁状态可能已经变化，提示要同步。
            syncLiteralLockState(output)
            return false
        }
        var rendered = output
        if DurnInputController.shouldAppendSpaceAfterCLICommit(
            key: input.key,
            modifiers: input.modifiers,
            mode: session.configuration.mode,
            hadComposition: !compositionBeforeSpace.isEmpty,
            committedText: output.committedText,
            remainingComposition: output.composition,
            isCLIHost: cliSpaceHost),
           let committed = output.committedText {
            rendered.committedText = committed + " "
        }
        apply(rendered, to: textClient)
        DurnInputLatencyTrace.mark("apply")
        return true
    }

    /// 返回 true 表示这一轮按键必须原样交给宿主，输入法不得组词或消费。
    /// 这里合并两类放行，避免两套判定互相抢按键：
    ///   ① 密码提示：识别后「整轮粘住」直到回车 / Esc；
    ///   ② CLI 英文直通：逐键判定，只放行无 Command / Control / Option 的英文按键，
    ///      切中文或离开终端立即恢复组词。
    private func shouldPassThroughToHost(_ event: NSEvent, client: Any?) -> Bool {
        // 诊断进程跳过依赖系统全局状态的放行判定（锁屏时安全输入 / 焦点探测都不可用）。
        guard !DurnInputLatencyTrace.isHarness else { return false }
        if passwordPassthrough {
            // 回车 / 小键盘回车 / Esc 之后结束本轮保护，下次输入重新判断。
            if event.type == .keyDown,
               event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
                passwordPassthrough = false
            }
            hardResetForPassword()
            return true
        }
        guard event.type == .keyDown else { return false }
        let now = Date().timeIntervalSinceReferenceDate

        // ① CLI 英文直通：终端里英文态与系统 ABC 行为一致，按键原样进 TTY。
        //    组合串不为空时由 cliEnglishContext 统一拦下：只要会话里还有未上屏的
        //    组合串，后续按键（含回车）必须先交给会话完成上屏，不能在直通分支里
        //    把组合串丢掉、更不能让回车绕过上屏直接执行终端命令。
        if session.configuration.mode == .english,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           cliEnglishContext(client: client, now: now) {
            if !cliPassthroughActive {
                cliPassthroughActive = true
                // 从普通输入框切进终端时，清掉宿主里可能残留的 marked text，
                // 否则终端会把旧组合串和新按键拼在一起，表现为重复输入。
                if let textClient = client as? IMKTextInput {
                    textClient.setMarkedText(
                        "", selectionRange: NSRange(location: 0, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                dismissComposer()
                DurnNoticeCenter.shared.hide()
                DurnEventLog.record("cli english passthrough: "
                                    + (DurnPasswordInputGuard.cliHostKind(
                                        bundleID: (client as? IMKTextInput)?.bundleIdentifier())
                                       == .nativeTerminal ? "native" : "embedded"))
            }
            return true
        }
        cliPassthroughActive = false

        // ② 密码提示按 250ms 节流探测，避免每次按键都做辅助功能查询。
        guard now - lastPasswordProbe >= 0.25 else { return false }
        lastPasswordProbe = now

        var reason: String?
        if DurnPasswordInputGuard.focusedFieldIsSecure() {
            reason = "辅助功能密码框"
        } else if let textClient = client as? IMKTextInput,
                  DurnPasswordInputGuard.isTerminal(bundleID: textClient.bundleIdentifier()),
                  DurnPasswordInputGuard.looksLikePasswordPrompt(lineBeforeCursor(textClient)) {
            reason = "终端密码提示"
        }
        guard let reason = reason else { return false }
        passwordPassthrough = true
        hardResetForPassword()
        DurnEventLog.record("password passthrough: \(reason)")
        return true
    }

    /// CLI 上下文判定：原生终端高置信；编辑器 / 浏览器必须辅助功能确认焦点是终端。
    /// 未授权辅助功能或标签不明确时返回 false，保守退化为现有组词行为。
    /// 组合串非空时统一返回 false：本次按键必须先会话上屏，不能直通/交还宿主。
    private func cliEnglishContext(client: Any?, now: TimeInterval) -> Bool {
        DurnPasswordInputGuard.shouldPassThroughCLIEnglish(
            bundleID: (client as? IMKTextInput)?.bundleIdentifier(),
            axLooksLikeTerminal: isCLIHost(client: client, now: now),
            compositionIsEmpty: session.composition.isEmpty)
    }

    /// 宿主是否确认为命令行：原生终端直接成立；编辑器 / 浏览器必须由辅助功能
    /// 确认焦点在终端文本区，否则编辑器里的普通代码输入会被误当成命令。
    /// 探测按 250ms 节流，避免每次回车都做一次跨进程辅助功能查询。
    private func isCLIHost(client: Any?, now: TimeInterval) -> Bool {
        let bundleID = (client as? IMKTextInput)?.bundleIdentifier()
        switch DurnPasswordInputGuard.cliHostKind(bundleID: bundleID) {
        case .nativeTerminal:
            return true
        case .editorTerminal, .browserTerminal:
            if now - lastCLIAXProbe >= 0.25 {
                lastCLIAXProbe = now
                cachedAXLooksLikeTerminal = DurnPasswordInputGuard.focusedElementLooksLikeTerminal()
            }
            return cachedAXLooksLikeTerminal
        case .unknown:
            return false
        }
    }

    /// 英文态回车是否必须「原样上屏组合串」而不是交给会话选词。
    /// 纯 ASCII 的英文组合串在系统拼音里统一原样上屏，不区分终端与普通输入框。
    /// 只对**无修饰键**的 Return 生效：Shift+Enter 是宿主的软换行、Command+Enter 是
    /// 宿主的提交快捷键，输入法一旦在这里抢先提交，宿主永远收不到这个组合
    /// （表现为「Shift+Enter 被吞」）。纯函数便于单测，不读取 AppKit / 辅助功能状态。
    public static func shouldCommitRawEnglishComposition(
        mode: InputMode, composition: String,
        modifiers: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard modifiers.intersection([.shift, .control, .option, .command]).isEmpty else {
            return false
        }
        guard mode == .english, !composition.isEmpty else { return false }
        return composition.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// 中英切换的唯一按键判定：真实事件路由与单测都走这里。
    /// 实际生效的是「恰好 Shift+Option+Space」：Command/Option+Space、
    /// 仅 Option+Space、仅 Shift+Space 都不触发。
    /// Control+Space 只在用户把设置显式改成该选项时成立。
    public static func modeSwitchTrigger(
        for key: KeyInput,
        shortcut: DurnModeSwitchShortcut
    ) -> DurnModeSwitchTrigger? {
        guard key.key == "space" else { return nil }
        if key.modifiers == [.option, .shift] { return .optionSpace }
        if shortcut == .controlSpace, key.modifiers.contains(.control) { return .controlSpace }
        return nil
    }

    /// 与安全输入同一条硬收起路径：清组合、隐藏候选与全局提示。
    private func hardResetForPassword() {
        if !session.composition.isEmpty { session.reset() }
        shiftChordUsed = false
        dismissComposer()
        DurnNoticeCenter.shared.hide()
    }

    /// 读取光标前一行以内的文本，只用于识别终端密码提示。
    private func lineBeforeCursor(_ client: IMKTextInput) -> String {
        textBeforeCursor(client)
    }

    /// 读取光标前最多 `maxLength` 个字符；宿主不支持时返回空串。
    private func textBeforeCursor(_ client: IMKTextInput, maxLength: Int = 240) -> String {
        let selection = client.selectedRange()
        guard selection.location != NSNotFound else { return "" }
        let length = min(maxLength, selection.location)
        guard length > 0 else { return "" }
        let range = NSRange(location: selection.location - length, length: length)
        return client.attributedSubstring(from: range)?.string ?? ""
    }

    /// K-037：Caps Lock 中英互切。三个旧缺陷在这里一次性收口：
    ///  ① 不依赖 modeSwitchShortcut 设置，始终生效；
    ///  ② Caps Lock 是电平开关，开→关、关→开两个边沿都算一次切换（旧实现只认上升沿，
    ///     用户按两下只切一次）；同一状态被系统重复投递 flagsChanged 时不会误切；
    ///  ③ 切换走 switchToFreshMode → apply，宿主输入框里的 marked text 真的被清空。
    /// 历史「单击 Shift 切中英」已移除：切中英由 Caps Lock / Shift+Option+Space 承担，
    /// Shift 轻点专用于字面锁三击手势，两者不再争抢同一个键。
    private func handleFlagsChanged(_ event: NSEvent, client sender: Any?) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let capsNow = flags.contains(.capsLock)
        let currentState = DurnCapsLockFlagState(
            capsLock: capsNow,
            shift: flags.contains(.shift),
            otherFunctionalModifiers: !flags.subtracting(
                [.shift, .capsLock, .function, .numericPad]).isEmpty)
        let wasShiftDown = lastCapsLockState.shift
        if !wasShiftDown, currentState.shift, !currentState.otherFunctionalModifiers {
            shiftChordUsed = false
        }
        if currentState.shift, currentState.otherFunctionalModifiers {
            shiftChordUsed = true
        }
        // 字面锁手势：干净松开左 Shift（没有参与 Shift+字母 / 快捷键）记一次轻点，
        // 连续三次开关字面锁。单击 Shift 不再承担中英切换，因此该手势无条件可用。
        let leftShiftReleased = event.keyCode == Self.leftShiftKeyCode
            && wasShiftDown && !currentState.shift
            && !shiftChordUsed && !currentState.otherFunctionalModifiers
        if leftShiftReleased {
            let output = session.registerLeftShiftTap()
            if output.handled, let textClient = sender as? IMKTextInput {
                apply(output, to: textClient)
            }
        }
        let reason = DurnCapsLockPolicy.decide(
            previous: lastCapsLockState, current: currentState)
        lastCapsLockState = currentState
        lastFlags = flags
        guard reason != .none else { return false }

        switchToFreshMode(client: sender)
        return true
    }

    /// 中英互切的唯一执行入口：会话状态、输出脚本硬约束、宿主 marked text、
    /// 候选窗与语音 composer 一起收口，杜绝「切了模式但拼音还留在输入框」。
    /// `source` 只用于事件日志区分触发通道（caps lock / menu），不改变任何行为。
    private func switchToFreshMode(client sender: Any?, source: String = "caps lock") {
        let target = DurnCapsLockPolicy.targetMode(current: session.configuration.mode)
        let output = session.switchToFreshMode(target,
                                               chineseOutputScript: settings.outputScript)
        // 切模式等同于开启一轮全新输入：上一轮的 AI 请求与缓存不得回填到新一轮。
        resetAIState()
        // 听写也是「任意输入状态」之一：切模式必须退回键盘输入。
        if voiceSession.isActive { cancelVoiceMode(notifyUser: false, replayDeferred: false) }
        if let textClient = sender as? IMKTextInput {
            // apply 内会走 DurnCapsLockHostSync，把 output.composition（空串）
            // 真正写进宿主 marked text；候选为空时同步隐藏候选窗。
            apply(output, to: textClient)
        }
        panel.hidePanel()
        // 中英切换是高频状态变更，必须给出和 composer 同源的即时反馈；
        // 英文态不再展示中文简繁，中文态恢复用户真实的简繁偏好。
        let chineseScript = settings.outputScript == .english
            ? DurnOutputScript.simplified : settings.outputScript
        let notice = target == .english
            ? DurnNotice(kind: .info, title: "英文输入",
                         detail: "字母与数字直接上屏 · Caps Lock 切回中文",
                         source: "input-mode")
            : DurnNotice(kind: .info, title: "中文输入",
                         detail: "\(chineseScript.displayName) · Caps Lock 切回英文",
                         source: "input-mode")
        DurnNoticeCenter.shared.show(notice,
                                     anchor: settings.panelAnchor,
                                     bottomInset: CGFloat(settings.panelBottomInset))
        DurnEventLog.record("\(source) mode switch -> \(target.rawValue)")
    }

    /// 输入法复合键的统一执行入口。只有真正被消费时才返回 true，
    /// 无候选可删等不适用场景交还宿主，避免吞掉别处的同键快捷方式。
    private func handleChord(_ chord: DurnInputChord, client: IMKTextInput) -> Bool {
        switch chord {
        case .togglePunctuationWidth:
            let width = session.togglePunctuationWidth()
            // 宽度是中英共用的单一全局状态，必须落盘：重启、换引擎、重建会话后都要保持。
            persistPunctuationWidth(width)
            // 全/半角只改变后续标点的宽度，本轮组合串与候选必须原样保留；
            // 这里只把当前会话状态同步给宿主与候选窗，不作废任何输入。
            apply(session.refreshedOutput(), to: client)
            let fullWidth = width.isFullWidth
            DurnNoticeCenter.shared.show(
                DurnNotice(kind: .info,
                           title: fullWidth ? "全角符号" : "半角符号",
                           detail: fullWidth ? "中文态字母、数字与标点使用全角"
                                             : "中文态字母、数字与标点使用半角",
                           source: "punctuation",
                           duration: DurnInputHintPanel.visibleDuration),
                anchor: settings.panelAnchor,
                bottomInset: CGFloat(settings.panelBottomInset))
            DurnEventLog.record("chord punctuation width -> \(width.rawValue)")
            return true
        case .deleteSelectedCandidate:
            let output = session.deleteSelectedCandidate()
            guard output.handled, let banned = output.bannedCandidate else { return false }
            apply(output, to: client)
            DurnNoticeCenter.shared.show(
                DurnNotice(kind: .info,
                           title: "已删除候选「\(banned)」",
                           detail: "同一编码后续不再出现；词条只在本机生效",
                           source: "candidate-ban",
                           duration: DurnInputHintPanel.visibleDuration),
                anchor: settings.panelAnchor,
                bottomInset: CGFloat(settings.panelBottomInset))
            // 隐私：只记录动作，不把被删除的词写进日志。
            DurnEventLog.record("chord candidate deleted")
            return true
        }
    }

    /// 终端 Tab 的唯一判定：已确认 CLI、组合串非空、且没有 Shift / Ctrl / Option / Command。
    /// 命中时控制器先原样上屏组合串，再把 Tab 放行给 shell 触发补全；
    /// 非 CLI 宿主与带修饰键的 Tab 仍走原会话逻辑（候选详情 / 焦点）。
    public static func shouldCommitCompositionBeforeTerminalTab(
        key: String, modifiers: Set<KeyModifier>, composition: String, isCLIHost: Bool
    ) -> Bool {
        guard key == "tab", isCLIHost, !composition.isEmpty else { return false }
        return !modifiers.contains(.shift) && !modifiers.contains(.control)
            && !modifiers.contains(.option) && !modifiers.contains(.command)
    }

    /// 终端空格补分隔符的唯一判定：
    /// - 只认无修饰键的空格、中文态、确认过的 CLI 宿主；
    /// - 必须是「本轮组合串整段上屏」（剩余组合串为空），部分上屏不能提前补空格；
    /// - 只给纯 ASCII 的命令 / 英文片段补空格；中文候选（含汉字）保持选词语义。
    /// 纯函数便于在不构造 IMK 宿主的情况下回归终端空格行为。
    public static func shouldAppendSpaceAfterCLICommit(
        key: String,
        modifiers: Set<KeyModifier>,
        mode: InputMode,
        hadComposition: Bool,
        committedText: String?,
        remainingComposition: String,
        isCLIHost: Bool
    ) -> Bool {
        guard key == "space",
              modifiers.isDisjoint(with: [.shift, .control, .option, .command]),
              isCLIHost, mode == .chinese else {
            return false
        }
        guard hadComposition, remainingComposition.isEmpty else { return false }
        guard let text = committedText, !text.isEmpty, !text.hasSuffix(" ") else {
            return false
        }
        return text.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// 把字面串写进宿主：先清 marked text 再插入，避免残留拼音与新文本叠加。
    private func commitLiteral(_ text: String, to client: IMKTextInput) {
        guard !text.isEmpty else { return }
        session.reset()
        client.setMarkedText(
            "", selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        // 与普通上屏同一口径：命令片段也计入本机个性化特征，便于下次补全排序。
        _ = DurnInputPersonalizationStore.record(text)
        dismissComposer()
    }

    /// 「候选窗正在选词」的唯一判定真源：候选池非空且面板真的可见。
    /// 抽成纯函数让单测可以覆盖，不必构造 IMKInputController / NSEvent。
    public static func candidateSelectionActive(candidateCount: Int, panelVisible: Bool) -> Bool {
        candidateCount > 0 && panelVisible
    }

    private func eventSnapshot(for event: NSEvent) -> DurnKeyEventSnapshot {
        var modifiers: KeyEventModifiers = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        return DurnKeyEventSnapshot(
            keyCode: event.keyCode,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            composition: session.composition,
            candidateCount: session.candidates.count,
            candidatePageCount: session.pageCount,
            panelVisible: panel.isVisible,
            mode: session.configuration.mode,
            precededByIdentifier: compositionPrecededByIdentifier
        )
    }

    /// 读光标前一个字符，判断是否处在 ASCII 标识符中间。
    /// 读不到（宿主不支持 attributedSubstring / 插入点在 0）时返回 false，
    /// 由「翻页后下一个键回滚」兜底，绝不因为探测失败就牺牲翻页。
    static func precededByIdentifier(_ sender: Any?) -> Bool {
        guard let client = sender as? IMKTextInput else { return false }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location > 0 else { return false }
        let range = NSRange(location: selection.location - 1, length: 1)
        guard let text = client.attributedSubstring(from: range)?.string,
              let character = text.last else { return false }
        return isIdentifierContinuation(character)
    }

    static func isIdentifierContinuation(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        if character.isLetter || character.isNumber { return true }
        return "_-.\\/@#$%^&*+={}[]|~`".contains(character)
    }

    private func keyInput(for event: NSEvent) -> KeyInput? {
        DurnInputController.keyInput(for: eventSnapshot(for: event))
    }

    /// NSEvent → KeyInput 的**完整事件层路由**，抽成纯函数供单测直接驱动。
    /// 这样「候选窗可见时 - ≡ ↑」不是只测工具函数，而是测真实走的那条分支。
    public static func keyInput(for snapshot: DurnKeyEventSnapshot) -> KeyInput? {
        // K-037：Caps Lock 已被接管为中英切换键，灯亮期间不再产生「全大写」副作用。
        // AppKit 此时给 characters="A" / charactersIgnoringModifiers="a"，
        // 事件层统一改用后者；Shift 是用户主动按的，仍按大写处理。
        let normalized = DurnCapsLockPolicy.normalizedCharacters(
            characters: snapshot.characters,
            ignoringModifiers: snapshot.charactersIgnoringModifiers,
            modifiers: snapshot.modifiers)
        var mapped: Set<KeyModifier> = []
        if normalized.modifiers.contains(.shift) { mapped.insert(.shift) }
        if normalized.modifiers.contains(.control) { mapped.insert(.control) }
        if normalized.modifiers.contains(.option) { mapped.insert(.option) }
        if normalized.modifiers.contains(.command) { mapped.insert(.command) }
        if normalized.modifiers.contains(.capsLock) { mapped.insert(.capsLock) }

        // composer 选词态：`-` ≡ PageUp、`=` ≡ PageDown，按当前每页候选数整屏翻页。
        // 口径（2026-12）：看组合串形态 + 前后文，不看应用身份。
        //   1) 中文态；
        //   2) 组合串是多字母合法拼音（单字母 / 已含字面成分 / 已进入字面串 → 非翻页）；
        //   3) 候选真的多到需要翻页（总页数 > 1）且候选窗可见；
        //   4) 组合串前一个字符不是 ASCII 标识符延续（`foo|`、`let|`、`a=|` 直接字面）；
        // 前一条不满足时，仍可能先翻页；若这次别名没有真的翻动候选页，
        // 下一个按键是字母 / 数字 / 标识符符号时会话会把别名回滚成字面
        // （data-id / page-size 不丢符号）；真翻过页后，普通文本框里的数字回到
        // 候选序号语义，终端 / 编辑器 / 地址栏里仍是字面（data=1），
        // 空格 / 中文标点则保持翻页结果。翻页能力因此不依赖 Vim / VS Code 身份。
        let literalRunActive = InputSession.containsLiteralSymbol(snapshot.composition)
        let normalizedComposition = snapshot.composition.lowercased()
        let pagingEligible = snapshot.mode == .chinese
            && !literalRunActive
            && !snapshot.precededByIdentifier
            && normalizedComposition.count >= 2
            && PinyinSyllables.isValidSequence(normalizedComposition)
            && snapshot.candidatePageCount > 1
            && candidateSelectionActive(
                candidateCount: snapshot.candidateCount, panelVisible: snapshot.panelVisible)
        let directional = pagingEligible
            ? KeyEventMapper.directionalKey(for: snapshot.keyCode,
                                            characters: normalized.characters,
                                            modifiers: normalized.modifiers)
            : nil

        // 组合串非空时标点优先：keyCode 27 / 24 原本映射成 -/= 分页键，
        // 但在 www.baidu.com / my-file.md 这类输入里必须按标点分段提交。
        // 选词态下的 -/= 已确定是整屏翻页，必须跳过标点分支。
        if directional == nil, !snapshot.composition.isEmpty,
           let symbol = normalized.characters, symbol.count == 1,
           KeyInput(key: symbol).isPunctuation {
            return KeyInput(key: symbol, modifiers: mapped)
        }
        return KeyEventMapper.keyInput(
            keyCode: snapshot.keyCode,
            charactersIgnoringModifiers: snapshot.charactersIgnoringModifiers,
            characters: normalized.characters,
            modifiers: normalized.modifiers,
            preserveCase: snapshot.mode == .english,
            candidateSelectionActive: pagingEligible
        )
    }

    // MARK: - Rendering

    private func apply(_ output: SessionOutput, to textClient: IMKTextInput) {
        syncLiteralLockState(output)
        // 组合串新鲜度与最近输入上下文：激活接管时据此判断接哪一轮、清哪个宿主。
        if !output.composition.isEmpty {
            lastCompositionAt = CFAbsoluteTimeGetCurrent()
        }
        lastClientObject = textClient
        // K-038：只把用户真正上屏的文本计入个性化特征（邮箱域名 / 网址 / 命令）。
        // 组合串、预览、候选列表都不写；文件 0600 且只在本机，不进事件日志、不联网。
        if let committed = output.committedText, !committed.isEmpty {
            _ = DurnInputPersonalizationStore.record(committed)
        }
        DurnInputLatencyTrace.mark("io.personalization")
        // 选词反馈只写本机文件，不联网、不随同步上传；内容变化时立即落盘。
        persistSelectionPolicyIfNeeded()
        DurnInputLatencyTrace.mark("io.policy")
        let model = session.continuousInput
        if model != lastSavedContinuousModel {
            ContinuousInputStore.save(model)
            lastSavedContinuousModel = model
        }
        DurnInputLatencyTrace.mark("io.continuous")
        let prediction = session.contextPrediction
        if prediction != lastSavedContextPredictionModel {
            ContextPredictionStore.save(prediction)
            lastSavedContextPredictionModel = prediction
        }
        DurnInputLatencyTrace.mark("io.prediction")
        for learning in session.takeCorrectionLearnings() {
            PinyinHabitStore.record(raw: learning.raw, corrected: learning.corrected)
        }
        DurnInputLatencyTrace.mark("io.habits")
        // 新词只可能在真正上屏的按键上达到确认门槛；其余按键跳过 3 万条 bonds 扫描。
        if output.committedText != nil || output.bondedWord != nil {
            enqueueBondInjections(session.takeBondInjections())
        }
        DurnInputLatencyTrace.mark("bonds.scan")
        DurnInputLatencyTrace.mark("io.bonds")
        // 保证 Caps Lock 切换后宿主里的拼音确实被清成空串，而不是只在会话里清了。
        _ = DurnCapsLockHostSync.apply(
            output,
            setMarkedText: { text in
                textClient.setMarkedText(
                    text,
                    selectionRange: NSRange(location: (text as NSString).length, length: 0),
                    replacementRange: NSRange(location: NSNotFound, length: 0)
                )
            },
            insertText: { text in
                textClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        )
        DurnInputLatencyTrace.mark("markedText")
        // 必须在 marked text 写进宿主之后再取插入点：组合串刚变长时，
        // 宿主的真实光标已经移到新串末尾，候选窗才不会落后一个字符。
        // 瞬时拿不到（窗口未 key / 宿主尚未布局）时沿用同一宿主上一次可信矩形，
        // 只有真正没有活动上下文或宿主从未提供光标时才回退到固定锚点。
        let caretOutcome = caretAnchor.update(
            hostKey: caretHostKey(for: textClient),
            rect: caretRect(for: textClient)
        )
        logCaretAnchorOutcome(caretOutcome)
        DurnInputLatencyTrace.mark("caret")

        // 语音模式下宿主仍可正常打字上屏，但 composer 不能被普通候选列表覆盖。
        if voiceSession.isActive { return }
        lastShownOutput = output
        if output.candidates.isEmpty {
            cancelAIOptimization()
            session.clearAIPrompts()
            hidePanelUnlessVoice()
            DurnInputLatencyTrace.mark("panel.hidden")
            return
        }
        refreshAIOptimization(for: output)
        // 第三列只保留原有 AI 优化结果；辅助提示词改写改由偏好设置打开。
        aiPromptTask?.cancel()
        aiPromptTask = nil
        aiPromptKey = nil
        session.clearAIPrompts()
        DurnInputLatencyTrace.annotate("candidates", "\(output.candidates.count)")
        DurnInputLatencyTrace.annotate("page", "\(output.pageIndex + 1)/\(output.pageCount)")
        showPanel(for: output)
        DurnInputLatencyTrace.mark("panel.done")
    }

    /// 字面锁状态提示 + 空闲自动解除计时器。只在状态切换时弹提示；
    /// 计时器到期先问会话「真的空闲了吗」，仍在打字就继续等下一轮。
    private func syncLiteralLockState(_ output: SessionOutput) {
        let active = output.literalLockActive
        guard active != lastLiteralLockActive else { return }
        lastLiteralLockActive = active
        if active {
            showLiteralLockNotice(
                active: true,
                detail: "按键按真实字符直通 · 回车 / Esc / 连按三次左 Shift 退出")
            scheduleLiteralLockIdleTimer()
        } else {
            literalLockIdleTimer?.cancel()
            literalLockIdleTimer = nil
            showLiteralLockNotice(
                active: false,
                detail: "已恢复上锁前的输入状态，中文与全半角设置不变")
        }
    }

    private func showLiteralLockNotice(active: Bool, detail: String) {
        DurnNoticeCenter.shared.show(
            DurnNotice(kind: .info,
                       title: active ? "字面输入已开启" : "字面输入已关闭",
                       detail: detail,
                       source: "literal-lock",
                       // 上锁提示覆盖整个空闲窗口：用户不按键时也能看到当前状态。
                       duration: active ? session.literalLockIdleTimeout
                                        : DurnInputHintPanel.visibleDuration),
            anchor: settings.panelAnchor,
            bottomInset: CGFloat(settings.panelBottomInset))
    }

    private func scheduleLiteralLockIdleTimer() {
        literalLockIdleTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.session.isLiteralLockActive else { return }
            if self.session.exitLiteralLockIfIdle() != nil {
                self.lastLiteralLockActive = false
                self.literalLockIdleTimer = nil
                self.hidePanelUnlessVoice()
                self.showLiteralLockNotice(
                    active: false,
                    detail: "\(Int(self.session.literalLockIdleTimeout)) 秒无输入，已自动恢复中文输入")
            } else {
                // 用户还在锁里打字：重新等一个完整空闲窗口。
                self.scheduleLiteralLockIdleTimer()
            }
        }
        literalLockIdleTimer = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + session.literalLockIdleTimeout + 0.2, execute: item)
    }

    /// 候选项面板的唯一渲染入口：控制器状态变化（设置、AI 结果回填）都走这里，
    /// 保证面板永远渲染「当前会话 + 当前 AI 状态」，不会两份状态各画一半。
    private func showPanel(for output: SessionOutput) {
        // 第二列下半部分：中文组合停顿后自动翻译为英文。缓存命中会同步回填会话。
        refreshEnglishTranslation(for: output)
        guard !output.candidates.isEmpty else {
            hidePanelUnlessVoice()
            return
        }
        // 右侧详情：Tab 展开时由会话给出；默认选中候选即展开（用户可在设置中关闭）。
        let detail: CandidateDetail? = output.detail ?? {
            guard output.candidates.indices.contains(output.selectedIndex) else { return nil }
            let candidate = output.candidates[output.selectedIndex]
            return CandidateDetail(candidate: candidate, availableActions: candidate.actions)
        }()
        var appearance = CandidatePanelAppearance.applying(
            settings,
            outputPageIndex: output.pageIndex,
            outputPageCount: output.pageCount,
            total: output.totalCandidateCount
        )
        // 模式显示以会话为准：英文模式优先显示「英文」，中文下再区分简/繁。
        appearance.outputScript = session.configuration.mode == .english
            ? .english
            : session.configuration.outputScript
        appearance.aiOptimization = aiOptimizationState
        appearance.aiPrompts = output.aiPrompts.map(\.text)
        appearance.aiModelTitle = DurnAIConfigStore.cached().displayTarget
        appearance.aiPromptSelectedIndex = output.aiPromptSelectedIndex
        appearance.aiPromptFocused = output.focus == .ai
        appearance.aiPromptScrollLine = output.aiPromptScrollLine
        appearance.englishTranslations = session.englishTranslations
        appearance.englishSelectedIndex = session.englishSelectedIndex
        appearance.englishTranslationLoading = englishTranslationState == .loading
        appearance.englishTranslationSource = englishTranslationSource
        if case let .unavailable(message) = englishTranslationState {
            appearance.englishTranslationMessage = message
        }
        panel.show(
            candidates: output.candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: glossary,
            appearance: appearance,
            caretRect: caretAnchor.rect,
            focus: output.focus,
            relatedCandidates: output.relatedCandidates,
            relatedSelectedIndex: output.relatedSelectedIndex,
            correctionHint: output.correctionHint,
            composition: output.composition
        )
    }

    // MARK: - 第三列：本机模型优化

    /// 用户停手后再请求本机模型：选中词 + 第二列同音短语作为输入。
    /// 连续敲键会不断取消上一个任务，只有最后一次组合真正发出去。
    private func refreshAIOptimization(for output: SessionOutput) {
        guard settings.showAIOptimizationColumn else {
            aiOptimizationState = .unavailable("已在偏好设置中关闭")
            aiRequestKey = nil
            aiTask?.cancel()
            aiTask = nil
            return
        }
        // 组合串为空（已上屏 / 空闲）时不请求，避免把上屏后的状态当成新输入。
        guard let anchor = output.candidates.indices.contains(output.selectedIndex)
                ? output.candidates[output.selectedIndex] : nil,
              !session.composition.isEmpty else {
            aiOptimizationState = .idle
            aiRequestKey = nil
            aiTask?.cancel()
            aiTask = nil
            return
        }
        // 第二列当前焦点的短语（未移动焦点时就是第一条）。
        let relatedIndex = output.relatedCandidates.indices.contains(output.relatedSelectedIndex)
            ? output.relatedSelectedIndex : 0
        let phrase = output.relatedCandidates.indices.contains(relatedIndex)
            ? output.relatedCandidates[relatedIndex].content.primary : ""
        let word = anchor.content.primary
        let key = "\(word)|\(phrase)"
        guard key != aiRequestKey else { return }
        aiRequestKey = key
        aiTask?.cancel()
        if let cached = aiCache[key] {
            aiOptimizationState = cached
            return
        }
        let config = DurnAIConfigStore.cached()
        let template = settings.aiAssistantPrompt
        aiOptimizationState = .loading(model: config.model)
        aiTask = Task { @MainActor [weak self] in
            // 350ms 去抖：正常打字节奏内不会每个字母都打一次模型。
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self = self else { return }
            let state = await DurnAIService.optimizeInput(
                word: word, phrase: phrase,
                promptTemplate: template, config: config
            )
            guard !Task.isCancelled, self.aiRequestKey == key else { return }
            self.aiOptimizationState = state
            if case .ready = state { self.aiCache[key] = state }
            // 旧实现只检查 lastShownOutput，导致「切换输入法 → 面板已收起 → AI 结果回来
            // 又把面板 show 回来」的孤儿窗口。上下文已失活或面板已不可见时绝不重画。
            guard self.isInputContextActive, self.panel.isVisible,
                  let latest = self.lastShownOutput else { return }
            self.showPanel(for: latest)
        }
    }

    // MARK: - 第二列：AI 英文翻译

    /// 中文组合停顿后翻译当前选中的中文，结果回填到第二列下半部分（编号 4 起）。
    /// 顺序固定：系统翻译优先 → 系统确实不可用时 AI 补充 → 都失败给出短原因。
    /// 连续敲键会取消上一个任务；每一级都有硬超时，不会长期停在「生成中」。
    private func refreshEnglishTranslation(for output: SessionOutput) {
        guard settings.showExplanationColumn,
              session.configuration.mode == .chinese,
              !session.composition.isEmpty,
              output.candidates.indices.contains(output.selectedIndex) else {
            cancelEnglishTranslation(clear: true)
            return
        }
        let text = output.candidates[output.selectedIndex].content.primary
        // 只有含中文的候选才需要翻译；英文 / 数字 / 符号串不发起请求。
        guard DurnEnglishTranslationChain.shouldTranslate(text) else {
            cancelEnglishTranslation(clear: true)
            return
        }
        guard englishTranslationKey != text else { return }
        englishTranslationKey = text
        englishTranslationTask?.cancel()
        englishTranslationTask = nil
        englishTranslationSource = .none
        if let cached = englishTranslationCache[text] {
            englishTranslationSource = cached.source
            englishTranslationState = .ready(cached.rows)
            session.setEnglishTranslations(cached.rows)
            return
        }
        let config = DurnAIConfigStore.cached()
        // 必须显式保存过 AI 配置才允许发 AI 请求：默认值指向本机端口，
        // 未配置的用户不该每输入一个词就打一次请求。
        let aiConfigured = FileManager.default.fileExists(atPath: DurnAIConfigStore.path())
            && !config.model.isEmpty && !config.endpoints.chatURLString.isEmpty
        englishTranslationState = .loading
        session.clearEnglishTranslations()
        let template = settings.translatePrompt
        englishTranslationTask = Task { @MainActor [weak self] in
            // 450ms 去抖：正常打字节奏内不会每个字都请求一次。
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self = self else { return }
            let status = await DurnTranslationProviders.systemStatus(for: text)
            guard !Task.isCancelled else { return }
            let result = await DurnEnglishTranslationChain.resolve(
                text: text,
                systemStatus: status,
                system: { await DurnTranslationProviders.appleTranslate(text) },
                aiConfigured: aiConfigured,
                ai: {
                    await DurnEnglishTranslationChain.aiChat(
                        text: text, promptTemplate: template, config: config)
                })
            // 期间又敲了新字 / 面板已切走：迟到结果不得覆盖新状态。
            guard !Task.isCancelled, self.englishTranslationKey == text else { return }
            if result.rows.isEmpty {
                self.englishTranslationSource = .none
                self.englishTranslationState = .unavailable(result.message ?? "翻译暂不可用")
                self.session.clearEnglishTranslations()
            } else {
                self.englishTranslationSource = result.source
                self.englishTranslationState = .ready(result.rows)
                if self.englishTranslationCache.count >= 300 {
                    self.englishTranslationCache.removeAll(keepingCapacity: true)
                }
                self.englishTranslationCache[text] = result
                self.session.setEnglishTranslations(result.rows)
            }
            DurnEventLog.record(
                "english-translation rows=\(result.rows.count) source=\(result.source.rawValue) "
                + "ms=\(result.elapsedMilliseconds) message=\(result.message ?? "")")
            guard self.isInputContextActive, self.panel.isVisible,
                  let latest = self.lastShownOutput else { return }
            self.showPanel(for: latest)
        }
    }

    private func cancelEnglishTranslation(clear: Bool) {
        englishTranslationTask?.cancel()
        englishTranslationTask = nil
        englishTranslationKey = nil
        englishTranslationState = .idle
        englishTranslationSource = .none
        if clear { session.clearEnglishTranslations() }
    }

    /// 解析模型输出：按行取前 3 条，去掉模型自作主张加的编号 / 引号 / 项目符号。
    /// 保留这个公开入口：既有偏好页诊断与单测直接断言它。
    public static func parseEnglishTranslations(_ answer: String) -> [String] {
        DurnEnglishTranslationChain.parseRows(answer)
    }

    private func cancelAIOptimization() {
        aiTask?.cancel()
        aiTask = nil
        aiRequestKey = nil
        aiOptimizationState = .idle
    }

    // MARK: - 第三列：AI 辅助提示词（chatbot / copilot / agent workflow）

    /// 真实识别当前窗口 / 应用 / 场景 / 用户标签，结合输入上下文生成三类提示词。
    /// 未配置模型时用本地确定性模板立即给出结果；配置后异步换成模型结果。
    private func refreshAIPromptAssist(for output: SessionOutput) -> SessionOutput {
        guard settings.showAIOptimizationColumn, settings.showAIAssistant,
              !session.composition.isEmpty else {
            aiPromptTask?.cancel()
            aiPromptTask = nil
            aiPromptKey = nil
            guard !session.aiPrompts.isEmpty else { return output }
            return session.setAIPrompts([])
        }
        let context = promptContext(input: session.composition)
        let key = "\(context.summary)|\(session.composition)"
        guard key != aiPromptKey else { return output }
        aiPromptKey = key
        aiPromptTask?.cancel()
        // 本地模板是真实可用的兜底：先同步回填，面板立刻能 Tab 进入并上屏。
        let local = DurnPromptAssist.localPrompts(context: context, input: session.composition)
        let displayed = session.setAIPrompts(local)
        lastShownOutput = displayed

        let config = DurnAIConfigStore.load()
        guard !config.endpoints.chatURLString.isEmpty else { return displayed }
        let input = session.composition
        aiPromptTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            let result = await DurnAIService.chat(
                messages: DurnPromptAssist.messages(context: context, input: input),
                config: config)
            guard !Task.isCancelled, self.aiPromptKey == key,
                  self.isInputContextActive, self.panel.isVisible,
                  result.ok else { return }
            let parsed = DurnPromptAssist.parse(result.answer, context: context, input: input)
            let updated = self.session.setAIPrompts(parsed)
            self.lastShownOutput = updated
            self.showPanel(for: updated)
        }
        return displayed
    }

    /// 上下文只包含当前输入框所属应用、窗口标题、场景与标签，不读取文档正文。
    private func promptContext(input: String) -> DurnPromptContext {
        let host = DurnHostContextProvider.current()
        let windowTitle = DurnHostContextProvider.focusedWindowTitle()
        let scene = DurnPromptAssist.scene(
            bundleIdentifier: host.bundleIdentifier,
            application: host.applicationName,
            windowTitle: windowTitle)
        var context = DurnPromptContext(
            window: windowTitle.isEmpty ? host.applicationName : windowTitle,
            application: host.applicationName,
            bundleIdentifier: host.bundleIdentifier,
            scene: scene,
            environment: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            userTags: [])
        context.userTags = DurnPromptAssist.tags(context: context, input: input)
        return context
    }

    /// 上屏后的统一入口：先识别隐式纠正，再记录本次上屏供退格检测，最后学习词频。
    private func handleCommittedCandidate(_ candidate: Candidate) {
        guard candidate.metadata.source == "durn.native" else {
            correctionTracker.reset()
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        let input = candidate.match.trigger
        let reading = candidate.content.secondary ?? candidate.match.matchedTerms.first
        // ① 2 秒内用同一输入、同一读音换了一个词：上一个词视为选错。
        if let rejected = correctionTracker.observeCommit(
            word: candidate.content.primary, input: input,
            reading: reading, now: now) {
            recordImplicitRejection(rejected)
        }
        // ② 记录本次上屏的真实文本，供退格精确比对。原样拼音 / 非中文候选不跟踪。
        let text = ScriptNormalizer.normalizedText(
            candidate.commitText,
            script: session.configuration.outputScript,
            reading: reading
        )
        if candidate.content.primary.containsChineseCharacter, !text.isEmpty {
            correctionTracker.recordCommit(
                word: candidate.content.primary, input: input,
                reading: reading, text: text, now: now
            )
        } else {
            correctionTracker.reset()
        }
        learnFromCommit(candidate)
    }

    /// 隐式负反馈：弱化被删掉 / 被改选的词。原生词频与选词策略各降一点，
    /// 幅度都小于一次正常选择；未学习过的词在内核里直接忽略。
    private func recordImplicitRejection(_ rejected: ImplicitCorrectionTracker.Pending) {
        guard session.selectionPolicy.parameters.globalLearnEnabled else { return }
        session.recordRetraction(input: rejected.input, word: rejected.word)
        nativeEngine?.penalize(word: rejected.word)
        persistSelectionPolicyIfNeeded()
    }

    /// 选词策略变化时落盘，并同步全局词频缩放（上屏 / 隐式纠正共用）。
    private func persistSelectionPolicyIfNeeded() {
        let policy = session.selectionPolicy
        guard policy != lastSavedSelectionPolicy else { return }
        SelectionRankingStore.save(policy)
        lastSavedSelectionPolicy = policy
        nativeEngine?.setLearnScale(
            policy.parameters.globalLearnEnabled ? policy.parameters.globalLearnScale : 0
        )
    }

    /// ② 全局词频学习可由策略关闭；开启时也只按缩放系数作为弱先验。
    /// 新词注入入队：合并同一段连续输入内的多次注入，等打字停顿后一次性执行。
    private func enqueueBondInjections(_ injections: [BondInjection]) {
        guard !injections.isEmpty else { return }
        pendingBondInjections.append(contentsOf: injections)
        bondInjectionFlush?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushBondInjections() }
        bondInjectionFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    /// 空闲期执行注入，并主动触发一次索引重建，避免 200ms 重建落在下一次按键里。
    private func flushBondInjections() {
        bondInjectionFlush = nil
        guard !pendingBondInjections.isEmpty else { return }
        let entries = pendingBondInjections
        pendingBondInjections.removeAll(keepingCapacity: true)
        nativeEngine?.addUserEntries(entries.map {
            (word: $0.word, reading: $0.reading, abbrev: nil,
             frequency: $0.frequency, type: Int32(1))
        })
        // 注入会让内核把静态索引标脏；这里用一次最廉价的查询把重建消化在空闲段。
        if let engine = nativeEngine, engine.isAvailable {
            _ = engine.candidates(
                for: MatchRequest(sessionID: session.configuration.sessionID, input: "a"),
                limit: 1)
        }
        guard let repository = runtime?.dictionaryRepository else { return }
        for entry in entries {
            let row = DictionaryEntry(
                id: "bond_\(entry.reading)_\(entry.word)",
                word: entry.word, reading: entry.reading,
                abbreviation: nil, frequency: Int(entry.frequency)
            )
            // SQLite 写入放后台：FULLMUTEX + 递归锁，跨线程安全，主线程不再等磁盘。
            DispatchQueue.global(qos: .utility).async { _ = try? repository.upsert(row) }
        }
    }

    private func learnFromCommit(_ candidate: Candidate) {
        guard session.selectionPolicy.parameters.globalLearnEnabled,
              candidate.metadata.source == "durn.native" else { return }
        // 词频键必须与词条存储词一致：上屏脚本可能做简繁转换（長尾巴→长尾巴），
        // 用转换后的文本学习会写到一个永远不会再命中的键上。
        nativeEngine?.learn(word: candidate.content.primary)
    }

    private func commitCandidate(at index: Int) {
        let candidates = session.candidates
        guard candidates.indices.contains(index), let textClient = client() else { return }
        let candidate = candidates[index]
        let output = session.commit(candidate)
        // 词频学习由会话的 onCandidateCommitted 统一触发（与键盘上屏同一出口），
        // 这里不再重复计数。
        apply(output, to: textClient)
    }

    private func selectCandidate(at index: Int) {
        guard let textClient = client() else { return }
        let output = session.select(at: index)
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    private func selectRelated(at index: Int) {
        guard let textClient = client() else { return }
        let output = session.selectRelated(at: index)
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    private func commitRelated(at index: Int) {
        guard session.relatedCandidates.indices.contains(index), let textClient = client() else { return }
        let output = session.commitRelated(at: index)
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    private func selectEnglish(at index: Int) {
        guard let textClient = client() else { return }
        let output = session.selectEnglish(at: index)
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    private func commitEnglish(at index: Int) {
        guard session.englishTranslations.indices.contains(index), let textClient = client() else { return }
        let output = session.commitEnglish(at: index)
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    private func changePage(by delta: Int) {
        guard settings.pagingEnabled, let textClient = client() else { return }
        let output = session.handle(KeyInput(key: delta < 0 ? "prevpage" : "nextpage"))
        guard output.handled else { return }
        apply(output, to: textClient)
    }

    /// 详情区动作：上屏 / 复制 / 预览。危险动作由详情区按钮做两步内联确认，
    /// 这里不再弹模态 NSAlert（输入法进程嵌套运行循环会重入按键处理）。
    /// Agent / 网络动作一律不自动执行。
    private func perform(action: CandidateAction, at index: Int) {
        let candidates = session.candidates
        guard candidates.indices.contains(index) else { return }
        let candidate = candidates[index]
        do {
            let result = try dispatcher.execute(candidate: candidate, action: action, confirmation: .explicit)
            switch result.actionKind {
            case .commitText:
                guard let textClient = client() else { return }
                apply(session.commit(candidate), to: textClient)
            case .copyText:
                // K-033：复制提示词时复制正文全文，不要复制候选栏里那个名称。
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.text ?? candidate.commitText, forType: .string)
            default:
                break
            }
        } catch {
            FileHandle.standardError.write("[durn] action \(action.actionID) rejected: \(error)\n".data(using: .utf8) ?? Data())
        }
    }

    /// 宿主身份用于判断「是否换了应用」。bundleIdentifier 在同一宿主内稳定；
    /// 没有 bundle 的宿主退回输入客户端对象身份，避免跨应用误共用旧光标。
    /// 不用 uniqueClientIdentifierString 做键——它是全局唯一串，不适合当稳定身份。
    private func caretHostKey(for textClient: IMKTextInput?) -> String? {
        guard let textClient else { return nil }
        if let bundle = textClient.bundleIdentifier(), !bundle.isEmpty { return bundle }
        return "client:\(ObjectIdentifier(textClient as AnyObject))"
    }

    /// 只记录「为什么这次没拿到光标」的状态切换，不写任何输入内容。
    /// resolved → kept-last 表示瞬时失败已用上一次可信位置兜住；
    /// unavailable 才意味着本轮会回退到固定锚点。
    private func logCaretAnchorOutcome(_ outcome: DurnCaretAnchorState.Update) {
        guard outcome != lastCaretAnchorOutcome else { return }
        lastCaretAnchorOutcome = outcome
        switch outcome {
        case .resolved:
            DurnEventLog.record("caret anchor resolved")
        case .keptLast:
            DurnEventLog.record("caret anchor kept last trusted rect (transient query failure)")
        case .unavailable:
            DurnEventLog.record("caret anchor unavailable; panel uses fallback anchor")
        }
    }

    private func caretRect(for textClient: IMKTextInput) -> NSRect? {
        var rect = NSRect.zero
        // IMK 协议规定：有组合串（inline session）时 index 相对组合串；
        // 没有组合串时传 0，表示取「当前选区」所在的插入点。
        // 传文档绝对位置会让宿主把候选窗放到错误字符上。
        let marked = textClient.markedRange()
        let selected = textClient.selectedRange()
        var index = 0
        if marked.location != NSNotFound, marked.length > 0 {
            let caretInMarked = selected.location == NSNotFound
                ? marked.length
                : selected.location - marked.location
            index = max(0, min(caretInMarked, marked.length))
        }
        let attributes = textClient.attributes(forCharacterIndex: index, lineHeightRectangle: &rect)
        guard attributes != nil else { return nil }
        // 协议保证这是「1 像素宽 + 行高」的插入点矩形；宽度异常说明宿主返回的不是
        // 插入点，统一按不可用处理并回退到默认锚点，绝不让候选窗跳到错误位置。
        guard let caret = DurnPanelCaretAnchor.validated(rect) else { return nil }
        // 瞬时坐标落在所有屏幕之外（全屏切换 / 窗口尚未 key）同样视为本次无效，
        // 由 DurnCaretAnchorState 继续使用同一宿主上一次可信位置。
        guard DurnPanelCaretAnchor.visibleFrame(for: caret) != nil else { return nil }
        return caret
    }
}
