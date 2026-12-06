import AppKit
import Foundation
import DurnProtocol
import DurnRuntime
import DurnStorage

// K-033：AI 提示词 / 常用语管理窗口（AppKit 版）。
// 参考图形态：
//   ① 「新增快捷指令」表单：左栏编码 + 名称 + 类型，右栏正文大文本框，底部取消 / 添加。
//   ② 列表：名称 +「内置」标签 + 蓝色 ID + 内容预览 + 编辑 / 删除。
// 数据真源是已有 prompts / phrases 两张 SQLite 表；保存后既有 Provider 立刻召回。
// 所有按钮都有真实动作，没有只写偏好标志位的占位实现。

private final class SnippetFlippedView: NSView {
    override var isFlipped: Bool { true }
}

public struct DurnSnippetWindowState: Codable, Equatable {
    public var page: String
    public var windowTitle: String
    public var statsText: String
    public var searchQuery: String
    public var renderedRowCount: Int
    public var viewportRowCount: Int
    public var builtinCount: Int
    public var userCount: Int
    public var rowTitles: [String]
    public var rowCodes: [String]
    public var rowPreviews: [String]
    public var rowBuiltin: [Bool]
    public var actionButtons: [String]
    public var editorCode: String
    public var editorTitle: String
    public var editorKind: String
    public var editorContent: String
    public var editorHint: String
    public var statusText: String
    public var lastError: String
}

public final class DurnSnippetLibraryWindowController: NSObject, NSSearchFieldDelegate {
    public static let shared = DurnSnippetLibraryWindowController()

    private static let windowWidth: CGFloat = 800
    private static let windowHeight: CGFloat = 640
    private static let rowHeight: CGFloat = 38
    private static let viewportRows = 10

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private var injectedLibrary: DurnSnippetLibrary?
    private var lazyLibrary: DurnSnippetLibrary?
    private var library: DurnSnippetLibrary? { injectedLibrary ?? lazyLibrary }

    private let listPage = SnippetFlippedView()
    private let editorPage = SnippetFlippedView()
    private var currentPage = "list"

    private let titleLabel = NSTextField(labelWithString: "提示词 / 常用语")
    private let statsLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private let listScroll = NSScrollView()
    private var rowViews: [NSView] = []

    private let addButton = NSButton()
    private let restoreButton = NSButton()
    private let refreshButton = NSButton()
    private let closeButton = NSButton()
    private let commitButton = NSButton()

    private let editorTitleLabel = NSTextField(labelWithString: "新增快捷指令")
    private let editorHintLabel = NSTextField(labelWithString: "")
    private let codeField = NSTextField()
    private let nameField = NSTextField()
    private let kindPopup = NSPopUpButton()
    private let contentText = NSTextView()
    private let cancelButton = NSButton()
    private let saveButton = NSButton()

    private var rows: [DurnSnippetItem] = []
    private var editingOriginal: DurnSnippetItem?
    private var searchQuery = ""
    private var selectedRowIndex = 0
    private var statusText = "就绪 · 数据保存在本机 SQLite，改动立即生效，不联网、不上传输入内容"
    private var lastError = ""

    /// 诊断注入隔离库；生产用懒加载的真实 ~/Library/Application Support/Durn 数据库。
    public init(library: DurnSnippetLibrary) {
        self.injectedLibrary = library
        super.init()
    }

    private override init() {
        super.init()
    }

    private func ensureLibrary() -> DurnSnippetLibrary? {
        if let library { return library }
        guard let runtime = DurnRuntime.shared else {
            lastError = "本机数据库不可用，路径 ~/Library/Application Support/Durn/database/durn.sqlite"
            return nil
        }
        let created = DurnSnippetLibrary(runtime: runtime)
        lazyLibrary = created
        return created
    }

    // MARK: - 窗口构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let width = Self.windowWidth
        let height = Self.windowHeight
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        panel.title = "启椟 Durn · 提示词 / 常用语"
        panel.isReleasedWhenClosed = false
        panel.center()

        for page in [listPage, editorPage] {
            page.frame = NSRect(x: 0, y: 0, width: width, height: height)
            page.wantsLayer = true
            page.layer?.backgroundColor = DS.current.window.cgColor
        }
        buildListPage(width: width, height: height)
        buildEditorPage(width: width, height: height)

