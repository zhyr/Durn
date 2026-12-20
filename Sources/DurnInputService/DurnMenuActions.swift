import AppKit
import Darwin
import Security
import DurnCore
import DurnPlugins
import DurnProtocol
import DurnSync

/// 输入法菜单（菜单栏 → 输入法图标 → 启椟 Durn）的动作目标。
/// IMKServer 会通过 IMKInputController.menu() 把这份菜单挂到系统输入法菜单下。
///
/// 2026-11-26 K-026 重构：此前版本标题子菜单与主菜单各生成了一整套
/// 「偏好设置 / 每页候选数 / 显示 AI 助手 / 两个 Prompt 配置」，共 6 组原样重复；
/// 勾选只在 makeMenu 构造时按入参算一次，点完菜单不会移动勾选，看起来就是「设置无效」。
///
/// 现在遵循单一真源（single source of truth）：
///  · 每个配置在整个菜单树里**只出现一次**；版本标题退化为纯展示行；
///  · 每个有状态的项用 `kind:value` 的 representedObject 声明语义，
///    动作解析与 `menuNeedsUpdate` 刷新共用同一个 `state(for:)` 函数；
///  · 每次弹出菜单、以及每次点击动作后，都从 `DurnSettingsStore` 重读偏好并刷新整棵树；
///  · 系统输入法菜单自带的「显示表情与符号 / 显示虚拟键盘 / 隐藏输入法名称 / 打开键盘设置」
///    由 macOS 提供，Durn 不再重复实现一份（此前截图底部那份重复即来自这里）；
///  · 规划中能力不出现在可操作菜单里，只在偏好设置「插件」页如实标注。
public final class DurnMenuActions: NSObject, NSMenuDelegate {
    public static let shared = DurnMenuActions()

    /// 菜单用途。系统输入法菜单由 TextInputMenuAgent 跨进程托管，只可靠回投一级项；
    /// 因此系统菜单只放精简入口，完整分组/多级结构在 Durn 进程内用自有 NSMenu 弹出。
    public enum MenuScope {
        /// 返回给系统宿主：必须是单层，不能依赖二级子菜单。
        case systemInput
        /// 进程内自有 NSMenu：支持多级子菜单与完整分组。
        case functionPanel
    }

    static let toggleModeNotification = Notification.Name("com.durn.menu.toggleMode")
    static let reloadDataNotification = Notification.Name("com.durn.menu.reloadData")
    /// 跨进程数据变更：偏好设置里的独立进程写完个人词库 / 短语后，
    /// IMK 进程收不到 NotificationCenter.default，必须用分布式通知触发重建。
    static let dataDidChangeDistributedNotification = Notification.Name("com.durn.data.didChange")
    static let showAboutNotification = Notification.Name("com.durn.menu.showAbout")

    private var store = DurnSettingsStore()
    /// P1-2：系统命令字典里的 NSMenuItem 可能不挂在已呈现的菜单树上，
    /// 此时 `sender.menu` 为 nil，勾选刷新会静默失效。保留最后一次构造的
    /// 菜单作为刷新兜底，保证动作写盘后整棵树都从同一份偏好重算。
    private weak var lastPresentedMenu: NSMenu?
    /// 最近一次构建系统输入菜单的控制器。自有功能菜单的动作仍以它为 target，
    /// 这样点击继续走既有的 router → DurnMenuActions 链路，不另起一套动作系统。
    private weak var menuOwner: DurnInputController?
    /// 同步 / 剪贴板 / 隔空传送三个开关必须读写真实的 SyncState，而不是只写偏好标志位。
    /// 每次都按当前 store 构造：测试注入隔离 store 后，插件开关判定同步隔离，
    /// 不会沿用注入前创建的注册表（那会读回用户真机偏好）。
    private var plugins: DurnPluginRegistry {
        let registry = DurnPluginRegistry(store: store)
        registry.runtimeState = DurnSyncPluginRuntimeState()
        return registry
    }

    /// 仅供回归测试替换存储域，避免测试写改用户真机偏好；生产代码不要调用。
    /// `makeMenu` 与所有动作共用 `shared`，因此注入后整条链路都在隔离域里验证。
    public static func setStoreForTesting(_ replacement: DurnSettingsStore) {
        shared.store = replacement
    }

    // MARK: - 菜单项语义真源

    /// representedObject 统一为 `kind:value`。禁止用标题文本反推语义：
    /// 标题会本地化、会加「（规划中）」后缀，靠字符串比对刷新勾选必然出错。
    private enum MenuPayload {
        static func make(_ kind: String, _ value: String) -> String { "\(kind):\(value)" }

        static func parts(_ raw: Any?) -> (String, String)? {
            guard let raw = raw as? String else { return nil }
            let pieces = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2 else { return nil }
            return (String(pieces[0]), String(pieces[1]))
        }

        static func value(_ raw: Any?, kind: String) -> String? {
            guard let pair = parts(raw), pair.0 == kind else { return nil }
            return pair.1
        }
    }

    /// 从当前偏好推导一个菜单项应有的勾选态。返回 nil 表示该项无状态（普通动作 / 分隔符）。
    /// `makeMenu` 的初始勾选与 `menuNeedsUpdate` 的动态刷新都只走这里。
    private func state(for item: NSMenuItem, settings: DurnSettings) -> NSControl.StateValue? {
        guard let (kind, value) = MenuPayload.parts(item.representedObject) else { return nil }
        switch kind {
        case "pageSize":
            return Int(value) == settings.pageSize ? .on : .off
        case "appearance":
            return value == settings.appearanceMode.rawValue ? .on : .off
        case "script":
            return value == settings.outputScript.rawValue ? .on : .off
        case "punct":
            // 宽度是持久化的全局单一状态；默认半角，只有显式全角时勾选「全角」。
            let width: DurnPunctuationWidth = value == "full" ? .fullWidth : .halfWidth
            return settings.punctuationWidth == width ? .on : .off
        case "toggle":
            let enabled: Bool
            switch value {
            case "aiColumn": enabled = settings.showAIOptimizationColumn
            case "aiAssistant": enabled = settings.showAIAssistant
            case "pinyinCorrection": enabled = settings.pinyinCorrectionEnabled
            case "continuousBonding": enabled = settings.continuousBondingEnabled
            case "shiftUppercase": enabled = settings.shiftInsertsUppercase
            case "mixedInput": enabled = settings.mixedInputEnabled
            default: return nil
            }
            return enabled ? .on : .off
        case "fuzzy":
            return FuzzyPinyinRules.resolved(settings.enabledFuzzyPinyinRules).contains(value) ? .on : .off
        case "plugin":
            guard let descriptor = DurnBuiltInPlugins.descriptor(id: value),
                  descriptor.availability != .planned else { return nil }
            return plugins.isEnabled(value) ? .on : .off
        case "voiceMode":
            // 运行时状态（不在偏好文件里）：每次弹出菜单都要反映 composer 当前是否处于语音模式。
            return DurnVoiceInputSession.shared.isActive ? .on : .off
        default:
            return nil
        }
    }

