import AppKit
import Foundation
import DurnCore
import DurnProtocol

/// 听写自检报告：真实打开悬浮条、断言它渲染出的文案与按钮，再单独校验失败文案。
/// 与候选窗自检同构：不靠 isVisible，靠真实窗口取图 + 真实 UI 树断言。
public struct DurnVoiceDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    /// 悬浮条是否真的在窗口里。
    public var hudActive: Bool
    public var hudTitle: String
    public var hudDetail: String
    public var hudHint: String
    public var hudActionTitle: String
    public var hudTimer: String
    /// 诊断不启动麦克风，避免占用输入设备 / 触发权限弹窗；如实标注。
    public var recordingStarted: Bool
    public var failureTitle: String
    public var failureDetail: String
    public var insertedTitle: String
    public var cancelledTitle: String
    /// 文案里不能出现开发者术语。
    public var plainLanguage: Bool
    public var forbiddenTermsFound: [String]
    public var route: String
    public var systemAvailable: Bool
    public var localAvailable: Bool
    public var localDetail: String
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
    /// 真实画出听写悬浮条，验证：状态 / 实时文字 / 结束方式 / 截图非空白 / 文案是使用者的说法。
    public static func probe(screenshotPath: String? = nil) -> DurnVoiceDiagnosticsReport {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()

        let sample = "今天天气很好，我们下午去公园散步"
        let state = DurnVoiceHUDState(
            phase: .listening,
            title: DurnVoiceCopy.listeningTitle,
            detail: sample,
            hint: DurnVoiceCopy.listeningHint,
            actionTitle: DurnVoiceCopy.stopAction,
            elapsed: 7,
            level: 0.42,
            showsWaveform: true,
            canFinish: true)

        let panel = CandidatePanel()
        let appearance = CandidatePanelAppearance.applying(
            DurnSettings.default, outputPageIndex: 0, outputPageCount: 1, total: 0)
        panel.showDictationHUD(state, appearance: appearance, caretRect: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))

        let capture = DurnWindowCapture.capture(
            windowNumber: panel.windowNumber, contentView: panel.contentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }

        let failure = DurnVoiceFailure(title: DurnVoiceCopy.microphoneDeniedTitle,
                                       detail: DurnVoiceCopy.microphoneDeniedDetail,
                                       remedy: .openMicrophoneSettings)
        let algorithm = algorithmReport()
        var forbidden: [String] = []
        let copy = DurnVoiceCopy.allUserFacing + [failure.title, failure.detail]
        for term in DurnVoiceCopy.forbiddenTerms where copy.contains(where: { $0.contains(term) }) {
            forbidden.append(term)
        }

        let title = panel.voiceHUDTitle ?? ""
        let detail = panel.voiceHUDDetail ?? ""
        let hint = panel.voiceHUDHint ?? ""
        let action = panel.voiceHUDActionTitle ?? ""
        let healthy = capture.windowMapped && capture.isUsable
            && panel.isDictationHUDActive
            && title == DurnVoiceCopy.listeningTitle
            && detail == sample
            && hint.contains("⌃⌥V")
            && action == DurnVoiceCopy.stopAction
            && forbidden.isEmpty
            && algorithm.segments.count >= 2 && algorithm.hasPunctuation

        let report = DurnVoiceDiagnosticsReport(
            page: "voice",
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source,
            screenshotUsable: capture.isUsable,
            hudActive: panel.isDictationHUDActive,
            hudTitle: title,
            hudDetail: detail,
            hudHint: hint,
            hudActionTitle: action,
            hudTimer: panel.voiceHUDTimer ?? "",
            recordingStarted: false,
            failureTitle: failure.title,
            failureDetail: failure.detail,
            insertedTitle: DurnVoiceCopy.insertedTitle(12),
            cancelledTitle: DurnVoiceCopy.cancelledTitle,
            plainLanguage: forbidden.isEmpty,
            forbiddenTermsFound: forbidden,
            route: session.resolution.route,
            systemAvailable: session.resolution.system.available,
            localAvailable: session.resolution.local.available,
            localDetail: session.resolution.local.detail,
            algorithm: algorithm,
            healthy: healthy)
        panel.hideDictationHUD()
        panel.hidePanel()
        session.exitVoiceMode()
        return report
    }

    private static func algorithmReport() -> DurnVoiceAlgorithmReport {
        let raw = "今天天气很好我们去公园散步然后顺便买点水果回来"
        let segments = DurnASRPunctuator.segment(raw)
        let noisy = "今天天气今天天气今天天气很好"
        let cleaned = DurnASRTextSanitizer.sanitize(noisy)
        return DurnVoiceAlgorithmReport(
            sanitizeInput: noisy,
            sanitizeOutput: cleaned.text,
            sanitizeReasons: cleaned.reasons,
            segments: segments,
            hasPunctuation: segments.contains { $0.contains("，") || $0.contains("。") },
            flushAt15: DurnASRPhraseFlusher.decide(
                liveCharCount: 15, elapsedMs: 0, vadEnded: false, force: false).reason,
            flushAt20: DurnASRPhraseFlusher.decide(
                liveCharCount: 20, elapsedMs: 0, vadEnded: false, force: false).reason)
    }
}
