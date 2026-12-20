import AppKit
import Foundation
import DurnCore
import DurnPlugins
import DurnProtocol

// MARK: - K-038 编程优化窗口：所有控件都接真实动作，无占位项

private final class AssistFlippedView: NSView {
    override var isFlipped: Bool { true }
}

public struct DurnTextAssistWindowState: Codable, Equatable {
    public var pluginEnabled: Bool
    public var hostSummary: String
    public var hostDetection: String
    public var axTrusted: Bool
    public var sceneTitles: [String]
    public var datasetRows: Int
    public var commandRows: Int
    public var siteRows: Int
    public var domainRows: Int
    public var sourceCounts: [String: Int]
    public var trialInput: String
    public var trialCandidates: [String]
    public var trialCandidateSources: [String]
    public var personalizationSummary: String
    public var actionButtons: [String]
    public var statusText: String
    public var windowMapped: Bool
}

public final class DurnTextAssistWindowController: NSObject, NSTextFieldDelegate,
                                                   NSSearchFieldDelegate,
                                                   NSTableViewDataSource, NSTableViewDelegate {
    public static let shared = DurnTextAssistWindowController()

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private var root: AssistFlippedView?
    private var pluginSwitch: NSButton?
    private var hostLabel: NSTextField?
    private var scenePopup: NSPopUpButton?
    private var datasetSearch: NSSearchField?
    private var datasetTable: NSTableView?
    private var trialField: NSTextField?
    private var candidateTable: NSTableView?
    private var personalizationLabel: NSTextField?
    private var statusLabel: NSTextField?
    private var actionButtons: [NSButton] = []

    private let registry: DurnPluginRegistry = {
        let r = DurnPluginRegistry()
        r.runtimeState = DurnSyncPluginRuntimeState()
        return r
    }()
    private var catalog = DurnTextAssistCatalog.load()
    private var datasetRows: [(kind: String, title: String, detail: String, meta: String)] = []
    private var candidates: [Candidate] = []
    private var candidateManager: CandidateManager?
    private var isProgrammaticUpdate = false

    private enum Layout {
        static let width: CGFloat = 980
        static let height: CGFloat = 660
    }

    // MARK: - Build

    public func show() {
        buildIfNeeded()
        refreshAll()
        guard let window else { return }
        DurnWindowPresentation.present(window)
    }

    /// 诊断入口：把试输入填进真实输入框并走真召回，不伪造候选列表。
    public func showForDiagnostics(trial: String) {
        DurnHostContextProvider.install()
        buildIfNeeded()
        refreshAll()
        isProgrammaticUpdate = true
        trialField?.stringValue = trial
        isProgrammaticUpdate = false
        runTrial()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: Layout.width, height: Layout.height)
        let panel = NSWindow(contentRect: rect,
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
        panel.title = "启椟 Durn · 编程优化"
        panel.minSize = NSSize(width: 820, height: 560)
        panel.isReleasedWhenClosed = false
        panel.center()
        let container = AssistFlippedView(frame: rect)
        panel.contentView = container
        self.window = panel
        self.root = container

        // 顶部：唯一插件开关 + 真实宿主上下文状态
        let title = label("在中英文输入状态下补全 CLI / Git / 运维指令、网址与邮箱；选中候选即整条上屏。",
                          size: 13, bold: true, frame: NSRect(x: 20, y: 14, width: 940, height: 22))
        container.addSubview(title)

        let toggle = NSButton(checkboxWithTitle: "启用「编程优化」插件",
                              target: self, action: #selector(pluginToggled(_:)))
        toggle.frame = NSRect(x: 20, y: 42, width: 430, height: 24)
        toggle.font = DS.Font.scaled(12)
        container.addSubview(toggle)
        pluginSwitch = toggle

        hostLabel = label("", size: 11, frame: NSRect(x: 465, y: 42, width: 410, height: 26))
        hostLabel?.textColor = DS.current.textSecondary
        container.addSubview(hostLabel!)

        let refresh = button("刷新宿主环境", #selector(refreshHost(_:)),
                             frame: NSRect(x: 880, y: 40, width: 82, height: 28))
        container.addSubview(refresh)
        actionButtons.append(refresh)

        // 左：数据集（场景筛选 + 搜索 + 表格）
        container.addSubview(label("指令 / 网址 / 邮箱数据集", size: 12, bold: true,
                                   frame: NSRect(x: 20, y: 78, width: 300, height: 20)))
        let popup = NSPopUpButton(frame: NSRect(x: 20, y: 104, width: 200, height: 26))
        popup.addItems(withTitles: ["全部场景"] + catalog.scenes)
        popup.target = self
        popup.action = #selector(sceneChanged(_:))
        container.addSubview(popup)
        scenePopup = popup

        let search = NSSearchField(frame: NSRect(x: 228, y: 104, width: 292, height: 26))
        search.placeholderString = "搜索命令 / 站点 / 域名"
        search.delegate = self
        container.addSubview(search)
        datasetSearch = search

        let dTable = makeTable(frame: NSRect(x: 20, y: 138, width: 500, height: 430),
                               widths: [56, 120, 240, 80])
        container.addSubview(dTable.0)
        datasetTable = dTable.1

        // 右：真试输入 + 真候选
        container.addSubview(label("试输入", size: 12, bold: true,
                                   frame: NSRect(x: 540, y: 78, width: 420, height: 20)))
        let trial = NSTextField(frame: NSRect(x: 540, y: 104, width: 420, height: 26))
        trial.placeholderString = "git / gst / rye@ / rye@g / www. / github"
        trial.delegate = self
        container.addSubview(trial)
        trialField = trial

        let cTable = makeTable(frame: NSRect(x: 540, y: 138, width: 420, height: 360),
                               widths: [50, 110, 190, 66])
        container.addSubview(cTable.0)
        candidateTable = cTable.1

        let actions: [(String, Selector, CGFloat)] = [
            ("复制选中", #selector(copySelected(_:)), 540),
            ("上屏选中", #selector(insertSelected(_:)), 645),
            ("记为已用", #selector(recordSelected(_:)), 750),
            ("试跑候选", #selector(runTrialClicked(_:)), 855)
        ]
        for (name, sel, x) in actions {
            let b = button(name, sel, frame: NSRect(x: x, y: 506, width: 100, height: 28))
            container.addSubview(b)
            actionButtons.append(b)
        }

        personalizationLabel = label("", size: 11,
                                     frame: NSRect(x: 540, y: 542, width: 420, height: 42))
        personalizationLabel?.textColor = DS.current.textSecondary
        container.addSubview(personalizationLabel!)

        let clear = button("清空个性化特征", #selector(clearPersonalization(_:)),
                           frame: NSRect(x: 540, y: 588, width: 150, height: 28))
        container.addSubview(clear)
        actionButtons.append(clear)

        statusLabel = label("提示：默认关闭。启用后输入 git / gst / rye@ / www. 即可看到补全候选；选中后整条上屏，上屏过的邮箱域名会自动优先。",
                            size: 11, frame: NSRect(x: 20, y: 578, width: 500, height: 60))
        statusLabel?.textColor = DS.current.textSecondary
        container.addSubview(statusLabel!)

        let close = button("关闭", #selector(closeWindow(_:)),
                           frame: NSRect(x: 880, y: 616, width: 80, height: 28))
        container.addSubview(close)
        actionButtons.append(close)

        candidateManager = CandidateManager(providers: [
            DurnCommandCompletionProvider(catalog: catalog),
            DurnURLCompletionProvider(catalog: catalog),
            DurnEmailCompletionProvider(catalog: catalog)
        ])
    }

    private func label(_ text: String, size: CGFloat, bold: Bool = false,
                       frame: NSRect) -> NSTextField {
        let field = NSTextField(frame: frame)
        field.stringValue = text
        field.isBezeled = false
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.lineBreakMode = .byWordWrapping
        return field
    }

    private func button(_ title: String, _ action: Selector, frame: NSRect) -> NSButton {
        let b = NSButton(frame: frame)
        b.title = title
        b.bezelStyle = .rounded
        b.target = self
        b.action = action
        b.font = DS.Font.scaled(11)
        return b
    }

    private func makeTable(frame: NSRect, widths: [CGFloat]) -> (NSScrollView, NSTableView) {
        let table = NSTableView(frame: .zero)
        let titles = ["类型", "名称", "内容 / 说明", "来源 / 场景"]
        for (index, title) in titles.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = widths.indices.contains(index) ? widths[index] : 80
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView(frame: frame)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return (scroll, table)
    }

    // MARK: - Actions

    private func refreshAll() {
        catalog = DurnTextAssistCatalog.load()
        candidateManager = CandidateManager(providers: [
            DurnCommandCompletionProvider(catalog: catalog),
            DurnURLCompletionProvider(catalog: catalog),
            DurnEmailCompletionProvider(catalog: catalog)
        ])
        isProgrammaticUpdate = true
        pluginSwitch?.state = registry.isEnabled("programmingAssist") ? .on : .off
        isProgrammaticUpdate = false
        refreshHost(nil)
        rebuildDatasetRows()
        refreshPersonalization()
        runTrial()
    }

    @objc private func pluginToggled(_ sender: NSButton) {
        guard !isProgrammaticUpdate else { return }
        registry.setEnabled("programmingAssist", sender.state == .on)
        setStatus(sender.state == .on
                  ? "已启用：插件 Provider 进入候选池，@ / . / 命令空格将保留在组合串中"
                  : "已关闭：三个 Provider 立即退出召回，输入语义恢复原状")
        refreshPersonalization()
    }

    @objc private func refreshHost(_ sender: Any?) {
        let host = DurnHostContextProvider.current()
        DurnTextAssistEnvironment.hostContextProvider = { host }
        let detail = host.bundleIdentifier.isEmpty ? "未取到前台应用" : host.bundleIdentifier
        hostLabel?.stringValue = "前台：\(host.applicationName.isEmpty ? "未知" : host.applicationName) · \(detail)\n"
            + "地址栏：\(host.isAddressBar ? "AX 已确认" : "未确认") · 探测：\(host.detection) · AX 授权：\(host.axTrusted ? "已授予" : "未授予")"
        if sender != nil {
            setStatus("宿主环境已刷新：\(host.detection)")
            runTrial()
        }
    }

    @objc private func sceneChanged(_ sender: Any?) { rebuildDatasetRows() }

    @objc private func runTrialClicked(_ sender: Any?) { runTrial() }

    @objc private func copySelected(_ sender: Any?) {
        guard let text = selectedCandidateText() else {
            setStatus("没有选中候选：请先在右侧候选表里点一行"); return
        }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text, forType: .string)
        setStatus(ok ? "已复制完整文本到剪贴板：\(text)" : "复制失败：剪贴板不可用")
    }

    @objc private func insertSelected(_ sender: Any?) {
        guard let text = selectedCandidateText() else {
            setStatus("没有选中候选：请先在右侧候选表里点一行"); return
        }
        // 与录音笔 / 提示词库共用生产上屏通道：IMK 控制器收到后 insertText 到当前输入框。
        NotificationCenter.default.post(name: DurnRecorderActions.sendTextNotification,
                                        object: nil, userInfo: [DurnRecorderActions.textKey: text])
        setStatus("已发送完整文本到当前输入框：\(text)")
    }

    @objc private func recordSelected(_ sender: Any?) {
        guard let text = selectedCandidateText() else {
            setStatus("没有选中候选：请先在右侧候选表里点一行"); return
        }
        let before = DurnInputPersonalizationStore.load()
        let after = DurnInputPersonalizationStore.record(text)
        guard after != before else {
            setStatus("该文本不是可学习的邮箱 / 网址 / 命令特征，未写入：\(text)"); return
        }
        setStatus("已记住该特征，下一次输入同名前缀会优先提取：\(text)")
        refreshPersonalization()
        runTrial()
    }

    @objc private func clearPersonalization(_ sender: Any?) {
        DurnInputPersonalizationStore.clear()
        setStatus("本机个性化特征已清空，0600 文件已删除")
        refreshPersonalization()
        runTrial()
    }

    @objc private func closeWindow(_ sender: Any?) { window?.orderOut(nil) }

    private func selectedCandidateText() -> String? {
        guard let table = candidateTable else { return nil }
        let row = table.selectedRow
        guard row >= 0, row < candidates.count else { return nil }
        return candidates[row].commitText
    }

    private func rebuildDatasetRows() {
        let scene = scenePopup?.titleOfSelectedItem ?? "全部场景"
        let query = (datasetSearch?.stringValue ?? "").lowercased()
        var rows: [(String, String, String, String)] = []
        for entry in catalog.commands where scene == "全部场景" || entry.scene == scene {
            rows.append(("指令", entry.title, entry.command, "\(entry.source) / \(entry.scene)"))
        }
        for entry in catalog.sites where scene == "全部场景" || entry.scene == scene {
            rows.append(("网址", entry.title, entry.url, "url / \(entry.scene)"))
        }
        for entry in catalog.domains where scene == "全部场景" || entry.scene == scene {
            rows.append(("邮箱", entry.title, entry.domain, "email / \(entry.scene)"))
        }
        if !query.isEmpty {
            rows = rows.filter { $0.1.lowercased().contains(query) || $0.2.lowercased().contains(query)
                || $0.3.lowercased().contains(query) }
        }
        datasetRows = rows
        datasetTable?.reloadData()
    }

    private func refreshPersonalization() {
        let p = DurnInputPersonalizationStore.load()
        let domains = p.emailDomains.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(4).map { "\($0.key)×\($0.value)" }.joined(separator: "、")
        personalizationLabel?.stringValue =
            "已学特征：邮箱域名 \(p.emailDomains.count) · 完整邮箱 \(p.emails.count) · "
            + "命令 \(p.commands.count) · 网址 \(p.urls.count)\n"
            + "优先域名：\(domains.isEmpty ? "暂无，上屏一次邮箱即自动记住" : domains)"
    }

    /// 真召回：不经过任何「演示用」静态列表，候选全部来自三个生产 Provider。
    private func runTrial() {
        let input = trialField?.stringValue ?? ""
        guard !input.isEmpty else { candidates = []; candidateTable?.reloadData(); return }
        let request = MatchRequest(sessionID: "text_assist_trial", input: input, mode: .chinese)
        candidates = candidateManager?.query(request, limit: 9).candidates ?? []
        candidateTable?.reloadData()
    }

    private func setStatus(_ text: String) {
        statusLabel?.stringValue = text
        // 文本辅助是 AI 与用户交互的入口之一，结果统一进入全局提示中心。
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: text),
                                                title: text, source: "text-assist"))
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidChange(_ obj: Notification) {
        guard !isProgrammaticUpdate else { return }
        if (obj.object as? NSTextField) === trialField { runTrial() }
        else if (obj.object as? NSTextField) === datasetSearch { rebuildDatasetRows() }
    }

    // MARK: - NSTableViewDataSource / Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === datasetTable ? datasetRows.count : candidates.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = tableColumn?.identifier.rawValue ?? ""
        let cell = NSTextField(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? 100, height: 22))
        cell.isBezeled = false
        cell.isEditable = false
        cell.drawsBackground = false
        cell.font = DS.Font.scaled(11)
        cell.lineBreakMode = .byTruncatingTail
        if tableView === datasetTable {
            guard row < datasetRows.count else { return cell }
            let item = datasetRows[row]
            cell.stringValue = [("类型", item.0), ("名称", item.1),
                                ("内容 / 说明", item.2), ("来源 / 场景", item.3)]
                .first { $0.0 == identifier }?.1 ?? ""
        } else {
            guard row < candidates.count else { return cell }
            let candidate = candidates[row]
            let kind = candidate.metadata.source.replacingOccurrences(of: "durn.textassist.", with: "")
            cell.stringValue = [("类型", kind), ("名称", candidate.metadata.title ?? ""),
                                ("内容 / 说明", candidate.commitText),
                                ("来源 / 场景", String(format: "%.2f · %@", candidate.match.score,
                                                     candidate.match.strategy.rawValue))]
                .first { $0.0 == identifier }?.1 ?? ""
        }
        return cell
    }

    // MARK: - Diagnostics

    public var diagnosticsWindow: NSWindow? { window }

    /// 强制整棵视图树完成一次绘制后再取证，避免拿到半张窗口。
    public func prepareCaptureForDiagnostics() {
        guard let window, let view = window.contentView else { return }
        view.needsDisplay = true
        view.displayIfNeeded()
        window.displayIfNeeded()
    }

    public func stateForDiagnostics() -> DurnTextAssistWindowState {
        buildIfNeeded()
        let host = DurnTextAssistEnvironment.hostContext
        let p = DurnInputPersonalizationStore.load()
        return DurnTextAssistWindowState(
            pluginEnabled: registry.isEnabled("programmingAssist"),
            hostSummary: host.bundleIdentifier,
            hostDetection: host.detection,
            axTrusted: host.axTrusted,
            sceneTitles: scenePopup?.itemTitles ?? [],
            datasetRows: datasetRows.count,
            commandRows: catalog.commands.count,
            siteRows: catalog.sites.count,
            domainRows: catalog.domains.count,
            sourceCounts: catalog.sourceCounts(),
            trialInput: trialField?.stringValue ?? "",
            trialCandidates: candidates.map(\.commitText),
            trialCandidateSources: candidates.map(\.metadata.source),
            personalizationSummary: "domains=\(p.emailDomains.count) emails=\(p.emails.count) commands=\(p.commands.count)",
            actionButtons: actionButtons.map(\.title),
            statusText: statusLabel?.stringValue ?? "",
            windowMapped: window?.isVisible == true && (window?.frame.width ?? 0) > 100
        )
    }
}
