import AppKit
import Foundation

// K-032：剪贴板历史窗口（AppKit 版）。
// 参考图 / Perch ContentView.swift 的形态：
//   标题「剪切板历史」+「共 N 条 · 显示最近 M 条」+「清空」「返回」；
//   每行正文预览、来源应用、时间，右侧复制 / 上屏 / 发送；
//   底部「较新」「日期 · 共 X 条 · 第 p/N 屏」「较旧」。
// Durn 额外加「刷新」「开始/暂停记录」和真实搜索框：Durn 没有 Perch 的笔记主列表，
// 「返回」在搜索态退回历史、在历史态关闭窗口；两处都是真实动作，不是摆设。

private final class ClipboardFlippedView: NSView {
    override var isFlipped: Bool { true }
}

public struct DurnClipboardHistoryWindowState: Codable, Equatable {
    public var mode: String
    public var page: String
    public var statsText: String
    public var dayTitle: String
    public var dayMetaText: String
    public var searchQuery: String
    public var searchCountText: String
    public var visibleRowCount: Int
    public var rowPreviews: [String]
    public var rowCaptions: [String]
    public var actionButtons: [String]
    public var hasNewer: Bool
    public var hasOlder: Bool
    public var dayJumpCount: Int
    public var dayJumpLabels: [String]
    public var totalCount: Int
    public var listedCount: Int
    public var captureEnabled: Bool
    public var monitorRunning: Bool
    public var storageHealthy: Bool
    public var clearRequiresConfirmation: Bool
    public var lastActionMessage: String
}

public final class DurnClipboardHistoryWindowController: NSObject, NSSearchFieldDelegate {
    public static let shared = DurnClipboardHistoryWindowController(
        center: DurnClipboardHistoryCenter.shared)

    private static let windowWidth: CGFloat = 760
    private static let windowHeight: CGFloat = 660

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private let center: DurnClipboardHistoryCenter
    private let root = ClipboardFlippedView()
    private let listCard = ClipboardFlippedView()
    private let titleLabel = NSTextField(labelWithString: "剪切板历史")
    private let statsLabel = NSTextField(labelWithString: "")
    private let resultLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private let dayTitleLabel = NSTextField(labelWithString: "")
    private let dayMetaLabel = NSTextField(labelWithString: "")
    private let newerButton = NSButton()
    private let olderButton = NSButton()
    private let captureButton = NSButton()
    private let clearButton = NSButton()
    private let backButton = NSButton()
    private let refreshButton = NSButton()
    private let searchButton = NSButton()
    private let dayJumpButton = NSButton()
    private var rowViews: [NSView] = []
    private var searchWork: DispatchWorkItem?

    public init(center: DurnClipboardHistoryCenter) {
        self.center = center
        super.init()
    }

    // MARK: - 窗口

