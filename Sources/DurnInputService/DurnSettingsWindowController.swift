import AppKit
import DurnCore
import DurnEngines
import DurnPlugins
import DurnProtocol
import DurnRuntime
import DurnStorage
import DurnSync
import UniformTypeIdentifiers

public enum DurnSettingsTab: Int, CaseIterable {
    case general, candidates, commit, sources, data, plugins, sync, about

    public var title: String {
        switch self {
        case .general: return "常规"
        case .candidates: return "候选与扩展"
        case .commit: return "上屏策略"
        case .sources: return "数据源"
        case .data: return "数据管理"
        case .plugins: return "插件"
        case .sync: return "设备与同步"
        case .about: return "关于"
        }
    }
}

/// 递归遍历视图树，供主题刷新统一着色。
/// K-040：设置窗口自检快照，只含界面文案与控件选项，不含任何用户输入或词库内容。
public struct DurnSettingsWindowDiagnostics: Codable, Equatable {
    public var statusText: String
    public var aboutPreferenceText: String
    public var windowMapped: Bool
    public var windowNumber: Int
    public var pageSizePopupOptions: [String]
    public var scriptPopupOptions: [String]
    public var brandLightFingerprint: String
    public var brandDarkFingerprint: String
    public var brandVisible: Bool
    public var brandFollowsTheme: Bool
    public var brandSwitchesWithTheme: Bool
    public var aboutIconNoteText: String
}

private func walkViews(_ view: NSView, _ apply: (NSView) -> Void) {
    apply(view)
    for subview in view.subviews { walkViews(subview, apply) }
}

/// 翻转坐标系的设置页：从顶部向下累加，页面高度由内容决定，
/// 外层用 NSScrollView 承载，避免「扩展功能」等长页面内容被固定窗口裁掉。
private final class SettingsPage: DSView {
    private var cursorY: CGFloat = 0
    private let pageWidth: CGFloat

