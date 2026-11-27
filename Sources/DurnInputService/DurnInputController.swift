import AppKit
import InputMethodKit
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
    private let panel = CandidatePanel()
    private let dispatcher = ActionDispatcher()
    private var lastCaretRect: NSRect?
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var lastFlags: NSEvent.ModifierFlags = []
    private var lastModeSwitchAt: TimeInterval = 0
    /// K-037：Caps Lock 是电平开关，单独记状态才能同时识别开→关与关→开两个边沿，
    /// 并避免系统重复投递同一状态的 flagsChanged 造成误切。
    private var lastCapsLockState: DurnCapsLockFlagState = .idle
    private var lastSavedSelectionPolicy: SelectionRankingPolicy?
    private var lastSavedContinuousModel: ContinuousInputModel?
    /// 偏好文件变更令牌的兜底轮询：通知被系统丢掉、或用户直接改 settings.json 时仍能生效。
    private var settingsToken: String = ""

    public override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        let store = DurnSettingsStore()
        let loaded = store.load()
        let runtime = try? DurnRuntime()
        let glossary = DurnInputController.makeGlossary(store: store, settings: loaded)

        let built = DurnInputController.makeSession(settings: loaded, runtime: runtime, plugins: pluginRegistry)
        self.settings = loaded
        self.runtime = runtime
        self.glossary = glossary
        self.session = built.session
        self.nativeEngine = built.native
        self.settingsToken = settingsStore.changeToken()
        super.init(server: server, delegate: delegate, client: inputClient)
        wirePanel()
        wireNotifications()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        nativeEngine?.deactivate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    // MARK: - 组装

    private static func makeGlossary(store: DurnSettingsStore, settings: DurnSettings) -> EnglishGlossary {
        let glossary = EnglishGlossary()
        if let custom = try? EnglishGlossary.loadCustom(from: store.customGlossaryURL(settings)) {
            glossary.merge(custom)
        }
        return glossary
    }

    /// 组装会话。默认中文引擎是 Durn 自有 C++17 内核；Rime 仅作为可选兼容项。
    /// 返回原生引擎引用是为了在用户上屏时写回词频学习结果。
    private static func makeSession(
        settings: DurnSettings,
        runtime: DurnRuntime?,
        plugins: DurnPluginRegistry
    ) -> (session: InputSession, native: DurnNativeEngine?) {
        let fallback: InputEngine = settings.isProviderEnabled("pinyin.fallback") ? PinyinEngine() : DisabledEngine()
        var native: DurnNativeEngine?
        let chinese: InputEngine
        switch settings.chineseEngine {
        case .native:
            let engine = DurnNativeEngine()
            injectPersonalDictionary(into: engine, runtime: runtime, settings: settings)
            injectPersonalFrequency(into: engine)
            native = engine.isAvailable ? engine : nil
            // 词库缺失等异常情况下仍保证中文可输入，不让用户卡在无候选状态。
            chinese = engine.isAvailable ? engine : fallback
        case .rime:
            chinese = settings.isProviderEnabled("rime") ? RimeInputEngine(fallback: fallback) : fallback
        case .fallback:
            chinese = fallback
        }
        let english: InputEngine = settings.isProviderEnabled("english.offline") ? EnglishEngine() : DisabledEngine()
        var configuration = SessionConfiguration.applying(settings)
        // 插件开关真正参与召回：被关闭插件负责的 Provider 不进入候选池。
        configuration.enabledProviderIDs = plugins.enabledProviderIDs(from: settings)
        // K-038：只有显式启用了「编程优化」才改变 @ / . / 命令空格的输入语义。
        configuration.textAssistEnabled = plugins.isEnabled("programmingAssist")
        let policy = SelectionRankingStore.load()
        // ② C++ 全局词频只是弱先验，缩放由条件化选词策略统一下发；禁用时置 0。
        native?.setLearnScale(policy.parameters.globalLearnEnabled ? policy.parameters.globalLearnScale : 0)
        let session = InputSession(
            configuration: configuration,
            chineseEngine: chinese,
            englishEngine: english,
            candidateManager: runtime?.candidateManager ?? CandidateManager(),
            selectionPolicy: policy,
            continuousInput: ContinuousInputStore.load()
        )
        return (session, native)
    }

    /// 把本地 SQLite 里的个人词库 / 自定义缩写注入原生引擎，
    /// 这样「用户自己定义的词」与内置词库走同一套切分、排序和上屏链路。
    private static func injectPersonalDictionary(
        into engine: DurnNativeEngine,
        runtime: DurnRuntime?,
        settings: DurnSettings
    ) {
        guard settings.isProviderEnabled("dictionary.personal"),
              let runtime = runtime,
              let rows = try? runtime.dictionaryRepository.all(),
              !rows.isEmpty else { return }
        let entries: [(word: String, reading: String, abbrev: String?, frequency: UInt32, type: Int32)] =
            rows.map { row in
                (row.word, row.reading, row.abbreviation,
                 UInt32(max(1, min(row.frequency + 500, 100_000))), 1)
            }
        engine.addUserEntries(entries)
    }

    /// 个性化调频词表：随包副本 + 用户本机表，运行期直接注入原生引擎。
    /// 编译期同一份 TSV 已被 durn-dictc 合并为 tier0 词条，两条路径结果一致；
    /// 这里保证用户改了本机表之后无需重新编译 DDB 也能立刻生效。
    private static func injectPersonalFrequency(into engine: DurnNativeEngine) {
        let entries = PersonalFrequency.loadEntries()
        guard !entries.isEmpty else { return }
        engine.addUserEntries(entries.map { entry in
            (word: entry.word, reading: entry.reading, abbrev: entry.abbreviation,
             frequency: entry.frequency, type: entry.type)
        })
    }

    private func wirePanel() {
        // 单击只选中（右侧展开英文与详情），双击才上屏。
        panel.onSelect = { [weak self] index in self?.selectCandidate(at: index) }
        panel.onCommit = { [weak self] index in self?.commitCandidate(at: index) }
        panel.onPageChange = { [weak self] delta in self?.changePage(by: delta) }
        panel.onAction = { [weak self] action, index in self?.perform(action: action, at: index) }
        panel.onRelatedSelect = { [weak self] index in self?.selectRelated(at: index) }
        panel.onRelatedCommit = { [weak self] index in self?.commitRelated(at: index) }
        panel.onConfigureAIPrompt = { kind in
            DurnSettingsWindowController.shared.showAIPromptEditor(kind: kind)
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
            guard let self = self else { return }
            self.session.setMode(self.session.configuration.mode == .chinese ? .english : .chinese)
            self.hidePanelUnlessVoice()
            DurnEventLog.record("session mode switched")
        })
        observers.append(center.addObserver(forName: DurnMenuActions.reloadDataNotification, object: nil, queue: .main) { [weak self] _ in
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
        // K-030 composer 语音输入：菜单 / 面板状态 / 退出都在同一个 IMK 进程内。
        observers.append(center.addObserver(forName: DurnVoiceInputActions.toggleNotification, object: nil, queue: .main) { [weak self] _ in
            self?.toggleVoiceMode()
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.exitNotification, object: nil, queue: .main) { [weak self] _ in
            self?.exitVoiceMode()
        })
        observers.append(center.addObserver(forName: DurnVoiceInputActions.stateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.voiceSession.isActive else { return }
            self.panel.refreshVoiceInput(self.voiceSession)
        })
    }

    // MARK: - composer 语音输入模式（K-030）

    private var voiceSession: DurnVoiceInputSession { .shared }

    /// 语音模式下不隐藏 composer：它承载实时转译与本次会话结果，
    /// 不是「组合串为空就该消失」的普通候选窗。
    private func hidePanelUnlessVoice() {
        guard !voiceSession.isActive else { return }
        panel.hidePanel()
    }

    private func toggleVoiceMode() {
        if voiceSession.isActive {
            exitVoiceMode()
            return
        }
        voiceSession.enter()
        let appearance = CandidatePanelAppearance.applying(
            settings, outputPageIndex: 0, outputPageCount: 1, total: 0)
        panel.showVoiceInput(voiceSession, appearance: appearance)
        DurnEventLog.record("voice input composer shown")
    }

    private func exitVoiceMode() {
        voiceSession.exitVoiceMode()
        panel.clearVoiceMode()
        panel.hidePanel()
        DurnEventLog.record("voice input composer exited")
    }

    private func reloadSettings() {
        settingsToken = settingsStore.changeToken()
        applySettings(settingsStore.load(), hidePanel: true)
    }

    /// 偏好应用唯一入口：切换引擎必须重建会话，其余只需重算 SessionConfiguration。
    /// `session.apply` 会重新切片 `applyPage()`，所以 pageSize 改动当轮就能改变可见行数。
    private func applySettings(_ loaded: DurnSettings, hidePanel: Bool) {
        // 用户在偏好设置里主动改了锚点，就放弃自定义拖拽位置，回到新的默认锚点。
        if loaded.panelAnchor != settings.panelAnchor { DurnPanelPosition.shared.reset() }
        let previousEngine = settings.chineseEngine
        settings = loaded
        if previousEngine != loaded.chineseEngine {
            rebuildSession()
        } else {
            var configuration = SessionConfiguration.applying(settings)
            configuration.enabledProviderIDs = pluginRegistry.enabledProviderIDs(from: settings)
            configuration.textAssistEnabled = pluginRegistry.isEnabled("programmingAssist")
            session.apply(configuration)
        }
        glossary = DurnInputController.makeGlossary(store: settingsStore, settings: settings)
        if hidePanel { hidePanelUnlessVoice() }
        DurnEventLog.record("settings reloaded in session")
    }

    /// 通知不可靠时的兜底：每次按键只做一次 stat，令牌变化才真正读盘 + 重载。
    private func syncSettingsIfNeeded() {
        let token = settingsStore.changeToken()
        guard token != settingsToken else { return }
        settingsToken = token
        // 组合中不清空输入，只重算配置；下一次按键会按新的 pageSize 重新渲染。
        applySettings(settingsStore.load(), hidePanel: session.composition.isEmpty)
    }

    private func rebuildSession() {
        nativeEngine?.deactivate()
        let built = DurnInputController.makeSession(settings: settings, runtime: runtime, plugins: pluginRegistry)
        session = built.session
        nativeEngine = built.native
        hidePanelUnlessVoice()
    }

    private func reloadRuntime() {
        runtime = try? DurnRuntime()
        rebuildSession()
    }

    // MARK: - 菜单栏

    /// IMKServer 会把这里返回的菜单挂到系统输入法菜单下。
    /// 不实现时 macOS 只弹出空菜单，视觉上就是一块没有内容的空白面板。
    public override func menu() -> NSMenu! {
        // 每次弹出都从磁盘真源重读：不能用 init 时的旧快照，否则
        // 「菜单里选了 7 个」之后勾选还停在 5。
        settings = settingsStore.load()
        settingsToken = settingsStore.changeToken()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        return DurnMenuActions.makeMenu(settings: settings, version: version)
    }

    // MARK: - Lifecycle

    public override func activateServer(_ sender: Any!) {
        // 外部用 settings.json、defaults 或设置窗口改过偏好时，重新激活即生效。
        settingsToken = settingsStore.changeToken()
        applySettings(settingsStore.load(), hidePanel: false)
        session.reset()
        // Durn 激活时 Caps Lock 可能已经是亮的；把它作为电平基线记下来，
        // 否则系统紧接着投递的一次 flagsChanged 会被误判成「刚按下」而切错模式。
        let currentFlags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        lastFlags = currentFlags
        lastCapsLockState = DurnCapsLockFlagState(
            capsLock: currentFlags.contains(.capsLock),
            shift: currentFlags.contains(.shift),
            otherFunctionalModifiers: !currentFlags.subtracting(
                [.shift, .capsLock, .function, .numericPad]).isEmpty)
        hidePanelUnlessVoice()
        super.activateServer(sender)
    }

    public override func deactivateServer(_ sender: Any!) {
        if let textClient = sender as? IMKTextInput, !session.composition.isEmpty {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
        session.reset()
        hidePanelUnlessVoice()
        super.deactivateServer(sender)
    }

    public override func inputControllerWillClose() {
        hidePanelUnlessVoice()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        observers.removeAll()
        distributedObservers.removeAll()
        super.inputControllerWillClose()
    }

    public override func commitComposition(_ sender: Any!) {
        // 系统在「切换输入源 / 宿主失焦」时调用。此前这里 handle(space) 会把首个候选
        // 强制上屏，用户尚未选词就被插入文本。正确做法是不主动插入任何内容：
        // marked text 的归宿由宿主应用决定，这里只重置会话并隐藏面板。
        session.reset()
        hidePanelUnlessVoice()
    }

    // MARK: - Key handling

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event else { return false }
        if event.type == .flagsChanged { return handleFlagsChanged(event, client: sender) }
        guard event.type == .keyDown else { return false }
        guard let textClient = sender as? IMKTextInput else { return false }
        // 跨进程 / 通知丢失 / 用户直接改 JSON 的兜底：每次按键一次 stat，令牌变了才读盘。
        syncSettingsIfNeeded()
        let quickSnapshot = eventSnapshot(for: event)
        // K-039：四个动作（Ctrl+A / Command+S / Ctrl+1 / Ctrl+Command+S）
        // 必须在「control / command 一律放行」之前判定。分发器真读设置：
        // 关掉的动作直接放行；Ctrl+A 没有明确翻译意图也放行给宿主行首。
        // 键码与修饰键只认 DurnHotKeyCatalog，避免界面文案与实际绑定不一致。
        if let hotKey = DurnHotKeyCatalog.resolve(quickSnapshot) {
            return DurnHotKeyDispatcher.perform(hotKey, source: .imk)
        }
        // K-041：功能直达快捷键（Ctrl+Option+字母）同样必须在
        // 「control / command 一律放行」之前判定。菜单项与这里共用同一个
        // selector；命中即消费按键，避免组合键漏给宿主产生乱码。
        if let shortcut = DurnFunctionShortcutCatalog.resolve(quickSnapshot) {
            _ = DurnFunctionShortcutDispatcher.perform(shortcut)
            return true
        }
        guard var input = DurnInputController.keyInput(for: quickSnapshot) else { return false }
        // 语音模式下 Esc 是「返回键盘输入」的稳定入口；面板上的按钮是等价入口。
        if voiceSession.isActive, input.key == "escape" {
            exitVoiceMode()
            return true
        }

        // Control+Space 通常被系统输入源切换截获；若用户明确选择它，尽力映射为会话的切换键。
        if settings.modeSwitchShortcut == .controlSpace,
           input.key == "space", input.modifiers.contains(.control) {
            input = KeyInput(key: "space", modifiers: [.option])
        }
        if input.modifiers.contains(.command) || input.modifiers.contains(.control) {
            return false
        }

        let output = session.handle(input)
        guard output.handled else { return false }
        if let caret = caretRect(for: textClient) { lastCaretRect = caret }
        apply(output, to: textClient)
        return true
    }

    /// K-037：Caps Lock 中英互切。三个旧缺陷在这里一次性收口：
    ///  ① 不再依赖 modeSwitchShortcut 设置，默认就生效；
    ///  ② Caps Lock 是电平开关，开→关、关→开两个边沿都算一次切换（旧实现只认上升沿，
    ///     用户按两下只切一次）；同一状态被系统重复投递 flagsChanged 时不会误切；
    ///  ③ 切换走 switchToFreshMode → apply，宿主输入框里的 marked text 真的被清空。
    /// 旧的「单击 Shift」设置仍然生效，但要与 Caps Lock 边沿互斥，避免一次按键切两次。
    private func handleFlagsChanged(_ event: NSEvent, client sender: Any?) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let capsNow = flags.contains(.capsLock)
        let currentState = DurnCapsLockFlagState(
            capsLock: capsNow,
            shift: flags.contains(.shift),
            otherFunctionalModifiers: !flags.subtracting(
                [.shift, .capsLock, .function, .numericPad]).isEmpty)
        let reason = DurnCapsLockPolicy.decide(
            previous: lastCapsLockState, current: currentState,
            shiftShortcutEnabled: settings.modeSwitchShortcut == .shift)
        lastCapsLockState = currentState
        lastFlags = flags
        guard reason != .none else { return false }

        // 旧的「单击 Shift」保留 0.35s 去抖；Caps Lock 是真实电平，
        // 不加时间窗，快速连按两下必须切两次（回到原模式），不会被吞掉。
        if reason == .shiftShortcut {
            let now = Date().timeIntervalSinceReferenceDate
            guard now - lastModeSwitchAt > 0.35 else { return false }
            lastModeSwitchAt = now
        }
        switchToFreshMode(client: sender)
        return true
    }

    /// 中英互切的唯一执行入口：会话状态、输出脚本硬约束、宿主 marked text、
    /// 候选窗与语音 composer 一起收口，杜绝「切了模式但拼音还留在输入框」。
    private func switchToFreshMode(client sender: Any?) {
        let target = DurnCapsLockPolicy.targetMode(current: session.configuration.mode)
        let output = session.switchToFreshMode(target,
                                               chineseOutputScript: settings.outputScript)
        // 语音 composer 也是「任意输入状态」之一：切模式必须退回键盘输入。
        if voiceSession.isActive { exitVoiceMode() }
        if let textClient = sender as? IMKTextInput {
            // apply 内会走 DurnCapsLockHostSync，把 output.composition（空串）
            // 真正写进宿主 marked text；候选为空时同步隐藏候选窗。
            apply(output, to: textClient)
        }
        panel.hidePanel()
        DurnEventLog.record("caps lock mode switch -> \(target.rawValue)")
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
            panelVisible: panel.isVisible,
            mode: session.configuration.mode
        )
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

        // composer 选词态：`-` ≡ ↑、`=` ≡ ↓（用户 2026-11-26 要求）。
        // 判定只看真实的会话与面板状态：候选池为空 / 面板已隐藏时仍是普通输入，
        // 所以 `my-file.md` 里的连字符照旧按标点分段提交，不会被吞掉。
        let selectionActive = candidateSelectionActive(
            candidateCount: snapshot.candidateCount, panelVisible: snapshot.panelVisible)
        let directional = selectionActive
            ? KeyEventMapper.directionalKey(for: snapshot.keyCode,
                                            characters: normalized.characters,
                                            modifiers: normalized.modifiers)
            : nil

        // 组合串非空时标点优先：keyCode 27 / 24 原本映射成 -/= 分页键，
        // 但在 www.baidu.com / my-file.md 这类输入里必须按标点分段提交。
        // 选词态下的 -/= 已确定是方向键，必须跳过标点分支。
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
            candidateSelectionActive: selectionActive
        )
    }

    // MARK: - Rendering

    private func apply(_ output: SessionOutput, to textClient: IMKTextInput) {
        // K-038：只把用户真正上屏的文本计入个性化特征（邮箱域名 / 网址 / 命令）。
        // 组合串、预览、候选列表都不写；文件 0600 且只在本机，不进事件日志、不联网。
        if let committed = output.committedText, !committed.isEmpty {
            _ = DurnInputPersonalizationStore.record(committed)
        }
        // 选词反馈只写本机文件，不联网、不随同步上传；内容变化时立即落盘。
        let policy = session.selectionPolicy
        if policy != lastSavedSelectionPolicy {
            SelectionRankingStore.save(policy)
            lastSavedSelectionPolicy = policy
            nativeEngine?.setLearnScale(
                policy.parameters.globalLearnEnabled ? policy.parameters.globalLearnScale : 0
            )
        }
        let model = session.continuousInput
        if model != lastSavedContinuousModel {
            ContinuousInputStore.save(model)
            lastSavedContinuousModel = model
        }
        for learning in session.takeCorrectionLearnings() {
            PinyinHabitStore.record(raw: learning.raw, corrected: learning.corrected)
        }
        // 达到确认门槛的新词：注入原生引擎索引，并落到 SQLite 个人词库以便重启后仍在。
        for entry in session.takeBondInjections() {
            nativeEngine?.addUserEntries([
                (word: entry.word, reading: entry.reading, abbrev: nil,
                 frequency: entry.frequency, type: Int32(1))
            ])
            let row = DictionaryEntry(
                id: "bond_\(entry.reading)_\(entry.word)",
                word: entry.word, reading: entry.reading,
                abbreviation: nil, frequency: Int(entry.frequency)
            )
            _ = try? runtime?.dictionaryRepository.upsert(row)
        }
        // K-037：marked text 同步走唯一真函数，控制器与诊断探针共用，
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

        // 语音模式下宿主仍可正常打字上屏，但 composer 不能被普通候选列表覆盖。
        if voiceSession.isActive { return }
        if output.candidates.isEmpty {
            hidePanelUnlessVoice()
            return
        }

        // 右侧详情：Tab 展开时由会话给出；默认选中候选即展开（用户可在设置中关闭）。
        let detail: CandidateDetail? = output.detail ?? {
            guard let candidate = output.candidates.indices.contains(output.selectedIndex)
                ? output.candidates[output.selectedIndex] : nil else { return nil }
            return CandidateDetail(candidate: candidate, availableActions: candidate.actions)
        }()
        let appearance = CandidatePanelAppearance.applying(
            settings,
            outputPageIndex: output.pageIndex,
            outputPageCount: output.pageCount,
            total: output.totalCandidateCount
        )
        panel.show(
            candidates: output.candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: glossary,
            appearance: appearance,
            caretRect: lastCaretRect,
            focus: output.focus,
            relatedCandidates: output.relatedCandidates,
            relatedSelectedIndex: output.relatedSelectedIndex,
            correctionHint: output.correctionHint,
            composition: output.composition
        )
    }

    /// ② 全局词频学习可由策略关闭；开启时也只按缩放系数作为弱先验。
    private func learnFromCommit(_ candidate: Candidate) {
        guard session.selectionPolicy.parameters.globalLearnEnabled,
              candidate.metadata.source == "durn.native" else { return }
        nativeEngine?.learn(word: ScriptNormalizer.normalizedText(
            candidate.content.primary, script: .simplified
        ))
    }

    private func commitCandidate(at index: Int) {
        let candidates = session.candidates
        guard candidates.indices.contains(index), let textClient = client() else { return }
        let candidate = candidates[index]
        let output = session.commit(candidate)
        // 用户确认上屏即写回词频：原生引擎会提升该词在后续同音候选中的排序。
        if candidate.metadata.source == "durn.native" {
            learnFromCommit(candidate)
        }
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
        // commitRelated 会清空相关候选，先取回词再做词频回写。
        let candidate = session.relatedCandidates[index]
        let output = session.commitRelated(at: index)
        guard output.handled else { return }
        if candidate.metadata.source == "durn.native" {
            learnFromCommit(candidate)
        }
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
                if candidate.metadata.source == "durn.native" {
                    learnFromCommit(candidate)
                }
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

    private func caretRect(for textClient: IMKTextInput) -> NSRect? {
        var rect = NSRect.zero
        // 用当前选区位置而不是硬编码 0：组合串变长后，光标矩形必须跟随插入点。
        let index = textClient.selectedRange().location
        let attributes = textClient.attributes(forCharacterIndex: index, lineHeightRectangle: &rect)
        guard attributes != nil, !rect.isEmpty, rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }
        return rect
    }
}
