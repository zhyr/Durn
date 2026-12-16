import AppKit
import DurnCore
import Foundation

/// 已交付的 AI 插件窗口：文本改写（aiAssistant）与 Prompt 执行（promptExecution）共用。
///
/// 两个模式都走 `DurnAIService.chat` 的真实 HTTP 路径：
/// · 未配置服务时明确报错，不会用模板假装模型结果；
/// · Prompt 执行前必须二次确认，避免「上屏 Prompt」被误解为「执行 Prompt」；
/// · 输出只在本机展示，用户显式复制后才离开窗口。
public enum DurnAIWorkbenchMode: String {
    case rewrite
    case execute

    public var title: String {
        switch self {
        case .rewrite: return "AI 助手与文本改写"
        case .execute: return "Prompt 执行 / Agent 调用"
        }
    }

    public var subtitle: String {
        switch self {
        case .rewrite:
            return "读取当前选中的文字，用已配置的模型改写 / 总结 / 扩写；结果先展示，复制后才离开本机。"
        case .execute:
            return "输入一条提示词并执行；每次执行前都会确认发送内容。上屏 Prompt 不等于执行 Prompt。"
        }
    }
}

private final class AIWorkbenchPageView: DSView {}

public final class DurnAIWorkbenchWindowController: NSObject {
    public static let shared = DurnAIWorkbenchWindowController()

    private let width: CGFloat = 760
    private let height: CGFloat = 620
    private var window: NSWindow?
    private var page: AIWorkbenchPageView?
    private var mode: DurnAIWorkbenchMode = .rewrite

    private var titleLabel: NSTextField!
    private var subtitleLabel: NSTextField!
    private var sourceView: NSTextView!
    private var outputView: NSTextView!
    private var statusLabel: NSTextField!
    private var rewriteButtons: [NSButton] = []
    private var executeButton: NSButton!
    private var configButton: NSButton!
    private var isRunning = false

    private override init() {
        super.init()
    }

    // MARK: - 入口

    public func show(mode: DurnAIWorkbenchMode) {
        buildIfNeeded()
        self.mode = mode
        applyMode()
        if let window { DurnWindowPresentation.present(window) }
        DurnEventLog.record("ai workbench shown mode=\(mode.rawValue)")
    }

    // MARK: - 构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.minSize = NSSize(width: 640, height: 520)
        win.isReleasedWhenClosed = false
        win.level = .floating
        let container = AIWorkbenchPageView(frame: rect)
        container.wantsLayer = true
        container.layer?.backgroundColor = DS.current.window.cgColor
        container.themeStyle = { [weak self] theme in self?.applyTheme(theme) }
        win.contentView = container
        page = container
        window = win

        titleLabel = label("", size: 20, bold: true,
                           frame: NSRect(x: 20, y: 578, width: 720, height: 26))
        subtitleLabel = label("", size: 11, frame: NSRect(x: 20, y: 542, width: 720, height: 30))
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 2

        _ = label("输入文本（可点「读取选中文本」从当前前台应用取）", size: 12, bold: true,
                  frame: NSRect(x: 20, y: 512, width: 720, height: 18))
        sourceView = textView(frame: NSRect(x: 20, y: 330, width: 720, height: 176), editable: true)
        _ = label("结果（真实模型返回；未配置模型时不会伪造）", size: 12, bold: true,
                  frame: NSRect(x: 20, y: 302, width: 720, height: 18))
        outputView = textView(frame: NSRect(x: 20, y: 132, width: 720, height: 164), editable: false)

