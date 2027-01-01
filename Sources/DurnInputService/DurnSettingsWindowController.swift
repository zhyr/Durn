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
    case general, candidates, commit, sources, data, plugins, shortcuts, sync, about

    public var title: String {
        switch self {
        case .general: return "常规"
        case .candidates: return "智能与个性化"
        case .commit: return "上屏策略"
        case .sources: return "数据源"
        case .data: return "数据管理"
        case .plugins: return "插件"
        case .shortcuts: return "快捷键"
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
    public var appearancePopupOptions: [String]
    public var brandLightFingerprint: String
    public var brandDarkFingerprint: String
    public var brandVisible: Bool
    public var brandFollowsTheme: Bool
    public var brandSwitchesWithTheme: Bool
    public var aboutIconNoteText: String
    /// 底部「应用设置」入口 / 插件授权按钮 / AI API 配置入口的真实界面证据。
    public var applyButtonTitle: String
    public var pluginAuthorizationButtons: Int
    public var aiConfigEntryPresent: Bool
    /// 「应用设置」是否真的绑定了写盘动作；文本框是否在结束编辑时提交。
    public var applyButtonWired: Bool
    public var textFieldsCommitOnEndEditing: Bool
    /// 插件行常显的授权状态文案（如「麦克风：已授权」「本地网络：按需授权」）。
    /// 让门禁能证明「不点授权按钮也能看到是否已授权」。
    public var pluginAuthorizationBadges: [String]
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
    /// 统一左边界：标题、控件、说明全部从这里开始，避免标题左对齐而内容缩进 / 居中的混排。
    private let leftInset = DS.Space.xl

    init(width: CGFloat) {
        self.pageWidth = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        cursorY = DS.Space.lg
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    var contentHeight: CGFloat { cursorY + DS.Space.lg }
    private var contentWidth: CGFloat { pageWidth - leftInset * 2 }

    /// 按可用宽度计算文本真实高度：说明文字完整折行，不会被截断或压住下一行。
    /// 用 NSTextField 自身的 cell 尺寸而不是字符串包围盒，避免行距差异吞掉最后一行。
    private static func textHeight(_ text: String, width: CGFloat, font: NSFont) -> CGFloat {
        let probe = NSTextField(labelWithString: text)
        probe.font = font
        probe.lineBreakMode = .byWordWrapping
        probe.usesSingleLineMode = false
        probe.maximumNumberOfLines = 0
        let bounds = NSRect(x: 0, y: 0, width: max(40, width), height: 1000)
        let size = probe.cell?.cellSize(forBounds: bounds) ?? .zero
        return max(15, ceil(size.height))
    }

    private func multilineLabel(_ text: String, font: NSFont, tag: Int,
                                width: CGFloat, height: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.tag = tag
        label.alignment = .left
        label.lineBreakMode = .byWordWrapping
        label.usesSingleLineMode = false
        label.maximumNumberOfLines = 0
        label.frame = NSRect(x: leftInset, y: cursorY, width: width, height: height)
        label.setAccessibilityLabel(text)
        addSubview(label)
        return label
    }

    func section(_ title: String) {
        // 与上一组设置留出呼吸空间，避免说明文字紧贴下一个分组标题。
        if cursorY > DS.Space.lg { cursorY += DS.Space.md }
        let label = NSTextField(labelWithString: title)
        label.font = DS.Font.scaled(12, weight: .bold)
        label.tag = 1
        label.alignment = .left
        label.frame = NSRect(x: leftInset, y: cursorY, width: contentWidth, height: 18)
        label.setAccessibilityLabel(title)
        addSubview(label)
        cursorY += 26
    }

    /// 单个设置项：标题在上、控件在下、说明再下一行，三者共用同一条左边界。
    /// `controlWidth` 用于让短选项的下拉框贴合内容，而不是一律拉满 420pt。
    func row(_ title: String, _ control: NSView, note: String? = nil,
             controlWidth: CGFloat? = nil) {
        var y = cursorY
        if !title.isEmpty {
            let label = NSTextField(labelWithString: title)
            label.font = DS.Font.scaled(12, weight: .medium)
            label.tag = 2
            label.alignment = .left
            label.frame = NSRect(x: leftInset, y: y, width: contentWidth, height: 18)
            label.setAccessibilityLabel(title)
            addSubview(label)
            y += 21
            control.setAccessibilityLabel(title)
            control.setAccessibilityHelp(title)
        }
        control.frame = NSRect(x: leftInset, y: y,
                               width: min(contentWidth, controlWidth ?? 420),
                               height: DS.Space.controlHeight)
        addSubview(control)
        y += DS.Space.controlHeight + 3
        if let note = note {
            let font = DS.Font.scaled(11)
            let height = Self.textHeight(note, width: contentWidth, font: font)
            cursorY = y
            _ = multilineLabel(note, font: font, tag: 3, width: contentWidth, height: height)
            y += height
        }
        cursorY = y + DS.Space.sm
    }

    /// 引擎状态行：左侧显示核心算法版本，右侧显示词库分类计数。
    /// 两列都从各自的左边界开始，并允许按窗口宽度折行，窄窗口不会隐藏内容。
    func statsRow(left: String, right: String) {
        let gap: CGFloat = 16
        let leftWidth: CGFloat = 190
        let rightX = leftInset + leftWidth + gap
        let rightWidth = max(120, pageWidth - leftInset - rightX)
        let leftFont = DS.Font.scaled(11, weight: .medium)
        let rightFont = DS.Font.scaled(11)
        let height = max(Self.textHeight(left, width: leftWidth, font: leftFont),
                         Self.textHeight(right, width: rightWidth, font: rightFont))
        let leftLabel = NSTextField(labelWithString: left)
        leftLabel.font = leftFont
        leftLabel.tag = 2
        leftLabel.alignment = .left
        leftLabel.lineBreakMode = .byWordWrapping
        leftLabel.usesSingleLineMode = false
        leftLabel.maximumNumberOfLines = 0
        leftLabel.frame = NSRect(x: leftInset, y: cursorY, width: leftWidth, height: height)
        leftLabel.setAccessibilityLabel(left)
        addSubview(leftLabel)

        let rightLabel = NSTextField(labelWithString: right)
        rightLabel.font = rightFont
        rightLabel.tag = 3
        rightLabel.alignment = .left
        rightLabel.lineBreakMode = .byWordWrapping
        rightLabel.usesSingleLineMode = false
        rightLabel.maximumNumberOfLines = 0
        rightLabel.frame = NSRect(x: rightX, y: cursorY, width: rightWidth, height: height)
        rightLabel.setAccessibilityLabel(right)
        addSubview(rightLabel)
        cursorY += height + DS.Space.sm
    }

    func paragraph(_ text: String, height: CGFloat = 0) {
        let font = DS.Font.scaled(11)
        let measured = Self.textHeight(text, width: contentWidth, font: font)
        _ = multilineLabel(text, font: font, tag: 4, width: contentWidth,
                           height: max(height, measured))
        cursorY += max(height, measured) + DS.Space.sm
    }

    func attach(_ view: NSView, height: CGFloat) {
        view.frame = NSRect(x: leftInset, y: cursorY, width: contentWidth, height: height)
        addSubview(view)
        cursorY += height + DS.Space.sm
    }
}

/// 插件列表容器 / 单行：从顶部向下排版，行内坐标与页面一致。
private final class DurnPluginListContainer: DSView {
    override var isFlipped: Bool { true }
}

private final class DurnPluginRowView: DSView {
    override var isFlipped: Bool { true }
}

public final class DurnSettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTabViewDelegate {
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
    private var aiCorpusStatusLabel: NSTextField?
    private var aiCorpusOptimizing = false
    private var knowledgeStatusLabel: NSTextField?
    private var predictionObservabilityLabel: NSTextField?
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
    private var fileReceiveDirLabel: NSTextField?
    private var syncPeers: [SyncPeer] = []
    private var syncAuditRows: [String] = []
    private var syncScopeButtons: [SyncScope: NSButton] = [:]
    /// 上一次观察到的同步通道健康快照：只在「运行 → 停止」的边沿提示一次。
    private var lastSyncHealth: SyncHealthSnapshot?
    // 插件页按行重建后保留复选框引用：授权成功后立即把对应开关置为已启用。
    private var pluginCheckboxes: [String: NSButton] = [:]

    // 快捷键页：录制结果先进入 draft，点「保存快捷键」才写盘并广播；
    // 这样清除后重新录制、冲突替换与恢复默认都能在一次保存里原子生效。
    private struct ShortcutRowRefs {
        let item: DurnShortcutItem
        let button: NSButton
        let clear: NSButton
        let restore: NSButton
    }
    private var shortcutRows: [ShortcutRowRefs] = []
    private var shortcutDraftBindings: [String: DurnShortcutBinding] = [:]
    private var shortcutDraftCleared: Set<String> = []
    private var shortcutDraftDirty = false
    private var shortcutRecorderMonitor: Any?
    private var shortcutRecordingItemID: String?
    private var shortcutStatusLabel: NSTextField?

    // 关于页：更新检查结果与反馈/支持入口。reload() 会重建页面并清空这些引用。
    private var updateStatusLabel: NSTextField?
    private var updateOpenButton: NSButton?
    private var pendingUpdateURL: URL?
    private var hasAutoCheckedUpdates = false

    // 菜单跳转：Prompt 配置入口需要把对应输入框设为第一响应者。
    private var aiAssistantPromptField: NSTextField?
    private var translatePromptField: NSTextField?
    private var pendingAIPromptFocus: String?

    /// 系统翻译语言包状态：页面重建后异步查询，不阻塞设置页打开。
    private var systemTranslationStatusField: NSTextField?

    /// 系统翻译的三种结论：可用 / 需下载语言包 / 当前不支持。
    /// 只记录语义，颜色每次按当前主题重新取 token——之前直接写 systemGreen / systemOrange，
    /// 浅色下这两支系统色只有约 2:1，切换主题后也不会重刷。
    private enum SystemTranslationState {
        case ready
        case needsPackage
        case unavailable
    }
    private var systemTranslationState: SystemTranslationState = .unavailable

    private func applySystemTranslationColor(_ theme: DS.Theme) {
        let color: NSColor
        switch systemTranslationState {
        case .ready: color = theme.success
        case .needsPackage: color = theme.warning
        case .unavailable: color = theme.textSecondary
        }
        systemTranslationStatusField?.textColor = color
    }

    private func syncCoordinator() -> LocalSyncCoordinator {
        // 进程级共享实例：启动时已创建 / 已在监听，设置页只负责绑定界面回调，
        // 不能再新建一份（会争同一 TCP 端口与 Bonjour 服务名）。
        let instance = DurnSyncRuntime.shared()
        coordinator = instance
        instance.onChange = { [weak self] in
            DispatchQueue.main.async { self?.refreshSyncViews() }
        }
        instance.onPendingRequest = { [weak self] request in
            DispatchQueue.main.async { self?.presentSyncRequest(request) }
        }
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
        tabView.delegate = self
        content.addSubview(tabView)

        statusLabel.font = DS.Font.scaled(11)
        statusLabel.tag = 6
        statusLabel.frame = NSRect(x: 16, y: 14, width: 420, height: 18)
        content.addSubview(statusLabel)

        let reset = NSButton(title: "恢复默认…", target: self, action: #selector(resetClicked))
        reset.bezelStyle = .rounded
        reset.tag = 5
        reset.frame = NSRect(x: 444, y: 10, width: 72, height: 24)
        reset.setAccessibilityHelp("清空全部偏好并恢复默认值，不会删除词库数据")
        content.addSubview(reset)

        let close = NSButton(title: "关闭", target: self, action: #selector(closeClicked))
        close.bezelStyle = .rounded
        // 此前 keyEquivalent="\r" 把关闭按钮设成默认按钮：在任意文本框按回车都会关窗，
        // 未提交的编辑内容随之丢失。改为 Escape 显式关闭，⌘W 由系统窗口处理。
        close.keyEquivalent = "\u{1b}"
        close.toolTip = "关闭偏好设置窗口，快捷键 Esc"
        close.setAccessibilityHelp("关闭偏好设置窗口")
        close.frame = NSRect(x: 522, y: 10, width: 54, height: 24)
        content.addSubview(close)

        // 用户要求：底部右侧提供「应用设置」入口，直接点击后新配置保存并立即生效。
        // 文本框此前只有按回车才写盘，点这里会先结束编辑，再把真源重新广播一次。
        let apply = NSButton(title: "应用设置", target: self, action: #selector(applyClicked))
        apply.bezelStyle = .rounded
        apply.frame = NSRect(x: 582, y: 10, width: 122, height: 24)
        apply.toolTip = "立即保存并应用当前修改，不需要重新打开输入法"
        apply.setAccessibilityHelp("立即保存并应用当前修改，不需要重新打开输入法")
        apply.setAccessibilityLabel("应用设置")
        content.addSubview(apply)
    }

    public func show(tab: DurnSettingsTab = .general) {
        // 菜单点击 / 快捷键 / 诊断最终都落在这里：真实日志能直接看到目标页。
        DurnEventLog.record("open settings tab=\(tab.title)")
        AppearanceManager.shared.refresh()
        reload()
        tabView.selectTabViewItem(at: tab.rawValue)
        scrollToTop()
        if let win = window {
            DurnWindowPresentation.presentCentered(win)
            DurnEventLog.record("settings shown tab=\(tab.title) visible=\(win.isVisible) "
                + "presentable=\(DurnWindowPresentation.isPresentable(win))")
        }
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

    /// 诊断接口：菜单点击后窗口真正停在哪个 tab，而不是只看动作是否被调用。
    public var selectedTabForDiagnostics: DurnSettingsTab? {
        guard let item = tabView.selectedTabViewItem else { return nil }
        return DurnSettingsTab(rawValue: tabView.indexOfTabViewItem(item))
    }

    /// K-040 诊断接口：把「窗口里用户真正看得到的保存路径」与两个 popup 的真实选项
    /// 暴露给 `--diagnose-settings`。只验证常量、不验证界面，挡不住文案写错路径的回归。
    public func stateForDiagnostics() -> DurnSettingsWindowDiagnostics {
        var aboutText = ""
        var iconNote = ""
        var pageSizeOptions: [String] = []
        var scriptOptions: [String] = []
        var appearanceOptions: [String] = []
        func scan(_ view: NSView, _ visit: (NSView) -> Void) {
            visit(view)
            for subview in view.subviews { scan(subview, visit) }
        }
        if let about = pages[.about] {
            scan(about) { view in
                if let label = view as? NSTextField {
                    if label.stringValue.contains("偏好：") { aboutText = label.stringValue }
                    if label.stringValue.contains("黑色图标") { iconNote = label.stringValue }
                }
            }
        }
        if let general = pages[.general] {
            scan(general) { view in
                guard let popup = view as? NSPopUpButton else { return }
                let titles = popup.itemTitles
                if titles.contains("7 个") && titles.contains("10 个") { pageSizeOptions = titles }
                if titles.contains("繁体中文") && titles.contains("简体中文") { scriptOptions = titles }
                if titles.contains("跟随系统") && titles.contains("深色") { appearanceOptions = titles }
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
        // 新入口取证：底部「应用设置」、插件授权按钮、AI API 配置入口必须真实存在。
        var applyTitle = ""
        var applyWired = false
        if let content = window?.contentView {
            scan(content) { view in
                if let button = view as? NSButton, button.title == "应用设置" {
                    applyTitle = button.title
                    applyWired = button.action == #selector(applyClicked) && button.target === self
                }
            }
        }
        var textFieldsCommit = false
        if let candidates = pages[.candidates] {
            scan(candidates) { view in
                if let field = view as? NSTextField, field.isEditable,
                   (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing == true {
                    textFieldsCommit = true
                }
            }
        }
        var authorizeButtons = 0
        var pluginBadges: [String] = []
        if let plugins = pages[.plugins] {
            scan(plugins) { view in
                if let button = view as? NSButton,
                   button.action == #selector(pluginAuthorizeClicked(_:)) {
                    authorizeButtons += 1
                }
                if let label = view as? NSTextField, label.tag == 3,
                   label.stringValue.contains("：") {
                    pluginBadges.append(label.stringValue)
                }
            }
        }
        var aiEntry = false
        if let candidates = pages[.candidates] {
            scan(candidates) { view in
                if let button = view as? NSButton, button.title == "AI API 配置…" {
                    aiEntry = true
                }
            }
        }
        return DurnSettingsWindowDiagnostics(
            statusText: statusLabel.stringValue,
            aboutPreferenceText: aboutText,
            windowMapped: (window?.windowNumber ?? -1) > 0,
            windowNumber: window?.windowNumber ?? -1,
            pageSizePopupOptions: pageSizeOptions,
            scriptPopupOptions: scriptOptions,
            appearancePopupOptions: appearanceOptions,
            brandLightFingerprint: lightFP,
            brandDarkFingerprint: darkFP,
            brandVisible: brandImageView?.image != nil,
            brandFollowsTheme: !currentFP.isEmpty
                && currentFP == (currentDark ? darkFP : lightFP),
            brandSwitchesWithTheme: switches,
            aboutIconNoteText: iconNote,
            applyButtonTitle: applyTitle,
            pluginAuthorizationButtons: authorizeButtons,
            aiConfigEntryPresent: aiEntry,
            applyButtonWired: applyWired,
            textFieldsCommitOnEndEditing: textFieldsCommit,
            pluginAuthorizationBadges: pluginBadges)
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
        cancelShortcutRecording()
        settings = store.load()
        shortcutRows.removeAll()
        shortcutStatusLabel = nil
        writers.removeAll()
        syncWriters.removeAll()
        syncScopeButtons.removeAll()
        syncStatusLabel = nil
        syncPeersTable = nil
        syncAuditTable = nil
        lastSyncHealth = nil
        updateStatusLabel = nil
        updateOpenButton = nil
        pendingUpdateURL = nil
        aiAssistantPromptField = nil
        translatePromptField = nil
        pages.removeAll()
        brandImageView = nil
        tabView.tabViewItems.forEach { tabView.removeTabViewItem($0) }
        runtime = DurnRuntime.shared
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
        // 状态文字是按语义记录、按主题取色的：主题切换后必须重刷，否则会留着上一套颜色。
        applySystemTranslationColor(theme)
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
        // 三项以内的短选项不需要 420pt 空槽：按最长标题收窄，减少横向空白。
        let longest = options.map(\.0.count).max() ?? 4
        let width = min(420, max(180, CGFloat(longest) * 13 + 56))
        page.row(title, button, note: note, controlWidth: width)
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
        // 点「应用设置」或切走焦点时都要把最新文本写盘，不能只在按回车时保存。
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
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
        case .shortcuts: buildShortcuts(page)
        case .sync: buildSync(page)
        case .about: buildAbout(page)
        }
    }

    private func buildGeneral(_ page: SettingsPage) {
        // 中文引擎调度由 Durn 内部决定：原生内核优先，不可用时自动回落到极简全拼兜底。
        // 不再向用户暴露引擎选择，避免「Rime / 原生」这类与输入体验无关的选项。
        page.section("中文输入引擎")
        // 复用进程内共享内核，避免设置页再加载一次 97 万条词库造成卡顿。
        let probe = DurnNativeEngine.shared
        let stats = probe.entryStats
        var customCount = 0
        if let runtime = runtime, let rows = try? runtime.dictionaryRepository.all() {
            customCount = rows.count
        }
        func grouped(_ value: Int) -> String {
            NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
        }
        if probe.isAvailable {
            let breakdown = "词库 \(grouped(stats.total)) 条\n"
                + "中文 \(grouped(stats.chinese)) · 英文 \(grouped(stats.english)) · "
                + "诗词 \(grouped(stats.sentence)) · 短语 \(grouped(stats.phrase))\n"
                + "个性化 \(grouped(PersonalFrequency.userEntryCount)) · 自定义 \(grouped(customCount))"
            page.statsRow(left: "核心引擎算法 \(DurnNativeEngine.algorithmDisplayVersion)",
                          right: breakdown)
        } else {
            page.statsRow(left: "核心引擎算法 兜底全拼",
                          right: "原生词库不可用，已使用内置全拼")
        }

        page.section("外观")
        popup(page, "主题", options: DurnAppearanceMode.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.appearanceMode.rawValue },
              set: { $0.appearanceMode = DurnAppearanceMode(rawValue: $1) ?? .system })
        slider(page, "输入法窗口透明度", min: 0, max: 30,
               get: { Int($0.panelTransparency) },
               set: { $0.panelTransparency = Double($1) }, suffix: " %",
               note: "0% 为完全不透明。调高后可透过候选窗看到下方输入位置，但会降低面板可读性。")

        page.section("候选窗口")
        popup(page, "每页候选数", options: (1...10).map { ("\($0) 个", "\($0)") },
              get: { String($0.pageSize) }, set: { $0.pageSize = Int($1) ?? 5 })
        slider(page, "候选池上限", min: 9, max: 100, get: { $0.maxCandidates },
               set: { $0.maxCandidates = $1 }, suffix: " 项")
        checkbox(page, "启用候选分页", get: { $0.pagingEnabled },
                 set: { $0.pagingEnabled = $1 }, note: "开启后可用 PageUp / PageDown 或 - / = 翻页（- 向上、= 向下）。")
        slider(page, "候选字号", min: 11, max: 24, get: { Int($0.candidateFontSize) },
               set: { $0.candidateFontSize = Double($1) }, suffix: " pt")
        slider(page, "候选列表宽度", min: 180, max: 520, get: { Int($0.panelWidth) },
               set: { $0.panelWidth = Double($1) }, suffix: " pt")
        popup(page, "候选窗固定位置", options: DurnPanelAnchor.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.panelAnchor.rawValue },
              set: { $0.panelAnchor = DurnPanelAnchor(rawValue: $1) ?? .bottomCenter })
        slider(page, "底部保留边距", min: 0, max: 320, get: { Int($0.panelBottomInset) },
               set: { $0.panelBottomInset = Double($1) }, suffix: " px")

        page.section("输入习惯")
        popup(page, "中英切换快捷键", options: DurnModeSwitchShortcut.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.modeSwitchShortcut.rawValue }, set: { $0.modeSwitchShortcut = DurnModeSwitchShortcut(rawValue: $1) ?? .optionSpace },
              note: "Caps Lock 始终切换中英文。")
        page.row("字面输入锁", NSTextField(labelWithString: "连按三次左 Shift 开启 / 关闭"),
                 note: "上锁时按键按真实字符直通（| ~ @ ! # 与密码、命令原样输入），"
                     + "候选窗显示状态标记；回车、Esc、失焦、点菜单或 8 秒无输入自动退出。"
                     + "退出后恢复上锁前的中文与全半角设置。")
        popup(page, "默认输入模式", options: DurnDefaultMode.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.defaultMode.rawValue }, set: { $0.defaultMode = DurnDefaultMode(rawValue: $1) ?? .chinese })
        checkbox(page, "拼音习惯纠错", get: { $0.pinyinCorrectionEnabled },
                 set: { $0.pinyinCorrectionEnabled = $1 },
                 note: "自动修正常见拼写错误，如 celue → celve。")
        checkbox(page, "连续输入自动组词", get: { $0.continuousBondingEnabled },
                 set: { $0.continuousBondingEnabled = $1 },
                 note: "连续选单字后自动拼成新词。")
        checkbox(page, "中英混输自动识别", get: { $0.mixedInputEnabled },
                 set: { $0.mixedInputEnabled = $1 },
                 note: "非拼音内容保留原样英文候选。")
        checkbox(page, "上下文预测候选", get: { $0.predictiveInputEnabled },
                 set: { $0.predictiveInputEnabled = $1 },
                 note: "根据上一个上屏词预测后续词，只在本机统计，不联网、不自动上屏。")
        checkbox(page, "允许 LLM 异步生产预测知识", get: { $0.predictiveKnowledgeEnabled },
                 set: { $0.predictiveKnowledgeEnabled = $1 },
                 note: "默认关闭。授权后仅上传脱敏中文词频与上下文，手动或空闲时执行；不上传原始输入时间线。")
        checkbox(page, "LLM 知识上下文打分", get: { $0.predictiveKnowledgeContextScoringEnabled },
                 set: { $0.predictiveKnowledgeContextScoringEnabled = $1 },
                 note: "默认关闭。按最近上屏词给本机已发布知识有界加分，不触发网络；需同时允许 LLM 异步生产预测知识才生效。")
        checkbox(page, "英文选词后自动补空格", get: { $0.englishAutoSpaceAfterSelection },
                 set: { $0.englishAutoSpaceAfterSelection = $1 },
                 note: "英文模式下空格选词自动补一个空格，回车不补。")
        checkbox(page, "Shift+字母直接输入大写字母", get: { $0.shiftInsertsUppercase },
                 set: { $0.shiftInsertsUppercase = $1 },
                 note: "组合为空时 Shift+字母直接上屏大写。")

        page.section("模糊音")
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

        page.section("输出模式")
        popup(page, "输出字符脚本", options: DurnOutputScript.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.outputScript.rawValue },
              set: { value, raw in
                  value.outputScript = DurnOutputScript(rawValue: raw) ?? .simplified
                  value.defaultMode = value.outputScript == .english ? .english : .chinese
              },
              note: "候选与上屏只输出所选字形。")

        page.section("组合串中的标点")
        popup(page, "中间标点策略", options: DurnPunctuationPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.punctuationPolicy.rawValue },
              set: { $0.punctuationPolicy = DurnPunctuationPolicy(rawValue: $1) ?? .followInputState },
              note: "只决定标点前上屏的是候选还是原始组合串，不影响标点宽度。")

        page.section("软件更新")
        checkbox(page, "打开偏好设置时检查更新", get: { $0.checkUpdatesOnLaunch },
                 set: { $0.checkUpdatesOnLaunch = $1 },
                 note: "只提示新版本，不自动安装。")
    }

    private func buildCandidates(_ page: SettingsPage) {
        // 放在本页最上方：用户打开「智能与个性化」即可看到 AI 服务地址、模型与密钥状态。
        page.section("AI 服务")
        let ai = DurnAIConfigStore.load()
        let aiStatus = NSTextField(labelWithString: ai.safeSummary)
        aiStatus.font = DS.Font.scaled(11)
        aiStatus.tag = 3
        aiStatus.lineBreakMode = .byTruncatingTail
        page.row("当前服务", aiStatus, note: "配置保存在本机，不上传。")
        page.attach(actionRow([
            ("AI API 配置…", #selector(openAIConfigClicked)),
            ("打开配置文件…", #selector(openAIConfigFileClicked))
        ]), height: 28)

        page.section("系统翻译")
        let translationStatus = NSTextField(labelWithString: "检查中…")
        translationStatus.font = DS.Font.scaled(11)
        translationStatus.lineBreakMode = .byTruncatingTail
        systemTranslationStatusField = translationStatus
        page.row("中英互译", translationStatus,
                 note: "截图翻译和第二列的英文翻译都优先使用系统自带的翻译。")
        page.paragraph("语言包在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载："
                       + "「中文（普通话，简体）」和「英语（美国）」两个都齐了才能互译。")
        page.attach(actionRow([
            ("打开系统翻译设置…", #selector(openSystemTranslationSettingsClicked)),
            ("重新检查", #selector(checkSystemTranslationClicked))
        ]), height: 28)
        Task { @MainActor [weak self] in await self?.refreshSystemTranslationStatus() }

        page.section("候选内容")
        // 候选行不再显示类型/英文括注标签；保留此项会让用户误以为还能恢复，直接移除入口。
        checkbox(page, "选中候选后向右展开详情", get: { $0.horizontalDetail }, set: { $0.horizontalDetail = $1 })
        checkbox(page, "精确快捷码自动展开", get: { $0.autoExpandOnExact }, set: { $0.autoExpandOnExact = $1 })

        page.section("英文扩展")
        checkbox(page, "选中候选右侧显示英文扩展", get: { $0.showEnglishGloss }, set: { $0.showEnglishGloss = $1 })
        popup(page, "英文展示样式", options: DurnGlossStyle.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.glossStyle.rawValue }, set: { $0.glossStyle = DurnGlossStyle(rawValue: $1) ?? .parentheses })
        checkbox(page, "详情区显示释义、例句与扩展词句", get: { $0.showEnglishInDetail }, set: { $0.showEnglishInDetail = $1 })
        checkbox(page, "学单词模式", get: { $0.learningMode }, set: { $0.learningMode = $1 },
                 note: "优先显示英文翻译与例句。")
        textField(page, "自定义词表 JSON", placeholder: "留空则使用默认词表",
                  get: { $0.customGlossaryPath }, set: { $0.customGlossaryPath = $1 })

        page.section("AI 优化")
        checkbox(page, "AI 解释扩展（相关候选前三）",
                 get: { $0.showExplanationColumn },
                 set: { $0.showExplanationColumn = $1 },
                 note: "取消后 composer 只显示第一列候选，不再展示相关候选与英文解释。")
        checkbox(page, "默认显示第三列 AI 优化", get: { $0.showAIOptimizationColumn },
                 set: { $0.showAIOptimizationColumn = $1 })
        page.attach(actionRow([
            ("AI 辅助优化…", #selector(openAIAssistantClicked))
        ]), height: 28)
        aiAssistantPromptField = textField(page, "AI 助手提示词",
                  placeholder: "使用 {text} 表示当前候选文本",
                  get: { $0.aiAssistantPrompt }, set: { $0.aiAssistantPrompt = $1 })
        translatePromptField = textField(page, "边写边译 Prompt",
                  placeholder: "使用 {text} 表示当前候选文本",
                  get: { $0.translatePrompt }, set: { $0.translatePrompt = $1 })

        // 一键优化候选语料：状态可见、点击触发、可清空（与面板第三列共用优化器实例）。
        let corpusStatus = NSTextField(labelWithString: "未优化")
        corpusStatus.font = DS.Font.scaled(11)
        corpusStatus.lineBreakMode = .byTruncatingTail
        aiCorpusStatusLabel = corpusStatus
        page.row("AI 语料", corpusStatus,
                 note: "仅点击触发：把拼音串发给 AI 生成分词候选并保存到本机 ai_corpus。")
        page.attach(actionRow([
            ("一键优化候选语料", #selector(optimizeAICorpusClicked)),
            ("清空 AI 语料", #selector(clearAICorpusClicked))
        ]), height: 28)

        let knowledgeStatus = NSTextField(labelWithString: "未生成")
        knowledgeStatus.font = DS.Font.scaled(11)
        knowledgeStatus.lineBreakMode = .byTruncatingTail
        knowledgeStatusLabel = knowledgeStatus
        page.row("预测知识", knowledgeStatus,
                 note: "独立版本库：仅展示通过本地治理的候选，推断词初始低信任，可回滚上一版。")
        page.attach(actionRow([
            ("生成预测知识", #selector(generateKnowledgeClicked)),
            ("回滚上一版", #selector(rollbackKnowledgeClicked)),
            ("清空预测知识", #selector(clearKnowledgeClicked))
        ]), height: 28)

        page.section("预测反馈（仅本机聚合）")
        let predictionStatus = NSTextField(labelWithString: "")
        predictionStatus.font = DS.Font.scaled(11)
        predictionStatus.lineBreakMode = .byWordWrapping
        predictionStatus.maximumNumberOfLines = 0
        predictionObservabilityLabel = predictionStatus
        refreshPredictionObservability()
        page.attach(predictionStatus, height: 58)
        page.paragraph("展示按可见页新出现计数；未选择不算拒绝。抑制只影响预测候选，不删除学习数据，也不显示输入文本。")
        page.attach(actionRow([
            ("刷新预测统计", #selector(refreshPredictionObservabilityClicked))
        ]), height: 28)
    }

    @objc private func refreshPredictionObservabilityClicked(_ sender: Any) {
        refreshPredictionObservability()
    }

    private func refreshPredictionObservability() {
        predictionObservabilityLabel?.stringValue =
            ContextPredictionStore.load().observabilitySummary.displayText
    }

    // MARK: - 一键优化候选语料

    /// 偏好设置入口：没有活跃组合串，只批处理最近 7 天的失败记录。
    @objc private func optimizeAICorpusClicked(_ sender: Any) {
        guard !aiCorpusOptimizing else { return }
        aiCorpusOptimizing = true
        aiCorpusStatusLabel?.stringValue = "优化中…"
        let model = ContinuousInputStore.load()
        guard let optimizer = AICorpusOptimizer.shared else {
            aiCorpusOptimizing = false
            aiCorpusStatusLabel?.stringValue = "失败 · 本机存储不可用"
            return
        }
        optimizer.optimize(
            currentComposition: "", recentFailuresFrom: model
        ) { [weak self] result in
            guard let self = self else { return }
            self.aiCorpusOptimizing = false
            switch result {
            case .success(let outcome):
                let detail: String
                if outcome.requestedReadings > 0 {
                    detail = "已生成 \(outcome.generated) 条候选（请求 \(outcome.requestedReadings) 条）"
                } else {
                    detail = "暂无可优化的失败记录（60s 内已优化过）"
                }
                self.aiCorpusStatusLabel?.stringValue = detail
            case .failure(.unavailable(let reason)):
                self.aiCorpusStatusLabel?.stringValue = "失败 · \(reason)"
            case .failure(.allFailed(let failures)):
                let reason = failures.first?.reason ?? "没有生成可用候选"
                self.aiCorpusStatusLabel?.stringValue = "失败 · \(reason)"
            }
        }
    }

    /// 清空本机 ai_corpus：不影响原生词库与个人词典。
    @objc private func clearAICorpusClicked(_ sender: Any) {
        if runtime == nil { runtime = DurnRuntime.shared }
        let removed = runtime?.aiCorpus.clear() ?? 0
        aiCorpusStatusLabel?.stringValue = "已清空 AI 语料（删除 \(removed) 条）"
    }

    // MARK: - Phase 3 异步候选知识

    private func refreshPublishedKnowledgeScoring() {
        if runtime == nil { runtime = DurnRuntime.shared }
        let current = store.load()
        let enabled = current.predictiveKnowledgeEnabled
            && current.predictiveKnowledgeContextScoringEnabled
        runtime?.knowledgeProvider.setContextScoringEnabled(
            enabled,
            entries: enabled ? runtime?.candidateKnowledge.currentEntries() ?? [] : [])
    }

    @objc private func generateKnowledgeClicked(_ sender: Any) {
        guard store.load().predictiveKnowledgeEnabled else {
            knowledgeStatusLabel?.stringValue = "请先在「输入习惯」中授权 LLM 异步生产预测知识"
            return
        }
        guard let producer = CandidateKnowledgeProducer.shared else {
            knowledgeStatusLabel?.stringValue = "失败 · 本机存储不可用"
            return
        }
        knowledgeStatusLabel?.stringValue = "正在后台生成…"
        let started = producer.start(
            model: ContextPredictionStore.load(), trigger: .manual
        ) { [weak self] result in
            switch result {
            case .success(let outcome):
                self?.refreshPublishedKnowledgeScoring()
                if outcome.noNewData {
                    self?.knowledgeStatusLabel?.stringValue = "暂无新的中文输入统计（新增 \(outcome.newOccurrences) 次）"
                } else if outcome.requested {
                    self?.knowledgeStatusLabel?.stringValue =
                        "已发布 \(outcome.generated) 条，治理拒绝 \(outcome.rejected) 条"
                } else {
                    self?.knowledgeStatusLabel?.stringValue = "本轮未发起请求"
                }
            case .failure(.disabled):
                self?.knowledgeStatusLabel?.stringValue = "未授权 LLM 异步知识生产"
            case .failure(.unavailable(let reason)), .failure(.failed(let reason)):
                self?.knowledgeStatusLabel?.stringValue = "失败 · \(reason)"
            }
        }
        if !started { knowledgeStatusLabel?.stringValue = "已有生成任务在后台运行" }
    }

    @objc private func rollbackKnowledgeClicked(_ sender: Any) {
        if runtime == nil { runtime = DurnRuntime.shared }
        guard let repository = runtime?.candidateKnowledge else {
            knowledgeStatusLabel?.stringValue = "失败 · 本机存储不可用"
            return
        }
        do {
            let version = try repository.rollback()
            refreshPublishedKnowledgeScoring()
            knowledgeStatusLabel?.stringValue = "已回滚到 \(version.recordCount) 条候选的版本"
        } catch CandidateKnowledgeRepositoryError.noPreviousVersion {
            knowledgeStatusLabel?.stringValue = "没有可回滚的上一版"
        } catch {
            knowledgeStatusLabel?.stringValue = "回滚失败 · \(error.localizedDescription)"
        }
    }

    @objc private func clearKnowledgeClicked(_ sender: Any) {
        if runtime == nil { runtime = DurnRuntime.shared }
        let removed = runtime?.candidateKnowledge.clear() ?? 0
        refreshPublishedKnowledgeScoring()
        knowledgeStatusLabel?.stringValue = "已清空预测知识（当前版本 \(removed) 条）"
    }

    private func buildCommit(_ page: SettingsPage) {
        page.section("按键与上屏策略")
        popup(page, "中文态字母与符号",
              options: DurnPunctuationWidth.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.punctuationWidth.rawValue },
              set: { $0.punctuationWidth = DurnPunctuationWidth(rawValue: $1) ?? .halfWidth },
              note: "默认半角：字母与数字按 ASCII 上屏；切到全角后中文态使用全角形态。可与 Shift+Ctrl+. 随时切换，两处始终是同一状态。")
        popup(page, "空格键", options: DurnSpacePolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.spacePolicy.rawValue }, set: { $0.spacePolicy = DurnSpacePolicy(rawValue: $1) ?? .selectedCandidate })
        popup(page, "回车键", options: DurnReturnPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.returnPolicy.rawValue }, set: { $0.returnPolicy = DurnReturnPolicy(rawValue: $1) ?? .rawComposition })
        popup(page, "数字键", options: DurnDigitPolicy.allCases.map { ($0.displayName, $0.rawValue) },
              get: { $0.digitPolicy.rawValue }, set: { $0.digitPolicy = DurnDigitPolicy(rawValue: $1) ?? .commit },
              note: "数字键只选择时，需再按空格或回车。")
        checkbox(page, "精确快捷码唯一命中时直接上屏", get: { $0.autoCommitExactShortcut },
                 set: { $0.autoCommitExactShortcut = $1 })

        page.section("字母后数字")
        textField(page, "数字字面词表",
                  placeholder: "例如：data, make, name",
                  get: { $0.digitLiteralWords.joined(separator: ", ") },
                  set: { value, text in
                      value.digitLiteralWords = text
                          .split(whereSeparator: { ",，、;； \n\t".contains($0) })
                          .map(String.init)
                  },
                  note: "用逗号分隔录入。整串命中后，字母后的数字按原样输入（data1 / make2 / name3），不再当候选序号。只作用于数字键；拼音词不要填，填了 shuru 之后 shuru3 就选不出字了。终端、编辑器、浏览器地址栏里数字本来就是字面，无需重复配置。")
        page.paragraph("默认留空：普通文本框里数字仍是候选序号（shuru → 3 选词）。把项目里常用的英文标识符加进来，即可让它们的数字后缀保持字面。")
    }

    private func buildSources(_ page: SettingsPage) {
        page.section("候选来源")
        for entry in DurnFeatureID.providers {
            checkbox(page, entry.name,
                     get: { $0.isProviderEnabled(entry.id) },
                     set: { $0.enabledProviders[entry.id] = $1 },
                     note: entry.note)
        }
        page.section("匹配策略")
        checkbox(page, "允许模糊匹配候选", get: { $0.fuzzyMatchEnabled }, set: { $0.fuzzyMatchEnabled = $1 })
    }

    private func buildData(_ page: SettingsPage) {
        page.section("个人数据")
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
            ("编辑选中…", #selector(editRecord), false),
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
        page.row("编辑对象", kindPopup, note: "导入会替换当前数据，可回滚。")
        loadDataRows()
        tableView.reloadData()
    }

    // MARK: - 插件（readme 功能清单 → 统一插件形态）

    /// 这些能力由各自的真实窗口 / 系统授权直接驱动，插件开关并不控制它们。
    /// 继续显示可勾选开关会变成「点了没效果」的假开关，因此只保留入口与授权。
    private static let pluginsWithoutToggle: Set<String> = [
        "aiRecorder", "screenshot", "screenRecording"
    ]

    private static func pluginOrder(_ availability: DurnPluginAvailability) -> Int {
        switch availability {
        case .available: return 0
        case .requiresSetup: return 1
        case .planned: return 2
        }
    }

    /// 插件页布局重排：每行只保留名称、状态和一句功能说明，所有行左边界与按钮列对齐。
    private func buildPlugins(_ page: SettingsPage) {
        page.section("全部插件")
        page.paragraph("打开开关即可启用；需要权限的插件先授权。")

        let ordered = pluginRegistry.descriptors.enumerated()
            .sorted { lhs, rhs in
                let left = Self.pluginOrder(lhs.element.availability)
                let right = Self.pluginOrder(rhs.element.availability)
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)

        let width: CGFloat = 680
        let rowHeight: CGFloat = 64
        let container = DurnPluginListContainer(
            frame: NSRect(x: 0, y: 0, width: width, height: CGFloat(ordered.count) * rowHeight))
        pluginCheckboxes.removeAll()
        for (index, descriptor) in ordered.enumerated() {
            let row = makePluginRow(descriptor, width: width)
            row.frame = NSRect(x: 0, y: CGFloat(index) * rowHeight,
                               width: width, height: rowHeight - DS.Space.xs)
            container.addSubview(row)
        }
        page.attach(container, height: CGFloat(ordered.count) * rowHeight)
    }

    private func makePluginRow(_ descriptor: DurnPluginDescriptor, width: CGFloat) -> NSView {
        let row = DurnPluginRowView(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        let enabled = pluginRegistry.isEnabled(descriptor.id, settings: settings)
        let toggleControlled = descriptor.availability != .planned
            && !Self.pluginsWithoutToggle.contains(descriptor.id)

        let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(pluginToggled(_:)))
        checkbox.frame = NSRect(x: 0, y: 2, width: 18, height: 18)
        checkbox.state = enabled ? .on : .off
        checkbox.isEnabled = toggleControlled
        checkbox.identifier = NSUserInterfaceItemIdentifier(descriptor.id)
        checkbox.setAccessibilityLabel("启用 \(descriptor.name)")
        checkbox.setAccessibilityHelp(descriptor.summary)
        row.addSubview(checkbox)
        if toggleControlled { pluginCheckboxes[descriptor.id] = checkbox }

        // 右侧操作列：授权 + 需要时的真实配置入口。
        var buttons: [NSButton] = []
        if DurnPluginAuthorizationCenter.canAuthorize(descriptor) {
            // 按钮标题与列表徽标同源：已授权也仍然提供入口（可重新检查 / 重新授权），
            // 但用户不点按钮就能从徽标直接看到当前是否已授权。
            let permissionState = DurnPluginAuthorizationCenter.state(for: descriptor.permission)
            let title: String
            switch permissionState ?? .notRequired {
            case .authorized: title = "已授权"
            case .denied: title = "去授权…"
            case .notDetermined: title = "授权…"
            case .managed: title = "去设置…"
            case .notRequired: title = "授权…"
            }
            let authorize = NSButton(title: title, target: self,
                                     action: #selector(pluginAuthorizeClicked(_:)))
            authorize.identifier = NSUserInterfaceItemIdentifier(descriptor.id)
            authorize.toolTip = "点击重新检查或发起系统授权"
            buttons.append(authorize)
        }
        if pluginEntryAvailable(descriptor.id) {
            let configure = NSButton(title: "配置…", target: self,
                                     action: #selector(pluginConfigureClicked(_:)))
            configure.identifier = NSUserInterfaceItemIdentifier(descriptor.id)
            buttons.append(configure)
        }
        var right = width
        for button in buttons.reversed() {
            right -= 68
            button.frame = NSRect(x: right, y: 18, width: 68, height: 24)
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(11)
            button.setAccessibilityLabel(button.title)
            row.addSubview(button)
            right -= DS.Space.sm
        }
        let textWidth = max(260, right - 26)

        let title = NSTextField(labelWithString: descriptor.name)
        title.font = DS.Font.scaled(13, weight: .semibold)
        title.tag = 2
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 26, y: 0, width: textWidth, height: 19)
        row.addSubview(title)

        // 状态必须常显，且授权状态与「是否启用」分开写：
        // 不能只写「需授权」——用户已经授权后仍然看到这三个字，等于没有状态。
        var badges: [String] = []
        switch descriptor.availability {
        case .planned:
            badges.append("规划中")
        case .requiresSetup:
            badges.append(enabled ? "已启用" : "未启用")
        case .available:
            badges.append(toggleControlled ? (enabled ? "已启用" : "未启用") : "已可用")
        }
        if let state = DurnPluginAuthorizationCenter.state(for: descriptor.permission),
           let label = state.displayName {
            // 即使状态是 .managed（按需授权），也要明确写出，不能只显示权限名。
            badges.append("\(descriptor.permission.displayName)：\(label)")
        } else if descriptor.permission != .none {
            badges.append(descriptor.permission.displayName)
        }
        let badge = NSTextField(labelWithString: badges.joined(separator: " · "))
        badge.font = DS.Font.scaled(11)
        badge.tag = 3
        badge.lineBreakMode = .byTruncatingTail
        badge.frame = NSRect(x: 26, y: 21, width: textWidth, height: 15)
        row.addSubview(badge)

        let summary = NSTextField(labelWithString: descriptor.summary)
        summary.font = DS.Font.scaled(11)
        summary.tag = 4
        summary.lineBreakMode = .byTruncatingTail
        summary.frame = NSRect(x: 26, y: 39, width: textWidth, height: 15)
        row.addSubview(summary)
        return row
    }

    private func pluginEntryAvailable(_ id: String) -> Bool {
        switch id {
        case "phraseLibrary", "promptLibrary", "vocabularyLearning", "programmingAssist",
             "dataImport", "sync", "clipboard", "airTransfer", "aiRecorder",
             "screenshot", "screenRecording", "aiAssistant", "promptExecution",
             "semanticRecall", "pluginEcosystem", "translation":
            return true
        default:
            return false
        }
    }

    // MARK: - 快捷键

    private func buildShortcuts(_ page: SettingsPage) {
        // draft 是本次打开页面的真实编辑状态；只有点「保存快捷键」才写盘并广播。
        shortcutDraftBindings = settings.shortcutBindings
        shortcutDraftCleared = settings.clearedShortcuts
        shortcutDraftDirty = false
        shortcutRows.removeAll()

        page.paragraph("点击中间的快捷键按钮后直接按下新组合；清除后仍可重新录制。"
                       + "保存后立即生效，无需重启输入法。"
                       + "系统功能、功能与插件快捷键在当前输入法为 Durn 时生效；"
                       + "选中组词没读到选中文字会放行；"
                       + "截图 / 截图翻译 / 复制翻译 / 录屏的全局注册仍遵循原设置。")

        for section in DurnShortcutSection.allCases {
            let items = DurnShortcutCatalog.items(in: section)
            guard !items.isEmpty else { continue }
            page.section(section.title)
            page.attach(makeShortcutHeader(), height: 22)
            for item in items {
                page.attach(makeShortcutRow(item), height: 38)
            }
        }

        let actions = actionRow([
            ("保存快捷键", #selector(saveShortcutsClicked)),
            ("恢复全部默认", #selector(restoreAllShortcutsClicked))
        ])
        page.attach(actions, height: 28)

        let status = NSTextField(labelWithString: "快捷键修改尚未保存")
        status.font = DS.Font.scaled(11)
        status.tag = 4
        status.lineBreakMode = .byTruncatingTail
        page.attach(status, height: 18)
        shortcutStatusLabel = status
    }

    private func makeShortcutHeader() -> NSView {
        let row = NSView(frame: .zero)
        let labels: [(String, CGFloat, CGFloat)] = [
            ("功能", 0, 300),
            ("快捷键", 318, 190),
            ("操作", 528, 140)
        ]
        for (text, x, width) in labels {
            let label = NSTextField(labelWithString: text)
            label.font = DS.Font.scaled(11, weight: .medium)
            label.tag = 3
            label.frame = NSRect(x: x, y: 2, width: width, height: 16)
            row.addSubview(label)
        }
        return row
    }

    private func makeShortcutRow(_ item: DurnShortcutItem) -> NSView {
        let row = NSView(frame: .zero)

        let title = NSTextField(labelWithString: item.title)
        title.font = DS.Font.scaled(12)
        title.tag = 2
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 0, y: 9, width: 300, height: 18)
        title.toolTip = item.note
        title.setAccessibilityHelp(item.note)
        row.addSubview(title)

        let button = NSButton(title: "", target: self, action: #selector(shortcutRecordClicked(_:)))
        button.bezelStyle = .rounded
        button.font = DS.Font.scaled(12)
        button.frame = NSRect(x: 318, y: 6, width: 190, height: 26)
        button.identifier = NSUserInterfaceItemIdentifier(item.id)
        button.setAccessibilityLabel("录制 \(item.title) 快捷键")
        row.addSubview(button)

        let clear = NSButton(title: "清除", target: self, action: #selector(clearShortcutClicked(_:)))
        clear.bezelStyle = .rounded
        clear.font = DS.Font.scaled(11)
        clear.tag = 5
        clear.frame = NSRect(x: 528, y: 7, width: 56, height: 24)
        clear.identifier = NSUserInterfaceItemIdentifier(item.id)
        clear.setAccessibilityHelp("清除「\(item.title)」的快捷键，清除后可以重新录制")
        row.addSubview(clear)

        let restore = NSButton(title: "恢复默认", target: self,
                               action: #selector(restoreShortcutClicked(_:)))
        restore.bezelStyle = .rounded
        restore.font = DS.Font.scaled(11)
        restore.frame = NSRect(x: 590, y: 7, width: 76, height: 24)
        restore.identifier = NSUserInterfaceItemIdentifier(item.id)
        restore.setAccessibilityHelp("恢复「\(item.title)」的默认快捷键")
        row.addSubview(restore)

        shortcutRows.append(ShortcutRowRefs(item: item, button: button,
                                            clear: clear, restore: restore))
        refreshShortcutRow(ShortcutRowRefs(item: item, button: button,
                                           clear: clear, restore: restore))
        return row
    }

    private func draftBinding(for item: DurnShortcutItem) -> DurnShortcutBinding? {
        if shortcutDraftCleared.contains(item.id) { return nil }
        if let value = shortcutDraftBindings[item.id] { return value }
        return item.defaultBinding
    }

    private func refreshShortcutRow(_ row: ShortcutRowRefs) {
        let binding = draftBinding(for: row.item)
        if shortcutRecordingItemID == row.item.id {
            row.button.title = "请按下快捷键…"
        } else if !row.item.isRecordable {
            row.button.title = "输入触发"
        } else if let binding {
            row.button.title = DurnShortcutFormatter.label(for: binding)
        } else {
            row.button.title = "未设置 · 点击录制"
        }
        row.button.isEnabled = row.item.isRecordable
        row.clear.isEnabled = binding != nil && row.item.isRecordable
        let customized = shortcutDraftCleared.contains(row.item.id)
            || shortcutDraftBindings[row.item.id] != nil
        row.restore.isEnabled = row.item.defaultBinding != nil && customized
        row.restore.toolTip = row.item.defaultBinding.map {
            "默认 " + DurnShortcutFormatter.label(for: $0)
        } ?? "该插件默认不占用快捷键"
    }

    private func refreshShortcutRows() {
        for row in shortcutRows { refreshShortcutRow(row) }
    }

    @objc private func shortcutRecordClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let item = DurnShortcutCatalog.item(id: raw), item.isRecordable else { return }
        beginShortcutRecording(item.id)
    }

    @objc private func clearShortcutClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        cancelShortcutRecording()
        shortcutDraftBindings.removeValue(forKey: raw)
        shortcutDraftCleared.insert(raw)
        shortcutDraftDirty = true
        refreshShortcutRows()
        shortcutStatusLabel?.stringValue = "已清除，点击「保存快捷键」后生效"
    }

    @objc private func restoreShortcutClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        cancelShortcutRecording()
        shortcutDraftBindings.removeValue(forKey: raw)
        shortcutDraftCleared.remove(raw)
        shortcutDraftDirty = true
        refreshShortcutRows()
        shortcutStatusLabel?.stringValue = "已恢复默认，点击「保存快捷键」后生效"
    }

    @objc private func restoreAllShortcutsClicked() {
        cancelShortcutRecording()
        shortcutDraftBindings.removeAll()
        shortcutDraftCleared.removeAll()
        shortcutDraftDirty = true
        refreshShortcutRows()
        shortcutStatusLabel?.stringValue = "已恢复全部默认，点击「保存快捷键」后生效"
    }

    @objc private func saveShortcutsClicked() {
        cancelShortcutRecording()
        let intendedBindings = shortcutDraftBindings
        let intendedCleared = shortcutDraftCleared
        var next = store.load()
        next.shortcutBindings = intendedBindings
        next.clearedShortcuts = intendedCleared
        let saved = store.save(next)
        let readBack = store.load()
        settings = readBack
        shortcutDraftBindings = readBack.shortcutBindings
        shortcutDraftCleared = readBack.clearedShortcuts
        shortcutDraftDirty = false
        refreshShortcutRows()
        let path = DurnSettingsStore.settingsFileDisplayPath
        if saved && readBack.shortcutBindings == intendedBindings
            && readBack.clearedShortcuts == intendedCleared {
            shortcutStatusLabel?.stringValue = "快捷键已保存并生效 · \(path)"
            statusLabel.stringValue = "快捷键已保存并生效 · \(path)"
            notify(.success, "快捷键已保存", "新的组合已立即生效")
        } else {
            shortcutStatusLabel?.stringValue = "快捷键写入异常：请检查 \(path) 的写入权限"
            statusLabel.stringValue = "快捷键写入异常 · \(path)"
            notify(.error, "快捷键写入异常", "请检查 \(path) 的写入权限")
        }
    }

    private func beginShortcutRecording(_ itemID: String) {
        cancelShortcutRecording()
        shortcutRecordingItemID = itemID
        refreshShortcutRows()
        shortcutStatusLabel?.stringValue = "请按下新快捷键；按 Esc 取消"
        shortcutRecorderMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleShortcutRecordingEvent(event)
        }
        // 让键盘焦点真正停在录制按钮上，读屏与全键盘操作也能感知当前状态。
        if let row = shortcutRows.first(where: { $0.item.id == itemID }) {
            window?.makeFirstResponder(row.button)
        }
    }

    private func cancelShortcutRecording() {
        if let monitor = shortcutRecorderMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutRecorderMonitor = nil
        }
        guard shortcutRecordingItemID != nil else { return }
        shortcutRecordingItemID = nil
        refreshShortcutRows()
    }

    private func handleShortcutRecordingEvent(_ event: NSEvent) -> NSEvent? {
        guard let itemID = shortcutRecordingItemID else { return event }
        if event.type == .flagsChanged {
            // 只按住修饰键时给出即时反馈，真正的绑定在非修饰键按下的 keyDown 里生成。
            if let row = shortcutRows.first(where: { $0.item.id == itemID }) {
                let bits = DurnShortcutFormatter.modifierBits(from: event.modifierFlags)
                let hints = [
                    (KeyEventModifiers.control.rawValue, "Ctrl"),
                    (KeyEventModifiers.option.rawValue, "Option"),
                    (KeyEventModifiers.shift.rawValue, "Shift"),
                    (KeyEventModifiers.command.rawValue, "Command")
                ].filter { bits & $0.0 != 0 }.map(\.1)
                row.button.title = hints.isEmpty ? "请按下快捷键…"
                    : hints.joined(separator: "+") + "+…"
            }
            return nil
        }
        guard event.type == .keyDown else { return nil }
        if event.keyCode == 53 {
            cancelShortcutRecording()
            shortcutStatusLabel?.stringValue = "已取消录制"
            return nil
        }
        if event.isARepeat { return nil }
        guard DurnShortcutFormatter.isAcceptableRecording(
            keyCode: event.keyCode, modifierFlags: event.modifierFlags) else {
            shortcutStatusLabel?.stringValue = "请至少按住 Ctrl / Option / Command 之一，或使用 F1–F20"
            return nil
        }
        let binding = DurnShortcutFormatter.binding(from: event)
        guard let item = DurnShortcutCatalog.item(id: itemID) else {
            cancelShortcutRecording()
            return nil
        }
        let draft = DurnSettings(
            shortcutBindings: shortcutDraftBindings,
            clearedShortcuts: shortcutDraftCleared)
        if let conflict = DurnShortcutCatalog.conflictingItem(
            for: binding, excluding: item.id, settings: draft) {
            cancelShortcutRecording()
            confirm(
                message: "快捷键冲突",
                info: "\(DurnShortcutFormatter.label(for: binding)) 已被「\(conflict.title)」使用。"
                    + "替换后对方的快捷键会被清除。",
                confirmTitle: "替换"
            ) { [weak self] in
                guard let self else { return }
                self.shortcutDraftBindings.removeValue(forKey: conflict.id)
                self.shortcutDraftCleared.insert(conflict.id)
                self.shortcutDraftBindings[item.id] = binding
                self.shortcutDraftCleared.remove(item.id)
                self.shortcutDraftDirty = true
                self.refreshShortcutRows()
                self.shortcutStatusLabel?.stringValue =
                    "已替换「\(conflict.title)」的快捷键，点击「保存快捷键」后生效"
            }
            return nil
        }
        shortcutDraftBindings[item.id] = binding
        shortcutDraftCleared.remove(item.id)
        shortcutDraftDirty = true
        cancelShortcutRecording()
        refreshShortcutRows()
        shortcutStatusLabel?.stringValue =
            "已录制 \(DurnShortcutFormatter.label(for: binding))，点击「保存快捷键」后生效"
        return nil
    }

    @objc private func pluginToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        pluginRegistry.setEnabled(id, sender.state == .on)
        settings = store.load()
        statusLabel.stringValue = "插件开关已保存 · 立即生效"
        notify(.success, "插件开关已保存", "已即时生效")
    }

    /// 每个插件的「配置…」都指向它自己的真实窗口或真实设置页，不做空动作。
    @objc private func pluginConfigureClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        switch id {
        case "phraseLibrary", "promptLibrary":
            DurnSnippetLibraryWindowController.shared.show()
        case "vocabularyLearning":
            selectSettingsTab(.candidates)
        case "programmingAssist":
            DurnTextAssistWindowController.shared.show()
        case "dataImport":
            selectSettingsTab(.data)
        case "sync":
            selectSettingsTab(.sync)
        case "clipboard":
            DurnClipboardHistoryWindowController.shared.show()
        case "airTransfer":
            DurnAirTransferWindowController.shared.show()
        case "aiRecorder":
            DurnRecorderWindowController.shared.show()
        case "screenshot", "screenRecording":
            DurnCaptureWindowController.shared.show()
        case "aiAssistant":
            DurnAIWorkbenchWindowController.shared.show(mode: .rewrite)
        case "promptExecution":
            DurnAIWorkbenchWindowController.shared.show(mode: .execute)
        case "semanticRecall":
            DurnSemanticRecallWindowController.shared.show()
        case "pluginEcosystem":
            DurnPluginEcosystemWindowController.shared.show()
        case "translation":
            selectSettingsTab(.candidates)
        default:
            return
        }
        statusLabel.stringValue = "已打开插件配置"
        notify(.info, "已打开插件配置", DurnBuiltInPlugins.descriptor(id: id)?.name ?? "插件")
    }

    private func selectSettingsTab(_ tab: DurnSettingsTab) {
        tabView.selectTabViewItem(at: tab.rawValue)
        if tab == .sync {
            syncCoordinator().start()
            refreshSyncViews()
        }
    }

    /// 「点击激活授权」：麦克风 / 屏幕录制走真实系统授权；本地网络 / 剪贴板 /
    /// 远程模型走各自的真实通道（启动 Bonjour、打开剪贴板窗口、打开密钥配置）。
    @objc private func pluginAuthorizeClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let descriptor = DurnBuiltInPlugins.descriptor(id: id) else { return }
        switch descriptor.permission {
        case .microphone, .screenCapture:
            sender.isEnabled = false
            DurnPluginAuthorizationCenter.request(descriptor.permission) { [weak self] state, message in
                DispatchQueue.main.async {
                    guard let self else { return }
                    sender.isEnabled = true
                    // 语音 / 录音 / 截图 / 录屏由各自窗口直接驱动，不往插件清单写一个假开关。
                    if state == .authorized || state == .managed,
                       !Self.pluginsWithoutToggle.contains(id) {
                        self.pluginRegistry.setEnabled(id, true)
                        self.settings = self.store.load()
                        self.pluginCheckboxes[id]?.state = .on
                    }
                    self.statusLabel.stringValue = "\(descriptor.name)：\(message)"
                    let authorized = state == .authorized || state == .managed
                    self.notify(authorized ? .success : .warning,
                                "\(descriptor.name)授权\(authorized ? "成功" : "未完成")",
                                message)
                }
            }
        case .localNetwork, .bluetooth:
            syncCoordinator().updateState { state in
                state.enabled = true
                state.lanEnabled = true
                state.bluetoothEnabled = true
            }
            syncCoordinator().start()
            pluginRegistry.setEnabled(id, true)
            settings = store.load()
            pluginCheckboxes[id]?.state = .on
            refreshSyncViews()
            let status = syncCoordinator().status()
            statusLabel.stringValue = "\(descriptor.name)：本地网络通道已启动 · 发现 \(status.discoveredCount) 台设备"
            notify(.success, "\(descriptor.name)已启用",
                   "本地网络通道已启动 · 发现 \(status.discoveredCount) 台设备")
        case .clipboardRead:
            pluginRegistry.setEnabled(id, true)
            settings = store.load()
            pluginCheckboxes[id]?.state = .on
            DurnClipboardHistoryWindowController.shared.show()
            statusLabel.stringValue = "\(descriptor.name)：已开启剪贴板读取，只采集文本"
            notify(.success, "\(descriptor.name)已开启", "只采集文本，不读取图片与文件")
        case .remoteModel:
            DurnAIConfigWindowController.shared.show()
            statusLabel.stringValue = "\(descriptor.name)：请在 AI API 配置里保存服务地址与 API Key"
            notify(.warning, "\(descriptor.name)尚待配置", "请在 AI API 配置里保存服务地址与 API Key")
        case .none, .agentExecution:
            statusLabel.stringValue = "\(descriptor.name)：当前版本无需额外授权"
            notify(.info, "\(descriptor.name)无需授权", "当前版本可直接使用")
        }
    }

    // MARK: - 设备与同步（Localbase：局域网 + 蓝牙，串码识别）

    private func buildSync(_ page: SettingsPage) {
        let coordinator = syncCoordinator()
        let state = coordinator.syncStore.state()

        page.paragraph("只在本机网络内传输，不经过云端。")

        page.section("本机设备")
        let code = NSTextField(labelWithString: coordinator.deviceCode)
        code.font = DS.Font.bold(16)
        code.tag = 2
        code.setAccessibilityLabel("本机设备串码 \(coordinator.deviceCode)")
        page.row("设备串码", code, note: "在另一台设备输入这串码完成配对。")
        page.attach(actionRow([
            ("复制串码", #selector(copyDeviceCode)),
            ("重置串码…", #selector(resetCode)),
            ("打开同步目录…", #selector(openSyncFolder))
        ]), height: 28)

        page.section("通道与授权")
        syncToggle(page, "启用本地同步", get: { $0.enabled }, set: { $0.enabled = $1 },
                   note: "开启后才会发现设备。")
        syncToggle(page, "同一局域网", get: { $0.lanEnabled }, set: { $0.lanEnabled = $1 },
                   note: "局域网直连，明文传输，仅在可信网络使用。")
        syncToggle(page, "蓝牙 / 点对点", get: { $0.bluetoothEnabled }, set: { $0.bluetoothEnabled = $1 },
                   note: "加密传输。")
        syncToggle(page, "接收端必须确认", get: { $0.requireReceiveConfirmation }, set: { $0.requireReceiveConfirmation = $1 })
        syncToggle(page, "自动同步已配对设备", get: { $0.autoSync }, set: { $0.autoSync = $1 })

        page.section("同步范围")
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

        page.section("隔空传送")
        syncToggle(page, "剪贴板历史自动同步",
                   get: { $0.clipboardHistoryAutoSync },
                   set: { $0.clipboardHistoryAutoSync = $1 },
                   note: "本机复制的文本自动发给在线的已配对设备；对方也开启时接收免确认")
        let dirRow = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        let dirLabel = NSTextField(labelWithString: coordinator.resolvedFileReceiveDirectory())
        dirLabel.font = DS.Font.scaled(11)
        dirLabel.textColor = DS.current.textSecondary
        dirLabel.lineBreakMode = .byTruncatingTail
        dirLabel.frame = NSRect(x: 0, y: 2, width: 320, height: 20)
        dirLabel.setAccessibilityLabel("接收文件保存目录")
        let chooseDir = NSButton(title: "选择…", target: self, action: #selector(chooseFileReceiveDirectory(_:)))
        chooseDir.bezelStyle = .rounded
        chooseDir.font = DS.Font.scaled(11)
        chooseDir.frame = NSRect(x: 326, y: 0, width: 70, height: 24)
        chooseDir.setAccessibilityLabel("选择接收文件保存目录")
        dirRow.addSubview(dirLabel)
        dirRow.addSubview(chooseDir)
        fileReceiveDirLabel = dirLabel
        page.row("接收文件保存到", dirRow, note: "未选择时保存到系统下载目录")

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
        // 剪贴板队列状态：积压 / 失败 / 最近失败原因都在状态栏可见。
        // 失败的可观测性落在这里（而不是一次性弹窗），条目清理后最近原因仍保留，
        // 直到下一次成功送达才清空。
        let clipboardStatus = coordinator.clipboardSyncStatus()
        let clipboardSuffix = (clipboardStatus.queued + clipboardStatus.awaitingAck
            + clipboardStatus.failed > 0 || !clipboardStatus.lastError.isEmpty)
            ? " · 剪贴板 \(clipboardStatus.summary)"
            : ""
        syncStatusLabel?.stringValue = "\(coordinator.lastMessage)\(clipboardSuffix) · 发现 \(status.discoveredCount) 台 · 配对 \(status.pairedCount) 台 · 本地 \(status.localRecordCount) 条 · 上次 \(status.lastSyncDescription)"
        syncPeersTable?.reloadData()
        syncAuditTable?.reloadData()
        notifySyncEdges(coordinator, status: status)
    }

    /// 同步页只保留「通道意外断开」这一个边沿提示；同步结果（成功 / 失败）一律
    /// 只更新本页状态栏与审计，不进桌面提示队列。
    private func notifySyncEdges(_ coordinator: LocalSyncCoordinator, status: SyncStatus) {
        let state = coordinator.syncStore.state()
        let current = SyncHealthSnapshot(
            enabled: state.enabled,
            lanRequested: state.lanEnabled,
            bluetoothRequested: state.bluetoothEnabled,
            lanRunning: status.lanRunning,
            bluetoothRunning: status.bluetoothRunning,
            stoppedByUser: coordinator.stoppedByUser)
        let channels = SyncHealth.disconnectedChannels(previous: lastSyncHealth, current: current)
        lastSyncHealth = current
        if let notice = DurnSyncNoticePolicy.disconnectedNotice(channels) {
            DurnNoticeCenter.shared.show(notice)
        }
        // 同步结果不进桌面提示队列（口径集中在 DurnSyncNoticePolicy.outcomeNotice）：
        // 状态、积压、失败条数与最近原因由 refreshSyncViews 写进本页状态栏，失败原因同时进审计。
        if let notice = DurnSyncNoticePolicy.outcomeNotice(coordinator.lastOutcome) {
            DurnNoticeCenter.shared.show(notice)
        }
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
        let records = DurnLocalSyncBridge.records(
            runtime: runtime,
            deviceID: syncCoordinator().deviceID,
            settings: store.load()
        )
        syncCoordinator().ingestLocal(records)
    }

    // MARK: - 同步页动作

    @objc private func syncControlChanged(_ sender: NSControl) {
        let writers = syncWriters
        syncCoordinator().updateState { value in
            for writer in writers { writer(&value) }
        }
        // 剪贴板自动同步开关变化：让中心据此启动/停止剪贴板监听。
        DurnClipboardHistoryCenter.shared.reconcileAutoSync()
        // 开关必须真的改变运行状态：只写配置不动通道时，取消「启用本地同步」
        // 仍然占着端口继续广播，勾选回来又没有任何恢复动作。
        let state = syncCoordinator().syncStore.state()
        if state.enabled, state.lanEnabled || state.bluetoothEnabled {
            syncCoordinator().start()
        } else {
            syncCoordinator().stop()
        }
        refreshSyncViews()
        // 通道启动失败时已由边沿检测弹出 error，不能再补一条“已保存”把它覆盖。
        if syncCoordinator().lastOutcome.kind != .failure {
            statusLabel.stringValue = "同步设置已保存"
            notify(.success, "同步设置已保存", "新的范围与通道已生效")
        }
    }

    @objc private func copyDeviceCode() {
        NSPasteboard.general.clearContents()
        let worked = NSPasteboard.general.setString(syncCoordinator().deviceCode, forType: .string)
        statusLabel.stringValue = worked ? "设备串码已复制" : "复制失败：系统剪贴板不可用"
        notify(worked ? .success : .error,
               worked ? "设备串码已复制" : "设备串码复制失败",
               worked ? "在另一台设备输入这串码即可配对" : "系统剪贴板不可用")
    }

    @objc private func resetCode() {
        confirm(message: "重置设备串码？",
                info: "旧串码立即失效，所有已配对设备都会被移除，需要重新配对。本地数据不会删除。",
                confirmTitle: "重置") { [weak self] in
            guard let self = self else { return }
            _ = DeviceIdentityStore().regenerate()
            // 旧协调器持有旧 deviceID / 密钥，必须丢弃后重建。
            DurnSyncRuntime.reset()
            self.coordinator = nil
            self.syncCoordinator().syncStore.updateState { $0.pairedDevices.removeAll() }
            self.reload()
            self.tabView.selectTabViewItem(at: DurnSettingsTab.sync.rawValue)
            self.syncCoordinator().start()
            self.refreshSyncViews()
            self.statusLabel.stringValue = "设备串码已重置，请重新配对"
            self.notify(.warning, "设备串码已重置", "旧串码立即失效，需要重新配对")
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
            notify(.warning, "设备配对未开始", "请先在附近设备列表中选择一台设备")
            return
        }
        let peer = syncPeers[table.selectedRow]
        let alert = NSAlert()
        alert.messageText = "与「\(peer.name)」配对"
        alert.informativeText = "输入对方设备上显示的串码，例如 DURN-XXXX-XXXX。串码只用于本地校验，不会发送到网络。"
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
                self.notify(.error, "设备配对未发送", "串码格式不正确，应为 DURN-XXXX-XXXX")
                return
            }
            let coordinator = self.syncCoordinator()
            coordinator.pair(peerKey: peer.key, code: code)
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
            // 发送结果（含失败）只在同步页状态栏展示，不弹桌面提示。
            statusLabel.stringValue = "剪贴板里没有文本内容，未发送"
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
            let coordinator = self.syncCoordinator()
            coordinator.sendText(field.stringValue, note: "隔空传送")
            self.refreshSyncViews()
        }
    }

    @objc private func refreshSync() {
        syncCoordinator().restart()
        refreshSyncViews()
    }

    @objc private func stopSync() {
        // 「停止同步」是持久选择：写入 enabled=false，重启进程后不再自动恢复，
        // 否则启动自愈会把用户刚关掉的通道又拉起来。
        syncCoordinator().syncStore.updateState { $0.enabled = false }
        syncCoordinator().stop()
        DurnClipboardHistoryCenter.shared.reconcileAutoSync()
        refreshSyncViews()
    }

    @objc private func chooseFileReceiveDirectory(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "选择接收文件的保存目录"
        panel.prompt = "选择"
        guard let window = window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self = self, let url = panel.url else { return }
            let coordinator = self.syncCoordinator()
            coordinator.updateState { $0.fileReceiveDirectory = url.path }
            self.fileReceiveDirLabel?.stringValue = coordinator.resolvedFileReceiveDirectory()
            self.refreshSyncViews()
            self.notify(.success, "接收目录已设置", url.path)
        }
    }

    private func presentSyncRequest(_ request: SyncPendingRequest) {
        // 协调器可能在网络线程回调；UI 一律回主线程。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.presentSyncRequest(request) }
            return
        }
        // 设置窗可能从未打开过。不先显示窗口，确认 sheet 就没有宿主，
        // 接收端会表现为「对方发起了配对，但本机没有任何提示」。
        if window == nil { show(tab: .sync) }
        window?.makeKeyAndOrderFront(nil)
        let title: String
        switch request.kind {
        case "pair": title = "信任设备「\(request.deviceName)」？"
        case "sync": title = "接收来自「\(request.deviceName)」的同步数据？"
        case "transfer":
            title = request.isFile
                ? "接收来自「\(request.deviceName)」的文件？"
                : "接收来自「\(request.deviceName)」的内容？"
        default: title = "接收来自「\(request.deviceName)」的内容？"
        }
        let info: String
        if request.kind == "transfer" && request.isFile {
            info = request.detail
        } else if request.kind == "transfer" && !request.preview.isEmpty {
            info = "\(request.detail)\n\n内容预览：\(request.preview)"
        } else {
            info = request.detail
        }
        confirm(message: title, info: info, confirmTitle: request.isFile ? "保存文件" : "确认接收",
                onCancel: { [weak self] in
                    guard let self = self else { return }
                    self.syncCoordinator().confirmPending(accept: false)
                }) { [weak self] in
            guard let self = self else { return }
            // 文本写剪贴板 + 入库、文件落盘，统一由剪贴板中心观察
            // didAcceptTransferNotification 执行，这里只触发确认，避免两份实现。
            self.syncCoordinator().confirmPending(accept: true)
            if request.kind == "sync" {
                self.runtime = DurnRuntime.reloadShared()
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
        page.section("版本")
        page.paragraph(info.fullLabel, height: 20)

        page.section("软件更新")
        let check = NSButton(title: "检查更新…", target: self, action: #selector(checkForUpdatesClicked(_:)))
        check.bezelStyle = .rounded
        check.setAccessibilityHelp("检查是否有新版本")
        let openUpdate = NSButton(title: "打开更新页面…", target: self, action: #selector(openUpdatePageClicked(_:)))
        openUpdate.bezelStyle = .rounded
        openUpdate.isEnabled = false
        openUpdate.setAccessibilityHelp("打开新版本的下载或发布说明页面")
        updateOpenButton = openUpdate
        let updateButtons = NSStackView(views: [check, openUpdate])
        updateButtons.orientation = .horizontal
        updateButtons.spacing = DS.Space.sm
        page.row("", updateButtons)
        // 更新源与构建路径属于发布配置，不在关于页展示；这里只显示检查更新后的结果。
        let status = NSTextField(labelWithString: "")
        status.font = DS.Font.scaled(11)
        status.tag = 3
        status.lineBreakMode = .byTruncatingTail
        status.setAccessibilityLabel("更新状态")
        updateStatusLabel = status
        page.attach(status, height: 18)

        page.section("社区与支持")
        let community = NSButton(title: "访问社区", target: self, action: #selector(openCommunity(_:)))
        community.bezelStyle = .rounded
        community.setAccessibilityHelp("打开 Durn 社区页面")
        page.row("", community)
        let copy = NSButton(title: "复制诊断信息", target: self, action: #selector(copyDiagnostics(_:)))
        copy.bezelStyle = .rounded
        copy.setAccessibilityHelp("复制版本、系统、架构与引擎状态，不包含输入内容或个人词库")
        page.row("", copy)

        page.section("安装位置")
        page.paragraph("安装目录：/Library/Input Methods/Durn.app")
        page.section("品牌图标")
        page.paragraph("浅色用黑色图标，深色用白色图标。")
        page.section("数据与偏好")
        page.paragraph("偏好：\(DurnSettingsStore.settingsFileDisplayPath)\n数据：~/Library/Application Support/Durn/")
        page.section("数据隐私和安全")
        page.paragraph("数据源：基础词库、个人词库、自定义短语、提示词、候选调频与负反馈、剪贴板历史保存在本机 ~/Library/Application Support/Durn/；语音转写只保留在本次会话内。基础输入不联网，只有你主动使用 AI、设备同步或隔空传送时才产生网络请求。")
        page.paragraph("代码安全：源码随仓库提供，可自行审计；官方发布包由 Developer ID 签名并经 Apple 公证，更新只走官方通道。第三方插件只读取本机 plugin.json 声明式清单，不执行任意脚本。")
        page.paragraph("AI 安全：请求只发往你在「AI API 配置」中填写的端点，不经过 Durn 的中间服务器，且只发送当次需要的拼音串或候选词。API Key 以 0600 权限保存在本机，不写日志与诊断摘要；推荐使用本地模型，使用云端端点时内容受该厂商隐私政策约束。")
        page.paragraph("隐私保护：不内置遥测与崩溃上报，不上传输入内容；durn.log 只记录菜单与配置动作，不含上屏文字、候选或剪贴板内容。剪贴板历史与设备同步都需要你手动开启，可随时暂停。")
        page.paragraph("你的权利与义务：可随时在「数据管理」查看、删除或回滚本机数据，在数据目录自行备份，并关闭 AI、同步、剪贴板或语音功能。请妥善保管 API Key 与设备串码，同步前确认接收设备，使用云端 AI 时自行评估对方的处理条款。")
        page.section("快捷键")
        page.paragraph("Caps Lock 中英切换 · Shift+Ctrl+. 全/半角 · Shift+Ctrl+- 删除选中候选 · ↑↓ 选择 · - / = 或 PageUp/PageDown 整屏翻页 · 数字键上屏 · → / Shift+Tab 展开右侧详情（终端内 Tab 交给 shell 补全） · Esc 取消")
        let open = NSButton(title: "打开数据目录…", target: DurnMenuActions.shared, action: #selector(DurnMenuActions.openDataFolder(_:)))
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
            notify(.warning, "链接未配置或格式无效", raw)
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func openCommunity(_ sender: Any?) { openConfiguredURL(DurnBuildInfo.current.communityURL) }

    @objc private func copyDiagnostics(_ sender: Any?) {
        var text = DurnBuildInfo.current.diagnosticsText
        let engine = DurnNativeEngine()
        text += "\n词库词条: \(engine.entryCount)"
        text += "\n引擎状态: \(engine.statusMessage)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusLabel.stringValue = "诊断信息已复制到剪贴板，不含输入内容与词库"
        notify(.success, "诊断信息已复制", "不包含输入内容与词库")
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
        let hasSource = DurnFeishuConfig.current.isConfigured || !info.updateFeedURL.isEmpty
        guard hasSource else {
            if !automatic { setUpdateStatus("未配置更新源：在 scripts/release/.feishu.env 配置飞书版本表，或填 DURN_UPDATE_FEED_URL") }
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
            setUpdateStatus("发现新版本 \(release.version) · build \(release.buildNumber) · 请手动下载安装")
        case .unconfigured:
            if !automatic { setUpdateStatus("未配置更新源") }
        case .failed(let message):
            setUpdateStatus("检查更新失败：\(message)")
        }
    }

    private func setUpdateStatus(_ message: String) {
        updateStatusLabel?.stringValue = message
        statusLabel.stringValue = message
        notify(.inferred(from: message), message, source: "update")
    }

    // MARK: - 保存与确认

    /// 设置窗口的用户操作结果统一进入全局提示中心；窗口内联状态仍保留，
    /// 二者同源。`source` 让同类提示互相覆盖，不会堆叠成一列。
    private func notify(_ kind: DurnNotice.Kind,
                        _ title: String,
                        _ detail: String? = nil,
                        source: String = "settings") {
        DurnNoticeCenter.shared.show(DurnNotice(kind: kind, title: title,
                                                detail: detail, source: source))
    }

    /// 简繁 / 英文输出切换的统一提示文案，菜单与设置窗口共用同一口径。
    private func notifyOutputScript(_ script: DurnOutputScript) {
        let detail: String
        switch script {
        case .simplified: detail = "候选与上屏已切换为简体字形"
        case .traditional: detail = "候选与上屏已切换为繁体字形"
        case .english: detail = "候选与上屏只保留英文字母与数字"
        }
        notify(.info, script.displayName, detail, source: "output-script")
    }

    // MARK: - 应用设置 / AI 配置入口

    /// 底部「应用设置」：先结束正在编辑的文本框，让 action 把最新值写盘，
    /// 再把磁盘真源重新广播一次，正在运行的 IMK 会话当场按新配置重建。
    @objc private func applyClicked() {
        cancelShortcutRecording()
        window?.makeFirstResponder(nil)
        let previousScript = store.load().outputScript
        // 快捷键页是延迟保存的 draft；窗口底部的「应用设置」也必须把它一起落盘，
        // 否则用户在长列表里改完快捷键再点底部按钮会出现「看起来保存了、实际没写」。
        var next = store.load()
        if shortcutDraftDirty {
            next.shortcutBindings = shortcutDraftBindings
            next.clearedShortcuts = shortcutDraftCleared
        }
        settings = next
        let saved = store.save(settings)
        let readBack = store.load()
        let path = DurnSettingsStore.settingsFileDisplayPath
        guard saved, readBack == settings else {
            statusLabel.stringValue = "应用失败：回读值与当前配置不一致，请检查 \(path) 的写入权限"
            notify(.error, "设置应用失败", "回读值与当前配置不一致，请检查 \(path) 的写入权限")
            return
        }
        if shortcutDraftDirty {
            shortcutDraftBindings = readBack.shortcutBindings
            shortcutDraftCleared = readBack.clearedShortcuts
            shortcutDraftDirty = false
            refreshShortcutRows()
            shortcutStatusLabel?.stringValue = "快捷键已随「应用设置」保存并生效 · \(path)"
        }
        statusLabel.stringValue = "已应用并立即生效 · 每页 \(readBack.pageSize) 条 · \(readBack.outputScript.displayName) · \(path)"
        // 输出字形变化合并进同一条提示，避免第二条覆盖第一条。
        notify(.success, "设置已应用并立即生效",
               Self.applyNoticeDetail(pageSize: readBack.pageSize,
                                      script: readBack.outputScript,
                                      previousScript: previousScript))
    }

    /// 「应用设置」的唯一提示文案：把每页候选数与输出字形变化合并在一条里。
    public static func applyNoticeDetail(pageSize: Int,
                                         script: DurnOutputScript,
                                         previousScript: DurnOutputScript) -> String {
        var detail = "每页 \(pageSize) 条"
        if script != previousScript {
            detail += " · 候选与上屏已切换为\(script.displayName)"
        } else {
            detail += " · \(script.displayName)"
        }
        return detail
    }

    @objc private func openAIAssistantClicked() {
        DurnAIWorkbenchWindowController.shared.show(mode: .rewrite)
    }

    /// 语言包只能在系统设置里下载：这里直接带用户过去，不让他自己找路径。
    @objc private func openSystemTranslationSettingsClicked() {
        DurnTranslationProviders.openSystemTranslationSettings()
    }

    @objc private func checkSystemTranslationClicked() {
        systemTranslationStatusField?.stringValue = "检查中…"
        systemTranslationState = .unavailable
        applySystemTranslationColor(DS.current)
        Task { @MainActor [weak self] in await self?.refreshSystemTranslationStatus() }
    }

    /// 中英两个方向都 installed 才算真正可用；缺语言包时如实说明，不假装能用。
    private func refreshSystemTranslationStatus() async {
        let enToZh = await DurnTranslationProviders.systemStatus(
            for: DurnLanguagePair(source: "en", target: "zh-Hans"))
        let zhToEn = await DurnTranslationProviders.systemStatus(
            for: DurnLanguagePair(source: "zh-Hans", target: "en"))
        let text: String
        if enToZh == .ready, zhToEn == .ready {
            text = "可用（中英双向）"
            systemTranslationState = .ready
        } else if enToZh == .requiresNewerOS || zhToEn == .requiresNewerOS {
            text = "当前系统版本不支持"
            systemTranslationState = .unavailable
        } else if enToZh == .unsupported || zhToEn == .unsupported {
            text = "当前系统不支持中英互译"
            systemTranslationState = .unavailable
        } else if enToZh == .unknown || zhToEn == .unknown {
            text = "暂时无法确认，可稍后重新检查"
            systemTranslationState = .unavailable
        } else {
            text = "需要下载语言包"
            systemTranslationState = .needsPackage
        }
        systemTranslationStatusField?.stringValue = text
        applySystemTranslationColor(DS.current)
    }

    /// AI API Key 配置与推理服务联通的唯一窗口入口，与输入法菜单指向同一个窗口。
    @objc private func openAIConfigClicked() {
        DurnAIConfigWindowController.shared.show()
        statusLabel.stringValue = "已打开 AI API 配置，保存后立即用于本机推理"
        notify(.info, "已打开 AI API 配置", "保存后立即用于本机推理")
    }

    @objc private func openAIConfigFileClicked() {
        let path = DurnAIConfigStore.path()
        guard FileManager.default.fileExists(atPath: path) else {
            statusLabel.stringValue = "AI 配置文件尚不存在，请先在 AI API 配置里保存"
            notify(.warning, "AI 配置文件尚不存在", "请先在 AI API 配置里保存")
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
        statusLabel.stringValue = "已用系统默认应用打开本机 AI 配置文件"
        notify(.warning, "AI 配置文件已打开", "文件含 API Key，请勿分享或上传")
    }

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
        let previousScript = store.load().outputScript
        settings = Self.mergedSettings(from: store, sender: sender, writers: writers)
        let saved = store.save(settings)
        // K-040：不能只说「已保存」。真回读一次，把实际落盘的值与真实路径一起显示，
        // 用户无需去猜配置存到了哪、有没有写进去；回读不一致时如实报错，不假装成功。
        let readBack = store.load()
        let path = DurnSettingsStore.settingsFileDisplayPath
        if saved && readBack == settings {
            statusLabel.stringValue = "已保存并回读一致 · 每页 \(readBack.pageSize) 条 · "
                + "\(readBack.outputScript.displayName) · \(path)"
            // 简繁 / 英文输出是全局输入行为，改完必须让用户看到它已生效；
            // 普通开关不逐条弹提示，避免每点一个复选框就打断一次。
            if readBack.outputScript != previousScript {
                notifyOutputScript(readBack.outputScript)
            }
        } else {
            statusLabel.stringValue = "写入异常：回读值与刚才选择不一致，请检查 \(path) 的写入权限"
            notify(.error, "设置写入异常", "回读值与刚才选择不一致，请检查 \(path) 的写入权限")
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
            self?.notify(.success, "已恢复默认设置", "词库、短语与 Prompt 数据未受影响")
        }
    }

    @objc private func closeClicked() {
        cancelShortcutRecording()
        close()
    }

    public func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        // 切换页时停止录制，避免本地事件监视器继续吞掉其他页面的键盘输入。
        cancelShortcutRecording()
    }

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
            notify(.error, "读取数据失败", String(describing: error))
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
            case 0: text = peer.displayName
            case 1: text = peer.channel == .lan ? "局域网" : "蓝牙 / 点对点"
            default: text = syncCoordinator().pairStatus(for: peer).displayName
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
        runtime = DurnRuntime.shared
        loadDataRows()
        tableView.reloadData()
    }

    /// 新增 / 编辑共用同一个三字段表单，避免两套字段顺序不一致。
    private func makeRecordAlert(
        message: String, primaryTitle: String, prefill: [String]
    ) -> (NSAlert, [NSTextField]) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = dataKind == "dictionary" ? "词 / 读音 / 缩写" : (dataKind == "phrase" ? "标题 / 内容 / 快捷码" : "名称 / 模板 / 触发词(逗号分隔)")
        alert.addButton(withTitle: primaryTitle)
        alert.addButton(withTitle: "取消")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 96))
        var fields: [NSTextField] = []
        for index in 0..<3 {
            let field = NSTextField(frame: NSRect(x: 0, y: 68 - CGFloat(index) * 32, width: 330, height: 24))
            field.placeholderString = ["①", "②", "③"][index]
            field.setAccessibilityLabel(["名称 / 词", "内容 / 模板", "读音 / 触发码"][index])
            if index < prefill.count { field.stringValue = prefill[index] }
            accessory.addSubview(field)
            fields.append(field)
        }
        alert.accessoryView = accessory
        return (alert, fields)
    }

    @objc private func addRecord() {
        guard let runtime = runtime else {
            statusLabel.stringValue = "添加失败：本机数据目录不可用"
            notify(.error, "添加失败", "本机数据目录不可用")
            return
        }
        let (alert, fields) = makeRecordAlert(
            message: "添加记录", primaryTitle: "添加", prefill: [])
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self else { return }
            let values = fields.map { $0.stringValue }
            guard !values[0].isEmpty, !values[1].isEmpty else {
                // 旧实现静默 return：用户填了半截表单点「添加」看不到任何反馈，
                // 很容易误以为已经落库。这里必须明确告知缺哪一项。
                self.statusLabel.stringValue = "添加失败：词与读音不能为空"
                self.notify(.error, "添加失败", "词与读音不能为空")
                return
            }
            do {
                switch self.dataKind {
                case "phrase":
                    try runtime.phraseRepository.upsert(PhraseEntry(title: values[0], content: values[1], triggerCode: values[2].isEmpty ? nil : values[2]))
                case "prompt":
                    try runtime.promptRepository.upsert(PromptEntry(name: values[0], triggerTerms: values[2].split(separator: ",").map(String.init), template: values[1]))
                default:
                    let entry = DictionaryEntry(
                        word: values[0], reading: values[1],
                        abbreviation: values[2].isEmpty ? nil : values[2])
                    try runtime.dictionaryRepository.upsert(entry)
                    // 落库校验：状态文案不能只信 upsert 没抛错，必须回读确认行真的存在。
                    let persisted = try runtime.dictionaryRepository.all()
                        .contains { $0.id == entry.id }
                    guard persisted else {
                        throw NSError(
                            domain: "DurnPersonalData", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "词条未写入本机数据库"])
                    }
                    // 立即注入共享原生引擎：下一次按键即可召回，不必等设置热重载。
                    DurnNativeEngine.shared.addUserEntries([(
                        word: entry.word, reading: entry.reading,
                        abbrev: entry.abbreviation, frequency: 500, type: 1)])
                    DurnEventLog.record(
                        "personal dictionary added id=\(entry.id) "
                        + "wordLen=\(entry.word.count) readingLen=\(entry.reading.count)")
                }
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已添加：\(values[0])"
                self.notify(.success, "已添加", values[0])
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
                // 偏好设置若运行在独立进程，进程内通知到不了 IMK 进程。
                DistributedNotificationCenter.default().post(
                    name: DurnMenuActions.dataDidChangeDistributedNotification, object: nil)
            } catch {
                self.statusLabel.stringValue = "添加失败：\(error)"
                self.notify(.error, "添加失败", String(describing: error))
            }
        }
    }

    @objc private func editRecord() {
        guard let runtime = runtime else {
            statusLabel.stringValue = "编辑失败：本机数据目录不可用"
            notify(.error, "编辑失败", "本机数据目录不可用")
            return
        }
        let row = tableView.selectedRow
        guard tableRows.indices.contains(row), rowIDs.indices.contains(row) else {
            statusLabel.stringValue = "编辑失败：请先选择一条记录"
            notify(.error, "编辑失败", "请先选择一条记录")
            return
        }
        let id = rowIDs[row]
        let (alert, fields) = makeRecordAlert(
            message: "编辑记录", primaryTitle: "保存", prefill: tableRows[row])
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self else { return }
            let values = fields.map { $0.stringValue }
            guard !values[0].isEmpty, !values[1].isEmpty else {
                self.statusLabel.stringValue = "编辑失败：词与读音不能为空"
                self.notify(.error, "编辑失败", "词与读音不能为空")
                return
            }
            do {
                switch self.dataKind {
                case "phrase":
                    guard var entry = try runtime.phraseRepository.all().first(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "记录不存在，可能已被删除"])
                    }
                    entry.title = values[0]
                    entry.content = values[1]
                    entry.triggerCode = values[2].isEmpty ? nil : values[2]
                    entry.updatedAt = DurnClock.now()
                    try runtime.phraseRepository.upsert(entry)
                    let saved = try runtime.phraseRepository.all().first(where: { $0.id == id })
                    guard saved?.title == values[0], saved?.content == values[1] else {
                        throw NSError(domain: "DurnPersonalData", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "修改未写入本机数据库"])
                    }
                case "prompt":
                    guard var entry = try runtime.promptRepository.all().first(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "记录不存在，可能已被删除"])
                    }
                    entry.name = values[0]
                    entry.template = values[1]
                    entry.triggerTerms = values[2].split(separator: ",").map(String.init)
                    entry.updatedAt = DurnClock.now()
                    try runtime.promptRepository.upsert(entry)
                    let saved = try runtime.promptRepository.all().first(where: { $0.id == id })
                    guard saved?.name == values[0], saved?.template == values[1] else {
                        throw NSError(domain: "DurnPersonalData", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "修改未写入本机数据库"])
                    }
                default:
                    guard var entry = try runtime.dictionaryRepository.all().first(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "记录不存在，可能已被删除"])
                    }
                    entry.word = values[0]
                    entry.reading = values[1]
                    entry.abbreviation = values[2].isEmpty ? nil : values[2]
                    entry.updatedAt = DurnClock.now()
                    try runtime.dictionaryRepository.upsert(entry)
                    // 与新增一致：保存后回读，字段不一致就当失败，不能只信 upsert 没抛错。
                    let saved = try runtime.dictionaryRepository.all().first(where: { $0.id == id })
                    guard saved?.word == entry.word,
                          saved?.reading == entry.reading,
                          saved?.abbreviation == entry.abbreviation else {
                        throw NSError(domain: "DurnPersonalData", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "修改未写入本机数据库"])
                    }
                    DurnEventLog.record(
                        "personal dictionary edited id=\(id) wordLen=\(entry.word.count)")
                }
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已保存：\(values[0])"
                self.notify(.success, "已保存", values[0])
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
                DistributedNotificationCenter.default().post(
                    name: DurnMenuActions.dataDidChangeDistributedNotification, object: nil)
            } catch {
                DurnEventLog.record("personal data edit failed kind=\(self.dataKind) id=\(id) error=\(error)")
                self.statusLabel.stringValue = "编辑失败：\(error)"
                self.notify(.error, "编辑失败", String(describing: error))
            }
        }
    }

    @objc private func deleteRecord() {
        guard let runtime = runtime, tableRows.indices.contains(tableView.selectedRow),
              rowIDs.indices.contains(tableView.selectedRow) else {
            statusLabel.stringValue = "删除失败：请先选择一条记录"
            notify(.error, "删除失败", "请先选择一条记录")
            return
        }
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
                case "phrase":
                    try runtime.phraseRepository.delete(id: id)
                    let remaining = try runtime.phraseRepository.all()
                    guard !remaining.contains(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 4,
                                      userInfo: [NSLocalizedDescriptionKey: "删除未生效"])
                    }
                case "prompt":
                    try runtime.promptRepository.delete(id: id)
                    let remaining = try runtime.promptRepository.all()
                    guard !remaining.contains(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 4,
                                      userInfo: [NSLocalizedDescriptionKey: "删除未生效"])
                    }
                default:
                    try runtime.dictionaryRepository.delete(id: id)
                    let remaining = try runtime.dictionaryRepository.all()
                    guard !remaining.contains(where: { $0.id == id }) else {
                        throw NSError(domain: "DurnPersonalData", code: 4,
                                      userInfo: [NSLocalizedDescriptionKey: "删除未生效"])
                    }
                    DurnEventLog.record("personal dictionary deleted id=\(id)")
                }
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已删除：\(name)"
                self.notify(.success, "已删除", name)
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
                DistributedNotificationCenter.default().post(
                    name: DurnMenuActions.dataDidChangeDistributedNotification, object: nil)
            } catch {
                DurnEventLog.record("personal data delete failed kind=\(self.dataKind) id=\(id) error=\(error)")
                self.statusLabel.stringValue = "删除失败：\(error)"
                self.notify(.error, "删除失败", String(describing: error))
            }
        }
    }

    @objc private func importData() {
        let panel = NSOpenPanel()
        // 开放语料生态：除 JSON/CSV 外，直接接受上游 Rime dict.yaml。
        var types: [UTType] = [.json, .commaSeparatedText, .plainText]
        if let yaml = UTType(filenameExtension: "yaml") { types.append(yaml) }
        panel.allowedContentTypes = types
        panel.message = "选择词库 / 短语 / Prompt 文件，支持 JSON / CSV / Rime dict.yaml；导入并部署为新版本"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = detectImportFormat(url)
        guard let kind = ImportKind(rawValue: dataKind) else { return }
        do {
            let manager = try DeploymentManager(paths: DurnPaths.applicationSupport())
            let record = try manager.importAndActivate(fileURL: url, kind: kind, format: format)
            manager.close()
            runtime = DurnRuntime.shared
            loadDataRows()
            tableView.reloadData()
            statusLabel.stringValue = "已部署版本 \(record.id)"
            notify(.success, "数据版本已部署", record.id)
            NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
        } catch {
            statusLabel.stringValue = "导入失败，当前数据未受影响：\(error)"
            notify(.error, "数据导入失败", "当前数据未受影响 · \(error)")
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
                self.runtime = DurnRuntime.reloadShared()
                self.loadDataRows()
                self.tableView.reloadData()
                self.statusLabel.stringValue = "已回滚到 \(record.id)"
                self.notify(.success, "数据版本已回滚", record.id)
                NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
            } catch {
                self.statusLabel.stringValue = "回滚失败：\(error)"
                self.notify(.error, "数据版本回滚失败", String(describing: error))
            }
        }
    }
}

/// 同步提示策略。纯函数，供单测锁定口径。
///
/// 现行口径：**任何同步结果都不产生桌面一次性提示**——自动同步、手动发送、
/// 配对、隔空传送一律只更新「偏好设置 → 设备与同步」的状态栏（积压 / 失败条数 /
/// 最近原因）与审计日志，避免打断正在进行的输入。
public enum DurnSyncNoticePolicy {
    /// 同步结果 → 桌面提示：恒为 nil。保留这个判定入口，让「不弹」成为
    /// 可测的规则而不是散落在调用点的隐式约定；新增结果级别时必须显式回到这里表态。
    public static func outcomeNotice(_ outcome: SyncOutcome) -> DurnNotice? {
        switch outcome.kind {
        case .info, .success, .warning, .failure:
            return nil
        }
    }

    public static func disconnectedNotice(_ channels: [String]) -> DurnNotice? {
        guard !channels.isEmpty else { return nil }
        return DurnNotice(kind: .warning, title: "同步连接已断开",
                          detail: "\(channels.joined(separator: "、"))通道已停止，请检查网络后重试。",
                          source: "sync")
    }
}