    init(width: CGFloat) {
        self.pageWidth = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        cursorY = DS.Space.lg
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    var contentHeight: CGFloat { cursorY + DS.Space.lg }

    func section(_ title: String) {
        let label = NSTextField(labelWithString: title)
        label.font = DS.Font.scaled(12, weight: .bold)
        label.tag = 1
        label.frame = NSRect(x: DS.Space.xl, y: cursorY, width: pageWidth - 40, height: 18)
        label.setAccessibilityLabel(title)
        addSubview(label)
        cursorY += 26
    }

    func row(_ title: String, _ control: NSView, note: String? = nil) {
        let height: CGFloat = note == nil ? 30 : 48
        if !title.isEmpty {
            let label = NSTextField(labelWithString: title)
            label.font = DS.Font.scaled(12)
            label.tag = 2
            label.alignment = .right
            label.frame = NSRect(x: DS.Space.lg, y: cursorY + 4, width: 178, height: 18)
            addSubview(label)
        }
        control.frame = NSRect(x: 204, y: cursorY, width: 360, height: DS.Space.controlHeight)
        if !title.isEmpty {
            control.setAccessibilityLabel(title)
            control.setAccessibilityHelp(title)
        }
        addSubview(control)
        if let note = note {
            let hint = NSTextField(labelWithString: note)
            hint.font = DS.Font.scaled(11)
            hint.tag = 3
            hint.lineBreakMode = .byTruncatingTail
            hint.frame = NSRect(x: 204, y: cursorY + 26, width: 480, height: 15)
            hint.setAccessibilityLabel(note)
            addSubview(hint)
        }
        cursorY += height + DS.Space.xs
    }

    func paragraph(_ text: String, height: CGFloat = 40) {
        let label = NSTextField(labelWithString: text)
        label.font = DS.Font.scaled(11)
        label.tag = 4
        label.lineBreakMode = .byWordWrapping
        label.frame = NSRect(x: DS.Space.xl, y: cursorY, width: pageWidth - 40, height: height)
        label.setAccessibilityLabel(text)
        addSubview(label)
        cursorY += height + DS.Space.sm
    }

    func attach(_ view: NSView, height: CGFloat) {
        view.frame = NSRect(x: DS.Space.xl, y: cursorY, width: pageWidth - 40, height: height)
        addSubview(view)
        cursorY += height + DS.Space.sm
    }
}

public final class DurnSettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    public static let shared = DurnSettingsWindowController()

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }

    private let store = DurnSettingsStore()
    private var settings: DurnSettings = .default
    /// 写入器按「控件」登记：改一个控件只写它对应的那一个偏好字段，
    /// 不再把整份窗口快照（可能已经过期）回写，避免把菜单里刚改的值偷偷覆盖掉。
    private var writers: [(NSControl, (inout DurnSettings) -> Void)] = []
    private let tabView = NSTabView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var runtime: DurnRuntime?
    private var tableRows: [[String]] = []
    private var rowIDs: [String] = []
    private var dataKind = "dictionary"
    private let tableView = NSTableView()
    private var pages: [DurnSettingsTab: SettingsPage] = [:]
    /// K-040：关于页的品牌图，按主题显示用户指定的浅 / 深两套图标。
    private var brandImageView: DurnBrandImageView?
    private var themeObserver: NSObjectProtocol?

    // 本地同步：只在用户打开「设备与同步」页时创建并启动，输入进程不持有网络对象。
    private var coordinator: LocalSyncCoordinator?
    private lazy var pluginRegistry: DurnPluginRegistry = {
        let registry = DurnPluginRegistry()
        registry.runtimeState = DurnSyncPluginRuntimeState()
        return registry
    }()
    private var syncWriters: [(inout SyncState) -> Void] = []
    private var syncStatusLabel: NSTextField?
    private var syncPeersTable: NSTableView?
    private var syncAuditTable: NSTableView?
    private var syncPeers: [SyncPeer] = []
    private var syncAuditRows: [String] = []
    private var syncScopeButtons: [SyncScope: NSButton] = [:]

    // 关于页：更新检查结果与反馈/支持入口。reload() 会重建页面并清空这些引用。
    private var updateStatusLabel: NSTextField?
    private var updateOpenButton: NSButton?
    private var pendingUpdateURL: URL?
    private var hasAutoCheckedUpdates = false

    // 菜单跳转：Prompt 配置入口需要把对应输入框设为第一响应者。
    private var aiAssistantPromptField: NSTextField?
    private var translatePromptField: NSTextField?
    private var pendingAIPromptFocus: String?

    private func syncCoordinator() -> LocalSyncCoordinator {
        if let existing = coordinator { return existing }
        let instance = LocalSyncCoordinator()
        instance.onChange = { [weak self] in
            DispatchQueue.main.async { self?.refreshSyncViews() }
        }
        instance.onPendingRequest = { [weak self] request in
            DispatchQueue.main.async { self?.presentSyncRequest(request) }
        }
        coordinator = instance
        return instance
    }

    /// 隔空传送窗口共用同一个 coordinator：两个窗口若各自起一份 LANTransport，
    /// 会争抢同一个 TCP 端口 / Bonjour 服务名，导致「发现到的设备」互相打架。
    public func sharedSyncCoordinator() -> LocalSyncCoordinator { syncCoordinator() }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "启椟 Durn · 偏好设置"
        window.isReleasedWhenClosed = false
        window.level = .floating
        super.init(window: window)
        buildChrome()
        themeObserver = NotificationCenter.default.addObserver(
            forName: AppearanceManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyAllThemes() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification, object: window
        )
        reload()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer = themeObserver { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - 窗口骨架

    private func buildChrome() {
        guard let content = window?.contentView else { return }
        tabView.frame = NSRect(x: 0, y: 44, width: 720, height: 516)
        tabView.font = DS.Font.scaled(12)
        content.addSubview(tabView)

        statusLabel.font = DS.Font.scaled(11)
        statusLabel.tag = 6
        statusLabel.frame = NSRect(x: 16, y: 14, width: 440, height: 18)
        content.addSubview(statusLabel)

        let reset = NSButton(title: "恢复默认…", target: self, action: #selector(resetClicked))
        reset.bezelStyle = .rounded
        reset.tag = 5
        reset.frame = NSRect(x: 570, y: 10, width: 62, height: 24)
        reset.setAccessibilityHelp("清空全部偏好并恢复默认值，不会删除词库数据")
        content.addSubview(reset)

        let close = NSButton(title: "关闭", target: self, action: #selector(closeClicked))
        close.bezelStyle = .rounded
        // 此前 keyEquivalent="\r" 把关闭按钮设成默认按钮：在任意文本框按回车都会关窗，
        // 未提交的编辑内容随之丢失。改为 Escape 显式关闭，⌘W 由系统窗口处理。
        close.keyEquivalent = "\u{1b}"
        close.toolTip = "关闭（Esc）"
        close.setAccessibilityHelp("关闭偏好设置窗口")
        close.frame = NSRect(x: 638, y: 10, width: 66, height: 24)
        content.addSubview(close)
    }

    public func show(tab: DurnSettingsTab = .general) {
        AppearanceManager.shared.refresh()
        reload()
        tabView.selectTabViewItem(at: tab.rawValue)
        scrollToTop()
        if let win = window { DurnWindowPresentation.present(win) }
        // 网络通道只在用户主动打开同步页时启动，绝不跟随输入法进程常驻。
        if tab == .sync {
            syncCoordinator().start()
            refreshSyncViews()
        }
        maybeAutoCheckUpdates()
        // 菜单「配置 AI 助手提示词… / 配置边写边译 Prompt…」直达对应输入框。
        if let focus = pendingAIPromptFocus {
            pendingAIPromptFocus = nil
            let field = focus == "translate" ? translatePromptField : aiAssistantPromptField
            if let field = field { window?.makeFirstResponder(field) }
        }
    }

    /// K-040 诊断接口：把「窗口里用户真正看得到的保存路径」与两个 popup 的真实选项
    /// 暴露给 `--diagnose-settings`。只验证常量、不验证界面，挡不住文案写错路径的回归。
    public func stateForDiagnostics() -> DurnSettingsWindowDiagnostics {
        var aboutText = ""
        var iconNote = ""
        var pageSizeOptions: [String] = []
        var scriptOptions: [String] = []
        func scan(_ view: NSView, _ visit: (NSView) -> Void) {
            visit(view)
            for subview in view.subviews { scan(subview, visit) }
        }
        if let about = pages[.about] {
            scan(about) { view in
                if let label = view as? NSTextField {
                    if label.stringValue.contains("偏好（唯一真源）") { aboutText = label.stringValue }
                    if label.stringValue.contains("菜单栏图标由 macOS") { iconNote = label.stringValue }
                }
            }
        }
        if let general = pages[.general] {
            scan(general) { view in
                guard let popup = view as? NSPopUpButton else { return }
                let titles = popup.itemTitles
                if titles.contains("7 个") && titles.contains("10 个") { pageSizeOptions = titles }
                if titles.contains("繁体中文") && titles.contains("简体中文") { scriptOptions = titles }
            }
        }
        // 品牌图标：两套资源必须真的不同，关于页必须显示当前主题那张，
        // 且强制切到另一主题时视图必须跟着换图（走的是生产同一条 apply 路径）。
        let lightFP = DurnBrandIcon.fingerprint(DurnBrandIcon.image(isDark: false))
        let darkFP = DurnBrandIcon.fingerprint(DurnBrandIcon.image(isDark: true))
        let currentDark = DS.current.isDark
        let currentFP = DurnBrandIcon.fingerprint(brandImageView?.image)
        var switches = false
        if let view = brandImageView {
            let forced = !currentDark
            view.forcedDark = forced
            let forcedFP = DurnBrandIcon.fingerprint(view.image)
            switches = !forcedFP.isEmpty && forcedFP == (forced ? darkFP : lightFP)
            view.forcedDark = nil
        }
        return DurnSettingsWindowDiagnostics(
            statusText: statusLabel.stringValue,
            aboutPreferenceText: aboutText,
            windowMapped: (window?.windowNumber ?? -1) > 0,
            windowNumber: window?.windowNumber ?? -1,
            pageSizePopupOptions: pageSizeOptions,
            scriptPopupOptions: scriptOptions,
            brandLightFingerprint: lightFP,
            brandDarkFingerprint: darkFP,
            brandVisible: brandImageView?.image != nil,
            brandFollowsTheme: !currentFP.isEmpty
                && currentFP == (currentDark ? darkFP : lightFP),
            brandSwitchesWithTheme: switches,
            aboutIconNoteText: iconNote)
    }

    /// 菜单「管理用户自定义词典… / 编辑自定义短语…」：打开数据管理页并切到对应数据集。
    public func showData(kind: String) {
        dataKind = ["dictionary", "phrase", "prompt"].contains(kind) ? kind : "dictionary"
        show(tab: .data)
    }

    /// 菜单「配置 AI 助手的提示词… / 配置边写边译 Prompt…」。
    public func showAIPromptEditor(kind: String) {
        pendingAIPromptFocus = kind
        show(tab: .candidates)
    }

    /// 菜单「恢复默认设置…」：确认框必须以 sheet 形式挂在设置窗口上，
    /// 输入法进程里直接 runModal 会重入 handle(_:client:)。
    public func resetFromMenu() {
        show(tab: .general)
        resetClicked()
    }

    /// 菜单「检查更新…」：打开关于页并立刻执行一次手动检查（只发一个 HTTPS GET）。
    public func checkUpdatesFromMenu() {
        show(tab: .about)
        performUpdateCheck(automatic: false)
    }

    /// 只有用户显式开启「打开偏好设置时检查更新」才发起请求；每次进程最多一次，
    /// 结果只写入底部状态栏，不弹窗、不下载、不安装。
    private func maybeAutoCheckUpdates() {
        guard settings.checkUpdatesOnLaunch, !hasAutoCheckedUpdates else { return }
        hasAutoCheckedUpdates = true
        performUpdateCheck(automatic: true)
    }

    private func scrollToTop() {
        for item in tabView.tabViewItems {
            (item.view as? NSScrollView)?.contentView.scroll(to: NSPoint(x: 0, y: 0))
        }
    }

    /// 每次打开都从偏好存储重建页面，保证外部修改（defaults / 菜单）能立即反映到 UI。
    private func reload() {
        settings = store.load()
        writers.removeAll()
        syncWriters.removeAll()
        syncScopeButtons.removeAll()
        syncStatusLabel = nil
        syncPeersTable = nil
        syncAuditTable = nil
        updateStatusLabel = nil
        updateOpenButton = nil
        pendingUpdateURL = nil
        aiAssistantPromptField = nil
        translatePromptField = nil
        pages.removeAll()
        brandImageView = nil
        tabView.tabViewItems.forEach { tabView.removeTabViewItem($0) }
        runtime = try? DurnRuntime()
        for tab in DurnSettingsTab.allCases {
            let page = SettingsPage(width: 720)
            build(tab, into: page)
            page.frame = NSRect(x: 0, y: 0, width: 720, height: max(516, page.contentHeight))
            let pageRef = page
            pageRef.themeStyle = { [weak pageRef] theme in
                guard let pageRef = pageRef else { return }
                pageRef.layer?.backgroundColor = theme.window.cgColor
                walkViews(pageRef) { view in
                    if let label = view as? NSTextField, !label.isEditable {
                        switch label.tag {
                        case 1: label.textColor = theme.brand
                        case 2: label.textColor = theme.text
                        case 3: label.textColor = theme.textTertiary
                        case 4, 6: label.textColor = theme.textSecondary
                        default: break
                        }
                    }
                    if let button = view as? NSButton {
                        button.contentTintColor = button.tag == 5 ? theme.warning : theme.brand
                    }
                    if let table = view as? NSTableView {
                        table.backgroundColor = theme.surfaceAlt
                    }
                }
            }
            page.applyTheme()
            pages[tab] = page

            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 720, height: 516))
            scroll.hasVerticalScroller = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            scroll.documentView = page
            let item = NSTabViewItem(identifier: tab.title)
            item.label = tab.title
            item.view = scroll
            tabView.addTabViewItem(item)
        }
        statusLabel.stringValue = "设置保存在 " + DurnSettingsStore.settingsFileDisplayPath
        applyAllThemes()
    }

    private func applyAllThemes() {
        let theme = DS.current
        window?.backgroundColor = theme.window
        statusLabel.textColor = theme.textSecondary
        for page in pages.values { page.applyTheme() }
        for view in window?.contentView?.subviews ?? [] {
            if let button = view as? NSButton {
                button.contentTintColor = button.tag == 5 ? theme.warning : theme.brand
            }
        }
        tableView.backgroundColor = theme.surfaceAlt
        tableView.reloadData()
    }

    // MARK: - 控件工厂

    private func checkbox(
        _ page: SettingsPage,
        _ title: String,
        get: @escaping (DurnSettings) -> Bool,
        set: @escaping (inout DurnSettings, Bool) -> Void,
        note: String? = nil
    ) {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(controlChanged(_:)))
        button.state = get(settings) ? .on : .off
        button.font = DS.Font.scaled(12)
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(note ?? title)
        page.row("", button, note: note)
        writers.append((button, { value in set(&value, button.state == .on) }))
    }

    private func popup(
        _ page: SettingsPage,
        _ title: String,
        options: [(String, String)],
        get: @escaping (DurnSettings) -> String,
        set: @escaping (inout DurnSettings, String) -> Void,
        note: String? = nil
    ) {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = self
        button.action = #selector(controlChanged(_:))
        for (name, value) in options {
            button.addItem(withTitle: name)
            button.lastItem?.representedObject = value
        }
        let current = get(settings)
        if let index = options.firstIndex(where: { $0.1 == current }) { button.selectItem(at: index) }
        page.row(title, button, note: note)
        writers.append((button, { value in
            if let raw = button.selectedItem?.representedObject as? String { set(&value, raw) }
        }))
    }

    private func slider(
        _ page: SettingsPage,
        _ title: String,
        min: Double,
        max: Double,
        get: @escaping (DurnSettings) -> Int,
        set: @escaping (inout DurnSettings, Int) -> Void,
        suffix: String = "",
        note: String? = nil
    ) {
        let container = NSView(frame: .zero)
        let control = NSSlider(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        control.minValue = min
        control.maxValue = max
        control.intValue = Int32(get(settings))
        // 拖动过程中不连续写偏好：否则每次数值变化都会广播 didChange，
        // 让正在输入的 IMK 会话反复 reloadSettings 并隐藏候选面板。
        control.isContinuous = false
        control.target = self
        control.action = #selector(controlChanged(_:))
        let label = NSTextField(labelWithString: "\(control.intValue)\(suffix)")
        label.font = DS.Font.scaled(11)
        label.tag = 3
        label.frame = NSRect(x: 258, y: 2, width: 96, height: 20)
        container.addSubview(control)
        container.addSubview(label)
        page.row(title, container, note: note)
        writers.append((control, { value in
            set(&value, Int(control.intValue))
            label.stringValue = "\(control.intValue)\(suffix)"
        }))
    }

    @discardableResult
    private func textField(
        _ page: SettingsPage,
        _ title: String,
        placeholder: String,
        get: @escaping (DurnSettings) -> String,
        set: @escaping (inout DurnSettings, String) -> Void,
        note: String? = nil
    ) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.stringValue = get(settings)
        field.placeholderString = placeholder
        field.target = self
        field.action = #selector(controlChanged(_:))
        page.row(title, field, note: note)
        writers.append((field, { value in set(&value, field.stringValue) }))
        return field
    }

    // MARK: - 页面

    private func build(_ tab: DurnSettingsTab, into page: SettingsPage) {
        switch tab {
        case .general: buildGeneral(page)
        case .candidates: buildCandidates(page)
        case .commit: buildCommit(page)
        case .sources: buildSources(page)
        case .data: buildData(page)
        case .plugins: buildPlugins(page)
        case .sync: buildSync(page)
        case .about: buildAbout(page)
        }
    }

    private func buildGeneral(_ page: SettingsPage) {
        page.section("中文输入引擎")
        popup(page, "引擎", options: DurnChineseEngine.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.chineseEngine.rawValue },
              set: { $0.chineseEngine = DurnChineseEngine(rawValue: $1) ?? .native },
              note: "默认使用 Durn 自有 C++17 内核；切换后重建输入会话，无需重新安装输入法。")
        let probe = DurnNativeEngine()
        if probe.isAvailable {
            page.paragraph("原生引擎状态：\(probe.entryCount) 条词条已加载 · \(probe.statusMessage)", height: 28)
            page.paragraph(DurnChineseEngine.native.explanatoryText, height: 32)
        } else {
            page.paragraph("原生引擎不可用：\(probe.statusMessage)。请运行 scripts/build-dict.sh 生成词库，或临时切换到 Rime 兼容引擎。", height: 40)
        }

        page.section("外观")
        popup(page, "主题", options: DurnAppearanceMode.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.appearanceMode.rawValue },
              set: { $0.appearanceMode = DurnAppearanceMode(rawValue: $1) ?? .system },
              note: "切换后立即生效。")

        page.section("候选窗口")
        popup(page, "每页候选数", options: (1...10).map { ("\($0) 个", "\($0)") },
              get: { String($0.pageSize) }, set: { $0.pageSize = Int($1) ?? 5 },
              note: "每页最多显示的候选条数，立即生效；词库候选不足时按实际数量显示。候选池上限需 ≥ 此值。")
        slider(page, "候选池上限", min: 9, max: 100, get: { $0.maxCandidates },
               set: { $0.maxCandidates = $1 }, suffix: " 项", note: "一轮输入最多保留多少候选用于分页。")
        checkbox(page, "启用候选分页", get: { $0.pagingEnabled },
                 set: { $0.pagingEnabled = $1 }, note: "翻页：PageUp / PageDown，或点面板右下角箭头；↑↓ 与 - / = 均用于移动选中项，到页尾自动翻页。")
        slider(page, "候选字号", min: 11, max: 24, get: { Int($0.candidateFontSize) },
               set: { $0.candidateFontSize = Double($1) }, suffix: " pt")
        slider(page, "候选列表宽度", min: 180, max: 520, get: { Int($0.panelWidth) },
               set: { $0.panelWidth = Double($1) }, suffix: " pt")
        popup(page, "候选窗固定位置", options: DurnPanelAnchor.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.panelAnchor.rawValue },
              set: { $0.panelAnchor = DurnPanelAnchor(rawValue: $1) ?? .bottomCenter },
              note: DurnPanelAnchor.bottomCenter.explanatoryText)
        slider(page, "底部保留边距", min: 0, max: 320, get: { Int($0.panelBottomInset) },
               set: { $0.panelBottomInset = Double($1) }, suffix: " px",
               note: "默认 123 像素；候选窗不再跟随光标或输入框漂移，右侧详情与 AI 第三列一起固定。")

        page.section("输入习惯")
        popup(page, "中英切换快捷键", options: DurnModeSwitchShortcut.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.modeSwitchShortcut.rawValue }, set: { $0.modeSwitchShortcut = DurnModeSwitchShortcut(rawValue: $1) ?? .optionSpace },
              note: "这里是「附加」快捷键。Caps Lock 始终独立用于中英互切：任意输入状态下按一下就清空组合串与候选，切到全新英文态（只输出 ASCII），再按一下回中文；灯亮期间不产生全大写，Shift 仍出大写。")
        popup(page, "默认输入模式", options: DurnDefaultMode.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.defaultMode.rawValue }, set: { $0.defaultMode = DurnDefaultMode(rawValue: $1) ?? .chinese })
        checkbox(page, "拼音习惯纠错（celue → celve）", get: { $0.pinyinCorrectionEnabled },
                 set: { $0.pinyinCorrectionEnabled = $1 },
                 note: "按汉语音节表与真实拼写错误习惯修正；修正候选排在正常词条之后，不抢占输入。")
        checkbox(page, "连续输入自动组词", get: { $0.continuousBondingEnabled },
                 set: { $0.continuousBondingEnabled = $1 },
                 note: "连续选单字上屏会自动粘成新词；二次确认后写入本机个人词库。按按键时间偏移自适应断句。")
        checkbox(page, "中英混输自动识别（U盘 / prompt）", get: { $0.mixedInputEnabled },
                 set: { $0.mixedInputEnabled = $1 },
                 note: "组合串含大写字母或不是合法拼音时，给一个保留原样大小写的 ASCII 上屏候选。")
        checkbox(page, "Shift+字母直接输入大写字母", get: { $0.shiftInsertsUppercase },
                 set: { $0.shiftInsertsUppercase = $1 },
                 note: "组合串为空时直接上屏大写字母；组合串非空且有右侧相关候选时 Shift+D 进入右侧焦点；其余情况按中英混输继续输入。→ 始终是稳定的焦点入口。")

        page.section("模糊音（参考鼠须管 / Rime 策略）")
        page.paragraph("按汉语音节切分后逐音节替换，结果必须通过音节表校验；每组可独立开关，关闭后不再生成对应修正候选。", height: 30)
        let resolvedRules = FuzzyPinyinRules.resolved(settings.enabledFuzzyPinyinRules)
        for group in FuzzyPinyinRules.groups {
            let ruleID = group.id
            checkbox(page, group.name,
                     get: { FuzzyPinyinRules.resolved($0.enabledFuzzyPinyinRules).contains(ruleID) },
                     set: { value, enabled in
                         var rules = FuzzyPinyinRules.resolved(value.enabledFuzzyPinyinRules)
                         if enabled { rules.insert(ruleID) } else { rules.remove(ruleID) }
                         value.enabledFuzzyPinyinRules = rules
                     },
                     note: group.note)
        }
        page.paragraph("当前启用 \(resolvedRules.count)/\(FuzzyPinyinRules.groups.count) 组；个性化调频词表可在「数据管理」或系统输入法菜单里打开编辑。", height: 28)

        page.section("输出模式（简体 / 繁体 / 英文）")
        popup(page, "输出字符脚本", options: DurnOutputScript.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.outputScript.rawValue },
              set: { value, raw in
                  value.outputScript = DurnOutputScript(rawValue: raw) ?? .simplified
                  value.defaultMode = value.outputScript == .english ? .english : .chinese
              },
              note: "硬约束：选中后候选列表与上屏文本只输出该模式的编码；也可从系统输入法菜单快速切换。")
        page.paragraph("简体：繁体词条自动转简体；繁体：简体词条自动转繁体；英文：只保留 ASCII 候选，汉字不进入列表（网址、文件名场景）。转换由本机 ICU 完成，不联网。", height: 42)

        page.section("组合串中的标点")
        popup(page, "中间标点策略", options: DurnPunctuationPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.punctuationPolicy.rawValue },
              set: { $0.punctuationPolicy = DurnPunctuationPolicy(rawValue: $1) ?? .rawPreferred },
              note: DurnPunctuationPolicy.rawPreferred.explanatoryText)
        page.paragraph("组合串未上屏时按标点会结束当前段并继续下一段：www → . → baidu → . → com，或 report → . → md。组合为空时标点仍交还原应用。", height: 42)
        page.paragraph("说明：按键与设置修改后立即生效，无需重新安装输入法；切换输入源或重新激活时会重载偏好。", height: 32)

        page.section("软件更新")
        checkbox(page, "打开偏好设置时检查更新", get: { $0.checkUpdatesOnLaunch },
                 set: { $0.checkUpdatesOnLaunch = $1 },
                 note: "默认关闭。开启后只向配置的 HTTPS 更新源发一个 GET 请求，不上传任何本机数据，也不会自动下载或安装。")
        let info = DurnBuildInfo.current
        page.paragraph("当前版本 \(info.version)（build \(info.buildNumber)）· 渠道 \(info.channel)。正式更新包由 Developer ID 签名并经 Apple 公证；安装仍需手动运行安装包。", height: 36)
    }

    private func buildCandidates(_ page: SettingsPage) {
        page.section("候选内容")
        checkbox(page, "显示候选类型标签", get: { $0.showTypeBadge }, set: { $0.showTypeBadge = $1 })
        checkbox(page, "选中候选后向右展开详情", get: { $0.horizontalDetail }, set: { $0.horizontalDetail = $1 },
                 note: "PRD 4.2：详情区出现在候选列表右侧，Tab 展开 / 收起，Esc 只收起详情。")
        checkbox(page, "精确快捷码自动展开", get: { $0.autoExpandOnExact }, set: { $0.autoExpandOnExact = $1 })

        page.section("英文扩展（学单词模式）")
        checkbox(page, "选中候选右侧显示英文扩展", get: { $0.showEnglishGloss }, set: { $0.showEnglishGloss = $1 },
                 note: "选中候选后在右侧以 (English) 括号形式给出英文；数据来自内置词表 + 自定义 JSON，全程本地。")
        popup(page, "英文展示样式", options: DurnGlossStyle.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.glossStyle.rawValue }, set: { $0.glossStyle = DurnGlossStyle(rawValue: $1) ?? .parentheses })
        checkbox(page, "详情区显示释义、例句与扩展词句", get: { $0.showEnglishInDetail }, set: { $0.showEnglishInDetail = $1 })
        checkbox(page, "学单词模式", get: { $0.learningMode }, set: { $0.learningMode = $1 },
                 note: "输入中文时优先展示该候选的英文翻译、释义、例句与扩展词句（PRD 3.2 / readme）。")
        textField(page, "自定义词表 JSON", placeholder: "留空则使用 ~/Library/Application Support/Durn/glossary.json",
                  get: { $0.customGlossaryPath }, set: { $0.customGlossaryPath = $1 },
                  note: "格式：{\"输入法\": {\"primary\": \"input method\", \"examples\": [\"...\"]}}")

        page.section("AI 优化（第三列）")
        checkbox(page, "默认显示第三列 AI 优化", get: { $0.showAIOptimizationColumn },
                 set: { $0.showAIOptimizationColumn = $1 },
                 note: "候选列表与相关详情之外再展开一列；默认关闭，也可从系统输入法菜单快速切换。")
        checkbox(page, "在第三列显示 AI 助手", get: { $0.showAIAssistant },
                 set: { $0.showAIAssistant = $1 },
                 note: "开启时会自动显示第三列；当前只显示本地配置状态，不调用任何模型。")
        aiAssistantPromptField = textField(page, "AI 助手提示词",
                  placeholder: "使用 {text} 表示当前候选文本",
                  get: { $0.aiAssistantPrompt }, set: { $0.aiAssistantPrompt = $1 },
                  note: "本地保存，供后续接入模型时使用；不会发起网络请求。")
        translatePromptField = textField(page, "边写边译 Prompt",
                  placeholder: "使用 {text} 表示当前候选文本",
                  get: { $0.translatePrompt }, set: { $0.translatePrompt = $1 },
                  note: "本地保存；在线翻译尚未接入，本版本不会自动执行。")
        page.paragraph("第三列是本地配置与状态的可视入口：当前版本未接入远程或本地模型，不生成 AI 结果、不发送输入内容、不上传任何数据。开关与提示词也可从系统输入法菜单的「AI 优化（第三列）」直接调整。", height: 56)
    }

    private func buildCommit(_ page: SettingsPage) {
        page.section("按键与上屏策略")
        popup(page, "空格键", options: DurnSpacePolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.spacePolicy.rawValue }, set: { $0.spacePolicy = DurnSpacePolicy(rawValue: $1) ?? .selectedCandidate })
        popup(page, "回车键", options: DurnReturnPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.returnPolicy.rawValue }, set: { $0.returnPolicy = DurnReturnPolicy(rawValue: $1) ?? .rawComposition })
        popup(page, "数字键", options: DurnDigitPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.digitPolicy.rawValue }, set: { $0.digitPolicy = DurnDigitPolicy(rawValue: $1) ?? .commit },
              note: "数字键仅选择时，需要再按空格 / 回车上屏；默认直接上屏对应候选。")
        checkbox(page, "精确快捷码唯一命中时直接上屏", get: { $0.autoCommitExactShortcut },
                 set: { $0.autoCommitExactShortcut = $1 }, note: "PRD 4.3.2：仅对唯一且精确匹配的缩写候选生效。")
        page.paragraph("上屏（commit）与 Agent / Prompt 执行是两个不同动作。任何需要确认的动作都必须在右侧详情中明确点击，不会因候选选择自动执行。", height: 42)
    }

    private func buildSources(_ page: SettingsPage) {
        page.section("召回数据源（V1.0 已实现）")
        for entry in DurnFeatureID.providers {
            checkbox(page, entry.name,
                     get: { $0.isProviderEnabled(entry.id) },
                     set: { $0.enabledProviders[entry.id] = $1 },
                     note: entry.note)
        }
        page.section("匹配策略")
        checkbox(page, "允许模糊匹配候选", get: { $0.fuzzyMatchEnabled }, set: { $0.fuzzyMatchEnabled = $1 },
                 note: "关闭后过滤 fuzzy 策略候选；精确、前缀、缩写、关键词召回不受影响。")
        checkbox(page, "本地向量语义召回（接口预留）", get: { $0.semanticRecallEnabled },
                 set: { $0.semanticRecallEnabled = $1 },
                 note: "Phase 2 能力：当前版本只记录偏好，不会发起模型或网络请求。")
    }

    private func buildData(_ page: SettingsPage) {
        page.section("个人数据（SQLite / 本地）")
        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        tableView.frame = NSRect(x: 0, y: 0, width: 680, height: 200)
        for (index, title) in ["名称 / 词", "内容 / 模板", "读音 / 触发码"].enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col\(index)"))
            column.title = title
            column.width = index == 1 ? 300 : 180
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        scroll.documentView = tableView
        page.attach(scroll, height: 208)

        let actions = NSView(frame: .zero)
        let buttons: [(String, Selector, Bool)] = [
            ("刷新", #selector(refreshData), false),
            ("添加…", #selector(addRecord), false),
            ("删除选中", #selector(deleteRecord), true),
            ("导入并部署…", #selector(importData), false),
            ("回滚上一版本", #selector(rollbackData), true),
        ]
        var x: CGFloat = 0
        for (title, action, destructive) in buttons {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(11)
            if destructive {
                button.tag = 5
                button.setAccessibilityHelp("破坏性操作，执行前会再次确认")
            }
            button.frame = NSRect(x: x, y: 0, width: title.count > 6 ? 116 : 92, height: 24)
            actions.addSubview(button)
            x += title.count > 6 ? 122 : 98
        }
        page.attach(actions, height: 28)

        let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        kindPopup.addItems(withTitles: ["个人词库", "短语与句子", "Prompt"])
        kindPopup.item(at: 0)?.representedObject = "dictionary"
        kindPopup.item(at: 1)?.representedObject = "phrase"
        kindPopup.item(at: 2)?.representedObject = "prompt"
        // 菜单「管理用户自定义词典… / 编辑自定义短语…」会预设 dataKind，
        // 这里必须同步弹出按钮，否则表格显示的数据与下拉框不一致。
        if let index = ["dictionary", "phrase", "prompt"].firstIndex(of: dataKind) {
            kindPopup.selectItem(at: index)
        }
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged(_:))
        page.row("编辑对象", kindPopup, note: "导入 / 部署会替换当前词库快照，可回滚；手工添加的数据请先导出或备份。")
        loadDataRows()
        tableView.reloadData()
    }

    // MARK: - 插件（readme 功能清单 → 统一插件形态）

    private func buildPlugins(_ page: SettingsPage) {
        page.paragraph("所有扩展能力统一登记为插件：每个插件声明权限、交付形态、负责的候选 Provider 与实际入口。未实现的能力标注「规划中」且开关禁用，不产生任何网络、语音、剪贴板或 Agent 行为；已可用插件关闭后，其 Provider 立即退出候选召回。", height: 56)
        let snapshot = settings
        for descriptor in pluginRegistry.descriptors {
            let enabled = pluginRegistry.isEnabled(descriptor.id, settings: snapshot)
            let button = NSButton(
                checkboxWithTitle: "\(descriptor.name)  ·  \(descriptor.availability.displayName)",
                target: self, action: #selector(pluginToggled(_:)))
            button.state = enabled ? .on : .off
            button.isEnabled = descriptor.availability != .planned
            button.font = DS.Font.scaled(12)
            button.identifier = NSUserInterfaceItemIdentifier(descriptor.id)
            button.setAccessibilityLabel(descriptor.name)
            button.setAccessibilityHelp(descriptor.summary)
            page.row("", button, note: "\(descriptor.phase) · 权限：\(descriptor.permission.displayName) · \(descriptor.summary)")
            if !descriptor.entryHint.isEmpty {
                page.paragraph("入口：\(descriptor.entryHint)", height: 16)
            }
        }
        page.section("说明")
        page.paragraph("插件开关与「数据源」页共用同一份偏好，切换后立即广播配置变更；基础中文 / 英文引擎不属于任何插件，永远不会因插件配置失效。语音、录音笔、AI 助手等尚未接入本地模型的能力不会被伪装成已实现。", height: 48)
    }

    @objc private func pluginToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        pluginRegistry.setEnabled(id, sender.state == .on)
        settings = store.load()
        statusLabel.stringValue = "插件开关已保存 · 立即生效"
    }

    // MARK: - 设备与同步（Localbase：局域网 + 蓝牙，串码识别）

    private func buildSync(_ page: SettingsPage) {
        let coordinator = syncCoordinator()
        let state = coordinator.syncStore.state()

        page.paragraph("Durn 是 Localbase：同步只在「同一局域网」或「蓝牙 / 点对点」直连完成，不经过任何云端服务器。每台设备本地生成串码用于识别；网络里只传串码摘要，配对、数据写入和隔空传送都必须由接收端确认。同步失败不影响本地数据，冲突记录保留两份。", height: 60)

        page.section("本机设备")
        let code = NSTextField(labelWithString: coordinator.deviceCode)
        code.font = DS.Font.bold(16)
        code.tag = 2
        code.setAccessibilityLabel("本机设备串码 \(coordinator.deviceCode)")
        page.row("设备串码", code, note: "把这一串码输入到另一台设备的「配对」窗口；串码本身不会发送到网络。")
        page.attach(actionRow([
            ("复制串码", #selector(copyDeviceCode)),
            ("重置串码…", #selector(resetCode)),
            ("打开同步目录…", #selector(openSyncFolder))
        ]), height: 28)
        page.paragraph("设备名：\(coordinator.deviceName) · 数据目录：~/Library/Application Support/Durn/sync/", height: 20)

        page.section("通道与授权")
        syncToggle(page, "启用本地同步（总开关）", get: { $0.enabled }, set: { $0.enabled = $1 },
                   note: "默认关闭。只有打开本开关才会启动网络发现；输入进程不参与同步。")
        syncToggle(page, "同一局域网 Bonjour + TCP", get: { $0.lanEnabled }, set: { $0.lanEnabled = $1 },
                   note: "_durn-sync._tcp 广播 + 直连 TCP；局域网通道传输明文 JSON，请只在可信网络使用。")
        syncToggle(page, "蓝牙 / 点对点 Multipeer", get: { $0.bluetoothEnabled }, set: { $0.bluetoothEnabled = $1 },
                   note: "MCSession 强制加密，系统会在蓝牙与点对点 Wi-Fi 之间自动选择。")
        syncToggle(page, "接收端必须确认", get: { $0.requireReceiveConfirmation }, set: { $0.requireReceiveConfirmation = $1 },
                   note: "Phase 4 验收要求：设备间传送与同步写入必须经过接收端确认。")
        syncToggle(page, "自动同步已配对设备", get: { $0.autoSync }, set: { $0.autoSync = $1 },
                   note: "默认关闭；开启后仍只同步下方勾选的范围。")

        page.section("同步范围（用户决定哪些数据同步）")
        for scope in SyncScope.allCases {
            let button = NSButton(checkboxWithTitle: scope.displayName, target: self,
                                  action: #selector(syncControlChanged(_:)))
            button.state = state.scopes.contains(scope) ? .on : .off
            button.font = DS.Font.scaled(12)
            button.setAccessibilityLabel(scope.displayName)
            page.row("", button)
            let captured = scope
            syncWriters.append { value in
                if button.state == .on { value.scopes.insert(captured) } else { value.scopes.remove(captured) }
            }
            syncScopeButtons[scope] = button
        }

        let status = NSTextField(labelWithString: "")
        status.tag = 3
        status.lineBreakMode = .byTruncatingTail
        page.row("状态", status)
        syncStatusLabel = status

        page.section("附近设备")
        let peers = makeSyncTable([("设备", 300), ("通道", 180), ("状态", 180)])
        syncPeersTable = peers
        let peersScroll = NSScrollView(frame: .zero)
        peersScroll.hasVerticalScroller = true
        peersScroll.borderType = .bezelBorder
        peers.frame = NSRect(x: 0, y: 0, width: 680, height: 130)
        peersScroll.documentView = peers
        page.attach(peersScroll, height: 138)
        page.attach(actionRow([
            ("配对…", #selector(pairDevice)),
            ("立即同步", #selector(syncNow)),
            ("刷新设备", #selector(refreshSync))
        ]), height: 28)
        page.attach(actionRow([
            ("发送剪贴板", #selector(sendClipboard)),
            ("隔空传送文本…", #selector(sendText)),
            ("停止同步", #selector(stopSync))
        ]), height: 28)
        page.paragraph("「发送剪贴板」只在点击时读取剪贴板；隔空传送的内容在接收端确认后才会写入。", height: 20)

        page.section("已配对设备")
        let paired = coordinator.syncStore.state().pairedDevices
        let pairedText = paired.isEmpty ? "暂无已配对设备" : paired.map { "\($0.name) · \($0.trusted ? "已信任" : "待确认")" }.joined(separator: "  /  ")
        page.paragraph(pairedText, height: 24)

        page.section("同步与传送审计")
        let audit = makeSyncTable([("最近操作", 660)])
        syncAuditTable = audit
        let auditScroll = NSScrollView(frame: .zero)
        auditScroll.hasVerticalScroller = true
        auditScroll.borderType = .bezelBorder
        audit.frame = NSRect(x: 0, y: 0, width: 680, height: 120)
        auditScroll.documentView = audit
        page.attach(auditScroll, height: 128)
        refreshSyncViews()
    }

    private func syncToggle(
        _ page: SettingsPage,
        _ title: String,
        get: @escaping (SyncState) -> Bool,
        set: @escaping (inout SyncState, Bool) -> Void,
        note: String? = nil
    ) {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(syncControlChanged(_:)))
        button.state = get(syncCoordinator().syncStore.state()) ? .on : .off
        button.font = DS.Font.scaled(12)
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(note ?? title)
        page.row("", button, note: note)
        syncWriters.append { value in set(&value, button.state == .on) }
    }

    private func makeSyncTable(_ columns: [(String, CGFloat)]) -> NSTableView {
        let table = NSTableView()
        for (index, column) in columns.enumerated() {
            let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("syncCol\(index)"))
            item.title = column.0
            item.width = column.1
            table.addTableColumn(item)
        }
        table.dataSource = self
        table.delegate = self
        return table
    }

    private func actionRow(_ entries: [(String, Selector)]) -> NSView {
        let container = NSView(frame: .zero)
        var x: CGFloat = 0
        for (title, action) in entries {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(11)
            let width: CGFloat = title.count > 5 ? 132 : 104
            button.frame = NSRect(x: x, y: 0, width: width, height: 24)
            button.setAccessibilityLabel(title)
            container.addSubview(button)
            x += width + 8
        }
        return container
    }

    private func refreshSyncViews() {
        guard let coordinator = coordinator else { return }
        let status = coordinator.status()
        syncPeers = coordinator.discoveredPeers
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        syncAuditRows = coordinator.syncStore.audit(limit: 20).map { entry in
            "\(formatter.string(from: Date(timeIntervalSince1970: entry.timestamp))) · \(entry.channel == .lan ? "局域网" : "蓝牙") · \(entry.peerName) · \(entry.result)"
        }
        syncStatusLabel?.stringValue = "\(coordinator.lastMessage) · 发现 \(status.discoveredCount) 台 · 配对 \(status.pairedCount) 台 · 本地 \(status.localRecordCount) 条 · 上次 \(status.lastSyncDescription)"
        syncPeersTable?.reloadData()
        syncAuditTable?.reloadData()
    }

    private func syncCell(_ text: String) -> NSTextField {
        let cell = NSTextField(labelWithString: text)
        cell.lineBreakMode = .byTruncatingTail
        cell.font = DS.Font.scaled(11)
        cell.textColor = DS.current.text
        cell.setAccessibilityLabel(text)
        return cell
    }

    /// 把本地 SQLite / 偏好 / 自定义词表映射成通用同步记录，交给 SyncStore。
    private func bridgeLocalData() {
        guard let runtime = runtime else { return }
        let deviceID = syncCoordinator().deviceID
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        func stamp(_ raw: String) -> Double {
            formatter.date(from: raw)?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        }
        func encode<T: Encodable>(_ value: T) -> String {
            (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }

        var records: [SyncRecord] = []
        if let entries = try? runtime.dictionaryRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "dict:\(entry.id)", scope: .dictionary,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt), deviceID: deviceID))
            }
        }
        if let entries = try? runtime.phraseRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "phrase:\(entry.id)", scope: .phrases,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt), deviceID: deviceID))
            }
        }
        if let entries = try? runtime.promptRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "prompt:\(entry.id)", scope: .prompts,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt), deviceID: deviceID))
            }
        }
        records.append(SyncRecord(id: "preferences:\(deviceID)", scope: .preferences,
                                  content: encode(store.load()), updatedAt: Date().timeIntervalSince1970,
                                  deviceID: deviceID))
        syncCoordinator().ingestLocal(records)
    }

    // MARK: - 同步页动作

    @objc private func syncControlChanged(_ sender: NSControl) {
        let writers = syncWriters
        syncCoordinator().updateState { value in
            for writer in writers { writer(&value) }
        }
        statusLabel.stringValue = "同步设置已保存"
        refreshSyncViews()
    }

    @objc private func copyDeviceCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(syncCoordinator().deviceCode, forType: .string)
        statusLabel.stringValue = "设备串码已复制"
    }

    @objc private func resetCode() {
        confirm(message: "重置设备串码？",
                info: "旧串码立即失效，所有已配对设备都会被移除，需要重新配对。本地数据不会删除。",
                confirmTitle: "重置") { [weak self] in
            guard let self = self else { return }
            _ = DeviceIdentityStore().regenerate()
            self.syncCoordinator().syncStore.updateState { $0.pairedDevices.removeAll() }
            self.coordinator?.stop()
            self.coordinator = nil
            self.reload()
            self.tabView.selectTabViewItem(at: DurnSettingsTab.sync.rawValue)
            self.syncCoordinator().start()
            self.refreshSyncViews()
            self.statusLabel.stringValue = "设备串码已重置，请重新配对"
        }
    }

    @objc private func openSyncFolder() {
        SyncPaths.ensureDirectory()
        NSWorkspace.shared.open(SyncPaths.root)
    }

    @objc private func pairDevice() {
        guard let table = syncPeersTable,
              syncPeers.indices.contains(table.selectedRow) else {
            statusLabel.stringValue = "请先在附近设备列表中选择一台设备"
            return
        }
        let peer = syncPeers[table.selectedRow]
        let alert = NSAlert()
        alert.messageText = "与「\(peer.name)」配对"
        alert.informativeText = "输入对方设备上显示的串码（例如 DURN-XXXX-XXXX）。串码只用于本地校验，不会发送到网络。"
        alert.addButton(withTitle: "发送配对请求")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "DURN-XXXX-XXXX"
        field.setAccessibilityLabel("对方设备串码")
        alert.accessoryView = field
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self else { return }
            let code = field.stringValue
            guard DeviceCode.isValid(code) else {
                self.statusLabel.stringValue = "串码格式不正确，请输入 DURN-XXXX-XXXX"
                return
            }
            self.syncCoordinator().pair(peerKey: peer.key, code: code)
            self.refreshSyncViews()
        }
    }

    @objc private func syncNow() {
        bridgeLocalData()
        syncCoordinator().syncNow()
        refreshSyncViews()
    }

    @objc private func sendClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            statusLabel.stringValue = "剪贴板里没有文本内容"
            return
        }
        syncCoordinator().sendText(text, note: "剪贴板同步")
        refreshSyncViews()
    }

    @objc private func sendText() {
        let alert = NSAlert()
        alert.messageText = "隔空传送文本"
        alert.informativeText = "内容经本地通道发送，接收端确认后才会被接收。"
        alert.addButton(withTitle: "发送")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "要发送的文本"
        field.setAccessibilityLabel("要发送的文本")
        alert.accessoryView = field
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self,
                  !field.stringValue.isEmpty else { return }
            self.syncCoordinator().sendText(field.stringValue, note: "隔空传送")
            self.refreshSyncViews()
        }
    }

    @objc private func refreshSync() {
        syncCoordinator().restart()
        refreshSyncViews()
    }

    @objc private func stopSync() {
        syncCoordinator().stop()
        refreshSyncViews()
    }

    private func presentSyncRequest(_ request: SyncPendingRequest) {
        let title: String
        switch request.kind {
        case "pair": title = "信任设备「\(request.deviceName)」？"
        case "sync": title = "接收来自「\(request.deviceName)」的同步数据？"
        default: title = "接收来自「\(request.deviceName)」的内容？"
        }
        let info = request.kind == "transfer" && !request.preview.isEmpty
            ? "\(request.detail)\n\n内容预览：\(request.preview)"
            : request.detail
        confirm(message: title, info: info, confirmTitle: "确认接收",
                onCancel: { [weak self] in
                    self?.syncCoordinator().confirmPending(accept: false)
                }) { [weak self] in
            guard let self = self else { return }
            if request.kind == "transfer", let text = request.payload.first?.content, !text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            self.syncCoordinator().confirmPending(accept: true)
            if request.kind == "sync" {
                self.runtime = try? DurnRuntime()
                self.loadDataRows()
                self.tableView.reloadData()
            }
            self.statusLabel.stringValue = "已确认：\(request.deviceName)"
            self.refreshSyncViews()
        }
    }

    private func buildAbout(_ page: SettingsPage) {
        let info = DurnBuildInfo.current
        // K-040：真实展示按主题切换的品牌图标，资源来自用户指定的两张新设计稿。
        let brand = DurnBrandImageView(size: 96)
        brandImageView = brand
        page.attach(brand, height: 96)
        page.paragraph("浅色 / 深色分别使用你指定的黑色图标 / 白色图标；菜单栏图标由 macOS 按明暗自动着色。", height: 30)
        page.section("版本")
        page.paragraph("\(info.fullLabel)\nLocal-first、可编程、以用户为中心的个人输入与人机交互 Agent。", height: 44)
        page.paragraph("中文引擎：Durn 自有 C++17 内核 · 词库与偏好全部保存在本机 · 更新只提示、不自动安装", height: 30)

        page.section("软件更新")
        let check = NSButton(title: "检查更新…", target: self, action: #selector(checkForUpdatesClicked(_:)))
        check.bezelStyle = .rounded
        check.setAccessibilityHelp("向配置的更新源发一个 HTTPS GET，比较版本号")
        let openUpdate = NSButton(title: "打开更新页面…", target: self, action: #selector(openUpdatePageClicked(_:)))
        openUpdate.bezelStyle = .rounded
        openUpdate.isEnabled = false
        openUpdate.setAccessibilityHelp("打开新版本的下载或发布说明页面")
        updateOpenButton = openUpdate
        let updateButtons = NSStackView(views: [check, openUpdate])
        updateButtons.orientation = .horizontal
        updateButtons.spacing = DS.Space.sm
        page.row("", updateButtons)
        let initial = info.updateFeedURL.isEmpty
            ? "更新源未配置：在 scripts/release/.env 填 DURN_UPDATE_FEED_URL 后重新打包。"
            : "更新源：\(info.updateFeedURL)"
        let status = NSTextField(labelWithString: initial)
        status.font = DS.Font.scaled(11)
        status.tag = 3
        status.lineBreakMode = .byTruncatingTail
        status.setAccessibilityLabel("更新状态")
        updateStatusLabel = status
        page.attach(status, height: 18)
        page.paragraph("检查只向更新源发一个 HTTPS GET，不上传任何本机数据；安装包需手动下载并以管理员权限安装。", height: 30)

        page.section("社区与支持")
        let community = NSButton(title: "访问社区", target: self, action: #selector(openCommunity(_:)))
        let support = NSButton(title: "帮助与支持", target: self, action: #selector(openSupport(_:)))
        let feedback = NSButton(title: "提交反馈", target: self, action: #selector(openFeedback(_:)))
        for button in [community, support, feedback] { button.bezelStyle = .rounded }
        community.setAccessibilityHelp("打开 Durn 社区页面")
        support.setAccessibilityHelp("打开帮助与支持页面")
        feedback.setAccessibilityHelp("打开反馈入口；附上诊断信息可加快定位")
        let links = NSStackView(views: [community, support, feedback])
        links.orientation = .horizontal
        links.spacing = DS.Space.sm
        page.row("", links)
        page.paragraph("社区：\(info.communityURL)\n帮助与支持：\(info.supportURL)\n反馈：\(info.feedbackURL)", height: 48)
        let copy = NSButton(title: "复制诊断信息", target: self, action: #selector(copyDiagnostics(_:)))
        copy.bezelStyle = .rounded
        copy.setAccessibilityHelp("复制版本、系统、架构与引擎状态，不包含输入内容或个人词库")
        page.row("", copy)

        page.section("安装与注册")
        page.paragraph("Bundle ID：com.durn.inputmethod.durn\n输入源 ID：com.durn.inputmethod.durn（传统单模式）\n安装目录：/Library/Input Methods/Durn.app", height: 60)
        page.section("数据与偏好")
        page.paragraph("偏好（唯一真源）：\(DurnSettingsStore.settingsFileDisplayPath)\n兼容镜像：~/Library/Preferences/\(DurnSettingsStore.suiteName).plist（仅供 defaults read 诊断，可能为空，不代表没保存）\n数据库：~/Library/Application Support/Durn/database/durn.sqlite\n自定义中英词表：~/Library/Application Support/Durn/glossary.json", height: 72)
        page.section("快捷键")
        page.paragraph("Option+Space 中英切换 · ↑↓ 或 - / = 选择 · 数字键上屏 · PageUp/PageDown 翻页 · Tab 展开/收起右侧详情 · Esc 取消", height: 34)
        let open = NSButton(title: "打开数据目录…", target: DurnMenuActions.shared, action: #selector(DurnMenuActions.openDataFolder))
        open.bezelStyle = .rounded
        page.row("", open)
    }

    // MARK: - 关于页动作

    /// 只放行 http(s) 与 mailto，避免 .env 里的错误值变成任意 scheme 调用。
    private func openConfiguredURL(_ raw: String) {
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme) else {
            statusLabel.stringValue = "链接未配置或格式无效：\(raw)"
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func openCommunity(_ sender: Any?) { openConfiguredURL(DurnBuildInfo.current.communityURL) }
    @objc private func openSupport(_ sender: Any?) { openConfiguredURL(DurnBuildInfo.current.supportURL) }
    @objc private func openFeedback(_ sender: Any?) { openConfiguredURL(DurnBuildInfo.current.feedbackURL) }

    @objc private func copyDiagnostics(_ sender: Any?) {
        var text = DurnBuildInfo.current.diagnosticsText
        let engine = DurnNativeEngine()
        text += "\n词库词条: \(engine.entryCount)"
        text += "\n引擎状态: \(engine.statusMessage)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusLabel.stringValue = "诊断信息已复制到剪贴板（不含输入内容与词库）"
    }

    @objc private func checkForUpdatesClicked(_ sender: Any?) { performUpdateCheck(automatic: false) }

    @objc private func openUpdatePageClicked(_ sender: Any?) {
        let info = DurnBuildInfo.current
        let raw = pendingUpdateURL?.absoluteString
            ?? (info.releaseNotesURL.isEmpty ? info.communityURL : info.releaseNotesURL)
        openConfiguredURL(raw)
    }

    private func performUpdateCheck(automatic: Bool) {
        let info = DurnBuildInfo.current
        guard !info.updateFeedURL.isEmpty else {
            if !automatic { setUpdateStatus("未配置更新源：在 scripts/release/.env 填 DURN_UPDATE_FEED_URL 后重新打包") }
            return
        }
        if !automatic { setUpdateStatus("正在检查更新…") }
        DurnUpdateChecker().check(feedURLString: info.updateFeedURL, current: info) { [weak self] outcome in
            DispatchQueue.main.async { self?.apply(outcome, automatic: automatic) }
        }
    }

    private func apply(_ outcome: DurnUpdateOutcome, automatic: Bool) {
        switch outcome {
        case .upToDate(let version):
            DurnUpdateHintStore.clear()
            setUpdateStatus("已是最新版本 \(version)")
        case .available(let release):
            let info = DurnBuildInfo.current
            let raw: String
            if let pkg = release.pkgDownload, !pkg.url.isEmpty {
                raw = pkg.url
            } else if !release.releaseNotesURL.isEmpty {
                raw = release.releaseNotesURL
            } else {
                raw = info.releaseNotesURL
            }
            pendingUpdateURL = raw.isEmpty ? nil : URL(string: raw)
            updateOpenButton?.isEnabled = pendingUpdateURL != nil
            // 菜单「关于」子菜单据此显示「更新至最新版本 x.y.z」提示；只存版本号与页面 URL。
            DurnUpdateHintStore.save(DurnUpdateHint(
                version: release.version, buildNumber: release.buildNumber,
                pageURL: pendingUpdateURL?.absoluteString ?? raw
            ))
            setUpdateStatus("发现新版本 \(release.version)（build \(release.buildNumber)）· 请手动下载安装")
        case .unconfigured:
            if !automatic { setUpdateStatus("未配置更新源") }
        case .failed(let message):
            setUpdateStatus("检查更新失败：\(message)")
        }
    }

    private func setUpdateStatus(_ message: String) {
        updateStatusLabel?.stringValue = message
        statusLabel.stringValue = message
    }

    // MARK: - 保存与确认

    /// 偏好合并真源：从磁盘读最新值，只应用「本次真正被改动的控件」的写入器。
    /// 抽成静态纯函数是为了能在单测里直接证明「菜单改成 7 后，动别的开关不会写回 5」。
    public static func mergedSettings(
        from store: DurnSettingsStore,
        sender: NSControl,
        writers: [(NSControl, (inout DurnSettings) -> Void)]
    ) -> DurnSettings {
        var next = store.load()
        for (control, writer) in writers where control === sender { writer(&next) }
        return next.normalized()
    }

    @objc private func controlChanged(_ sender: NSControl) {
        // K-026：此前这里从「打开窗口时的旧快照」出发、再跑遍所有页面的全部 writers，
        // 菜单里刚把「每页候选数」改成 7，只要在窗口里动任意一个开关就会被写回 5。
        // 现在只写被改动的字段，其余字段一律保留磁盘上的最新值。
        settings = Self.mergedSettings(from: store, sender: sender, writers: writers)
        store.save(settings)
        // K-040：不能只说「已保存」。真回读一次，把实际落盘的值与真实路径一起显示，
        // 用户无需去猜配置存到了哪、有没有写进去；回读不一致时如实报错，不假装成功。
        let readBack = store.load()
        let path = DurnSettingsStore.settingsFileDisplayPath
        if readBack == settings {
            statusLabel.stringValue = "已保存并回读一致 · 每页 \(readBack.pageSize) 条 · "
                + "\(readBack.outputScript.displayName) · \(path)"
        } else {
            statusLabel.stringValue = "写入异常：回读值与刚才选择不一致，请检查 \(path) 的写入权限"
        }
    }

    /// 窗口重新成为前台时重读偏好：菜单 / 另一个进程改过的设置会同步到所有控件，
    /// 避免控件仍是旧值、下一次编辑又把它写回去。保留当前选中的标签页。
    @objc private func windowDidBecomeKey(_ note: Notification) {
        guard (note.object as? NSWindow) === window, window?.isVisible == true else { return }
        let selected = tabView.selectedTabViewItem
            .flatMap { tabView.tabViewItems.firstIndex(of: $0) } ?? DurnSettingsTab.general.rawValue
        reload()
        tabView.selectTabViewItem(at: min(max(selected, 0), tabView.tabViewItems.count - 1))
    }

    /// 所有确认框使用 sheet 而非 runModal：输入法进程嵌套运行循环会重入 handle(_:client:)，
    /// 导致按键顺序错乱。sheet 的回调在主循环里正常派发。
    private func confirm(
        message: String,
        info: String,
        confirmTitle: String,
        onCancel: (() -> Void)? = nil,
        onConfirm: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { onConfirm() } else { onCancel?() }
        }
    }

    @objc private func resetClicked() {
        confirm(
            message: "恢复默认设置？",
            info: "仅重置偏好设置，不删除词库、短语或 Prompt 数据。",
            confirmTitle: "恢复默认"
        ) { [weak self] in
            self?.store.reset()
            self?.reload()
            self?.statusLabel.stringValue = "已恢复默认设置"
        }
    }

    @objc private func closeClicked() { close() }

    // MARK: - 数据管理

    private func loadDataRows() {
        guard let runtime = runtime else { tableRows = []; rowIDs = []; return }
        do {
            switch dataKind {
            case "phrase":
                let entries = try runtime.phraseRepository.all()
                tableRows = entries.map { [$0.title, $0.content, $0.triggerCode ?? ""] }
                rowIDs = entries.map { $0.id }
            case "prompt":
                let entries = try runtime.promptRepository.all()
                tableRows = entries.map { [$0.name, $0.template, $0.triggerTerms.joined(separator: ",")] }
                rowIDs = entries.map { $0.id }
            default:
                let entries = try runtime.dictionaryRepository.all()
                tableRows = entries.map { [$0.word, $0.reading, $0.abbreviation ?? ""] }
                rowIDs = entries.map { $0.id }
            }
        } catch {
            tableRows = []
            rowIDs = []
            statusLabel.stringValue = "读取数据失败：\(error)"
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === syncPeersTable { return syncPeers.count }
        if tableView === syncAuditTable { return syncAuditRows.count }
        return tableRows.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === syncPeersTable {
            guard syncPeers.indices.contains(row), let column = tableColumn else { return nil }
            let index = tableView.tableColumns.firstIndex(of: column) ?? 0
            let peer = syncPeers[row]
            let text: String
            switch index {
            case 0: text = peer.name
            case 1: text = peer.channel == .lan ? "局域网" : "蓝牙 / 点对点"
            default: text = syncCoordinator().isPaired(peer.deviceID) ? "已配对" : "未配对"
            }
            return syncCell(text)
        }
        if tableView === syncAuditTable {
            guard syncAuditRows.indices.contains(row) else { return nil }
            return syncCell(syncAuditRows[row])
        }
        guard let column = tableColumn,
              let index = tableView.tableColumns.firstIndex(of: column),
              tableRows.indices.contains(row),
              tableRows[row].indices.contains(index) else { return nil }
        return syncCell(tableRows[row][index])
    }

    @objc private func kindChanged(_ sender: NSPopUpButton) {
        dataKind = sender.selectedItem?.representedObject as? String ?? "dictionary"
        loadDataRows()
        tableView.reloadData()
    }

    @objc private func refreshData() {
        runtime = try? DurnRuntime()
        loadDataRows()
        tableView.reloadData()
    }

    @objc private func addRecord() {
        guard let runtime = runtime else { return }
        let alert = NSAlert()
        alert.messageText = "添加记录"
        alert.informativeText = dataKind == "dictionary" ? "词 / 读音 / 缩写" : (dataKind == "phrase" ? "标题 / 内容 / 快捷码" : "名称 / 模板 / 触发词(逗号分隔)")
        alert.addButton(withTitle: "添加")
        alert.addButton(withTitle: "取消")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 96))
        var fields: [NSTextField] = []
        for index in 0..<3 {
            let field = NSTextField(frame: NSRect(x: 0, y: 68 - CGFloat(index) * 32, width: 330, height: 24))
            field.placeholderString = ["①", "②", "③"][index]
            field.setAccessibilityLabel(["名称 / 词", "内容 / 模板", "读音 / 触发码"][index])
            accessory.addSubview(field)
            fields.append(field)
        }
        alert.accessoryView = accessory
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self else { return }
            let values = fields.map { $0.stringValue }
            guard !values[0].isEmpty, !values[1].isEmpty else { return }
            do {
                switch self.dataKind {
                case "phrase":
                    try runtime.phraseRepository.upsert(PhraseEntry(title: values[0], content: values[1], triggerCode: values[2].isEmpty ? nil : values[2]))
                case "prompt":
                    try runtime.promptRepository.upsert(PromptEntry(name: values[0], triggerTerms: values[2].split(separator: ",").map(String.init), template: values[1]))
                default:
                    try runtime.dictionaryRepository.upsert(DictionaryEntry(word: values[0], reading: values[1], abbreviation: values[2].isEmpty ? nil : values[2]))
                }
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已添加：\(values[0])"
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
            } catch {
                self.statusLabel.stringValue = "添加失败：\(error)"
            }
        }
    }

    @objc private func deleteRecord() {
        guard let runtime = runtime, tableRows.indices.contains(tableView.selectedRow),
              rowIDs.indices.contains(tableView.selectedRow) else { return }
        let row = tableView.selectedRow
        let name = tableRows[row][0]
        let id = rowIDs[row]
        confirm(
            message: "删除「\(name)」？",
            info: "这是破坏性操作，删除后无法在本窗口撤销。",
            confirmTitle: "删除"
        ) { [weak self] in
            guard let self = self else { return }
            do {
                // 按稳定 ID 删除，避免同名记录误删第一条。
                switch self.dataKind {
                case "phrase": try runtime.phraseRepository.delete(id: id)
                case "prompt": try runtime.promptRepository.delete(id: id)
                default: try runtime.dictionaryRepository.delete(id: id)
                }
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已删除：\(name)"
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
            } catch {
                self.statusLabel.stringValue = "删除失败：\(error)"
            }
        }
    }

    @objc private func importData() {
        let panel = NSOpenPanel()
        // 开放语料生态：除 JSON/CSV 外，直接接受上游 Rime dict.yaml。
        var types: [UTType] = [.json, .commaSeparatedText, .plainText]
        if let yaml = UTType(filenameExtension: "yaml") { types.append(yaml) }
        panel.allowedContentTypes = types
        panel.message = "选择词库 / 短语 / Prompt 文件（JSON / CSV / Rime dict.yaml），导入并部署为新版本"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = detectImportFormat(url)
        guard let kind = ImportKind(rawValue: dataKind) else { return }
        do {
            let manager = try DeploymentManager(paths: DurnPaths.applicationSupport())
            let record = try manager.importAndActivate(fileURL: url, kind: kind, format: format)
            manager.close()
            runtime = try? DurnRuntime()
            loadDataRows()
            tableView.reloadData()
            statusLabel.stringValue = "已部署版本 \(record.id)"
            NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
        } catch {
            statusLabel.stringValue = "导入失败（当前数据未受影响）：\(error)"
        }
    }

    private func detectImportFormat(_ url: URL) -> ImportFormat {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "csv": return .csv
        case "yaml", "yml", "rime": return .rime
        case "txt":
            // .txt 既可能是 custom_phrase.txt（Tab 分隔），也可能是普通 CSV；
            // 用前 2KB 内容嗅探，避免把用户文件解析成空词库。
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let head = text.prefix(2048)
                if head.contains("# Rime") || head.contains("---") || head.contains("\t") {
                    return .rime
                }
            }
            return .csv
        default: return .json
        }
    }

    @objc private func rollbackData() {
        confirm(
            message: "回滚到上一版本？",
            info: "当前数据快照会被上一版本替换，此操作不可在本窗口撤销。",
            confirmTitle: "回滚"
        ) { [weak self] in
            guard let self = self else { return }
            do {
                let manager = try DeploymentManager(paths: DurnPaths.applicationSupport())
                let record = try manager.rollback()
                manager.close()
                self.runtime = try? DurnRuntime()
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已回滚到 \(record.id)"
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
            } catch {
                self.statusLabel.stringValue = "回滚失败：\(error)"
            }
        }
    }
}