        panel.contentView = listPage
        window = panel
    }

    private func buildListPage(width: CGFloat, height: CGFloat) {
        configureLabel(titleLabel, size: 18, bold: true)
        titleLabel.frame = NSRect(x: 24, y: 16, width: 320, height: 28)
        listPage.addSubview(titleLabel)

        configureButton(addButton, title: "新增…", action: #selector(openNewEditor(_:)))
        addButton.frame = NSRect(x: 496, y: 16, width: 80, height: 28)
        configureButton(restoreButton, title: "恢复内置", action: #selector(restoreBuiltins(_:)))
        restoreButton.frame = NSRect(x: 582, y: 16, width: 88, height: 28)
        restoreButton.toolTip = "补回被删除的内置条目，不覆盖已修改的自定义记录"
        configureButton(closeButton, title: "关闭", action: #selector(closeWindow(_:)))
        closeButton.frame = NSRect(x: 676, y: 16, width: 100, height: 28)
        for button in [addButton, restoreButton, closeButton] { listPage.addSubview(button) }

        configureLabel(statsLabel, size: 12, color: DS.current.textSecondary)
        statsLabel.frame = NSRect(x: 24, y: 50, width: 752, height: 20)
        listPage.addSubview(statsLabel)

        searchField.frame = NSRect(x: 24, y: 78, width: 560, height: 28)
        searchField.placeholderString = "搜索编码 / 名称 / 正文"
        searchField.font = DS.Font.scaled(12)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        listPage.addSubview(searchField)

        configureLabel(hintLabel, size: 11, color: DS.current.textTertiary)
        hintLabel.stringValue = "内置项来自 durn-base.tsv"
        hintLabel.frame = NSRect(x: 592, y: 82, width: 184, height: 20)
        listPage.addSubview(hintLabel)

        // 表头
        let header = SnippetFlippedView(frame: NSRect(x: 20, y: 116, width: 760, height: 24))
        header.wantsLayer = true
        header.layer?.backgroundColor = DS.current.surfaceAlt.cgColor
        header.layer?.cornerRadius = DS.Radius.small
        for (text, x, w) in [("名称", 14, 180), ("ID / 编码", 200, 130),
                             ("内容预览", 336, 300), ("操作", 644, 100)] as [(String, CGFloat, CGFloat)] {
            let label = NSTextField(labelWithString: text)
            configureLabel(label, size: 11, color: DS.current.textSecondary)
            label.frame = NSRect(x: x, y: 4, width: w, height: 16)
            header.addSubview(label)
        }
        listPage.addSubview(header)

        listScroll.frame = NSRect(x: 20, y: 144, width: 760, height: Self.rowHeight * CGFloat(Self.viewportRows) + 4)
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .lineBorder
        listScroll.wantsLayer = true
        listScroll.layer?.borderColor = DS.current.border.cgColor
        listScroll.layer?.cornerRadius = DS.Radius.small
        listScroll.backgroundColor = DS.current.surface
        listScroll.documentView = SnippetFlippedView()
        listPage.addSubview(listScroll)

        configureButton(refreshButton, title: "刷新", action: #selector(refreshList(_:)))
        refreshButton.frame = NSRect(x: 20, y: 534, width: 76, height: 28)
        configureButton(commitButton, title: "上屏选中", action: #selector(commitSelected(_:)))
        commitButton.frame = NSRect(x: 104, y: 534, width: 100, height: 28)
        commitButton.toolTip = "把列表中第一条记录的正文全文发送到当前输入框，与录音笔 / 剪贴板同一通道"
        listPage.addSubview(refreshButton)
        listPage.addSubview(commitButton)

        let explanation = NSTextField(labelWithString: "输入标题或编码 → 候选窗右侧显示正文全文 → 空格 / 数字 / 双击即把全文插入输入框")
        configureLabel(explanation, size: 11, color: DS.current.textTertiary)
        explanation.frame = NSRect(x: 216, y: 538, width: 564, height: 20)
        listPage.addSubview(explanation)

        configureLabel(statusLabel, size: 11, color: DS.current.textTertiary)
        statusLabel.frame = NSRect(x: 24, y: 576, width: 752, height: 20)
        statusLabel.lineBreakMode = .byTruncatingTail
        listPage.addSubview(statusLabel)
    }

    private func buildEditorPage(width: CGFloat, height: CGFloat) {
        configureLabel(editorTitleLabel, size: 18, bold: true)
        editorTitleLabel.frame = NSRect(x: 24, y: 16, width: 400, height: 28)
        editorPage.addSubview(editorTitleLabel)

        let formWidth: CGFloat = 250
        for (label, y) in [("编码 / ID", 70 as CGFloat), ("名称", 130 as CGFloat), ("类型", 190 as CGFloat)] {
            let caption = NSTextField(labelWithString: label)
            configureLabel(caption, size: 12, color: DS.current.textSecondary)
            caption.frame = NSRect(x: 24, y: y, width: formWidth, height: 18)
            editorPage.addSubview(caption)
        }

        codeField.frame = NSRect(x: 24, y: 92, width: formWidth, height: 28)
        codeField.placeholderString = "如 completion"
        nameField.frame = NSRect(x: 24, y: 152, width: formWidth, height: 28)
        nameField.placeholderString = "如 代码补全"
        for field in [codeField, nameField] {
            field.font = DS.Font.scaled(13)
            field.isEditable = true
            field.isSelectable = true
            field.bezelStyle = .roundedBezel
            editorPage.addSubview(field)
        }

        kindPopup.frame = NSRect(x: 24, y: 212, width: formWidth, height: 28)
        kindPopup.addItems(withTitles: DurnSnippetKind.allCases.map(\.displayName))
        kindPopup.font = DS.Font.scaled(12)
        editorPage.addSubview(kindPopup)

        configureLabel(editorHintLabel, size: 11, color: DS.current.textTertiary)
        editorHintLabel.frame = NSRect(x: 24, y: 252, width: formWidth, height: 56)
        editorHintLabel.lineBreakMode = .byWordWrapping
        editorPage.addSubview(editorHintLabel)

        let bodyCaption = NSTextField(labelWithString: "指令正文 / 常用语全文，选中候选时插入的内容")
        configureLabel(bodyCaption, size: 12, color: DS.current.textSecondary)
        bodyCaption.frame = NSRect(x: 294, y: 70, width: 480, height: 18)
        editorPage.addSubview(bodyCaption)

        let scroll = NSScrollView(frame: NSRect(x: 294, y: 92, width: 480, height: 400))
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.wantsLayer = true
        scroll.layer?.borderColor = DS.current.border.cgColor
        scroll.layer?.cornerRadius = DS.Radius.small
        contentText.frame = NSRect(x: 0, y: 0, width: 464, height: 400)
        contentText.font = DS.Font.scaled(13)
        contentText.isEditable = true
        contentText.isSelectable = true
        contentText.isRichText = false
        contentText.autoresizingMask = [.width]
        scroll.documentView = contentText
        editorPage.addSubview(scroll)

        configureButton(cancelButton, title: "取消", action: #selector(cancelEditor(_:)))
        cancelButton.frame = NSRect(x: 560, y: 522, width: 96, height: 30)
        configureButton(saveButton, title: "添加", action: #selector(saveEditor(_:)))
        saveButton.frame = NSRect(x: 664, y: 522, width: 110, height: 30)
        editorPage.addSubview(cancelButton)
        editorPage.addSubview(saveButton)

        let footer = NSTextField(labelWithString: "保存写入本机 SQLite；保存后输入编码或名称即可在候选窗召回，不需要重启输入法")
        configureLabel(footer, size: 11, color: DS.current.textTertiary)
        footer.frame = NSRect(x: 24, y: 566, width: 752, height: 20)
        editorPage.addSubview(footer)
    }

    // MARK: - 控件工厂

    private func configureLabel(_ field: NSTextField, size: CGFloat, bold: Bool = false,
                                color: NSColor? = nil) {
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.textColor = color ?? DS.current.text
        field.alignment = .left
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

    // MARK: - 显示 / 渲染

    public func show() {
        buildIfNeeded()
        if let library = ensureLibrary() {
            do {
                let seeded = try library.seedBuiltinsIfNeeded()
                if seeded > 0 { statusText = "已载入 \(seeded) 条内置指令，来自 durn-base.tsv" }
            } catch {
                lastError = "内置清单载入失败：\(error)"
            }
        }
        currentPage = "list"
        window?.contentView = listPage
        reloadRows()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 诊断专用：跳过生产单例的懒加载真机目录，只用注入的隔离库。
    public func showForDiagnostics() {
        buildIfNeeded()
        currentPage = "list"
        window?.contentView = listPage
        reloadRows()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    private func reloadRows() {
        guard let library else {
            rows = []
            render()
            return
        }
        do {
            rows = try library.search(searchQuery)
            lastError = ""
        } catch {
            rows = []
            lastError = "读取失败：\(error)"
        }
        if rows.isEmpty { selectedRowIndex = 0 }
        else if selectedRowIndex >= rows.count { selectedRowIndex = rows.count - 1 }
        render()
    }

    private func render() {
        buildIfNeeded()
        let builtinCount = rows.filter(\.builtin).count
        let userCount = rows.count - builtinCount
        statsLabel.stringValue = "内置 \(builtinCount) 条 · 自定义 \(userCount) 条 · 当前显示 \(rows.count) 条"
        searchField.stringValue = searchQuery
        statusLabel.stringValue = lastError.isEmpty ? statusText : lastError
        renderRows()
    }

    private func renderRows() {
        for view in rowViews { view.removeFromSuperview() }
        rowViews.removeAll()

        let documentHeight = max(CGFloat(rows.count) * Self.rowHeight,
                                Self.rowHeight * CGFloat(Self.viewportRows))
        let document = SnippetFlippedView(frame: NSRect(
            x: 0, y: 0, width: 756, height: documentHeight))
        document.wantsLayer = true
        document.layer?.backgroundColor = DS.current.surface.cgColor

        for (index, item) in rows.enumerated() {
            let row = SnippetFlippedView(frame: NSRect(
                x: 0, y: CGFloat(index) * Self.rowHeight, width: 756, height: Self.rowHeight))
            row.wantsLayer = true
            row.layer?.backgroundColor = (index == selectedRowIndex
                ? DS.current.brandSubtle
                : (index % 2 == 0 ? DS.current.surface : DS.current.surfaceAlt)).cgColor

            // 单击行选中：让「上屏选中」真的作用于用户选中的那一条，
            // 而不是永远发第一条。按钮只覆盖到操作列之前，不抢编辑 / 删除点击。
            let selectHit = NSButton(frame: NSRect(x: 0, y: 0, width: 636, height: Self.rowHeight))
            selectHit.title = ""
            selectHit.isBordered = false
            selectHit.bezelStyle = .regularSquare
            selectHit.target = self
            selectHit.action = #selector(selectRow(_:))
            selectHit.tag = index
            selectHit.toolTip = "选中这一条；「上屏选中」会把它的正文全文插入输入框"

            let title = NSTextField(labelWithString: item.title)
            configureLabel(title, size: 12, bold: true)
            title.frame = NSRect(x: 14, y: 10, width: 168, height: 18)
            row.addSubview(title)

            if item.builtin {
                let pill = NSTextField(labelWithString: "内置")
                configureLabel(pill, size: 10, color: DS.current.tealText)
                pill.frame = NSRect(x: 168, y: 10, width: 30, height: 18)
                row.addSubview(pill)
            }

            let code = NSTextField(labelWithString: item.code)
            configureLabel(code, size: 11, color: DS.current.brand)
            code.frame = NSRect(x: 200, y: 10, width: 128, height: 18)
            row.addSubview(code)

            let preview = NSTextField(labelWithString: item.preview)
            configureLabel(preview, size: 11, color: DS.current.textSecondary)
            preview.frame = NSRect(x: 336, y: 10, width: 300, height: 18)
            row.addSubview(preview)

            let edit = NSButton()
            configureButton(edit, title: "编辑", action: #selector(editRow(_:)))
            edit.tag = index
            edit.frame = NSRect(x: 644, y: 6, width: 50, height: 24)
            row.addSubview(edit)

            let remove = NSButton()
            configureButton(remove, title: "删除", action: #selector(deleteRow(_:)))
            remove.tag = index
            remove.contentTintColor = DS.current.warning
            remove.frame = NSRect(x: 698, y: 6, width: 50, height: 24)
            row.addSubview(remove)

            // 放在最上层才能可靠接住点击；透明无边框不遮挡文字，
            // 且宽度只到操作列之前，编辑 / 删除仍然可点。
            row.addSubview(selectHit)

            document.addSubview(row)
            rowViews.append(row)
        }
        listScroll.documentView = document
    }

    // MARK: - 动作（全部真写 SQLite）

    @objc private func openNewEditor(_ sender: Any?) {
        editingOriginal = nil
        editorTitleLabel.stringValue = "新增快捷指令"
        saveButton.title = "添加"
        codeField.stringValue = ""
        nameField.stringValue = ""
        kindPopup.selectItem(at: 0)
        contentText.string = ""
        editorHintLabel.stringValue = "编码只能用字母、数字、点、下划线和连字符；保存后可输入编码或名称召回。"
        currentPage = "editor"
        window?.contentView = editorPage
        lastError = ""
    }

    @objc private func editRow(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let item = rows[sender.tag]
        editingOriginal = item
        editorTitleLabel.stringValue = "编辑 · \(item.title)"
        saveButton.title = "保存"
        codeField.stringValue = item.code
        nameField.stringValue = item.title
        kindPopup.selectItem(at: DurnSnippetKind.allCases.firstIndex(of: item.kind) ?? 0)
        contentText.string = item.content
        editorHintLabel.stringValue = item.builtin
            ? "这是内置条目：保存会「另存为自定义」，不会覆盖 durn-base.tsv 的种子；删除后可用「恢复内置」补回。"
            : "修改编码或类型会替换原记录；正文全文就是选中候选后插入输入框的内容。"
        currentPage = "editor"
        window?.contentView = editorPage
        lastError = ""
    }

    @objc private func selectRow(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        selectedRowIndex = sender.tag
        statusText = "已选中「\(rows[selectedRowIndex].title)」· 点「上屏选中」把正文全文插入输入框"
        lastError = ""
        render()
    }

    @objc private func cancelEditor(_ sender: Any?) {
        currentPage = "list"
        window?.contentView = listPage
        editingOriginal = nil
        lastError = ""
        reloadRows()
    }

    @objc private func saveEditor(_ sender: Any?) {
        guard let library else { lastError = "本机数据库不可用"; return }
        let kind = DurnSnippetKind.allCases[kindPopup.indexOfSelectedItem.clamped(to: DurnSnippetKind.allCases.indices)]
        let draft = DurnSnippetItem(
            rowID: "", code: codeField.stringValue, title: nameField.stringValue,
            content: contentText.string, kind: kind, builtin: false)
        do {
            let saved = try library.save(draft, replacing: editingOriginal)
            notifyRuntimeReload()
            statusText = "已保存「\(saved.title)」· 输入 \(saved.code) 或「\(saved.title)」即可召回"
            lastError = ""
            editingOriginal = nil
            currentPage = "list"
            window?.contentView = listPage
            reloadRows()
            notifyStatus()
        } catch {
            lastError = "保存失败：\(error)"
            editorHintLabel.stringValue = lastError
            render()
            notifyStatus()
        }
    }

    @objc private func deleteRow(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), let library else { return }
        let item = rows[sender.tag]
        do {
            try library.delete(item)
            notifyRuntimeReload()
            statusText = item.builtin
                ? "已删除内置「\(item.title)」；点「恢复内置」可补回"
                : "已删除「\(item.title)」"
            lastError = ""
        } catch {
            lastError = "删除失败：\(error)"
        }
        reloadRows()
        notifyStatus()
    }

    @objc private func restoreBuiltins(_ sender: Any?) {
        guard let library else { return }
        do {
            let added = try library.restoreBuiltins()
            if added > 0 { notifyRuntimeReload() }
            statusText = added > 0 ? "已恢复 \(added) 条内置指令" : "内置清单完整，无需恢复"
            lastError = ""
        } catch {
            lastError = "恢复内置失败：\(error)"
        }
        reloadRows()
        notifyStatus()
    }

    @objc private func refreshList(_ sender: Any?) {
        searchQuery = ""
        lastError = ""
        reloadRows()
    }

    @objc private func closeWindow(_ sender: Any?) {
        window?.orderOut(nil)
    }

    /// 与录音笔 / 剪贴板「上屏」同一条真实通道：发通知给 IMK 控制器插入文本。
    @objc private func commitSelected(_ sender: Any?) {
        guard rows.indices.contains(selectedRowIndex) else {
            lastError = "列表为空，先新增一条再上屏"
            render()
            notifyStatus()
            return
        }
        let selected = rows[selectedRowIndex]
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification,
            object: nil,
            userInfo: [DurnRecorderActions.textKey: selected.content])
        statusText = "已把「\(selected.title)」的正文全文发送到当前输入框"
        lastError = ""
        render()
        notifyStatus()
    }

    private func notifyRuntimeReload() {
        NotificationCenter.default.post(name: DurnMenuActions.reloadDataNotification, object: nil)
    }

    /// 指令库的显式编辑 / 上屏结果进入全局提示；列表刷新本身不弹提示。
    private func notifyStatus() {
        let message = lastError.isEmpty ? statusText : lastError
        guard !message.isEmpty else { return }
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: message),
                                                title: message, source: "snippets"))
    }

    public func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSObject === searchField else { return }
        searchQuery = searchField.stringValue
        reloadRows()
    }

    // MARK: - 诊断接口

    public func stateForDiagnostics() -> DurnSnippetWindowState {
        let builtinCount = rows.filter(\.builtin).count
        var buttons: Set<String> = []
        for page in [listPage, editorPage] { collectButtonTitles(in: page, into: &buttons) }
        return DurnSnippetWindowState(
            page: currentPage,
            windowTitle: editorTitleLabel.stringValue,
            statsText: statsLabel.stringValue,
            searchQuery: searchQuery,
            renderedRowCount: rows.count,
            viewportRowCount: min(rows.count, Self.viewportRows),
            builtinCount: builtinCount,
            userCount: rows.count - builtinCount,
            rowTitles: rows.map(\.title),
            rowCodes: rows.map(\.code),
            rowPreviews: rows.map(\.preview),
            rowBuiltin: rows.map(\.builtin),
            actionButtons: buttons.sorted(),
            editorCode: codeField.stringValue,
            editorTitle: nameField.stringValue,
            editorKind: DurnSnippetKind.allCases[kindPopup.indexOfSelectedItem.clamped(to: DurnSnippetKind.allCases.indices)].rawValue,
            editorContent: contentText.string,
            editorHint: editorHintLabel.stringValue,
            statusText: statusLabel.stringValue,
            lastError: lastError)
    }

    /// 只统计以本控制器为 target 的按钮，避免把 NSSearchField 内部按钮算成 Durn 的动作。
    private func collectButtonTitles(in view: NSView, into result: inout Set<String>) {
        for subview in view.subviews {
            if let button = subview as? NSButton, button.target === self, !button.title.isEmpty {
                result.insert(button.title)
            }
            collectButtonTitles(in: subview, into: &result)
        }
    }

    public func openEditorForDiagnostics(code: String, title: String, content: String,
                                        kind: DurnSnippetKind, originalIndex: Int? = nil) {
        if let originalIndex, rows.indices.contains(originalIndex) {
            editRow(makeTagButton(originalIndex))
        } else {
            openNewEditor(nil)
        }
        codeField.stringValue = code
        nameField.stringValue = title
        contentText.string = content
        kindPopup.selectItem(at: DurnSnippetKind.allCases.firstIndex(of: kind) ?? 0)
    }

    public func saveEditorForDiagnostics() { saveEditor(nil) }
    public func cancelEditorForDiagnostics() { cancelEditor(nil) }
    public func deleteRowForDiagnostics(_ index: Int) { deleteRow(makeTagButton(index)) }
    public func duplicateBuiltinForDiagnostics(_ index: Int) -> String {
        guard rows.indices.contains(index), let library else { return "" }
        do {
            let copied = try library.duplicateAsUser(rows[index])
            notifyRuntimeReload()
            reloadRows()
            return copied.code
        } catch { lastError = "复制失败：\(error)"; return "" }
    }
    public func applySearchForDiagnostics(_ query: String) {
        searchQuery = query
        searchField.stringValue = query
        reloadRows()
    }
    public func restoreBuiltinsForDiagnostics() { restoreBuiltins(nil) }
    public func selectRowForDiagnostics(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        selectedRowIndex = index
        render()
    }

    public func commitSelectedForDiagnostics() -> String {
        commitSelected(nil)
        return rows.indices.contains(selectedRowIndex) ? rows[selectedRowIndex].content : ""
    }
    public func libraryForDiagnostics() -> DurnSnippetLibrary? { library }

    private func makeTagButton(_ tag: Int) -> NSButton {
        let button = NSButton()
        button.tag = tag
        return button
    }
}

private extension Int {
    func clamped(to range: Range<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound - 1)
    }
}
