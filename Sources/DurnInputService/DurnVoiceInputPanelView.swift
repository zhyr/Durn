import AppKit
import Foundation
import DurnCore

/// 语音输入模式下 composer 的内容视图（K-030）。
///
/// 布局对齐用户参考图：左窄卡 = 语音输入状态 + 实时转译（标注 3），
/// 右大卡 = 此次打开语音输入以来所有语音输入的转译结果（标注 4）。
/// 两栏都在同一个 NSPanel 的 container 里，仍然复用固定居中 / 拖拽位置 / 主题机制。
final class DurnVoiceFlippedView: DSView {
    override var isFlipped: Bool { true }
}

final class DurnVoiceInputPanelView: NSObject, NSTextViewDelegate {
    let root = DurnVoiceFlippedView()

    var onToggleRecording: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSend: (() -> Void)?
    var onClear: (() -> Void)?
    var onExit: (() -> Void)?
    var onEdited: ((String) -> Void)?
    var onRequestAuthorization: (() -> Void)?
    var onInstallLocal: (() -> Void)?

    private let statusPill = DSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let liveLabel = NSTextField(wrappingLabelWithString: "")
    private let liveHint = NSTextField(labelWithString: "实时转译")
    private let waveform = DurnVoiceWaveformView()
    private let micButton = NSButton(title: "", target: nil, action: nil)
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let resultHeader = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    let transcriptView = NSTextView()
    private let copyButton = NSButton(title: "复制", target: nil, action: nil)
    private let sendButton = NSButton(title: "发送", target: nil, action: nil)
    private let clearButton = NSButton(title: "清空", target: nil, action: nil)
    private let editButton = NSButton(title: "编辑", target: nil, action: nil)
    private let exitButton = NSButton(title: "返回键盘输入", target: nil, action: nil)
    private let authButton = NSButton(title: "申请权限…", target: nil, action: nil)
    private let installButton = NSButton(title: "安装本地兜底", target: nil, action: nil)
    private let engineLabel = NSTextField(labelWithString: "")

    private var clearArmed = false
    private var lastRenderedText = ""
    /// 程序化回填 transcriptView.string 会触发 textDidChange，必须把它和「用户真的编辑」分开，
    /// 否则一次刷新就会把会话真源反向清空（诊断首次运行时右栏为空的根因）。
    private var isProgrammaticUpdate = false
    /// 只有用户主动点「编辑」才保护光标内容；不能靠 firstResponder 判断——
    /// 语音面板 canBecomeKey=true 时系统会自动把 NSTextView 设成 firstResponder。
    private var isEditingByUser = false

    /// 诊断用：左栏真实渲染出来的状态文字。
    var statusText: String { statusLabel.stringValue }

    override init() {
        super.init()
        buildViews()
        wireActions()
        root.applyTheme()
    }

