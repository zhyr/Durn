import AppKit
import Foundation
import DurnCore

/// 听写悬浮条：贴着光标显示「现在在听什么」，本身不是编辑器。
///
/// 交互只有三件事：
///  · 状态点 / 标题 / 计时告诉用户现在在听写还是正在出字；
///  · 中间一行显示还在等确认的文字（同时以 marked text 形式出现在宿主光标处）；
///  · 一行提示 + 一个按钮给出结束方式（⌃⌥V / 回车 / Esc）。
final class DurnVoiceFlippedView: DSView {
    override var isFlipped: Bool { true }
}

/// 听写悬浮条的排版口径（设计 token）：预览超宽时必须露出最新内容。
public enum DurnVoiceHUDMetrics {
    /// 头部截断 = 保留结尾；听写时用户要看的正是刚说出的字。
    public static let detailTruncation: NSLineBreakMode = .byTruncatingHead
}

final class DurnVoiceHUDView: NSObject {
    static let size = NSSize(width: 424, height: 92)

    let root = DurnVoiceFlippedView()

    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    /// 当前按钮是「完成」还是「取消 / 关闭」，决定点击走哪条回调。
    private var actionFinishes = false

    /// 诊断 / 回归用：真实渲染出来的文字与按钮标题。
    var renderedTitle: String { titleLabel.stringValue }
    var renderedDetail: String { detailLabel.stringValue }
    var renderedHint: String { hintLabel.stringValue }
    var renderedActionTitle: String { actionButton.title }
    var renderedTimer: String { timerLabel.stringValue }
    /// 听写预览的截断方向：必须显示「最新说出的字」，不能把尾巴藏掉。
    var detailTruncationModeForDiagnostics: NSLineBreakMode { detailLabel.lineBreakMode }

    private let dot = NSView()
    /// 状态点的语义来源：颜色只能由主题 token 决定，不能写死 systemRed。
    private enum DotKind { case idle, recording, failed }
    private var dotKind: DotKind = .idle
    private let titleLabel = NSTextField(labelWithString: "")
    private let timerLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let waveform = DurnVoiceWaveformView()
    private let actionButton = NSButton(title: "", target: nil, action: nil)

    override init() {
        super.init()
        buildViews()
        root.applyTheme()
    }

    private func buildViews() {
        root.wantsLayer = true
        root.layer?.cornerRadius = DS.Radius.large
        root.layer?.borderWidth = 1
        root.themeStyle = { [weak self] theme in
            guard let self else { return }
            self.root.layer?.backgroundColor = theme.window.cgColor
            self.root.layer?.borderColor = theme.border.cgColor
            self.titleLabel.textColor = theme.text
            self.detailLabel.textColor = theme.textSecondary
            self.hintLabel.textColor = theme.textTertiary
            self.timerLabel.textColor = theme.textSecondary
            self.applyDot(theme)
        }

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.frame = NSRect(x: 14, y: 16, width: 8, height: 8)
        root.addSubview(dot)

        titleLabel.font = DS.Font.scaled(13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 30, y: 10, width: 280, height: 18)
        root.addSubview(titleLabel)

        timerLabel.font = DS.Font.scaled(11, weight: .medium)
        timerLabel.alignment = .right
        timerLabel.frame = NSRect(x: 320, y: 11, width: 88, height: 16)
        root.addSubview(timerLabel)

        detailLabel.font = DS.Font.scaled(12.5)
        // 听写时用户关心的是刚说出的最后几个字：超宽必须从**头部**截断（…最新内容），
        // 尾巴截断会让新内容被藏起来，看起来像「越说越不动」。
        detailLabel.lineBreakMode = DurnVoiceHUDMetrics.detailTruncation
        detailLabel.maximumNumberOfLines = 2
        detailLabel.frame = NSRect(x: 14, y: 32, width: 396, height: 32)
        root.addSubview(detailLabel)

        waveform.frame = NSRect(x: 14, y: 70, width: 56, height: 14)
        root.addSubview(waveform)

        hintLabel.font = DS.Font.scaled(10.5)
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.frame = NSRect(x: 78, y: 68, width: 232, height: 16)
        root.addSubview(hintLabel)

        actionButton.bezelStyle = .rounded
        actionButton.font = DS.Font.scaled(11)
        actionButton.target = self
        actionButton.action = #selector(actionTapped)
        actionButton.frame = NSRect(x: 318, y: 62, width: 92, height: 24)
        actionButton.setAccessibilityHelp("结束听写并把文字插入光标处")
        root.addSubview(actionButton)
    }

    func update(_ state: DurnVoiceHUDState) {
        titleLabel.stringValue = state.title
        detailLabel.stringValue = state.detail
        hintLabel.stringValue = state.hint
        timerLabel.stringValue = state.showsWaveform ? Self.format(state.elapsed) : ""
        waveform.level = state.level
        waveform.isRecording = state.phase == .listening
        waveform.isHidden = !state.showsWaveform
        // 错误 / 等待授权用警告色提醒，正常听写用录音色表示正在录音。
        switch state.phase {
        case .listening:
            dotKind = .recording
        case .failed:
            dotKind = .failed
        default:
            dotKind = .idle
        }
        applyDot(DS.current)
        actionButton.title = state.actionTitle
        actionButton.isEnabled = true
        actionButton.setAccessibilityLabel(state.actionTitle)
        actionFinishes = state.canFinish
        if state.showsWaveform {
            waveform.refresh()
            detailLabel.frame = NSRect(x: 14, y: 32, width: 396, height: 32)
        } else {
            // 没有波形时提示行左移，避免中间空一块。
            hintLabel.frame = NSRect(x: 14, y: 68, width: 296, height: 16)
        }
        root.applyTheme()
    }

    /// 状态点颜色只从主题读取：录音 / 错误 / 空闲三种语义各有 token，
    /// 主题切换时由 root.themeStyle 重新调用，不会留下旧主题的 CGColor 快照。
    private func applyDot(_ theme: DS.Theme) {
        let color: NSColor
        switch dotKind {
        case .recording: color = theme.recording
        case .failed: color = theme.warning
        case .idle: color = theme.textTertiary
        }
        dot.layer?.backgroundColor = color.cgColor
    }

    static func format(_ interval: TimeInterval) -> String {        let total = max(0, Int(interval))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    @objc private func actionTapped() {
        if actionFinishes { onFinish?() } else { onCancel?() }
    }
}

/// 真实 RMS 电平驱动的波形：不是随机动画，level 来自 AVAudioEngine 每一帧。
final class DurnVoiceWaveformView: DSView {
    var level: Float = 0
    var isRecording = false

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bars = 9
        let barWidth: CGFloat = 3
        let gap: CGFloat = 3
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
