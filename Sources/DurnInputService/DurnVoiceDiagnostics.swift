import AppKit
import Foundation
import DurnCore
import DurnProtocol

/// K-030 composer 语音输入自检报告。
/// 与 K-021 的候选窗自检同构：不靠 isVisible，靠真实窗口取图 + 真实 UI 树断言。
public struct DurnVoiceDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var voiceModeActive: Bool
    /// 诊断不启动麦克风，避免占用输入设备 / 触发权限弹窗；如实标注。
    public var recordingStarted: Bool
    public var renderedTranscript: String
    public var expectedTranscript: String
    /// 渲染那一刻会话真源的值：用来区分「会话没写入」和「视图没显示」两类问题。
    public var sessionTextAtRender: String
    public var firstResponderIsTextView: Bool
    public var leftStatus: String
    public var actionButtons: [String]
    public var route: String
    public var systemAvailable: Bool
    public var localAvailable: Bool
    public var localDetail: String
    public var copyWorked: Bool
    public var clearWorked: Bool
    public var algorithm: DurnVoiceAlgorithmReport
    public var healthy: Bool
}

public struct DurnVoiceAlgorithmReport: Codable, Equatable {
    public var sanitizeInput: String
    public var sanitizeOutput: String
    public var sanitizeReasons: [String]
    public var segments: [String]
    public var hasPunctuation: Bool
    public var flushAt15: String
    public var flushAt20: String
}

public enum DurnVoiceDiagnostics {
    /// 真实打开两栏语音面板、注入一段真实文本，验证：
    /// 左状态 / 右结果 / 四个动作 / 10~15~20 字断句标点 / 截图非空白 / 后端状态诚实。
    public static func probe(screenshotPath: String? = nil) -> DurnVoiceDiagnosticsReport {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        session.enter()
        let raw = "今天天气很好我们去公园散步然后顺便买点水果回来"
        let segments = DurnASRPunctuator.segment(raw)
        let expected = segments.joined()
        session.updateEdited(expected)

        let panel = CandidatePanel()
        let appearance = CandidatePanelAppearance.applying(
            DurnSettings.default, outputPageIndex: 0, outputPageCount: 1, total: 0)
        panel.showVoiceInput(session, appearance: appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))

        let rendered = panel.displayedVoiceTranscript ?? ""
        let sessionTextAtRender = session.transcript.currentText
        let firstResponderIsTextView = panel.voiceFirstResponderIsTranscriptView
        let titles = panel.voiceActionTitles
        let status = panel.voiceStatusText ?? ""
        let capture = DurnWindowCapture.capture(
            windowNumber: panel.windowNumber, contentView: panel.contentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }

        // 复制确实写剪贴板（随后恢复用户原内容），清空确实把真源置空。
        let previousPasteboard = NSPasteboard.general.string(forType: .string)
        let copied = session.copyTranscript()
        if let previousPasteboard {
            NSPasteboard.general.clearContents()
            _ = NSPasteboard.general.setString(previousPasteboard, forType: .string)
        }
        session.clearTranscript()
        let cleared = session.transcript.currentText.isEmpty

        let noisy = "今天天气今天天气今天天气很好"
        let cleaned = DurnASRTextSanitizer.sanitize(noisy)
        let algorithm = DurnVoiceAlgorithmReport(
            sanitizeInput: noisy,
            sanitizeOutput: cleaned.text,
            sanitizeReasons: cleaned.reasons,
            segments: segments,
            hasPunctuation: segments.contains { $0.contains("，") || $0.contains("。") },
            flushAt15: DurnASRPhraseFlusher.decide(
                liveCharCount: 15, elapsedMs: 0, vadEnded: false, force: false).reason,
            flushAt20: DurnASRPhraseFlusher.decide(
                liveCharCount: 20, elapsedMs: 0, vadEnded: false, force: false).reason
        )
        let requiredActions = ["编辑", "复制", "发送", "清空", "返回键盘输入"]
        let healthy = capture.windowMapped && capture.isUsable && panel.voiceModeIsActive
            && rendered == expected && !rendered.isEmpty
            && requiredActions.allSatisfy { titles.contains($0) }
            && copied && cleared
            && segments.count >= 2 && algorithm.hasPunctuation
        let report = DurnVoiceDiagnosticsReport(
            page: "voice",
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source,
            screenshotUsable: capture.isUsable,
            voiceModeActive: panel.voiceModeIsActive,
            recordingStarted: false,
            renderedTranscript: rendered,
            expectedTranscript: expected,
            sessionTextAtRender: sessionTextAtRender,
            firstResponderIsTextView: firstResponderIsTextView,
            leftStatus: status,
            actionButtons: titles,
            route: session.resolution.route,
            systemAvailable: session.resolution.system.available,
            localAvailable: session.resolution.local.available,
            localDetail: session.resolution.local.detail,
            copyWorked: copied,
            clearWorked: cleared,
            algorithm: algorithm,
            healthy: healthy
        )
        panel.hidePanel()
        session.exitVoiceMode()
        return report
    }
}
