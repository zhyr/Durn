import AppKit
import Darwin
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

    static let toggleModeNotification = Notification.Name("com.durn.menu.toggleMode")
    static let reloadDataNotification = Notification.Name("com.durn.menu.reloadData")
    static let showAboutNotification = Notification.Name("com.durn.menu.showAbout")

    private var store = DurnSettingsStore()
    /// 同步 / 剪贴板 / 隔空传送三个开关必须读写真实的 SyncState，而不是只写偏好标志位。
    private lazy var plugins: DurnPluginRegistry = {
        let registry = DurnPluginRegistry()
        registry.runtimeState = DurnSyncPluginRuntimeState()
        return registry
    }()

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
            let isFullWidth = settings.punctuationPolicy == .fullWidth
            return (value == "full") == isFullWidth ? .on : .off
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
        guard let menu = sender?.menu else { return }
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

    // MARK: - 主要入口

    @objc func openSettings() {
        DurnEventLog.record("open settings")
        DurnSettingsWindowController.shared.show(tab: .general)
    }

    @objc func openPlugins() {
        DurnEventLog.record("open plugins")
        DurnSettingsWindowController.shared.show(tab: .plugins)
    }

    @objc func openSync() {
        DurnEventLog.record("open sync")
        DurnSettingsWindowController.shared.show(tab: .sync)
    }

    /// 录音笔笔记：打开界面 1（真实检测权限 / 设备 / 可用性）。
    @objc func openRecorder() {
        DurnEventLog.record("open recorder")
        DurnRecorderWindowController.shared.show()
    }

    /// 隔空传送：界面 1 列真实设备与功能，界面 2 生成 6 位 / 5 分钟连接码。
    @objc func openAirTransfer() {
        DurnEventLog.record("open air transfer")
        DurnAirTransferWindowController.shared.show()
    }

    /// 剪贴板历史（K-032）：复用 Perch 的列表 / 保存 / 搜索机制。
    /// 打开窗口本身是一次明确授权；首次打开会启动 0.5s 轮询，之后尊重用户的暂停选择。
    @objc public func openClipboardHistory() {
        DurnEventLog.record("open clipboard history")
        DurnClipboardHistoryWindowController.shared.show()
    }

    /// 语音输入：把 composer 整体切换成两栏语音界面（K-030）。
    /// 菜单 action 与 IMKInputController 在同一个 IMK 进程（K-026 已确认），
    /// 因此进程内通知即可生效，不需要 DistributedNotificationCenter。
    @objc func toggleVoiceInput() {
        DurnEventLog.record("toggle voice input mode")
        NotificationCenter.default.post(name: DurnVoiceInputActions.toggleNotification, object: nil)
    }

    /// 放弃用户拖拽过的候选窗位置，回到偏好设置里的默认锚点。
    @objc func resetPanelPosition() {
        DurnPanelPosition.shared.reset()
        DurnEventLog.record("panel position reset")
    }

    @objc func showAbout() {
        DurnEventLog.record("open about")
        DurnSettingsWindowController.shared.show(tab: .about)
    }

    @objc func openDictionary() {
        DurnEventLog.record("open dictionary manager")
        DurnSettingsWindowController.shared.showData(kind: "dictionary")
    }

    /// K-033：旧的「编辑自定义短语…」入口改指向真实管理窗口。
    /// 原先只打开设置页 .data（只有增 / 删，不能编辑），属于「有动作但效果不完整」。
    @objc public func openPhrases() {
        DurnEventLog.record("open snippet library from phrase entry")
        DurnSnippetLibraryWindowController.shared.show()
    }

    /// K-034：截图 / 截图翻译 / 录屏的唯一一级入口。
    /// 权限挂在 Durn 输入进程内，不另起 helper；所有文件只写本机。
    @objc public func openCapture() {
        DurnEventLog.record("open capture")
        DurnCaptureWindowController.shared.show()
    }

    /// K-039：四个动作快捷键配置与快速翻译结果的唯一一级入口。
    /// 窗口里可查看每一级真实状态、编辑原文 / 译文、复制、上屏、清空，
    /// 并逐项启停 / 全局化 Ctrl+A、Command+S、Ctrl+1、Ctrl+Command+S。
    @objc public func openQuickTranslate() {
        DurnEventLog.record("open quick translate")
        DurnQuickTranslateWindowController.shared.show()
    }

    /// K-038：编程优化插件的唯一一级入口（开关在偏好设置 → 插件，这里看数据与试跑）。
    @objc public func openTextAssist() {
        DurnEventLog.record("open text assist")
        DurnTextAssistWindowController.shared.show()
    }

    /// K-036：AI API 配置与服务联通的唯一一级入口。
    /// 同一份配置驱动 K-034 三通道与 K-035 LLM 兜底，不另设第二套配置。
    @objc public func openAIConfig() {
        DurnEventLog.record("open ai config")
        DurnAIConfigWindowController.shared.show()
    }

    /// K-033：提示词 / 常用语的唯一一级入口。
    @objc public func openSnippetLibrary() {
        DurnEventLog.record("open snippet library")
        DurnSnippetLibraryWindowController.shared.show()
    }

    @objc func openLogs() {
        DurnEventLog.record("open log")
        DurnEventLog.reveal()
    }

    @objc func toggleMode() {
        DurnEventLog.record("toggle input mode")
        NotificationCenter.default.post(name: DurnMenuActions.toggleModeNotification, object: nil)
    }

    @objc func reloadData() {
        DurnEventLog.record("reload user data")
        NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
    }

    @objc func openDataFolder() {
        DurnEventLog.record("open data folder")
        let url = URL(fileURLWithPath: DurnDataPaths.root, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    // MARK: - 偏好写入（每项都写盘 + 广播 + 刷新勾选）

    @objc func setCandidateCount(_ sender: NSMenuItem) {
        // 兼容旧调用方可能塞 NSNumber 的情况；新菜单一律用 `pageSize:N`。
        let number = payload(sender, kind: "pageSize").flatMap(Int.init)
            ?? (sender.representedObject as? NSNumber)?.intValue
        guard let number else { return }
        var settings = store.load()
        settings.pageSize = number
        // 候选池必须至少铺得满一页，否则「设置 7 个」在候选池只有 5 条时仍看不出变化。
        settings.maxCandidates = max(settings.maxCandidates, number)
        commit(settings, event: "candidate page size = \(number)", sender: sender)
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "appearance"),
              let mode = DurnAppearanceMode(rawValue: raw) else { return }
        var settings = store.load()
        settings.appearanceMode = mode
        commit(settings, event: "appearance = \(raw)", sender: sender)
    }

    @objc func setOutputScript(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "script"),
              let script = DurnOutputScript(rawValue: raw) else { return }
        var settings = store.load()
        settings.outputScript = script
        // 输出模式与默认输入模式同步，避免「选了简体却还是英文输入」这类错配。
        settings.defaultMode = script == .english ? .english : .chinese
        commit(settings, event: "output script = \(raw)", sender: sender)
    }

    /// 「使用英文标点符号」= 半角；「使用全角输入」= 中文全角。两者互斥，
    /// 直接改写会话正在读取的 punctuationPolicy，不另建一套状态。
    @objc func setPunctuationStyle(_ sender: NSMenuItem) {
        guard let raw = payload(sender, kind: "punct") else { return }
        var settings = store.load()
        switch raw {
        case "full": settings.punctuationPolicy = .fullWidth
        default:
            // .rawPreferred 保持网址 / 文件名分段的默认行为；若用户此前在设置里
            // 选了「总是上屏选中候选」且为半角，也保持不动。
            if settings.punctuationPolicy == .fullWidth { settings.punctuationPolicy = .rawPreferred }
        }
        commit(settings, event: "punctuation style = \(raw)", sender: sender)
    }

    @objc func toggleAIColumn(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.showAIOptimizationColumn.toggle()
        if !settings.showAIOptimizationColumn { settings.showAIAssistant = false }
        commit(settings, event: "AI column = \(settings.showAIOptimizationColumn)", sender: sender)
    }

    @objc func toggleAIAssistant(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.showAIAssistant.toggle()
        if settings.showAIAssistant { settings.showAIOptimizationColumn = true }
        commit(settings, event: "AI assistant = \(settings.showAIAssistant)", sender: sender)
    }

    /// 输入习惯学习开关。两个开关都只影响本机会话召回，不触发任何网络请求。
    @objc func togglePinyinCorrection(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.pinyinCorrectionEnabled.toggle()
        commit(settings, event: "pinyin correction = \(settings.pinyinCorrectionEnabled)", sender: sender)
    }

    @objc func toggleContinuousBonding(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.continuousBondingEnabled.toggle()
        commit(settings, event: "continuous bonding = \(settings.continuousBondingEnabled)", sender: sender)
    }

    /// 模糊音逐组开关：写回同一份 settings，会话重建后由 FuzzyPinyinRules 读取。
    @objc func toggleFuzzyRule(_ sender: NSMenuItem) {
        guard let id = payload(sender, kind: "fuzzy") else { return }
        var settings = store.load()
        var enabled = FuzzyPinyinRules.resolved(settings.enabledFuzzyPinyinRules)
        if enabled.contains(id) { enabled.remove(id) } else { enabled.insert(id) }
        settings.enabledFuzzyPinyinRules = enabled
        commit(settings, event: "fuzzy rule \(id) = \(enabled.contains(id))", sender: sender)
    }

    @objc func toggleShiftUppercase(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.shiftInsertsUppercase.toggle()
        commit(settings, event: "shift uppercase = \(settings.shiftInsertsUppercase)", sender: sender)
    }

    @objc func toggleMixedInput(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.mixedInputEnabled.toggle()
        commit(settings, event: "mixed input = \(settings.mixedInputEnabled)", sender: sender)
    }

    /// 打开本机个性化调频词表；首次使用会放一份带格式说明的模板。
    @objc func openPersonalFrequency() {
        let url = PersonalFrequency.ensureUserTemplate()
        NSWorkspace.shared.activateFileViewerSelecting([url])
        DurnEventLog.record("open personal frequency table")
    }

    /// 打开本机习惯模型文件供用户检查 / 手工调参（不上传、不随同步外发）。
    @objc func openBehaviorModel() {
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
        let enabled = !plugins.isEnabled(id)
        plugins.setEnabled(id, enabled)
        DurnEventLog.record("plugin \(id) = \(enabled)")
        refresh(from: sender)
    }

    @objc func resetSettings() {
        // 输入法进程里 NSAlert.runModal 会嵌套运行循环并重入按键处理，
        // 统一交给偏好设置窗口用 sheet 确认。
        DurnSettingsWindowController.shared.resetFromMenu()
    }

    // MARK: - 关于 / 更新

    @objc func checkUpdates() {
        DurnEventLog.record("check updates")
        DurnSettingsWindowController.shared.checkUpdatesFromMenu()
    }

    @objc func openUpdatePage() {
        let info = DurnBuildInfo.current
        let hint = DurnUpdateHintStore.load()
        let raw = hint?.pageURL ?? (info.releaseNotesURL.isEmpty ? info.communityURL : info.releaseNotesURL)
        openURL(raw)
        DurnEventLog.record("open update page")
    }

    @objc func openCommunity() { openURL(DurnBuildInfo.current.communityURL) }
    @objc func openSupport() { openURL(DurnBuildInfo.current.supportURL) }
    @objc func openFeedback() { openURL(DurnBuildInfo.current.feedbackURL) }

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
    public static func makeMenu(settings: DurnSettings, version: String? = nil) -> NSMenu {
        let info = DurnBuildInfo.current
        let versionText = version ?? info.version
        let menu = NSMenu(title: "启椟 Durn")
        // 关闭自动启用：否则 AppKit 会按「有 target/action」把纯展示项重新点亮。
        menu.autoenablesItems = false
        let actions = DurnMenuActions.shared

        func item(
            _ title: String,
            _ action: Selector?,
            _ key: String = "",
            object: String? = nil,
            enabled: Bool = true,
            tip: String? = nil,
            shortcut: DurnFunctionShortcutID? = nil
        ) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            // 输入法菜单由系统转发点击。target 指向进程内动作单例，
            // 标准 target/action 通道可直接到达真源；即使系统改走 IMK
            // doCommandBySelector，控制器仍会经 DurnIMKMenuCommandRouter 兜底。
            // 之前把 target 置 nil 后，实机点击完全没有任何事件日志。
            entry.target = actions
            entry.representedObject = object ?? shortcut.map { "shortcut:\($0.rawValue)" }
            entry.state = .off
            entry.isEnabled = enabled && action != nil
            entry.toolTip = tip
            // K-041：右侧快捷键由单一真源投影；真正的按键路由在 IMK 通道，
            // 与菜单点击共用同一个 selector，不存在两套状态。
            if shortcut != nil {
                entry.keyEquivalentModifierMask = [.control, .option]
            }
            return entry
        }

        func parent(_ title: String, _ children: [NSMenuItem], tip: String? = nil) -> NSMenuItem {
            let sub = NSMenu(title: title)
            sub.autoenablesItems = false
            for child in children { sub.addItem(child) }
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

        // ① 版本信息：纯展示行，不再是塞满重复配置的子菜单。
        menu.addItem(disabled("启椟 Durn \(versionText) · build \(info.buildNumber) · \(info.channel)"))
        menu.addItem(.separator())

        // ② 唯一的偏好设置入口。
        menu.addItem(item("偏好设置…", #selector(DurnMenuActions.openSettings), ","))
        menu.addItem(.separator())

        // ③ 输入行为分组：一个配置只出现一次。
        var modeItems: [NSMenuItem] = DurnOutputScript.allCases.map { script in
            item(script.displayName, #selector(DurnMenuActions.setOutputScript(_:)),
                 object: payload("script", script.rawValue), tip: script.explanatoryText)
        }
        modeItems.append(.separator())
        modeItems.append(item("使用英文标点符号", #selector(DurnMenuActions.setPunctuationStyle(_:)),
                              object: payload("punct", "half"),
                              tip: "半角标点：www.baidu.com、report.md 可正确分段"))
        modeItems.append(item("使用全角输入", #selector(DurnMenuActions.setPunctuationStyle(_:)),
                              object: payload("punct", "full"), tip: "，。？！：；等中文全角标点"))
        modeItems.append(.separator())
        modeItems.append(item("切换中 / 英文输入", #selector(DurnMenuActions.toggleMode)))
        menu.addItem(parent("中 / 英文切换", modeItems, tip: "支持简体中文、繁体中文、英文输出"))

        menu.addItem(parent("每页候选数", (1...10).map { count in
            item("\(count) 个", #selector(DurnMenuActions.setCandidateCount(_:)),
                 object: payload("pageSize", "\(count)"))
        }, tip: "每页最多显示 N 条候选；词库候选不足时按实际数量显示。修改后立即生效，无需重装输入法。"))

        var appearanceItems: [NSMenuItem] = DurnAppearanceMode.allCases.map { mode in
            item(mode.displayName, #selector(DurnMenuActions.setAppearance(_:)),
                 object: payload("appearance", mode.rawValue), tip: mode.explanatoryText)
        }
        appearanceItems.append(.separator())
        appearanceItems.append(item("重置候选窗位置", #selector(DurnMenuActions.resetPanelPosition),
                                  tip: "清掉拖拽记忆，回到「屏幕中间底部」默认锚点"))
        menu.addItem(parent("外观", appearanceItems))

        let fuzzyItems: [NSMenuItem] = FuzzyPinyinRules.groups.map { group in
            item(group.name, #selector(DurnMenuActions.toggleFuzzyRule(_:)),
                 object: payload("fuzzy", group.id), tip: group.note)
        }
        menu.addItem(parent("输入习惯", [
            item("拼音习惯纠错", #selector(DurnMenuActions.togglePinyinCorrection(_:)),
                 object: payload("toggle", "pinyinCorrection"),
                 tip: "按汉语音节与常见拼写错误修正读音；只在没有高置信度词条时触发"),
            parent("模糊音规则", fuzzyItems,
                   tip: "逐组启停平翘舌、前后鼻音、n/l、f/h、ü/v 等模糊音"),
            item("中英混输自动识别", #selector(DurnMenuActions.toggleMixedInput(_:)),
                 object: payload("toggle", "mixedInput"),
                 tip: "upan → U盘；输入 prompt / report.md 时给原样英文候选"),
            item("Shift+字母直接输入大写字母", #selector(DurnMenuActions.toggleShiftUppercase(_:)),
                 object: payload("toggle", "shiftUppercase"),
                 tip: "组合为空直接上屏大写；组合非空且有相关候选时 Shift+D 进右侧焦点，其余按混输继续输入"),
            item("连续输入自动组词", #selector(DurnMenuActions.toggleContinuousBonding(_:)),
                 object: payload("toggle", "continuousBonding"),
                 tip: "连续单字上屏自动粘成新词，二次确认后写入本机个人词库"),
            .separator(),
            item("查看学习习惯模型…", #selector(DurnMenuActions.openBehaviorModel),
                 tip: "打开本机 continuous-input.json，可直接调整阈值参数")
        ], tip: "全部在本机计算与保存，不联网、不上传输入内容"))

        menu.addItem(parent("AI 优化", [
            item("默认显示第三列", #selector(DurnMenuActions.toggleAIColumn(_:)),
                 object: payload("toggle", "aiColumn")),
            item("显示 AI 助手", #selector(DurnMenuActions.toggleAIAssistant(_:)),
                 object: payload("toggle", "aiAssistant")),
            .separator(),
            item("配置 AI 助手的提示词…", #selector(DurnMenuActions.configureAIPrompt(_:)),
                 object: payload("prompt", "assistant")),
            item("配置边写边译 Prompt…", #selector(DurnMenuActions.configureAIPrompt(_:)),
                 object: payload("prompt", "translate"))
        ], tip: "第三列只显示本地配置与状态，未接入模型，不发起网络请求"))

        menu.addItem(.separator())

        // ④ K-041：插件与数据功能全部收到两个主菜单的下一级，顶层不再平铺。
        //    每一项都带真实 action；右侧 Ctrl+Option+字母 由 DurnFunctionShortcutCatalog
        //    投影，IMK 通道走同一个 selector，菜单点击与快捷键永远等价。
        func shortcutItem(_ id: DurnFunctionShortcutID, object: String? = nil) -> NSMenuItem {
            item(id.title, id.selector, id.character, object: object,
                 tip: "\(id.menuLabel) 直达 · \(id.note)", shortcut: id)
        }

        var pluginChildren: [NSMenuItem] = DurnFunctionShortcutCatalog.all
            .filter { $0.group == .plugins && $0 != .managePlugins }
            .map { id in
                id == .voice
                    ? shortcutItem(id, object: MenuPayload.make("voiceMode", "toggle"))
                    : shortcutItem(id)
            }
        pluginChildren.append(.separator())
        // 插件开关：只列真实可启停的插件；已有一级窗口入口的能力不重复放假开关。
        pluginChildren += DurnBuiltInPlugins.all.compactMap { descriptor in
            guard descriptor.availability != .planned,
                  // 录音笔 / 语音输入 / 隔空传送 / 截图 / 录屏各有一级真实入口。
                  // 这些能力由系统授权与窗口动作直接驱动，插件开关不控制它们，
                  // 因此绝不列成一个「点了没效果」的假开关（K-026 / K-034 口径）。
                  descriptor.id != "aiRecorder", descriptor.id != "voiceInput",
                  descriptor.id != "airTransfer", descriptor.id != "screenshot",
                  descriptor.id != "screenRecording" else { return nil }
            return item(descriptor.name, #selector(DurnMenuActions.togglePlugin(_:)),
                        object: payload("plugin", descriptor.id),
                        tip: "点击启停该插件；\(descriptor.summary)")
        }
        pluginChildren.append(.separator())
        pluginChildren.append(shortcutItem(.managePlugins))
        menu.addItem(parent("插件管理…", pluginChildren,
                            tip: "所有插件功能的唯一一级入口；子项右侧快捷键仅在当前输入法是 Durn 时生效，菜单点击是等价入口"))

        var dataChildren: [NSMenuItem] = DurnFunctionShortcutCatalog.all
            .filter { $0.group == .data }
            .map { shortcutItem($0) }
        dataChildren.append(.separator())
        dataChildren.append(item("恢复默认设置…", #selector(DurnMenuActions.resetSettings),
                                 tip: "破坏性操作：只保留菜单点击入口，不绑定直达快捷键，避免误触清空本机偏好"))
        menu.addItem(parent("数据与个性化", dataChildren,
                            tip: "提示词 / 词典 / 短语 / 调频 / 数据重载 / 目录 / 日志 / 恢复默认的唯一一级入口"))
        menu.addItem(.separator())

        // ⑤ 关于与更新：唯一一份。系统输入法菜单自带的「显示表情与符号 / 显示虚拟键盘 /
        //    隐藏输入法名称 / 打开键盘设置」由 macOS 提供，这里不再重复实现。
        let hint = DurnUpdateHintStore.load()
        let hasNewer = hint.flatMap { h -> Bool in
            guard let remote = DurnSemanticVersion(h.version),
                  let local = DurnSemanticVersion(info.version) else { return false }
            return remote > local
        } ?? false
        let updateItem = item(
            hasNewer ? "更新至最新版本 \(hint?.version ?? "")" : "更新至最新版本…",
            #selector(DurnMenuActions.openUpdatePage),
            tip: hasNewer ? "发现新版本，打开下载或发布说明页面，不会自动下载安装" : "打开发布说明 / 社区页面"
        )
        menu.addItem(parent("关于与更新", [
            disabled("启椟 Durn \(info.version) · build \(info.buildNumber)"),
            disabled("渠道 \(info.channel) · \(info.gitCommit)"),
            .separator(),
            item("检查更新…", #selector(DurnMenuActions.checkUpdates)),
            updateItem,
            .separator(),
            item("访问社区", #selector(DurnMenuActions.openCommunity)),
            item("帮助与支持", #selector(DurnMenuActions.openSupport)),
            item("帮助与反馈", #selector(DurnMenuActions.openFeedback)),
            .separator(),
            item("关于启椟 Durn…", #selector(DurnMenuActions.showAbout))
        ], tip: "版本信息、社区链接、更新检测与更新提示"))

        // 勾选态 / 插件态统一由同一份偏好推导；delegate 负责每次弹出时刷新。
        actions.applyState(menu, settings)
        menu.delegate = actions
        return menu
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
        let base = URL(fileURLWithPath: root, isDirectory: true)
        return base.appendingPathComponent("logs/durn.log", isDirectory: false)
    }
}

/// 本地事件日志：只记录菜单/配置动作与时间戳，绝不写入输入内容、
/// 候选文本、词库数据或设备串码。文件保存在用户本机，不上传、不随同步外发。
enum DurnEventLog {
    static func record(_ event: String) {
        let sanitized = event
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let line = "\(timestamp()) \(String(sanitized.prefix(160)))\n"
        let url = DurnDataPaths.logFile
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
        append(line, to: url)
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

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "[" + formatter.string(from: Date()) + "]"
    }
}
