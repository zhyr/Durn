import AppKit
import DurnCore
import DurnPlugins
import DurnProtocol

/// 输入法菜单（菜单栏 → 输入法图标 → 启椟 Durn）的动作目标。
/// IMKServer 会通过 IMKInputController.menu() 把这份菜单挂到系统输入法菜单下，
/// 没有实现 menu() 时系统只会弹出一个空菜单，看起来就是一块空白面板。
///
/// 2026-11-26 视觉对齐：菜单分组与子菜单按标注图 1–5 重排。
/// ① 顶部版本标题同时是「偏好设置 / 候选数量 / AI 优化」的快捷聚合子菜单；
/// ② 插件管理子菜单列出可点选的插件；③ 中/英文切换子菜单含简繁英与标点；
/// ④ 数据组新增自定义词典管理与日志；⑤ 关于子菜单含版本、社区、更新检测与提示。
/// 所有项都接真实动作；规划中能力明确标注且不伪装成已实现。
public final class DurnMenuActions: NSObject {
    static let shared = DurnMenuActions()

    static let toggleModeNotification = Notification.Name("com.durn.menu.toggleMode")
    static let reloadDataNotification = Notification.Name("com.durn.menu.reloadData")
    static let showAboutNotification = Notification.Name("com.durn.menu.showAbout")

    private let store = DurnSettingsStore()
    private let plugins = DurnPluginRegistry()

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

    @objc func showAbout() {
        DurnEventLog.record("open about")
        DurnSettingsWindowController.shared.show(tab: .about)
    }

    @objc func openDictionary() {
        DurnEventLog.record("open dictionary manager")
        DurnSettingsWindowController.shared.showData(kind: "dictionary")
    }

    @objc func openPhrases() {
        DurnEventLog.record("open phrase manager")
        DurnSettingsWindowController.shared.showData(kind: "phrase")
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

    // MARK: - 偏好写入

    @objc func setCandidateCount(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        var settings = store.load()
        settings.pageSize = number.intValue
        // 不改写 pagingEnabled：用户可能在设置里主动关闭分页，菜单不应把它偷偷打开。
        store.save(settings)
        DurnEventLog.record("candidate page size = \(number.intValue)")
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DurnAppearanceMode(rawValue: raw) else { return }
        var settings = store.load()
        settings.appearanceMode = mode
        store.save(settings)
        DurnEventLog.record("appearance = \(raw)")
    }

    @objc func setOutputScript(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let script = DurnOutputScript(rawValue: raw) else { return }
        var settings = store.load()
        settings.outputScript = script
        // 输出模式与默认输入模式同步，避免「选了简体却还是英文输入」这类错配。
        settings.defaultMode = script == .english ? .english : .chinese
        store.save(settings)
        DurnEventLog.record("output script = \(raw)")
    }

    /// 「使用英文标点符号」= 半角；「使用全角输入」= 中文全角。两者互斥，
    /// 直接改写会话正在读取的 punctuationPolicy，不另建一套状态。
    @objc func setPunctuationStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        var settings = store.load()
        switch raw {
        case "full": settings.punctuationPolicy = .fullWidth
        default:
            // .rawPreferred 保持网址 / 文件名分段的默认行为；若用户此前在设置里
            // 选了「总是上屏选中候选」且为半角，也保持不动。
            if settings.punctuationPolicy == .fullWidth { settings.punctuationPolicy = .rawPreferred }
        }
        store.save(settings)
        DurnEventLog.record("punctuation style = \(raw)")
    }

    @objc func toggleAIColumn(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.showAIOptimizationColumn.toggle()
        if !settings.showAIOptimizationColumn { settings.showAIAssistant = false }
        store.save(settings)
        sender.state = settings.showAIOptimizationColumn ? .on : .off
        DurnEventLog.record("AI column = \(settings.showAIOptimizationColumn)")
    }