    private func applyState(_ menu: NSMenu, _ settings: DurnSettings) {
        for item in menu.items {
            if let state = state(for: item, settings: settings) { item.state = state }
            if let submenu = item.submenu { applyState(submenu, settings) }
        }
    }

    private func rootMenu(of menu: NSMenu) -> NSMenu {
        var current = menu
        while let parent = current.supermenu { current = parent }
        return current
    }

    /// NSMenuDelegate：每次弹出都重读磁盘偏好并刷新整棵菜单树（含所有子菜单）。
    /// 这样「菜单里选了 7 个」之后，勾选会立刻从 5 移到 7，不再需要重启输入法。
    public func menuNeedsUpdate(_ menu: NSMenu) {
        applyState(rootMenu(of: menu), store.load())
    }

    /// 动作写盘后立刻刷新：不依赖「下一次弹出菜单」，用户当场就能看到勾选变化。
    private func refresh(from sender: NSMenuItem?) {
        let menu = sender?.menu ?? lastPresentedMenu
        guard let menu else { return }
        applyState(rootMenu(of: menu), store.load())
    }

    private func commit(_ settings: DurnSettings, event: String, sender: NSMenuItem?) {
        guard store.save(settings) else {
            DurnEventLog.record("settings save failed")
            return
        }
        DurnEventLog.record(event)
        refresh(from: sender)
    }

    private func payload(_ sender: NSMenuItem, kind: String) -> String? {
        MenuPayload.value(sender.representedObject, kind: kind)
    }

    /// P1-3：同一点击可能同时走 AppKit target/action 与 IMK doCommand 两条路。
    /// 开关类动作若执行两次会互相抵消，用户看到「点了没反应」。
    /// 这里按动作 + payload 做 50ms 幂等窗口，只抑制同一次投递的重复，
    /// 不影响用户真实的连续点击（间隔远大于 50ms）。
    private static var lastActionTimes: [String: TimeInterval] = [:]
    private func shouldSuppressDuplicate(_ key: String, sender: NSMenuItem?) -> Bool {
        // 必须带上菜单项对象身份：同一次点击的两条投递路径拿到的是同一个
        // NSMenuItem；不同菜单实例/不同测试轮次的同类点击则不能互相抑制。
        let identity = sender.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        let fullKey = "\(key)|\(identity)"
        let now = Date().timeIntervalSinceReferenceDate
        if let last = Self.lastActionTimes[fullKey], now - last < 0.05 {
            DurnEventLog.record("duplicate menu action suppressed \(key)")
            return true
        }
        Self.lastActionTimes[fullKey] = now
        return false
    }

    // MARK: - 主要入口

    @objc func openSettings(_ sender: Any? = nil) {
        DurnEventLog.record("open settings")
        DurnSettingsWindowController.shared.show(tab: .general)
    }

    /// 由 `DurnInputController.menu()` 在每次构造系统菜单时登记；
    /// 只用 weak，控制器释放后自动回退到进程内命令端点。
    func noteMenuOwner(_ owner: DurnInputController) {
        menuOwner = owner
    }

    @objc func openPlugins(_ sender: Any? = nil) {
        DurnEventLog.record("open plugins")
        DurnSettingsWindowController.shared.show(tab: .plugins)
    }

    /// P0-1：父菜单本身只负责展开，不能冒充可点入口。
    /// 每个分组都在自己的子菜单首项放一个真实设置入口，点开就是对应配置界面。
    @objc func openInputHabitSettings(_ sender: Any? = nil) {
        DurnEventLog.record("open input habit settings")
        DurnSettingsWindowController.shared.show(tab: .general)
    }

    @objc func openAIOptimizationSettings(_ sender: Any? = nil) {
        DurnEventLog.record("open AI optimization settings")
        DurnSettingsWindowController.shared.show(tab: .candidates)
    }

    @objc func openDataPersonalizationSettings(_ sender: Any? = nil) {
        DurnEventLog.record("open data personalization settings")
        DurnSettingsWindowController.shared.show(tab: .data)
    }

    @objc func openSync(_ sender: Any? = nil) {
        DurnEventLog.record("open sync")
        DurnSettingsWindowController.shared.show(tab: .sync)
    }

    /// 录音笔笔记：打开界面 1（真实检测权限 / 设备 / 可用性）。
    @objc func openRecorder(_ sender: Any? = nil) {
        DurnEventLog.record("open recorder")
        DurnRecorderWindowController.shared.show()
    }

    /// 隔空传送：界面 1 列真实设备与功能，界面 2 生成 6 位 / 5 分钟连接码。
    @objc func openAirTransfer(_ sender: Any? = nil) {
        DurnEventLog.record("open air transfer")
        DurnAirTransferWindowController.shared.show()
    }

    /// 剪贴板历史（K-032）：复用 Perch 的列表 / 保存 / 搜索机制。
    /// 打开窗口本身是一次明确授权；首次打开会启动 0.5s 轮询，之后尊重用户的暂停选择。
    @objc public func openClipboardHistory(_ sender: Any? = nil) {
        DurnEventLog.record("open clipboard history")
        DurnClipboardHistoryWindowController.shared.show()
    }