        let readSelection = button("读取选中文本", action: #selector(readSelectionClicked))
        readSelection.frame = NSRect(x: 20, y: 96, width: 120, height: 28)
        for (title, selector) in [
            ("改写", #selector(rewriteClicked)),
            ("总结", #selector(summarizeClicked)),
            ("扩写", #selector(expandClicked))
        ] {
            let item = button(title, action: selector)
            item.frame = NSRect(x: 150 + CGFloat(rewriteButtons.count) * 78, y: 96,
                                width: 70, height: 28)
            rewriteButtons.append(item)
        }
        executeButton = button("执行 Prompt…", action: #selector(executeClicked))
        executeButton.frame = NSRect(x: 150, y: 96, width: 130, height: 28)
        configButton = button("AI API 配置…", action: #selector(openConfig))
        configButton.frame = NSRect(x: 290, y: 96, width: 120, height: 28)
        let copy = button("复制结果", action: #selector(copyResult))
        copy.frame = NSRect(x: 620, y: 96, width: 120, height: 28)
        statusLabel = label("", size: 11, frame: NSRect(x: 20, y: 60, width: 720, height: 32))
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        container.applyTheme()
    }

    /// 主题变化时重刷窗口底、文本与输入区，避免旧主题快照残留。
    private func applyTheme(_ theme: DS.Theme) {
        guard let page else { return }
        DS.applyTheme(theme, to: page, window: window)
    }

    private func applyMode() {
        window?.title = "启椟 Durn · \(mode.title)"
        titleLabel.stringValue = mode.title
        subtitleLabel.stringValue = mode.subtitle
        rewriteButtons.forEach { $0.isHidden = mode != .rewrite }
        executeButton.isHidden = mode != .execute
        configButton.isHidden = false
        if sourceView.string.isEmpty {
            sourceView.string = mode == .execute ? "请把要执行的提示词写在这里。" : ""
        }
        setStatus("服务：\(DurnAIConfigStore.load().endpoints.chatURLString)")
    }

    // MARK: - 动作

    @objc private func readSelectionClicked() {
        let selected = DurnHostContextProvider.selectedText()
        guard !selected.isEmpty else {
            setStatus("没有读到选中文本：请先在目标应用里选中文字（需辅助功能授权）")
            return
        }
        sourceView.string = selected
        setStatus("已读取 \(selected.count) 个字符的选中文本")
    }

    @objc private func rewriteClicked() { run(instruction: "在不改变事实的前提下改写下面这段文字，使表达更清晰、通顺。只输出改写结果。") }
    @objc private func summarizeClicked() { run(instruction: "用中文总结下面这段文字的关键信息，保留数字与专有名词。只输出总结。") }
    @objc private func expandClicked() { run(instruction: "在不编造事实的前提下扩写下面这段文字，补充必要的过渡与细节。只输出扩写结果。") }

    @objc private func executeClicked() {
        let prompt = sourceView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            setStatus("提示词为空：请先输入要执行的内容")
            return
        }
        let alert = NSAlert()
        alert.messageText = "确认执行这条提示词？"
        alert.informativeText = "将把以下内容发送到当前配置的模型：\n\n\(prompt.prefix(400))"
        alert.addButton(withTitle: "确认执行")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            setStatus("已取消执行，没有发送任何内容")
            return
        }
        send(messages: [
            ["role": "system", "content": "你是一个按提示词执行任务的助手。直接输出可用的结果，不要复述提示词。"],
            ["role": "user", "content": prompt]
        ])
    }

    private func run(instruction: String) {
        let text = sourceView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            setStatus("没有可处理的文字：请先输入或读取选中文本")
            return
        }
        send(messages: [
            ["role": "system", "content": "你是严谨的中文写作助手。\(instruction)"],
            ["role": "user", "content": text]
        ])
    }

    private func send(messages: [[String: String]]) {
        guard !isRunning else { return }
        isRunning = true
        setStatus("正在请求模型…")
        let config = DurnAIConfigStore.load()
        Task { @MainActor [weak self] in
            let result = await DurnAIService.chat(messages: messages, config: config)
            guard let self else { return }
            self.isRunning = false
            if result.ok {
                self.outputView.string = result.answer
                self.setStatus("模型返回 · \(result.elapsedMilliseconds) ms · \(result.endpoint)")
            } else {
                self.outputView.string = ""
                self.setStatus("调用失败：\(result.detail)")
            }
        }
    }

    @objc private func copyResult() {
        let text = outputView.string
        guard !text.isEmpty else {
            setStatus("没有可复制的结果")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        setStatus("已复制 \(text.count) 个字符到剪贴板")
    }

    @objc private func openConfig() {
        DurnAIConfigWindowController.shared.show()
    }

    // MARK: - 视图工具

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
        DurnEventLog.record("ai workbench status: \(text.prefix(120))")
    }

    private func label(_ text: String, size: CGFloat, bold: Bool = false,
                       frame: NSRect) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DS.Font.scaled(size, weight: bold ? .semibold : .regular)
        // 标题与正文必须分层：此前所有标签都用次要色，20pt 标题和 11pt 说明同色，
        // 用户无法一眼判断窗口主标题。
        field.textColor = bold ? DS.current.text : DS.current.textSecondary
        field.identifier = bold ? DS.Role.text : DS.Role.secondary
        field.frame = frame
        field.lineBreakMode = .byTruncatingTail
        page?.addSubview(field)
        return field
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.bezelStyle = .rounded
        control.font = DS.Font.scaled(12)
        page?.addSubview(control)
        return control
    }

    private func textView(frame: NSRect, editable: Bool) -> NSTextView {
        let scroll = NSScrollView(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.autoresizingMask = [.width, .height]
        let view = NSTextView(frame: NSRect(origin: .zero, size: frame.size))
        view.isEditable = editable
        view.isSelectable = true
        view.font = DS.Font.scaled(13)
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.autoresizingMask = [.width]
        scroll.documentView = view
        page?.addSubview(scroll)
        return view
    }
}