    @objc func toggleAIAssistant(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.showAIAssistant.toggle()
        if settings.showAIAssistant { settings.showAIOptimizationColumn = true }
        store.save(settings)
        sender.state = settings.showAIAssistant ? .on : .off
        DurnEventLog.record("AI assistant = \(settings.showAIAssistant)")
    }

    /// 输入习惯学习开关。两个开关都只影响本机会话召回，不触发任何网络请求。
    @objc func togglePinyinCorrection(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.pinyinCorrectionEnabled.toggle()
        store.save(settings)
        sender.state = settings.pinyinCorrectionEnabled ? .on : .off
        DurnEventLog.record("pinyin correction = \(settings.pinyinCorrectionEnabled)")
    }

    @objc func toggleContinuousBonding(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.continuousBondingEnabled.toggle()
        store.save(settings)
        sender.state = settings.continuousBondingEnabled ? .on : .off
        DurnEventLog.record("continuous bonding = \(settings.continuousBondingEnabled)")
    }

    /// 模糊音逐组开关：写回同一份 settings，会话重建后由 FuzzyPinyinRules 读取。
    @objc func toggleFuzzyRule(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var settings = store.load()
        var enabled = settings.enabledFuzzyPinyinRules
        if enabled.contains(id) { enabled.remove(id) } else { enabled.insert(id) }
        settings.enabledFuzzyPinyinRules = enabled
        store.save(settings)
        sender.state = enabled.contains(id) ? .on : .off
        DurnEventLog.record("fuzzy rule \(id) = \(enabled.contains(id))")
    }

    @objc func toggleShiftUppercase(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.shiftInsertsUppercase.toggle()
        store.save(settings)
        sender.state = settings.shiftInsertsUppercase ? .on : .off
        DurnEventLog.record("shift uppercase = \(settings.shiftInsertsUppercase)")
    }

    @objc func toggleMixedInput(_ sender: NSMenuItem) {
        var settings = store.load()
        settings.mixedInputEnabled.toggle()
        store.save(settings)
        sender.state = settings.mixedInputEnabled ? .on : .off
        DurnEventLog.record("mixed input = \(settings.mixedInputEnabled)")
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
        let kind = sender.representedObject as? String ?? "assistant"
        DurnSettingsWindowController.shared.showAIPromptEditor(kind: kind)
        DurnEventLog.record("configure prompt = \(kind)")
    }