    private func buildIfNeeded() {
        guard window == nil else { return }
        let width = Self.windowWidth
        let height = Self.windowHeight
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        panel.title = "启椟 Durn · 剪切板历史"
        panel.isReleasedWhenClosed = false
        panel.center()

        root.frame = NSRect(x: 0, y: 0, width: width, height: height)
        root.wantsLayer = true
        root.layer?.backgroundColor = DS.current.window.cgColor

        // ① 头部：标题 + 三个真实动作。
        configureLabel(titleLabel, size: 18, bold: true)
        titleLabel.frame = NSRect(x: 24, y: 16, width: 300, height: 28)
        root.addSubview(titleLabel)

        configureButton(captureButton, title: "", action: #selector(toggleCapture(_:)))
        captureButton.frame = NSRect(x: 468, y: 16, width: 118, height: 28)
        root.addSubview(captureButton)
        configureButton(clearButton, title: "清空", action: #selector(clearAll(_:)))
        clearButton.frame = NSRect(x: 592, y: 16, width: 64, height: 28)
        clearButton.toolTip = "二次确认后删除本机全部剪贴板历史与图片附件，不可撤销"
        root.addSubview(clearButton)
        configureButton(backButton, title: "返回", action: #selector(goBack(_:)))
        backButton.frame = NSRect(x: 662, y: 16, width: 74, height: 28)
        backButton.toolTip = "搜索结果页退回历史列表；历史页关闭本窗口"
        root.addSubview(backButton)

        // ② 统计（Perch 文案公式）+ 搜索框（输入即搜，260ms 防抖）。
        configureLabel(statsLabel, size: 12, color: DS.current.textSecondary)
        statsLabel.toolTip = "列表按内容去重，只展示最近 99 条；更早的记录仍可通过搜索找到"
        statsLabel.frame = NSRect(x: 24, y: 50, width: 712, height: 20)
        root.addSubview(statsLabel)

        searchField.frame = NSRect(x: 24, y: 78, width: 478, height: 28)
        searchField.placeholderString = "搜索剪贴板内容"
        searchField.font = DS.Font.scaled(12)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = false
        root.addSubview(searchField)

        configureButton(searchButton, title: "搜索", action: #selector(runSearchNow(_:)))
        searchButton.frame = NSRect(x: 510, y: 78, width: 64, height: 28)
        root.addSubview(searchButton)

        let hint = NSTextField(labelWithString: "% 与 _ 按字面匹配")
        configureLabel(hint, size: 11, color: DS.current.textTertiary)
        hint.frame = NSRect(x: 582, y: 82, width: 154, height: 20)
        root.addSubview(hint)

        configureLabel(resultLabel, size: 11, color: DS.current.textTertiary)
        resultLabel.frame = NSRect(x: 24, y: 112, width: 712, height: 18)
        root.addSubview(resultLabel)

        // ③ 列表卡片：每屏最多 10 行，全部由 center.visibleRows 真源驱动。
        listCard.frame = NSRect(x: 20, y: 138, width: 720, height: 440)
        listCard.wantsLayer = true
        listCard.layer?.backgroundColor = DS.current.surface.cgColor
        listCard.layer?.borderColor = DS.current.border.cgColor
        listCard.layer?.borderWidth = 1
        listCard.layer?.cornerRadius = DS.Radius.medium
        root.addSubview(listCard)

        // ④ 底部分页栏。
        configureButton(refreshButton, title: "刷新", action: #selector(refreshAll(_:)))
        refreshButton.frame = NSRect(x: 20, y: 590, width: 68, height: 28)
        root.addSubview(refreshButton)
        configureButton(newerButton, title: "较新", action: #selector(goNewer(_:)))
        newerButton.frame = NSRect(x: 96, y: 590, width: 80, height: 28)
        root.addSubview(newerButton)

        let dayRegion = ClipboardFlippedView(frame: NSRect(x: 198, y: 584, width: 364, height: 42))
        configureLabel(dayTitleLabel, size: 13, bold: true, alignment: .center)
        dayTitleLabel.frame = NSRect(x: 0, y: 0, width: 364, height: 20)
        dayRegion.addSubview(dayTitleLabel)
        configureLabel(dayMetaLabel, size: 11, color: DS.current.textSecondary, alignment: .center)
        dayMetaLabel.frame = NSRect(x: 0, y: 21, width: 364, height: 18)
        dayRegion.addSubview(dayMetaLabel)
        // 透明按钮覆盖整个日期区：点击弹出「跳转到有记录的日期」。
        dayJumpButton.title = ""
        dayJumpButton.isBordered = false
        dayJumpButton.bezelStyle = .regularSquare
        dayJumpButton.target = self
        dayJumpButton.action = #selector(showDayJump(_:))
        dayJumpButton.frame = NSRect(x: 0, y: 0, width: 364, height: 42)
        dayJumpButton.toolTip = "按天跳转；只有一天时点这里回到最新一屏"
        dayRegion.addSubview(dayJumpButton)
        root.addSubview(dayRegion)

        configureButton(olderButton, title: "较旧", action: #selector(goOlder(_:)))
        olderButton.frame = NSRect(x: 640, y: 590, width: 100, height: 28)
        root.addSubview(olderButton)

        configureLabel(statusLabel, size: 11, color: DS.current.textTertiary)
        statusLabel.frame = NSRect(x: 24, y: 624, width: 712, height: 20)
        statusLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(statusLabel)

        panel.contentView = root
        window = panel
        center.historyWindow = panel
        center.onChange = { [weak self] in self?.render() }
    }

    public func show() {
        buildIfNeeded()
        // 生产实例接真实同步协调器；诊断注入的隔离 center 不触碰真机 Bonjour / socket。
        if center === DurnClipboardHistoryCenter.shared {
            center.attachSync(DurnSettingsWindowController.shared.sharedSyncCoordinator())
        }
        center.authorizeFromMenuOpen()
        render()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 诊断专用：不改变采集授权，只用注入的隔离 center 渲染。
    public func showForDiagnostics() {
        buildIfNeeded()
        render()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    // MARK: - 控件工厂

    private func configureLabel(_ field: NSTextField, size: CGFloat, bold: Bool = false,
                                color: NSColor? = nil,
                                alignment: NSTextAlignment = .left) {
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.textColor = color ?? DS.current.text
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.isBezeled = false
    }

    private func configureButton(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.font = DS.Font.scaled(12, weight: .medium)
    }

    // MARK: - 渲染

    private func render() {
        buildIfNeeded()
        statsLabel.stringValue = center.statsText
        resultLabel.stringValue = center.mode == .search
            ? center.searchResultCountText
            : "按日期分组 · 每屏 \(DurnClipboardConfig.pageSize) 条 · 最近 \(DurnClipboardConfig.clipboardRecentLimit) 条去重记录"
        dayTitleLabel.stringValue = center.dayTitle
        dayMetaLabel.stringValue = center.dayMetaText
        captureButton.title = center.captureEnabled ? "暂停记录" : "开始记录"
        captureButton.toolTip = center.captureEnabled
            ? "停止 0.5 秒剪贴板轮询，期间不再采集"
            : "开始 0.5 秒剪贴板轮询，RunLoop 使用 .common 模式，采集结果写入本机 SQLite"
        newerButton.isEnabled = center.hasNewer
        olderButton.isEnabled = center.hasOlder
        backButton.title = center.mode == .search ? "返回历史" : "返回"

        let message: String
        if let error = center.storageErrorText {
            message = "存储不可用：\(error)"
        } else if !center.lastActionMessage.isEmpty {
            message = center.lastActionMessage
        } else {
            message = "历史只存本机；「发送」经已配对设备传输且需接收端确认，不上传云端"
        }
        statusLabel.stringValue = message
        renderRows()
    }

    private func renderRows() {
        for view in rowViews { view.removeFromSuperview() }
        rowViews.removeAll()
        let rows = center.visibleRows
        if rows.isEmpty {
            let empty = NSTextField(labelWithString: center.mode == .search
                ? "没有匹配的剪贴板记录" : "暂无剪贴板历史 · 点「开始记录」后复制任意文本即可入库")
            configureLabel(empty, size: 13, color: DS.current.textSecondary, alignment: .center)
            empty.frame = NSRect(x: 12, y: 180, width: 696, height: 24)
            listCard.addSubview(empty)
            rowViews.append(empty)
            return
        }
        for (index, row) in rows.enumerated() {
            let y = CGFloat(8 + index * 42)
            let rowView = ClipboardFlippedView(frame: NSRect(x: 10, y: y, width: 700, height: 40))
            rowView.wantsLayer = true
            rowView.layer?.backgroundColor = (index % 2 == 0
                ? DS.current.surfaceAlt : DS.current.surface).cgColor
            rowView.layer?.cornerRadius = DS.Radius.small

            let content = NSTextField(labelWithString: row.preview)
            configureLabel(content, size: 12)
            content.frame = NSRect(x: 10, y: 2, width: 516, height: 22)
            content.maximumNumberOfLines = 2
            content.lineBreakMode = .byTruncatingTail
            content.cell?.wraps = true
            content.cell?.isScrollable = false
            content.toolTip = String(row.preview.prefix(400))
            rowView.addSubview(content)

            let caption = NSTextField(labelWithString: row.caption)
            configureLabel(caption, size: 10, color: DS.current.textTertiary)
            caption.frame = NSRect(x: 10, y: 25, width: 516, height: 14)
            rowView.addSubview(caption)

            // 行体单击 = 复制（Perch onTapGesture）。透明按钮覆盖正文区，不遮挡右侧动作。
            let overlay = NSButton(frame: NSRect(x: 0, y: 0, width: 532, height: 40))
            overlay.title = ""
            overlay.isBordered = false
            overlay.bezelStyle = .regularSquare
            overlay.target = self
            overlay.action = #selector(copyRow(_:))
            overlay.tag = index
            overlay.toolTip = "单击复制该条记录"
            rowView.addSubview(overlay)

            let copy = NSButton(title: "复制", target: self, action: #selector(copyRow(_:)))
            let commit = NSButton(title: "上屏", target: self, action: #selector(commitRow(_:)))
            let send = NSButton(title: "发送", target: self, action: #selector(sendRow(_:)))
            for (offset, button) in [copy, commit, send].enumerated() {
                button.bezelStyle = .rounded
                button.font = DS.Font.scaled(11, weight: .medium)
                button.tag = index
                button.frame = NSRect(x: CGFloat(540 + offset * 52), y: 7, width: 48, height: 26)
                rowView.addSubview(button)
            }
            copy.toolTip = "复制到剪贴板，自身复制只更新时间戳，不新增历史条目"
            commit.toolTip = "把正文插入当前输入框"
            send.toolTip = "通过已配对的本地设备发送，接收端需确认"

            listCard.addSubview(rowView)
            rowViews.append(rowView)
        }
    }

    // MARK: - 动作

    @objc private func toggleCapture(_ sender: NSButton) {
        center.setCaptureEnabled(!center.captureEnabled)
        render()
        notifyLastAction()
    }

    /// 剪贴板窗口的显式操作结果统一进入全局提示中心。
    private func notifyLastAction() {
        let message = center.lastActionMessage
        guard !message.isEmpty else { return }
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: message),
                                                title: message, source: "clipboard"))
    }

    @objc private func clearAll(_ sender: NSButton) {
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史？"
        alert.informativeText = "将删除本机保存的 \(center.totalCount) 条记录及图片附件。此操作不可撤销。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            _ = self?.center.clearAll()
            self?.render()
            self?.notifyLastAction()
        }
    }

    @objc private func goBack(_ sender: NSButton) {
        if center.mode == .search {
            searchWork?.cancel()
            searchField.stringValue = ""
            center.clearSearch()
            render()
        } else {
            window?.close()
        }
    }

    @objc private func refreshAll(_ sender: NSButton) {
        center.refresh()
        render()
    }

    @objc private func goNewer(_ sender: NSButton) { center.goNewer(); render() }
    @objc private func goOlder(_ sender: NSButton) { center.goOlder(); render() }

    @objc private func runSearchNow(_ sender: Any) {
        searchWork?.cancel()
        center.performSearch(searchField.stringValue)
        render()
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let text = field.stringValue
        searchWork?.cancel()
        guard DurnClipboardSearchQuery.pattern(text) != nil else {
            center.clearSearch()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.center.performSearch(text)
        }
        searchWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + DurnClipboardConfig.searchDebounce, execute: work)
    }

    @objc private func showDayJump(_ sender: NSButton) {
        guard center.pageModel.dayJumps.count > 1 else {
            center.goNewest()
            render()
            return
        }
        let menu = NSMenu(title: "跳转到有记录的日期")
        for jump in center.pageModel.dayJumps {
            let item = NSMenuItem(title: "\(jump.label) · \(jump.count) 条",
                                  action: #selector(jumpDay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = jump.dayKey
            if jump.dayKey == center.currentUnit?.dayKey { item.state = .on }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let newest = NSMenuItem(title: "最新记录", action: #selector(goNewest(_:)), keyEquivalent: "")
        newest.target = self
        menu.addItem(newest)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func jumpDay(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        center.jumpToDay(key)
        render()
    }

    @objc private func goNewest(_ sender: Any) { center.goNewest(); render() }

    @objc private func copyRow(_ sender: NSButton) {
        _ = center.copy(rowAt: sender.tag)
        render()
        notifyLastAction()
    }

    @objc private func commitRow(_ sender: NSButton) {
        _ = center.commitToInput(rowAt: sender.tag)
        render()
        notifyLastAction()
    }

    @objc private func sendRow(_ sender: NSButton) {
        _ = center.sendToPeers(rowAt: sender.tag)
        render()
        // 同步结果（含失败）只留在本窗口状态栏与「设备与同步」页，不弹桌面提示，
        // 避免打断正在进行的输入。render() 已把 center.lastActionMessage 写进状态栏。
    }

    // MARK: - 诊断接口（全部驱动与按钮相同的 center 真源）

    public func stateForDiagnostics() -> DurnClipboardHistoryWindowState {
        let rows = center.visibleRows
        var titles: Set<String> = []
        if let view = window?.contentView { collectButtonTitles(in: view, into: &titles) }
        return DurnClipboardHistoryWindowState(
            mode: center.mode.rawValue,
            page: center.mode == .search ? "search" : "history",
            statsText: center.statsText,
            dayTitle: center.dayTitle,
            dayMetaText: center.dayMetaText,
            searchQuery: center.searchQuery,
            searchCountText: center.searchResultCountText,
            visibleRowCount: rows.count,
            rowPreviews: rows.map { DurnClipboardPreview.make($0.preview, limit: 40) },
            rowCaptions: rows.map(\.caption),
            actionButtons: titles.sorted(),
            hasNewer: center.hasNewer,
            hasOlder: center.hasOlder,
            dayJumpCount: center.pageModel.dayJumps.count,
            dayJumpLabels: center.pageModel.dayJumps.map(\.label),
            totalCount: center.totalCount,
            listedCount: center.listedCount,
            captureEnabled: center.captureEnabled,
            monitorRunning: center.monitorIsRunning,
            storageHealthy: center.storageErrorText == nil,
            clearRequiresConfirmation: clearButton.toolTip?.contains("二次确认") == true
                && clearButton.action == #selector(clearAll(_:)),
            lastActionMessage: center.lastActionMessage
        )
    }

    /// 只统计以本控制器为 target 的按钮：NSSearchField 内部自带的 "search" 按钮
    /// 不是 Durn 提供的动作，混进清单会让「每个按钮都有效」的断言失真。
    private func collectButtonTitles(in view: NSView, into result: inout Set<String>) {
        for subview in view.subviews {
            if let button = subview as? NSButton,
               button.target === self, !button.title.isEmpty {
                result.insert(button.title)
            }
            collectButtonTitles(in: subview, into: &result)
        }
    }

    public func applySearchForDiagnostics(_ query: String) {
        searchField.stringValue = query
        runSearchNow(self)
    }

    public func goOlderForDiagnostics() { goOlder(olderButton) }
    public func goNewerForDiagnostics() { goNewer(newerButton) }
    public func refreshForDiagnostics() { refreshAll(refreshButton) }
    public func clearAllForDiagnostics() -> Int { center.clearAll() }
    public func copyRowForDiagnostics(_ index: Int, using pasteboard: NSPasteboard) -> Bool {
        center.copy(rowAt: index, using: pasteboard)
    }
    public func commitRowForDiagnostics(_ index: Int) -> Bool { center.commitToInput(rowAt: index) }
    public func sendRowForDiagnostics(_ index: Int) -> String { center.sendToPeers(rowAt: index) }
    public func setCaptureForDiagnostics(_ enabled: Bool) { center.setCaptureEnabled(enabled); render() }
}
