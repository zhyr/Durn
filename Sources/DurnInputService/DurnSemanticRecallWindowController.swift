import AppKit
import DurnCore
import DurnRuntime
import DurnStorage
import Foundation

/// 本地语义召回窗口（插件 semanticRecall）。
///
/// 数据来自本机 SQLite 的提示词 / 短语 / 词典，检索由 `DurnSemanticRecall`
/// 的 IDF 加权二元组余弦完成：完全离线、不加载模型、不联网。
public final class DurnSemanticRecallWindowController: NSObject,
    NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    public static let shared = DurnSemanticRecallWindowController()

    private var window: NSWindow?
    private var searchField: NSSearchField!
    private var tableView: NSTableView!
    private var statusLabel: NSTextField!
    private var documents: [SemanticDocument] = []
    private var hits: [SemanticHit] = []

    private override init() { super.init() }

    public func show() {
        buildIfNeeded()
        reloadDocuments()
        if let window { DurnWindowPresentation.present(window) }
        DurnEventLog.record("semantic recall shown")
    }

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: 720, height: 520)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "启椟 Durn · 语义召回"
        win.minSize = NSSize(width: 620, height: 420)
        win.isReleasedWhenClosed = false
        win.level = .floating
        let container = DSView(frame: rect)
        container.wantsLayer = true
        container.layer?.backgroundColor = DS.current.window.cgColor
        container.themeStyle = { [weak self] theme in self?.applyTheme(theme) }
        win.contentView = container
        window = win

        let heading = NSTextField(labelWithString: "本地语义召回")
        heading.font = DS.Font.scaled(20, weight: .semibold)
        heading.identifier = DS.Role.text
        heading.frame = NSRect(x: 20, y: 474, width: 680, height: 26)
        container.addSubview(heading)
        let note = NSTextField(labelWithString:
            "IDF 加权中文二元组 + 英文单词余弦相似度；数据只来自本机提示词、短语与词典，不联网。")
        note.font = DS.Font.scaled(11)
        note.textColor = DS.current.textSecondary
        note.identifier = DS.Role.secondary
        note.frame = NSRect(x: 20, y: 446, width: 680, height: 20)
        container.addSubview(note)

        searchField = NSSearchField(frame: NSRect(x: 20, y: 406, width: 680, height: 28))
        searchField.placeholderString = "输入一句话，按语义查找已保存的内容"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(queryChanged)
        container.addSubview(searchField)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 92, width: 680, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        tableView = NSTableView()
        tableView.headerView = NSTableHeaderView()
        for (title, width) in [("标题", 300.0), ("来源", 90.0), ("相似度", 80.0),
                               ("内容", 200.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = width
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.doubleAction = #selector(copySelected)
        tableView.target = self
        scroll.documentView = tableView
        container.addSubview(scroll)

        let copy = NSButton(title: "复制选中内容", target: self, action: #selector(copySelected))
        copy.bezelStyle = .rounded
        copy.frame = NSRect(x: 20, y: 54, width: 130, height: 28)
        container.addSubview(copy)
        let refresh = NSButton(title: "重新载入本机数据", target: self, action: #selector(reloadClicked))
        refresh.bezelStyle = .rounded
        refresh.frame = NSRect(x: 160, y: 54, width: 150, height: 28)
        container.addSubview(refresh)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = DS.Font.scaled(11)
        statusLabel.textColor = DS.current.textSecondary
        statusLabel.identifier = DS.Role.secondary
        statusLabel.frame = NSRect(x: 20, y: 24, width: 680, height: 20)
        container.addSubview(statusLabel)
        container.applyTheme()
    }

    /// 主题变化时重刷窗口底、表格与文本，避免旧主题快照残留。
    private func applyTheme(_ theme: DS.Theme) {
        guard let root = window?.contentView else { return }
        DS.applyTheme(theme, to: root, window: window)
    }

    @objc private func reloadClicked() { reloadDocuments() }

    private func reloadDocuments() {
        var documents: [SemanticDocument] = []
        if let runtime = DurnRuntime.shared {
            if let prompts = try? runtime.promptRepository.all(limit: 2000) {
                documents += prompts.map {
                    SemanticDocument(id: $0.id, title: $0.name,
                                     text: [$0.promptDescription, $0.triggerTerms.joined(separator: " "),
                                            $0.template].joined(separator: "\n"),
                                     source: "提示词")
                }
            }
            if let phrases = try? runtime.phraseRepository.all(limit: 2000) {
                documents += phrases.map {
                    SemanticDocument(id: $0.id, title: $0.title,
                                     text: [$0.content, ($0.triggerCode ?? ""),
                                            $0.tags.joined(separator: " ")].joined(separator: "\n"),
                                     source: "短语")
                }
            }
            if let dictionary = try? runtime.dictionaryRepository.all(limit: 2000) {
                documents += dictionary.map {
                    SemanticDocument(id: $0.id, title: $0.word,
                                     text: [$0.reading, ($0.abbreviation ?? ""),
                                            ($0.category ?? "")].joined(separator: " "),
                                     source: "词典")
                }
            }
        }
        self.documents = documents
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        hits = query.isEmpty ? [] : DurnSemanticRecall.search(query, documents: documents)
        tableView.reloadData()
        statusLabel.stringValue = query.isEmpty
            ? "已载入 \(documents.count) 条本机数据；输入关键词开始检索"
            : "命中 \(hits.count) 条 / 共 \(documents.count) 条"
    }

    @objc private func queryChanged() { reloadDocuments() }

    @objc private func copySelected() {
        let row = tableView.selectedRow
        guard hits.indices.contains(row) else { return }
        let hit = hits[row]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hit.document.text, forType: .string)
        statusLabel.stringValue = "已复制「\(hit.document.title)」"
    }

    public func numberOfRows(in tableView: NSTableView) -> Int { hits.count }

    public func tableView(_ tableView: NSTableView,
                          viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard hits.indices.contains(row), let column = tableColumn else { return nil }
        let hit = hits[row]
        let text: String
        switch column.identifier.rawValue {
        case "标题": text = hit.document.title
        case "来源": text = hit.document.source
        case "相似度": text = String(format: "%.3f", hit.score)
        default:
            text = hit.document.text
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(120).description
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