    /// 听写：按一次开始听，再按一次结束并直接写入当前输入框。
    /// 菜单 action 与 IMKInputController 在同一个 IMK 进程（K-026 已确认），
    /// 因此进程内通知即可生效，不需要 DistributedNotificationCenter。
    ///
    /// 实机反馈：菜单点击必须总有可见结果。没有活动输入上下文时，
    /// 悬浮条没有可锚定的光标——这里明确提示，绝不静默无反应。
    @objc func toggleVoiceInput(_ sender: Any? = nil) {
        DurnEventLog.record("toggle voice input mode")
        // 语音能力本身已交付：即使旧偏好里把它记成关闭，点击菜单也直接启用并继续，
        // 不再出现「授权通过但点了没反应」。
        if !plugins.isEnabled("voiceInput") {
            plugins.setEnabled("voiceInput", true)
        }
        let wasActive = DurnVoiceInputSession.shared.isActive
        NotificationCenter.default.post(name: DurnVoiceInputActions.toggleNotification, object: nil)
        let active = DurnVoiceInputSession.shared.isActive
        if active == wasActive {
            // 状态没变说明没有活动输入上下文（或事件没被任何控制器接收）。
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: .warning, title: "没有可以听写的输入框",
                detail: "先把光标放进能打字的地方，再按 ⌃⌥V",
                source: "voice-input"))
            return
        }
        // 开始听写由悬浮条本身反馈（它就在光标旁边）；
        // 结束的提示由控制器在结果出来时统一给，这里不重复弹同一个状态。
    }

    /// 放弃用户拖拽过的候选窗位置，回到偏好设置里的默认锚点。
    @objc func resetPanelPosition(_ sender: Any? = nil) {
        DurnPanelPosition.shared.reset()
        DurnEventLog.record("panel position reset")
    }

    @objc func showAbout(_ sender: Any? = nil) {
        DurnEventLog.record("open about")
        DurnSettingsWindowController.shared.show(tab: .about)
    }

    @objc func openDictionary(_ sender: Any? = nil) {
        DurnEventLog.record("open dictionary manager")
        DurnSettingsWindowController.shared.showData(kind: "dictionary")
    }

    /// K-033：旧的「编辑自定义短语…」入口改指向真实管理窗口。
    /// 原先只打开设置页 .data（只有增 / 删，不能编辑），属于「有动作但效果不完整」。
    @objc public func openPhrases(_ sender: Any? = nil) {
        DurnEventLog.record("open snippet library from phrase entry")
        DurnSnippetLibraryWindowController.shared.show()
    }

    /// K-034：截图 / 截图翻译 / 录屏的窗口入口。
    /// 三者是三种不同操作，菜单与快捷键各自独立，不能合并成一个「截图 / 翻译 / 录屏…」。
    /// 权限挂在 Durn 输入进程内，不另起 helper；所有文件只写本机。
    /// 2026-11-30 修正：菜单点击不再只打开窗口，而是与文档约定的快捷键执行同一动作。
    @objc public func performScreenshotHotKey(_ sender: Any? = nil) {
        let outcome = DurnCaptureHotKeyActions.perform(.screenshot)
        DurnEventLog.record("menu screenshot ok=\(outcome.ok)")
        // 抓屏已异步化：立即结果为空，由后台完成回调统一提示。
        guard !outcome.note.isEmpty else { return }
        DurnNoticeCenter.shared.show(DurnNotice(
            kind: .inferred(from: outcome.ok ? "截图已保存" : outcome.note),
            title: outcome.note,
            detail: outcome.path.isEmpty ? nil : outcome.path,
            source: "menu-capture"))
    }

    @objc public func performScreenTranslateHotKey(_ sender: Any? = nil) {
        DurnEventLog.record("menu screen translate")
        // 与 Command+S 完全同一条真实链路：抓屏 → 落盘 → Vision OCR → 系统翻译 → LLM 兜底。
        Task { @MainActor in
            await DurnQuickTranslateCenter.shared.run(action: .screenshot, source: .menu)
        }
    }

    @objc public func performScreenRecordingHotKey(_ sender: Any? = nil) {
        let outcome = DurnCaptureHotKeyActions.perform(.screenRecording)
        DurnEventLog.record("menu screen recording ok=\(outcome.ok)")
        // 停止录屏改为异步：立即结果为空，由后台完成回调统一提示，这里不能重复弹「成功」。
        guard !outcome.note.isEmpty else { return }
        DurnNoticeCenter.shared.show(DurnNotice(
            kind: .inferred(from: outcome.ok ? "录屏已开始" : outcome.note),
            title: outcome.note,
            detail: outcome.path.isEmpty ? nil : outcome.path,
            source: "menu-recording"))
    }

    /// 操作类入口被点击即视为启用对应插件：旧偏好里的 false 不再让入口「点了没反应」。
    private func ensurePluginEnabled(_ id: String) {
        guard !plugins.isEnabled(id) else { return }
        plugins.setEnabled(id, true)
    }

    /// AI 插件是操作类入口：直接打开窗口，不落到偏好设置页。
    @objc public func openAIAssistant(_ sender: Any? = nil) {
        ensurePluginEnabled("aiAssistant")
        DurnEventLog.record("open ai assistant")
        DurnAIWorkbenchWindowController.shared.show(mode: .rewrite)
    }

    @objc public func openPromptExecution(_ sender: Any? = nil) {
        ensurePluginEnabled("promptExecution")
        DurnEventLog.record("open prompt execution")
        DurnAIWorkbenchWindowController.shared.show(mode: .execute)
    }

    @objc public func openSemanticRecall(_ sender: Any? = nil) {
        ensurePluginEnabled("semanticRecall")
        DurnEventLog.record("open semantic recall")
        DurnSemanticRecallWindowController.shared.show()
    }

    @objc public func openPluginEcosystem(_ sender: Any? = nil) {
        ensurePluginEnabled("pluginEcosystem")
        DurnEventLog.record("open plugin ecosystem")
        DurnPluginEcosystemWindowController.shared.show()
    }

    /// K-039：四个动作快捷键配置与快速翻译结果的唯一一级入口。
    /// 窗口里可查看每一级真实状态、编辑原文 / 译文、复制、上屏、清空，
    /// 并逐项启停 / 全局化 Ctrl+A、Command+S、Ctrl+1、Ctrl+Command+S。
    @objc public func openQuickTranslate(_ sender: Any? = nil) {
        DurnEventLog.record("open quick translate")
        DurnQuickTranslateWindowController.shared.show()
    }

    /// K-038：编程优化插件的唯一一级入口（开关在偏好设置 → 插件，这里看数据与试跑）。
    @objc public func openTextAssist(_ sender: Any? = nil) {
        DurnEventLog.record("open text assist")
        DurnTextAssistWindowController.shared.show()
    }

    /// K-036：AI API 配置与服务联通的唯一一级入口。
    /// 同一份配置驱动 K-034 三通道与 K-035 LLM 兜底，不另设第二套配置。
    @objc public func openAIConfig(_ sender: Any? = nil) {
        DurnEventLog.record("open ai config")
        DurnAIConfigWindowController.shared.show()
    }

    /// K-033：提示词 / 常用语的唯一一级入口。
    @objc public func openSnippetLibrary(_ sender: Any? = nil) {
        DurnEventLog.record("open snippet library")
        DurnSnippetLibraryWindowController.shared.show()
    }

    @objc func openLogs(_ sender: Any? = nil) {
        DurnEventLog.record("open log")
        DurnEventLog.reveal()
    }

    @objc func toggleMode(_ sender: Any? = nil) {
        DurnEventLog.record("toggle input mode")
        NotificationCenter.default.post(name: DurnMenuActions.toggleModeNotification, object: nil)
    }

    @objc func reloadData(_ sender: Any? = nil) {
        DurnEventLog.record("reload user data")
        NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
        DistributedNotificationCenter.default().post(
            name: DurnMenuActions.dataDidChangeDistributedNotification, object: nil)
    }

    @objc func openDataFolder(_ sender: Any? = nil) {
        DurnEventLog.record("open data folder")
        let url = URL(fileURLWithPath: DurnDataPaths.root, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    // MARK: - 偏好写入（每项都写盘 + 广播 + 刷新勾选）

    @objc func setCandidateCount(_ sender: NSMenuItem) {
        // 兼容旧调用方可能塞 NSNumber 的情况；新菜单一律用 `pageSize:N`。
        var number = payload(sender, kind: "pageSize").flatMap(Int.init)
            ?? (sender.representedObject as? NSNumber)?.intValue
        // 系统输入法菜单在部分版本会丢掉 representedObject；按「每页候选数」
        // 子菜单里的位置兜底（固定 1...10，位置即数值），绝不按标题文本猜测。
        if number == nil, let menu = sender.menu {
            let items = menu.items.filter { $0.action == #selector(setCandidateCount(_:)) }
            if let index = items.firstIndex(where: { $0 === sender }) { number = index + 1 }
        }
        guard let number else {
            DurnEventLog.record("candidate page size action without payload")
            return
        }
        if shouldSuppressDuplicate("pageSize:\(number)", sender: sender) { return }
        var settings = store.load()
        settings.pageSize = number
        // 候选池必须至少铺得满一页，否则「设置 7 个」在候选池只有 5 条时仍看不出变化。
        settings.maxCandidates = max(settings.maxCandidates, number)
        commit(settings, event: "candidate page size = \(number)", sender: sender)
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "appearance"),
              let mode = DurnAppearanceMode(rawValue: raw) else { return }
        if shouldSuppressDuplicate("appearance:\(raw)", sender: sender) { return }
        var settings = store.load()
        settings.appearanceMode = mode
        commit(settings, event: "appearance = \(raw)", sender: sender)
    }

    @objc func setOutputScript(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "script"),
              let script = DurnOutputScript(rawValue: raw) else { return }
        if shouldSuppressDuplicate("script:\(raw)", sender: sender) { return }
        var settings = store.load()
        settings.outputScript = script
        // 输出模式与默认输入模式同步，避免「选了简体却还是英文输入」这类错配。
        settings.defaultMode = script == .english ? .english : .chinese
        commit(settings, event: "output script = \(raw)", sender: sender)
        // 简繁/英文输出是全局状态，菜单里切换后立刻在 composer 位置给出结果，
        // 不再只靠菜单勾选状态让用户猜有没有生效。
        let detail: String
        switch script {
        case .simplified: detail = "候选与上屏已切换为简体字形"
        case .traditional: detail = "候选与上屏已切换为繁体字形"
        case .english: detail = "候选与上屏只保留英文字母与数字"
        }
        DurnNoticeCenter.shared.show(DurnNotice(kind: .info, title: script.displayName,
                                                detail: detail, source: "output-script"))
    }

    /// 「使用英文标点符号」= 半角；「使用全角输入」= 全角。两者互斥，
    /// 直接改写 settings 里那份中英共用的 `punctuationWidth`，与 Shift+Ctrl+. 同源。
    /// 当前菜单未挂载标点项；宽度对用户只暴露为 Shift+Ctrl+. 运行期切换。
    @objc func setPunctuationStyle(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "punct") else { return }
        if shouldSuppressDuplicate("punct:\(raw)", sender: sender) { return }
        var settings = store.load()
        settings.punctuationWidth = raw == "full" ? .fullWidth : .halfWidth
        commit(settings, event: "punctuation width = \(settings.punctuationWidth.rawValue)", sender: sender)
    }

    @objc func toggleAIColumn(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:aiColumn", sender: sender) { return }
        var settings = store.load()
        settings.showAIOptimizationColumn.toggle()
        if !settings.showAIOptimizationColumn { settings.showAIAssistant = false }
        commit(settings, event: "AI column = \(settings.showAIOptimizationColumn)", sender: sender)
    }

    @objc func toggleAIAssistant(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:aiAssistant", sender: sender) { return }
        var settings = store.load()
        settings.showAIAssistant.toggle()
        if settings.showAIAssistant { settings.showAIOptimizationColumn = true }
        commit(settings, event: "AI assistant = \(settings.showAIAssistant)", sender: sender)
    }

    /// 输入习惯学习开关。两个开关都只影响本机会话召回，不触发任何网络请求。
    @objc func togglePinyinCorrection(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:pinyinCorrection", sender: sender) { return }
        var settings = store.load()
        settings.pinyinCorrectionEnabled.toggle()
        commit(settings, event: "pinyin correction = \(settings.pinyinCorrectionEnabled)", sender: sender)
    }

    @objc func toggleContinuousBonding(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:continuousBonding", sender: sender) { return }
        var settings = store.load()
        settings.continuousBondingEnabled.toggle()
        commit(settings, event: "continuous bonding = \(settings.continuousBondingEnabled)", sender: sender)
    }

    /// 模糊音逐组开关：写回同一份 settings，会话重建后由 FuzzyPinyinRules 读取。
    @objc func toggleFuzzyRule(_ sender: NSMenuItem) {
        guard let id = payload(sender, kind: "fuzzy") else { return }
        if shouldSuppressDuplicate("fuzzy:\(id)", sender: sender) { return }
        var settings = store.load()
        var enabled = FuzzyPinyinRules.resolved(settings.enabledFuzzyPinyinRules)
        if enabled.contains(id) { enabled.remove(id) } else { enabled.insert(id) }
        settings.enabledFuzzyPinyinRules = enabled
        commit(settings, event: "fuzzy rule \(id) = \(enabled.contains(id))", sender: sender)
    }

    @objc func toggleShiftUppercase(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:shiftUppercase", sender: sender) { return }
        var settings = store.load()
        settings.shiftInsertsUppercase.toggle()
        commit(settings, event: "shift uppercase = \(settings.shiftInsertsUppercase)", sender: sender)
    }

    @objc func toggleMixedInput(_ sender: NSMenuItem) {
        if shouldSuppressDuplicate("toggle:mixedInput", sender: sender) { return }
        var settings = store.load()
        settings.mixedInputEnabled.toggle()
        commit(settings, event: "mixed input = \(settings.mixedInputEnabled)", sender: sender)
    }

    /// 打开本机个性化调频词表；首次使用会放一份带格式说明的模板。
    @objc func openPersonalFrequency(_ sender: Any? = nil) {
        let url = PersonalFrequency.ensureUserTemplate()
        NSWorkspace.shared.activateFileViewerSelecting([url])
        DurnEventLog.record("open personal frequency table")
    }

    /// 打开本机习惯模型文件供用户检查 / 手工调参（不上传、不随同步外发）。
    @objc func openBehaviorModel(_ sender: Any? = nil) {
        let url = ContinuousInputStore.fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            ContinuousInputStore.save(ContinuousInputStore.load())
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        DurnEventLog.record("open behavior model")
    }

    @objc func configureAIPrompt(_ sender: NSMenuItem) {
        let kind = payload(sender, kind: "prompt") ?? "assistant"
        DurnSettingsWindowController.shared.showAIPromptEditor(kind: kind)
        DurnEventLog.record("configure prompt = \(kind)")
    }

    /// 插件子菜单：点击即可启停已交付的插件；规划中的能力根本不进菜单。
    @objc func togglePlugin(_ sender: NSMenuItem) {
        guard let id = payload(sender, kind: "plugin"),
              let descriptor = DurnBuiltInPlugins.descriptor(id: id),
              descriptor.availability != .planned else { return }
        if shouldSuppressDuplicate("plugin:\(id)", sender: sender) { return }
        let enabled = !plugins.isEnabled(id)
        plugins.setEnabled(id, enabled)
        DurnEventLog.record("plugin \(id) = \(enabled)")
        DurnNoticeCenter.shared.show(DurnNotice(kind: .success,
                                                title: "\(descriptor.name)\(enabled ? "已开启" : "已关闭")",
                                                source: "plugin"))
        refresh(from: sender)
    }

    @objc func resetSettings(_ sender: Any? = nil) {
        // 输入法进程里 NSAlert.runModal 会嵌套运行循环并重入按键处理，
        // 统一交给偏好设置窗口用 sheet 确认。
        DurnSettingsWindowController.shared.resetFromMenu()
    }

    // MARK: - 关于 / 更新

    @objc func checkUpdates(_ sender: Any? = nil) {
        DurnEventLog.record("check updates")
        DurnSettingsWindowController.shared.checkUpdatesFromMenu()
    }

    /// 菜单与诊断共用的「打开更新下载页」：地址来自最近一次检查写入的提示，
    /// 即飞书版本表「下载地址」列；只交给默认浏览器，不自动下载安装。
    @objc public func openUpdatePage(_ sender: Any? = nil) {
        let info = DurnBuildInfo.current
        let hint = DurnUpdateHintStore.load()
        let raw = hint?.pageURL ?? (info.releaseNotesURL.isEmpty ? info.communityURL : info.releaseNotesURL)
        openURL(raw)
        DurnEventLog.record("open update page")
    }

    @objc func openCommunity(_ sender: Any? = nil) { openURL(DurnBuildInfo.current.communityURL) }
    @objc func openFeedback(_ sender: Any? = nil) { openURL(DurnBuildInfo.current.feedbackURL) }

    /// 只放行 http(s) 与 mailto，避免配置里的错误值变成任意 scheme 调用。
    private func openURL(_ raw: String) {
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme) else {
            DurnEventLog.record("reject invalid URL scheme")
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 菜单构建

    /// 每个配置项在整棵菜单树里只有一处；勾选态由 `state(for:)` 从同一份偏好推导。
    /// `settings` 是构造时的快照（IMK 控制器传入 store.load()，测试可显式构造），
    /// 真正的实时同步由 `menuNeedsUpdate` 负责。
    /// `scope = .systemInput` 时返回精简一级入口（偏好设置 / 智能与个性化 / 插件 /
    /// 语音输入 / 数据 / 关于），因为 TextInputMenuAgent 只可靠回投一级项；
    /// 除「语音输入」是按需求直连真实动作外，其余一级项点击后直接打开偏好设置窗口并
    /// 定位到对应 tab（复用 show(tab:) 动作），不弹任何游离的自有菜单。
    /// 默认 `.functionPanel` 保留完整分组树，供进程内诊断/测试复用。
    public static func makeMenu(settings: DurnSettings, version: String? = nil,
                                target: AnyObject? = nil,
                                scope: MenuScope = .functionPanel,
                                recordForRefresh: Bool = true) -> NSMenu {
        let info = DurnBuildInfo.current
        let versionText = version ?? info.version
        let menu = NSMenu(title: "启椟 Durn")
        // 关闭自动启用：否则 AppKit 会按「有 target/action」把纯展示项重新点亮。
        menu.autoenablesItems = false
        let actions = DurnMenuActions.shared
        let itemTarget = target ?? DurnMenuCommandEndpoint.shared

        func item(
            _ title: String,
            _ action: Selector?,
            _ key: String = "",
            object: String? = nil,
            enabled: Bool = true,
            tip: String? = nil,
            shortcut: DurnFunctionShortcutID? = nil,
            modifiers: NSEvent.ModifierFlags? = nil
        ) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            // 端点经 responds/forwarding 到达 DurnMenuActions；doCommand 路由也到同一真源。
            entry.target = itemTarget
            // 不再写 tag：tag 是 IMK 宿主可见的 NSMenuItem 状态，曾导致真实菜单点击
            // 在宿主侧被静默丢弃；层级只由 menu() 构建日志按真实树深度记录。
            entry.representedObject = object ?? shortcut.map { "shortcut:\($0.rawValue)" }
            entry.state = .off
            entry.isEnabled = enabled && action != nil
            entry.toolTip = tip
            // 右侧快捷键由单一真源投影；真正的按键路由在 IMK 通道，
            // 与菜单点击共用同一个 selector，不存在两套状态。
            if let modifiers {
                entry.keyEquivalentModifierMask = modifiers
            } else if shortcut != nil {
                entry.keyEquivalentModifierMask = [.control, .option]
            }
            return entry
        }

        func parent(_ title: String, _ children: [NSMenuItem], tip: String? = nil) -> NSMenuItem {
            let sub = NSMenu(title: title)
            sub.autoenablesItems = false
            for child in children {
                sub.addItem(child)
            }
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            entry.submenu = sub
            entry.toolTip = tip
            return entry
        }

        func disabled(_ title: String) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            return entry
        }

        func payload(_ kind: String, _ value: String) -> String {
            MenuPayload.make(kind, value)
        }

        if scope == .systemInput {
            // 系统宿主只可靠回投一级项：这里绝不能挂 submenu。
            // 一级项是偏好设置的正式页面导航：点击直接打开偏好设置窗口并定位到对应
            // tab（智能与个性化→智能与个性化、插件→插件、数据→数据管理、关于→关于），
            // 复用已有的 show(tab:) 动作，不弹任何游离的自有菜单。
            // 唯一例外是「语音输入」：按用户要求它是直达动作，但它同样必须是单层项。
            menu.addItem(item("偏好设置…", #selector(DurnMenuActions.openSettings(_:)), ","))
            menu.addItem(item("智能与个性化", #selector(DurnMenuActions.openAIOptimizationSettings(_:)),
                              tip: "打开偏好设置 → 智能与个性化：AI 优化与个性化候选配置"))
            menu.addItem(item("插件", #selector(DurnMenuActions.openPlugins(_:)),
                              tip: "打开偏好设置 → 插件：语音、截图、录屏等启停与授权"))
            // 「插件」分组的直达项。这一层只能是「分组入口 + 紧邻的直达项」：
            // TextInputMenuAgent 只可靠回投一级项，嵌套 submenu 的点击会被静默丢弃，
            // 所以不能把「语音输入」放进「插件」的子菜单里。
            // 动作与 Ctrl+Option+V、进程内「插件管理…」子菜单完全同源
            // （DurnFunctionShortcutID.voice.selector → DurnMenuActions.toggleVoiceInput），
            // 不另造第二套实现。
            // 可用性：插件被旧偏好记成关闭时，动作会先启用再继续；没有活动输入上下文时
            // 明确提示而不是静默无反应，因此这里保持可点，不做「点了没反应」的禁用项。
            let voice = DurnFunctionShortcutID.voice
            let voiceBinding = DurnFunctionShortcutCatalog.binding(for: voice, settings: settings)
            let voiceKey = voiceBinding.flatMap(DurnShortcutFormatter.menuKeyEquivalent) ?? ""
            menu.addItem(item(
                voice.title, voice.selector, voiceKey,
                object: MenuPayload.make("voiceMode", "toggle"),
                tip: voiceBinding.map { "\(DurnShortcutFormatter.label(for: $0)) 直达 · \(voice.note)" }
                    ?? "未设置快捷键 · \(voice.note)",
                shortcut: voiceKey.isEmpty ? nil : voice,
                modifiers: voiceBinding.map(DurnShortcutFormatter.menuModifierMask)))
            menu.addItem(item("数据", #selector(DurnMenuActions.openDataPersonalizationSettings(_:)),
                              tip: "打开偏好设置 → 数据管理：词库、剪贴板与同步"))
            menu.addItem(.separator())
            menu.addItem(item("关于启椟 Durn", #selector(DurnMenuActions.showAbout(_:)),
                              tip: "版本、更新、社区与帮助"))
            actions.applyState(menu, settings)
            if recordForRefresh { actions.lastPresentedMenu = menu }
            menu.delegate = actions
            return menu
        }

        // ① 版本信息只放在「关于启椟 Durn」子菜单和偏好设置的关于页，菜单顶部不再占用一行。

        // ② 唯一的一级入口：偏好设置 + 四个分类父菜单。父菜单只负责分组，
        //    打开对应偏好设置页的动作放到子菜单第一条，避免「点了只展开」失去入口。
        menu.addItem(item("偏好设置…", #selector(DurnMenuActions.openSettings(_:)), ","))
        menu.addItem(item("输入习惯…", #selector(DurnMenuActions.openInputHabitSettings(_:)),
                          tip: "打开偏好设置 → 常规：输入习惯与模糊音规则"))

        func shortcutItem(_ id: DurnFunctionShortcutID, object: String? = nil) -> NSMenuItem {
            // 用户录制 / 清除后必须同步到菜单：键位文案与实际 IMK 路由共用同一份绑定。
            let binding = DurnFunctionShortcutCatalog.binding(for: id, settings: settings)
            let key = binding.flatMap(DurnShortcutFormatter.menuKeyEquivalent) ?? ""
            let mask = binding.map(DurnShortcutFormatter.menuModifierMask)
            let tip: String
            if let binding {
                tip = "\(DurnShortcutFormatter.label(for: binding)) 直达 · \(id.note)"
            } else {
                tip = "未设置快捷键 · \(id.note)"
            }
            return item(id.title, id.selector, key, object: object, tip: tip,
                        shortcut: key.isEmpty ? nil : id, modifiers: mask)
        }

        /// 四个动作热键（截图 / 截图翻译 / 复制翻译 / 录屏）。
        /// 标题、右侧字符与修饰键全部从用户生效绑定投影，菜单点击直接执行动作。
        func documentedActionItem(_ id: DurnHotKeyID,
                                  _ action: Selector,
                                  note: String) -> NSMenuItem {
            guard let binding = DurnShortcutCatalog.effectiveBinding(
                forHotKey: id, settings: settings) else {
                return item(id.title, action, "", tip: "未设置快捷键 · \(note)")
            }
            let key = DurnShortcutFormatter.menuKeyEquivalent(for: binding) ?? ""
            return item(id.title, action, key,
                        tip: "\(DurnShortcutFormatter.label(for: binding)) 直接执行 · \(note)",
                        modifiers: DurnShortcutFormatter.menuModifierMask(for: binding))
        }

        // ③ AI 增强：AI 配置、文本优化与翻译都收在 智能优化下一级。
        menu.addItem(parent("智能优化…", [
            item("偏好设置 → 智能与个性化", #selector(DurnMenuActions.openAIOptimizationSettings(_:)),
                 tip: "打开偏好设置 → 智能与个性化：第三列与 AI 助手"),
            item("AI 助手改写…", #selector(DurnMenuActions.openAIAssistant(_:)),
                 tip: "读取选中文本，用已配置模型改写 / 总结 / 扩写"),
            item("Prompt 执行…", #selector(DurnMenuActions.openPromptExecution(_:)),
                 tip: "执行提示词前会二次确认发送内容"),
            .separator(),
            shortcutItem(.aiConfig),
            shortcutItem(.textAssist),
            shortcutItem(.quickTranslate)
        ], tip: "AI 配置、文本优化与翻译"))

        // ④ 插件：语音、录音笔、截图、截图翻译、录屏各自独立入口与快捷键。
        menu.addItem(parent("插件管理…", [
            item("偏好设置 → 插件", #selector(DurnMenuActions.openPlugins(_:)),
                 tip: "打开偏好设置 → 插件：启停、授权与配置"),
            .separator(),
            shortcutItem(.voice, object: MenuPayload.make("voiceMode", "toggle")),
            shortcutItem(.recorder),
            // 需求文本：截图(Ctrl+1) / 截图翻译(Command+S) / 录屏(Ctrl+Command+S)。
            // 这三项点击即执行真实动作（截图与录屏落盘、截图翻译走 OCR + 翻译），
            // 不再只是打开配置窗口，也不再用 Ctrl+Option 字母另造一套快捷键。
            documentedActionItem(.screenshot,
                                 #selector(DurnMenuActions.performScreenshotHotKey(_:)),
                                 note: "全屏截图并保存到本机"),
            documentedActionItem(.screenshotTranslate,
                                 #selector(DurnMenuActions.performScreenTranslateHotKey(_:)),
                                 note: "截屏 OCR 后系统翻译，LLM API 兜底"),
            documentedActionItem(.screenRecording,
                                 #selector(DurnMenuActions.performScreenRecordingHotKey(_:)),
                                 note: "第一次开始、第二次停止，MOV 保存到本机"),
            item("第三方插件…", #selector(DurnMenuActions.openPluginEcosystem(_:)),
                 tip: "加载本机声明式插件包，不执行任意代码")
        ], tip: "语音、录音笔、截图、截图翻译与录屏"))

        // ⑤ 数据与个性化：同步、剪贴板、隔空传送、词库 / 短语 / 日志与重置。
        menu.addItem(parent("数据与个性化…", [
            item("偏好设置 → 数据管理", #selector(DurnMenuActions.openDataPersonalizationSettings(_:)),
                 tip: "打开偏好设置 → 数据管理"),
            item("语义召回…", #selector(DurnMenuActions.openSemanticRecall(_:)),
                 tip: "按语义查找本机提示词 / 短语 / 词典，完全离线"),
            .separator(),
            shortcutItem(.sync),
            shortcutItem(.clipboard),
            shortcutItem(.airTransfer),
            .separator(),
            shortcutItem(.snippets),
            shortcutItem(.phrases),
            shortcutItem(.frequency),
            .separator(),
            shortcutItem(.reloadData),
            shortcutItem(.dataFolder),
            shortcutItem(.logs),
            item("查看学习习惯模型…", #selector(DurnMenuActions.openBehaviorModel(_:)),
                 tip: "打开本机 continuous-input.json，可直接调整阈值参数"),
            item("恢复默认设置…", #selector(DurnMenuActions.resetSettings(_:)),
                 tip: "破坏性操作：只保留菜单点击入口，不绑定直达快捷键，避免误触清空本机偏好")
        ], tip: "同步、剪贴板、隔空传送、词库短语与日志"))

        menu.addItem(.separator())

        // ⑥ 关于：版本信息只读，更新 / 社区 / 帮助 / 关于全部收在二级菜单。
        let hint = DurnUpdateHintStore.load()
        // 与更新检查同一口径：版本更高，或同版本但 hashcode 不同（热修）。
        let hasNewer = hint.map { h in
            DurnFeishuUpdate.indicatesUpdate(remoteVersion: h.version, remoteHash: h.buildNumber,
                                             localVersion: info.version, localHash: info.versionHash)
        } ?? false
        menu.addItem(parent("关于启椟 Durn", [
            disabled("启椟 Durn \(versionText) · build \(info.buildNumber)"),
            disabled("渠道 \(info.channel) · \(info.gitCommit)"),
            .separator(),
            item("检查更新…", #selector(DurnMenuActions.checkUpdates(_:))),
            item(
                hasNewer ? "更新至最新版本 \(hint?.version ?? "")" : "更新至最新版本…",
                #selector(DurnMenuActions.openUpdatePage(_:)),
                tip: hasNewer ? "发现新版本，打开下载或发布说明页面，不会自动下载安装" : "打开发布说明 / 社区页面"
            ),
            item("访问社区", #selector(DurnMenuActions.openCommunity(_:))),
            item("帮助与反馈", #selector(DurnMenuActions.openFeedback(_:))),
            .separator(),
            item("关于启椟 Durn…", #selector(DurnMenuActions.showAbout(_:)))
        ], tip: "版本、更新、社区与帮助"))

        // 勾选态 / 插件态统一由同一份偏好推导；delegate 负责每次弹出时刷新。
        actions.applyState(menu, settings)
        if recordForRefresh { actions.lastPresentedMenu = menu }
        menu.delegate = actions
        return menu
    }

    /// 仅用于按 selector 反查 payload 的临时菜单：不能覆盖「已呈现菜单」的刷新目标。
    static func makeLookupMenu() -> NSMenu {
        makeMenu(settings: DurnSettingsStore().load(), recordForRefresh: false)
    }
}

/// 数据目录路径在 InputService 侧单独提供，避免仅为取路径而链接整个 DurnStorage 模块。
public enum DurnDataPaths {
    public static var root: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn", isDirectory: true).path
    }

    public static var logFile: URL {
        // 诊疗/单测可把事件日志重定向到临时文件，避免污染用户真实日志。
        if let raw = getenv("DURN_EVENT_LOG_PATH"), let path = String(validatingUTF8: raw),
           !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        let base = URL(fileURLWithPath: root, isDirectory: true)
        return base.appendingPathComponent("logs/durn.log", isDirectory: false)
    }
}

/// 本地事件日志：只记录菜单/配置动作与时间戳，绝不写入输入内容、
/// 候选文本、词库数据或设备串码。文件保存在用户本机，不上传、不随同步外发。
enum DurnEventLog {
    private static let lock = NSLock()
    private static var didLogIdentity = false
    private static var preparedPaths = Set<String>()
    private static var recordCount = 0
    /// 日志按大小轮转，避免长期运行把单个文件写到几十 MB。
    /// DURN_EVENT_LOG_MAX_BYTES 可覆盖，默认 16MB。
    private static let maxLogBytes: Int64 = {
        if let raw = getenv("DURN_EVENT_LOG_MAX_BYTES"),
           let value = String(validatingUTF8: raw), let bytes = Int64(value) {
            return bytes
        }
        return 16 * 1024 * 1024
    }()
    /// 轮转检查间隔；DURN_EVENT_LOG_ROTATE_EVERY 可覆盖，便于诊断自测。
    private static let rotateEvery: Int = {
        if let raw = getenv("DURN_EVENT_LOG_ROTATE_EVERY"),
           let value = String(validatingUTF8: raw), let count = Int(value), count > 0 {
            return count
        }
        return 64
    }()
    private static let processID = getpid()
    private static let build = DurnBuildInfo.current
    private static let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
    private static let buildTag: String = {
        let buildNumber = build.buildNumber.isEmpty ? "dev" : build.buildNumber
        let commit = build.gitCommit.isEmpty ? "unknown" : build.gitCommit
        return "build=v\(build.version)(\(buildNumber))/\(commit)/\(build.channel)"
    }()

    /// 每行都带 PID + 构建标识：同一台机器同时跑 IMK 进程、诊断和开发构建时，
    /// 仍能明确区分「哪条日志来自哪个进程 / 哪个版本」，避免再把诊断日志当成实机点击。
    private static var prefix: String {
        "pid=\(processID) \(buildTag) bundle=\(bundleID)"
    }

    static func record(_ event: String) {
        let sanitized = event
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        lock.lock()
        defer { lock.unlock() }
        let url = DurnDataPaths.logFile
        if !preparedPaths.contains(url.path) {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                logFailure(error)
                return
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                append("# Durn 事件日志 · 只记录动作，不含输入内容\n", to: url)
            }
            preparedPaths.insert(url.path)
        }
        if !didLogIdentity {
            didLogIdentity = true
            append("\(timestamp()) \(prefix) build-identity \(buildIdentity())\n", to: url)
        }
        append("\(timestamp()) \(prefix) \(String(sanitized.prefix(512)))\n", to: url)
        recordCount += 1
        if recordCount % rotateEvery == 0 { rotateIfNeeded(url) }
    }

    /// 每 `rotateEvery` 条检查一次大小；轮转后下一条会重新写文件头和构建标识。
    /// O_APPEND 写入与 rename 都是原子操作，多进程并发不会丢整行；极少数在途
    /// 写入可能落到轮转后的 .1 文件，但不会撕裂当前文件。
    private static func rotateIfNeeded(_ url: URL) {
        guard maxLogBytes > 0 else { return }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = (attributes?[.size] as? NSNumber)?.int64Value,
              size > maxLogBytes else { return }
        let backup = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
        preparedPaths.remove(url.path)
        didLogIdentity = false
    }

    private static func buildIdentity() -> String {
        let buildNumber = build.buildNumber.isEmpty ? "dev" : build.buildNumber
        let commit = build.gitCommit.isEmpty ? "unknown" : build.gitCommit
        let executable = Bundle.main.executablePath ?? "unknown"
        return "version=\(build.version) build=\(buildNumber) commit=\(commit) "
            + "channel=\(build.channel) executable=\(executable) \(signatureSummary())"
    }

    /// 运行期签名状态：区分 ad-hoc / Developer ID，并带 identifier / team。
    /// 不调用 codesign 子进程，避免输入法在热路径上被外部工具拖慢。
    private static func signatureSummary() -> String {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
            return "signature=unknown"
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return "signature=unknown"
        }
        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(
                staticCode,
                SecCSFlags(rawValue: kSecCSSigningInformation),
                &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any] else {
            return "signature=unsigned"
        }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String ?? "unknown"
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String ?? "none"
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adhoc = (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0
        return "signature=\(adhoc ? "adhoc" : "developer-id") "
            + "identifier=\(identifier) team=\(team)"
    }

    /// 记录窗口是否真的可见。`presentable` 同时要求 windowNumber 有效、
    /// isVisible=true、hidesOnDeactivate=false，避免「isVisible 为真但屏幕无图」。
    static func recordWindowShown(_ name: String, window: NSWindow?) {
        guard let window else {
            record("window shown name=\"\(name)\" visible=false presentable=false number=0")
            return
        }
        record("window shown name=\"\(name)\" visible=\(window.isVisible) "
               + "presentable=\(DurnWindowPresentation.isPresentable(window)) "
               + "number=\(window.windowNumber)")
    }

    /// 用 O_APPEND 单次追加：文件偏移由内核原子更新，多进程并发不会互相覆盖。
    /// 此前 `FileHandle(forWritingTo:) + seekToEnd()` 在 IMK 高频写
    /// 「settings reloaded in session」与诊断并写时会覆盖彼此，日志里出现过
    /// `sion` / ` session` 撕裂行，取证不可靠（K-042）。
    private static func append(_ text: String, to url: URL) {
        let bytes = Array(text.utf8)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o600))
        guard fd >= 0 else { logFailure(posixError()); return }
        defer { close(fd) }
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                Int(write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset))
            }
            if written <= 0 { logFailure(posixError()); return }
            offset += written
        }
    }

    private static func posixError() -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
    }

    private static func logFailure(_ error: Error) {
        FileHandle.standardError.write(
            "[durn] log write failed: \(error)\n".data(using: .utf8) ?? Data())
    }

    static func reveal() {
        let url = DurnDataPaths.logFile
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { record("open log") }
        NSWorkspace.shared.open(url)
    }

    /// DateFormatter 创建成本高，缓存复用；所有调用都在 `lock` 内，线程安全。
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func timestamp() -> String {
        "[" + timestampFormatter.string(from: Date()) + "]"
    }
}