    // MARK: - 构建

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DS.Font.scaled(size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private func buildViews() {
        let theme = DS.current
        root.wantsLayer = true
        root.layer?.cornerRadius = DS.Radius.small
        root.layer?.borderWidth = 1
        root.themeStyle = { [weak self] t in
            guard let self = self else { return }
            self.root.layer?.backgroundColor = t.window.cgColor
            self.root.layer?.borderColor = t.border.cgColor
            self.statusPill.layer?.backgroundColor = t.brandSubtle.cgColor
            self.statusLabel.textColor = t.text
            self.liveLabel.textColor = t.text
            self.liveHint.textColor = t.textTertiary
            self.timerLabel.textColor = t.textSecondary
            self.resultHeader.textColor = t.textSecondary
            self.engineLabel.textColor = t.textTertiary
            self.transcriptView.textColor = t.text
            self.transcriptView.backgroundColor = t.window
            self.scroll.layer?.borderColor = t.border.cgColor
        }

        // 左卡（标注 3）
        let left = DurnVoiceFlippedView()
        left.wantsLayer = true
        left.layer?.cornerRadius = DS.Radius.small
        left.layer?.borderWidth = 1
        left.themeStyle = { [weak left] t in
            left?.layer?.backgroundColor = t.surface.cgColor
            left?.layer?.borderColor = t.border.cgColor
        }
        root.addSubview(left)
        left.frame = NSRect(x: 12, y: 12, width: 250, height: 272)

        statusPill.wantsLayer = true
        statusPill.layer?.cornerRadius = 12
        statusPill.addSubview(statusLabel)
        left.addSubview(statusPill)

        let leftTitle = label("语音输入状态 · 实时转译", size: 11, weight: .semibold,
                             color: theme.textSecondary)
        leftTitle.frame = NSRect(x: 14, y: 12, width: 222, height: 18)
        left.addSubview(leftTitle)

        statusPill.frame = NSRect(x: 12, y: 38, width: 226, height: 28)
        statusLabel.font = DS.Font.scaled(11)
        statusLabel.frame = NSRect(x: 10, y: 5, width: 206, height: 18)
        statusLabel.lineBreakMode = .byTruncatingTail

        liveHint.frame = NSRect(x: 14, y: 76, width: 100, height: 16)
        liveHint.font = DS.Font.scaled(10)
        left.addSubview(liveHint)

        liveLabel.frame = NSRect(x: 14, y: 94, width: 222, height: 68)
        liveLabel.font = DS.Font.scaled(15, weight: .medium)
        liveLabel.lineBreakMode = .byWordWrapping
        liveLabel.maximumNumberOfLines = 3
        left.addSubview(liveLabel)

        waveform.frame = NSRect(x: 14, y: 166, width: 150, height: 22)
        left.addSubview(waveform)

        timerLabel.font = DS.Font.scaled(11, weight: .medium)
        timerLabel.frame = NSRect(x: 176, y: 168, width: 60, height: 18)
        timerLabel.alignment = .right
        left.addSubview(timerLabel)

        micButton.bezelStyle = .circular
        micButton.isBordered = false
        micButton.wantsLayer = true
        micButton.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "麦克风")
        micButton.contentTintColor = .white
        micButton.layer?.backgroundColor = NSColor.systemRed.cgColor
        micButton.layer?.cornerRadius = 22
        micButton.frame = NSRect(x: 96, y: 198, width: 44, height: 44)
        micButton.toolTip = "开始 / 停止语音输入"
        left.addSubview(micButton)

        authButton.bezelStyle = .rounded
        authButton.font = DS.Font.scaled(10)
        authButton.frame = NSRect(x: 14, y: 248, width: 104, height: 20)
        left.addSubview(authButton)

        installButton.bezelStyle = .rounded
        installButton.font = DS.Font.scaled(10)
        installButton.frame = NSRect(x: 124, y: 248, width: 112, height: 20)
        left.addSubview(installButton)

        // 右卡（标注 4）
        let right = DurnVoiceFlippedView()
        right.wantsLayer = true
        right.layer?.cornerRadius = DS.Radius.small
        right.layer?.borderWidth = 1
        right.themeStyle = { [weak right] t in
            right?.layer?.backgroundColor = t.surface.cgColor
            right?.layer?.borderColor = t.border.cgColor
        }
        root.addSubview(right)
        right.frame = NSRect(x: 274, y: 12, width: 474, height: 272)

        resultHeader.font = DS.Font.scaled(11, weight: .semibold)
        resultHeader.frame = NSRect(x: 14, y: 12, width: 446, height: 18)
        right.addSubview(resultHeader)

        engineLabel.font = DS.Font.scaled(10)
        engineLabel.frame = NSRect(x: 14, y: 32, width: 446, height: 16)
        right.addSubview(engineLabel)

        scroll.frame = NSRect(x: 12, y: 52, width: 450, height: 156)
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = DS.Radius.small
        transcriptView.frame = NSRect(x: 0, y: 0, width: 450, height: 156)
        transcriptView.isEditable = false
        transcriptView.isRichText = false
        transcriptView.font = DS.Font.scaled(13)
        transcriptView.delegate = self
        transcriptView.allowsUndo = true
        transcriptView.textContainerInset = NSSize(width: 6, height: 6)
        scroll.documentView = transcriptView
        right.addSubview(scroll)

        let actions: [(NSButton, CGFloat)] = [
            (editButton, 12), (copyButton, 108), (sendButton, 204), (clearButton, 300),
        ]
        for (button, x) in actions {
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(11)
            button.frame = NSRect(x: x, y: 216, width: 88, height: 24)
            right.addSubview(button)
        }
        exitButton.bezelStyle = .rounded
        exitButton.font = DS.Font.scaled(10)
        exitButton.frame = NSRect(x: 12, y: 246, width: 120, height: 20)
        right.addSubview(exitButton)

        left.applyTheme()
        right.applyTheme()
        statusPill.applyTheme()
    }

    private func wireActions() {
        micButton.target = self
        micButton.action = #selector(micTapped)
        copyButton.target = self; copyButton.action = #selector(copyTapped)
        sendButton.target = self; sendButton.action = #selector(sendTapped)
        clearButton.target = self; clearButton.action = #selector(clearTapped)
        editButton.target = self; editButton.action = #selector(editTapped)
        exitButton.target = self; exitButton.action = #selector(exitTapped)
        authButton.target = self; authButton.action = #selector(authTapped)
        installButton.target = self; installButton.action = #selector(installTapped)
    }

