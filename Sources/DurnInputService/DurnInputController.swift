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
    private var lastFlags: NSEvent.ModifierFlags = []
    private var lastModeSwitchAt: TimeInterval = 0
    private var lastSavedSelectionPolicy: SelectionRankingPolicy?
    private var lastSavedContinuousModel: ContinuousInputModel?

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
        super.init(server: server, delegate: delegate, client: inputClient)
        wirePanel()
        wireNotifications()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        nativeEngine?.deactivate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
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
        observers.append(center.addObserver(forName: DurnMenuActions.toggleModeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.session.setMode(self.session.configuration.mode == .chinese ? .english : .chinese)
            self.panel.hidePanel()
            DurnEventLog.record("session mode switched")
        })
        observers.append(center.addObserver(forName: DurnMenuActions.reloadDataNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadRuntime()
        })
        observers.append(center.addObserver(forName: DurnMenuActions.showAboutNotification, object: nil, queue: .main) { _ in
            DurnSettingsWindowController.shared.show(tab: .about)
        })
        observers.append(center.addObserver(forName: AppearanceManager.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // 系统外观变化或用户切换主题时，已显示的候选面板必须重设 CGColor 快照。
            self?.panel.refreshTheme()
        })
    }

    private func reloadSettings() {
        let previousEngine = settings.chineseEngine
        settings = settingsStore.load()
        // 切换中文引擎必须重建会话：只 apply configuration 不会替换 chineseEngine 实例。
        if previousEngine != settings.chineseEngine {
            rebuildSession()
        } else {
            var configuration = SessionConfiguration.applying(settings)
            configuration.enabledProviderIDs = pluginRegistry.enabledProviderIDs(from: settings)
            session.apply(configuration)
        }
        glossary = DurnInputController.makeGlossary(store: settingsStore, settings: settings)
        panel.hidePanel()
        DurnEventLog.record("settings reloaded in session")
    }

    private func rebuildSession() {
        nativeEngine?.deactivate()
        let built = DurnInputController.makeSession(settings: settings, runtime: runtime, plugins: pluginRegistry)
        session = built.session
        nativeEngine = built.native
        panel.hidePanel()
    }

    private func reloadRuntime() {
        runtime = try? DurnRuntime()
        rebuildSession()
    }

    // MARK: - 菜单栏

    /// IMKServer 会把这里返回的菜单挂到系统输入法菜单下。
    /// 不实现时 macOS 只弹出空菜单，视觉上就是一块没有内容的空白面板。
    public override func menu() -> NSMenu! {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        return DurnMenuActions.makeMenu(settings: settings, version: version)
    }

    // MARK: - Lifecycle

    public override func activateServer(_ sender: Any!) {
        // 外部用 defaults 或设置窗口改过偏好时，重新激活即生效。
        let previousEngine = settings.chineseEngine
        let loaded = settingsStore.load()
        settings = loaded
        if previousEngine != loaded.chineseEngine {
            rebuildSession()
        } else {
            var configuration = SessionConfiguration.applying(settings)
            configuration.enabledProviderIDs = pluginRegistry.enabledProviderIDs(from: settings)
            session.apply(configuration)
        }
        session.reset()
        panel.hidePanel()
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
        panel.hidePanel()
        super.deactivateServer(sender)
    }

    public override func inputControllerWillClose() {
        panel.hidePanel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        super.inputControllerWillClose()
    }

    public override func commitComposition(_ sender: Any!) {
        // 系统在「切换输入源 / 宿主失焦」时调用。此前这里 handle(space) 会把首个候选
        // 强制上屏，用户尚未选词就被插入文本。正确做法是不主动插入任何内容：
        // marked text 的归宿由宿主应用决定，这里只重置会话并隐藏面板。
        session.reset()
        panel.hidePanel()
    }

    // MARK: - Key handling

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event else { return false }
        if event.type == .flagsChanged { return handleFlagsChanged(event) }
        guard event.type == .keyDown else { return false }
        guard let textClient = sender as? IMKTextInput else { return false }
        guard var input = keyInput(for: event) else { return false }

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

    /// 单独按 Shift / Caps Lock 切换中英：只在「从无到有」的边沿触发，避免松手再次切换。
    private func handleFlagsChanged(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let previous = lastFlags
        lastFlags = flags
        guard settings.modeSwitchShortcut == .shift || settings.modeSwitchShortcut == .capsLock else { return false }
        let target: NSEvent.ModifierFlags = settings.modeSwitchShortcut == .capsLock ? .capsLock : .shift
        guard !previous.contains(target), flags.contains(target) else { return false }
        let others = flags.subtracting(target).subtracting([.function, .numericPad])
        guard others.isEmpty else { return false }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastModeSwitchAt > 0.35 else { return false }
        lastModeSwitchAt = now
        session.setMode(session.configuration.mode == .chinese ? .english : .chinese)
        panel.hidePanel()
        return true
    }

    private func keyInput(for event: NSEvent) -> KeyInput? {
        var modifiers: KeyEventModifiers = []
        var mapped: Set<KeyModifier> = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) { modifiers.insert(.shift); mapped.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control); mapped.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option); mapped.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command); mapped.insert(.command) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock); mapped.insert(.capsLock) }

        // 组合串非空时标点优先：keyCode 27 / 24 原本映射成 -/= 翻页键，
        // 但在 www.baidu.com / my-file.md 这类输入里必须按标点分段提交。
        // event.characters 保留 Shift 后的真实符号（Shift+1 → "!"）。
        if !session.composition.isEmpty,
           let symbol = event.characters, symbol.count == 1,
           KeyInput(key: symbol).isPunctuation {
            return KeyInput(key: symbol, modifiers: mapped)
        }
        return KeyEventMapper.keyInput(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            characters: event.characters,
            modifiers: modifiers,
            preserveCase: session.configuration.mode == .english
        )
    }

    // MARK: - Rendering

    private func apply(_ output: SessionOutput, to textClient: IMKTextInput) {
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
        if let committed = output.committedText, !committed.isEmpty {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            textClient.insertText(committed, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            let composition = output.composition
            textClient.setMarkedText(
                composition,
                selectionRange: NSRange(location: (composition as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }

        if output.candidates.isEmpty {
            panel.hidePanel()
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
            correctionHint: output.correctionHint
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
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(candidate.content.primary, forType: .string)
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