    /// 插件子菜单：点击即可启停已交付的插件；规划中的项在菜单里禁用，
    /// 与偏好设置插件页的口径完全一致，不产生任何网络 / 语音 / 屏幕采集行为。
    @objc func togglePlugin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let descriptor = DurnBuiltInPlugins.descriptor(id: id),
              descriptor.availability != .planned else { return }
        let enabled = !plugins.isEnabled(id)
        plugins.setEnabled(id, enabled)
        sender.state = enabled ? .on : .off
        DurnEventLog.record("plugin \(id) = \(enabled)")
    }

    @objc func resetSettings() {
        // 输入法进程里 NSAlert.runModal 会嵌套运行循环并重入按键处理，
        // 统一交给偏好设置窗口用 sheet 确认。
        DurnSettingsWindowController.shared.resetFromMenu()
    }

    // MARK: - 关于 / 更新 / 系统入口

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

    @objc func showCharacterPalette() {
        DurnEventLog.record("show character palette")
        NSApp.orderFrontCharacterPalette(nil)
    }

    /// macOS 的「键盘检视器」没有稳定的公开 URL；优先打开系统自带 App，
    /// 找不到时退到「系统设置 → 键盘」，用户可在那里打开检视器。
    @objc func showKeyboardViewer() {
        let candidates = [
            "/System/Library/CoreServices/Keyboard Viewer.app",
            "/System/Library/Input Methods/KeyboardViewer.app"
        ]
        if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            DurnEventLog.record("show keyboard viewer")
        } else {
            openKeyboardPreferences()
            DurnEventLog.record("keyboard viewer unavailable → keyboard settings")
        }
    }

    @objc func openKeyboardPreferences() {
        DurnEventLog.record("open keyboard preferences")
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 菜单构建

    /// 每次弹出菜单都会重新构造，勾选状态、版本号与更新提示都取当前偏好，
    /// 不会出现「设置改了菜单还显示旧值」。
    public static func makeMenu(settings: DurnSettings, version: String? = nil) -> NSMenu {
        let info = DurnBuildInfo.current
        let versionText = version ?? info.version
        let menu = NSMenu(title: "启椟 Durn")
        // 关闭自动启用：否则 AppKit 会按「有 target/action」把「规划中」项重新点亮，
        // 也会把版本信息这类纯展示项变成可点击。
        menu.autoenablesItems = false
        let actions = DurnMenuActions.shared

        func item(
            _ title: String,
            _ action: Selector?,
            _ key: String = "",
            object: Any? = nil,
            checked: Bool = false,
            enabled: Bool = true,
            tip: String? = nil
        ) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = actions
            entry.representedObject = object
            entry.state = checked ? .on : .off
            entry.isEnabled = enabled && action != nil
            entry.toolTip = tip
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

        // MARK: ① 顶部版本标题：偏好设置 / 候选数量 / AI 优化聚合在此，主菜单也保留常用入口
        let headerChildren: [NSMenuItem] = [
            disabled(info.fullLabel),
            .separator(),
            item("偏好设置…", #selector(DurnMenuActions.openSettings), ","),
            parent("每页候选数", (1...10).map { count in
                item("\(count) 个", #selector(DurnMenuActions.setCandidateCount(_:)),
                     object: NSNumber(value: count), checked: count == settings.pageSize)
            }),
            .separator(),
            item("默认显示 AI 优化（第三列）", #selector(DurnMenuActions.toggleAIColumn(_:)),
                 checked: settings.showAIOptimizationColumn,
                 tip: "控制候选窗口第三列是否默认出现；当前版本只显示本地配置骨架，不接入模型"),
            item("显示 AI 助手", #selector(DurnMenuActions.toggleAIAssistant(_:)),
                 checked: settings.showAIAssistant, tip: "开启后第三列显示 AI 助手区；需先显示第三列"),
            item("配置 AI 助手的提示词…", #selector(DurnMenuActions.configureAIPrompt(_:)), object: "assistant"),
            item("配置边写边译 Prompt…", #selector(DurnMenuActions.configureAIPrompt(_:)), object: "translate"),
            item("AI 优化设置…", #selector(DurnMenuActions.openSettings))
        ]
        menu.addItem(parent("启椟 Durn \(versionText)", headerChildren,
                            tip: "版本信息 · 偏好设置 · 候选数量 · AI 优化配置"))
        menu.addItem(.separator())

        // MARK: 主菜单第一组（截图布局）
        menu.addItem(item("偏好设置…", #selector(DurnMenuActions.openSettings), ","))

        // ② 插件管理子菜单：语音录入 / AI 录音笔 / 隔空传送 / 剪切板同步 /
        //    AI 提示词 / 常用语 / 截图 / 录屏
        let pluginIDs: [(String, String)] = [
            ("voiceInput", "语音录入"),
            ("aiRecorder", "AI 录音笔"),
            ("airTransfer", "隔空传送"),
            ("clipboard", "剪切板同步"),
            ("promptLibrary", "AI 提示词"),
            ("phraseLibrary", "常用语"),
            ("screenshot", "截图"),
            ("screenRecording", "录屏")
        ]
        var pluginItems: [NSMenuItem] = pluginIDs.map { id, name in
            let descriptor = DurnBuiltInPlugins.descriptor(id: id)
            let planned = descriptor?.availability == .planned
            return item(
                planned ? "\(name)（规划中）" : name,
                #selector(DurnMenuActions.togglePlugin(_:)),
                object: id,
                checked: !planned && actions.plugins.isEnabled(id),
                enabled: !planned,
                tip: planned ? (descriptor?.summary ?? "尚未实现") : "点击启停该插件；\(descriptor?.summary ?? "")"
            )
        }
        pluginItems.append(.separator())
        pluginItems.append(item("管理全部插件…", #selector(DurnMenuActions.openPlugins)))
        menu.addItem(parent("插件管理…", pluginItems, tip: "点击选择插件；规划中能力不会伪装成已实现"))

        menu.addItem(item("设备与同步…", #selector(DurnMenuActions.openSync)))

        // ③ 中 / 英文切换：简 / 繁 / 英 + 英文标点 / 全角
        var modeItems: [NSMenuItem] = DurnOutputScript.allCases.map { script in
            item(script.displayName, #selector(DurnMenuActions.setOutputScript(_:)),
                 object: script.rawValue, checked: script == settings.outputScript, tip: script.explanatoryText)
        }
        modeItems.append(.separator())
        modeItems.append(item("使用英文标点符号", #selector(DurnMenuActions.setPunctuationStyle(_:)),
                              object: "half", checked: settings.punctuationPolicy != .fullWidth,
                              tip: "半角标点：www.baidu.com、report.md 可正确分段"))
        modeItems.append(item("使用全角输入", #selector(DurnMenuActions.setPunctuationStyle(_:)),
                              object: "full", checked: settings.punctuationPolicy == .fullWidth,
                              tip: "，。？！：；等中文全角标点"))
        modeItems.append(.separator())
        modeItems.append(item("切换中 / 英文输入", #selector(DurnMenuActions.toggleMode)))
        menu.addItem(parent("中 / 英文切换", modeItems, tip: "支持简体中文、繁体中文、英文输出"))

        menu.addItem(parent("每页候选数", (1...10).map { count in
            item("\(count) 个", #selector(DurnMenuActions.setCandidateCount(_:)),
                 object: NSNumber(value: count), checked: count == settings.pageSize)
        }))

        menu.addItem(parent("外观", DurnAppearanceMode.allCases.map { mode in
            item(mode.displayName, #selector(DurnMenuActions.setAppearance(_:)),
                 object: mode.rawValue, checked: mode == settings.appearanceMode, tip: mode.explanatoryText)
        }))

        // 输入习惯学习：拼音纠错 / 模糊音分组 / 连续输入粘接 / 中英混输。
        let activeRules = FuzzyPinyinRules.resolved(settings.enabledFuzzyPinyinRules)
        let fuzzyItems: [NSMenuItem] = FuzzyPinyinRules.groups.map { group in
            item(group.name, #selector(DurnMenuActions.toggleFuzzyRule(_:)),
                 object: group.id, checked: activeRules.contains(group.id), tip: group.note)
        }
        menu.addItem(parent("输入习惯", [
            item("拼音习惯纠错（celue → celve）", #selector(DurnMenuActions.togglePinyinCorrection(_:)),
                 checked: settings.pinyinCorrectionEnabled,
                 tip: "按汉语音节与常见拼写错误修正读音；只在没有高置信度词条时触发"),
            parent("模糊音规则（鼠须管风格）", fuzzyItems,
                   tip: "逐组启停平翘舌、前后鼻音、n/l、f/h、ü/v 等模糊音"),
            item("中英混输自动识别", #selector(DurnMenuActions.toggleMixedInput(_:)),
                 checked: settings.mixedInputEnabled,
                 tip: "upan → U盘；输入 prompt / report.md 时给原样英文候选"),
            item("Shift+字母直接输入大写字母", #selector(DurnMenuActions.toggleShiftUppercase(_:)),
                 checked: settings.shiftInsertsUppercase,
                 tip: "开启后 Shift+D 不再作为右侧焦点快捷键，→ 仍可用"),
            item("连续输入自动组词", #selector(DurnMenuActions.toggleContinuousBonding(_:)),
                 checked: settings.continuousBondingEnabled,
                 tip: "连续单字上屏自动粘成新词，二次确认后写入本机个人词库"),
            .separator(),
            item("查看学习习惯模型…", #selector(DurnMenuActions.openBehaviorModel),
                 tip: "打开本机 continuous-input.json，可直接调整阈值参数"),
            item("打开个性化调频词表…", #selector(DurnMenuActions.openPersonalFrequency),
                 tip: "打开本机 personal-frequency.tsv，改完用「重新载入用户数据」生效")
        ], tip: "全部在本机计算与保存，不联网、不上传输入内容"))

        // ① 的 AI 优化在主菜单也有独立入口，避免必须展开版本标题才能找到。
        menu.addItem(parent("AI 优化（第三列）", [
            item("默认显示第三列", #selector(DurnMenuActions.toggleAIColumn(_:)),
                 checked: settings.showAIOptimizationColumn),
            item("显示 AI 助手", #selector(DurnMenuActions.toggleAIAssistant(_:)),
                 checked: settings.showAIAssistant),
            .separator(),
            item("配置 AI 助手的提示词…", #selector(DurnMenuActions.configureAIPrompt(_:)), object: "assistant"),
            item("配置边写边译 Prompt…", #selector(DurnMenuActions.configureAIPrompt(_:)), object: "translate")
        ], tip: "第三列只显示本地配置与状态，未接入模型，不发起网络请求"))

        menu.addItem(.separator())

        // MARK: ④ 数据组：新增用户自定义词典管理与日志
        menu.addItem(item("管理用户自定义词典…", #selector(DurnMenuActions.openDictionary)))
        menu.addItem(item("个性化调频词汇…", #selector(DurnMenuActions.openPersonalFrequency)))
        menu.addItem(item("重新载入用户数据", #selector(DurnMenuActions.reloadData)))
        menu.addItem(item("打开数据目录…", #selector(DurnMenuActions.openDataFolder)))
        menu.addItem(item("查看日志…", #selector(DurnMenuActions.openLogs)))
        menu.addItem(item("恢复默认设置…", #selector(DurnMenuActions.resetSettings)))

        menu.addItem(.separator())

        // MARK: ⑤ 关于子菜单：版本、社区、更新检测与更新提示
        let hint = DurnUpdateHintStore.load()
        let hasNewer = hint.flatMap { h -> Bool in
            guard let remote = DurnSemanticVersion(h.version),
                  let local = DurnSemanticVersion(info.version) else { return false }
            return remote > local
        } ?? false
        let updateItem = item(
            hasNewer ? "更新至最新版本 \(hint?.version ?? "")" : "更新至最新版本…",
            #selector(DurnMenuActions.openUpdatePage),
            tip: hasNewer ? "发现新版本，打开下载或发布说明页面（不自动下载安装）" : "打开发布说明 / 社区页面"
        )
        let aboutChildren: [NSMenuItem] = [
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
        ]
        menu.addItem(parent("关于启椟 Durn", aboutChildren, tip: "版本信息、社区链接、更新检测与更新提示"))

        menu.addItem(.separator())

        // MARK: 底部系统相关组（截图布局）
        menu.addItem(item("编辑自定义短语…", #selector(DurnMenuActions.openPhrases)))
        menu.addItem(item("显示表情与符号", #selector(DurnMenuActions.showCharacterPalette)))
        menu.addItem(item("显示虚拟键盘…", #selector(DurnMenuActions.showKeyboardViewer),
                          tip: "优先打开系统键盘检视器；本机不可用时退到系统设置 → 键盘"))
        menu.addItem(item("打开键盘偏好设置…", #selector(DurnMenuActions.openKeyboardPreferences)))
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
        guard let data = line.data(using: .utf8) else { return }
        do {
            let url = DurnDataPaths.logFile
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try "# Durn 事件日志（只记录动作，不含输入内容）\n".data(using: .utf8)?.write(to: url)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            FileHandle.standardError.write("[durn] log write failed: \(error)\n".data(using: .utf8) ?? Data())
        }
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