    // MARK: - 状态刷新（只更新文本，不重建视图）

    func update(_ session: DurnVoiceInputSession) {
        statusLabel.stringValue = session.statusLine
        liveLabel.stringValue = session.liveText.isEmpty
            ? (session.isRecording ? "正在听…" : "点下方麦克风开始")
            : session.liveText
        timerLabel.stringValue = Self.format(session.elapsed)
        waveform.level = session.level
        waveform.isRecording = session.isRecording
        waveform.refresh()
        micButton.image = NSImage(
            systemSymbolName: session.isRecording ? "stop.fill" : "mic.fill",
            accessibilityDescription: session.isRecording ? "停止" : "开始")
        micButton.layer?.backgroundColor = NSColor.systemRed.cgColor

        let text = session.transcript.currentText
        // 用户正在编辑时不能用自动转写覆盖光标下的内容。
        if text != lastRenderedText, !isEditingByUser {
            isProgrammaticUpdate = true
            transcriptView.string = text
            isProgrammaticUpdate = false
            lastRenderedText = text
        }
        resultHeader.stringValue = "本次转译结果 · 可编辑 / 复制 / 发送 / 清空 · 共 \(session.transcript.sentences) 句"
        engineLabel.stringValue = "\(session.resolution.backend.displayName) · \(session.resolution.reason)"

        copyButton.isEnabled = !text.isEmpty
        sendButton.isEnabled = !text.isEmpty
        clearButton.isEnabled = !text.isEmpty
        editButton.title = transcriptView.isEditable ? "完成编辑" : "编辑"
        authButton.isHidden = session.resolution.system.available
        installButton.isHidden = session.resolution.local.available
        if !clearArmed { clearButton.title = "清空" }
        root.applyTheme()
    }

    func textDidChange(_ notification: Notification) {
        guard !isProgrammaticUpdate else { return }
        lastRenderedText = transcriptView.string
        onEdited?(transcriptView.string)
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - 动作

    @objc private func micTapped() { onToggleRecording?() }
    @objc private func copyTapped() { onCopy?() }
    @objc private func sendTapped() {
        if transcriptView.isEditable {
            transcriptView.isEditable = false
            isEditingByUser = false
            editButton.title = "编辑"
            onEdited?(transcriptView.string)
        }
        // 先把 key 让回去，再走 IMKTextInput.insertText 上屏到宿主输入框。
        root.window?.resignKey()
        onSend?()
    }
    @objc private func exitTapped() { onExit?() }
    @objc private func authTapped() { onRequestAuthorization?() }

    @objc private func editTapped() {
        transcriptView.isEditable.toggle()
        isEditingByUser = transcriptView.isEditable
        if transcriptView.isEditable {
            // 普通候选窗是 non-activating；只有用户明确点「编辑」时才让语音面板成为 key，
            // 否则 NSTextView 拿不到 firstResponder，键盘改不了转译结果。
            root.window?.makeKey()
            root.window?.makeFirstResponder(transcriptView)
            editButton.title = "完成编辑"
        } else {
            onEdited?(transcriptView.string)
            editButton.title = "编辑"
        }
    }

    @objc private func clearTapped() {
        if !clearArmed {
            clearArmed = true
            clearButton.title = "确认清空？"
            return
        }
        clearArmed = false
        clearButton.title = "清空"
        isProgrammaticUpdate = true
        transcriptView.string = ""
        isProgrammaticUpdate = false
        lastRenderedText = ""
        onClear?()
    }

    @objc private func installTapped() { onInstallLocal?() }
}

/// 真实 RMS 电平驱动的波形：不是随机动画，level 来自 AVAudioEngine 每一帧。
final class DurnVoiceWaveformView: DSView {
    var level: Float = 0
    var isRecording = false

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bars = 18
        let barWidth: CGFloat = 3
        let gap: CGFloat = 5
        let centerY = bounds.midY
        let color = isRecording ? DS.current.brand : DS.current.textTertiary
        color.setFill()
        for index in 0..<bars {
            let seed = abs(sin(Float(index) * 1.7 + Float(level) * 9))
            let amplitude = CGFloat(max(0.08, min(1, (0.15 + level * 2.2) * (0.45 + seed * 0.55))))
            let height = max(3, bounds.height * amplitude)
            let rect = NSRect(
                x: CGFloat(index) * (barWidth + gap),
                y: centerY - height / 2,
                width: barWidth, height: height)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    func refresh() { needsDisplay = true }
}
