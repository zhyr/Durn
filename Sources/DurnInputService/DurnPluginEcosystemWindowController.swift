import AppKit
import DurnPlugins
import DurnRuntime
import DurnStorage
import Foundation

/// 第三方插件与 Agent Connector 窗口（pluginEcosystem）。
///
/// 只加载声明式插件包：`~/Library/Application Support/Durn/plugins/<id>/plugin.json`。
/// · 提示词包：可一键写入本机提示词库（PromptRepository），随后立即参与召回；
/// · Connector：可发真实 HTTP 请求验证连通性；
/// · 不执行任意代码，未识别的类型 / 权限直接拒绝安装。
public final class DurnPluginEcosystemWindowController: NSObject,
    NSTableViewDataSource, NSTableViewDelegate {
    public static let shared = DurnPluginEcosystemWindowController()

    private var window: NSWindow?
    private var tableView: NSTableView!
    private var statusLabel: NSTextField!
    private var manifests: [DurnThirdPartyManifest] = []
    private var permissionNote: NSTextField!

    private override init() { super.init() }

    public func show() {
        buildIfNeeded()
        reload()
        if let window { DurnWindowPresentation.present(window) }
        DurnEventLog.record("third-party plugin window shown")
    }

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: 820, height: 560)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "启椟 Durn · 第三方插件与 Agent Connector"
        win.minSize = NSSize(width: 700, height: 460)
        win.isReleasedWhenClosed = false
        win.level = .floating
        let container = DSView(frame: rect)
        container.wantsLayer = true
        container.layer?.backgroundColor = DS.current.window.cgColor
        container.themeStyle = { [weak self] theme in self?.applyTheme(theme) }
        win.contentView = container
        window = win

        let heading = NSTextField(labelWithString: "第三方插件与 Agent Connector")
        heading.font = DS.Font.scaled(20, weight: .semibold)
        heading.identifier = DS.Role.text
        heading.frame = NSRect(x: 20, y: 514, width: 780, height: 26)
        container.addSubview(heading)
        let note = NSTextField(labelWithString:
            "只支持声明式插件包（提示词包 / HTTP Connector）；不会执行插件里的任意代码。")
        note.font = DS.Font.scaled(11)
        note.textColor = DS.current.textSecondary
        note.identifier = DS.Role.secondary
        note.frame = NSRect(x: 20, y: 486, width: 780, height: 20)
        container.addSubview(note)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 150, width: 780, height: 320))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        tableView = NSTableView()
        tableView.headerView = NSTableHeaderView()
        for (title, width) in [("名称", 200.0), ("ID", 170.0), ("版本", 70.0),
                               ("类型", 100.0), ("权限", 90.0), ("摘要", 220.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = width
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        scroll.documentView = tableView
        container.addSubview(scroll)

        permissionNote = NSTextField(labelWithString: "")
        permissionNote.font = DS.Font.scaled(11)
        permissionNote.textColor = DS.current.textSecondary
        permissionNote.identifier = DS.Role.secondary
        permissionNote.frame = NSRect(x: 20, y: 118, width: 780, height: 20)
        container.addSubview(permissionNote)

        var x: CGFloat = 20
        for (title, selector) in [
            ("打开插件目录", #selector(openDirectory)),
            ("从文件夹安装…", #selector(installClicked)),
            ("导入提示词", #selector(importPrompts)),
            ("测试 Connector", #selector(probeConnector)),
            ("刷新", #selector(refreshClicked))
        ] {
            let button = NSButton(title: title, target: self, action: selector)
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(12)
            let width: CGFloat = title.count > 5 ? 130 : 110
            button.frame = NSRect(x: x, y: 76, width: width, height: 28)
            container.addSubview(button)
            x += width + 10
        }

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = DS.Font.scaled(11)
        statusLabel.textColor = DS.current.textSecondary
        statusLabel.identifier = DS.Role.secondary
        statusLabel.frame = NSRect(x: 20, y: 30, width: 780, height: 32)
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        container.addSubview(statusLabel)
        container.applyTheme()
    }

    /// 主题变化时重刷窗口底、表头/表格与文本，避免旧主题快照残留。
    private func applyTheme(_ theme: DS.Theme) {
        guard let root = window?.contentView else { return }
        DS.applyTheme(theme, to: root, window: window)
    }

    @objc private func refreshClicked() { reload() }

    private func reload() {
        manifests = DurnThirdPartyPluginStore.installed()
        tableView.reloadData()
        statusLabel.stringValue = manifests.isEmpty
            ? "尚未安装第三方插件；点「从文件夹安装…」选择包含 plugin.json 的目录"
            : "已加载 \(manifests.count) 个插件包 · 目录：\(DurnThirdPartyPluginStore.directory().path)"
        updatePermissionNote()
    }

    private var selectedManifest: DurnThirdPartyManifest? {
        let row = tableView.selectedRow
        return manifests.indices.contains(row) ? manifests[row] : nil
    }

    @objc private func openDirectory() {
        let directory = DurnThirdPartyPluginStore.directory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    @objc private func installClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择包含 plugin.json 的插件包目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let manifest = try DurnThirdPartyPluginStore.install(from: url)
            reload()
            statusLabel.stringValue = "已安装「\(manifest.name)」\(manifest.version)"
        } catch {
            statusLabel.stringValue = "安装失败：\(error.localizedDescription)"
        }
    }

    @objc private func importPrompts() {
        guard let manifest = selectedManifest else {
            statusLabel.stringValue = "请先在列表里选中一个提示词包"
            return
        }
        guard manifest.kind == .promptPack else {
            statusLabel.stringValue = "「\(manifest.name)」不是提示词包，不能导入提示词"
            return
        }
        guard let runtime = DurnRuntime.shared else {
            statusLabel.stringValue = "无法打开本机数据库"
            return
        }
        var imported = 0
        for prompt in manifest.prompts {
            let entry = PromptEntry(
                id: "third.\(manifest.id).\(prompt.name)",
                name: prompt.name,
                promptDescription: manifest.summary,
                triggerTerms: prompt.triggerTerms,
                template: prompt.template)
            if (try? runtime.promptRepository.upsert(entry)) != nil { imported += 1 }
        }
        statusLabel.stringValue = "已把 \(imported) 条提示词写入本机提示词库（\(manifest.name)）"
        DurnEventLog.record("third-party prompt pack imported count=\(imported)")
    }

    @objc private func probeConnector() {
        guard let manifest = selectedManifest else {
            statusLabel.stringValue = "请先在列表里选中一个 Connector"
            return
        }
        guard manifest.kind == .connector else {
            statusLabel.stringValue = "「\(manifest.name)」不是 Connector"
            return
        }
        statusLabel.stringValue = "正在请求 \(manifest.endpoint ?? "") …"
        Task { @MainActor [weak self] in
            let (ok, detail) = await DurnThirdPartyPluginStore.probeConnector(manifest)
            self?.statusLabel.stringValue = "\(ok ? "连接成功" : "连接失败")：\(detail)"
        }
    }

    private func updatePermissionNote() {
        guard let manifest = selectedManifest else {
            permissionNote.stringValue = ""
            return
        }
        permissionNote.stringValue = "声明权限：\(manifest.permission) · "
            + (manifest.kind == .connector
               ? "\(manifest.method ?? "GET") \(manifest.endpoint ?? "")"
               : "\(manifest.prompts.count) 条提示词")
    }

    // MARK: - Table

    public func numberOfRows(in tableView: NSTableView) -> Int { manifests.count }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updatePermissionNote()
    }

    public func tableView(_ tableView: NSTableView,
                          viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard manifests.indices.contains(row), let column = tableColumn else { return nil }
        let manifest = manifests[row]
        let text: String
        switch column.identifier.rawValue {
        case "名称": text = manifest.name
        case "ID": text = manifest.id
        case "版本": text = manifest.version
        case "类型": text = manifest.kind.displayName
        case "权限": text = manifest.permission
        default: text = manifest.summary
        }
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self)
            as? NSTableCellView ?? {
                let view = NSTableCellView()
                view.identifier = identifier
                let field = NSTextField(labelWithString: "")
                field.font = DS.Font.scaled(12)
                field.lineBreakMode = .byTruncatingTail
                field.frame = NSRect(x: 2, y: 0, width: column.width - 4, height: 18)
                view.addSubview(field)
                view.textField = field
                return view
            }()
        cell.textField?.stringValue = text
        return cell
    }
}
