import AppKit
import AVFoundation
import Foundation
import Speech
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

// MARK: - 真实麦克风 / 识别端到端探针

/// 真机听写证据：真实麦克风 + 真实识别 + 真实 helper，不注入任何假后端。
///
/// 用途：在没有图形宿主可自动输入时，仍能证明「采集到音频 → 出字 → 一次会话一份全文」，
/// 同时把 TCC 状态、执行位置、音频帧数与停止耗时一并落进报告，避免口头结论。
public struct DurnVoiceLiveReport: Codable, Equatable {
    public var route: String
    /// "helper" | "in-process" | "starting"：这次实际在哪执行。
    public var recordingPath: String
    public var requestedSeconds: Double
    public var recordMilliseconds: Int
    public var stopMilliseconds: Int
    public var transcript: String
    public var insertedCharacters: Int
    public var asrStatus: String
    public var failureTitle: String
    public var failureDetail: String
    public var audioFileName: String
    public var audioPath: String
    public var audioBytes: Int64
    public var audioFrames: Int64
    public var audioSeconds: Double
    public var historyCount: Int
    public var microphoneStatus: String
    public var speechStatus: String
    public var onDeviceModelAvailable: Bool
    /// 真实采到音频且真的出了字，才算通过。
    public var ok: Bool
}

public enum DurnVoiceLiveProbe {
    /// 跑一次真实的「开始 → 说话 → 结束」，把整条链路的证据写进报告。
    ///
    /// - Parameter phrase: 非空时用系统 `say` 朗读这句话做声学回环；nil 时靠现场环境声。
    @MainActor
    public static func run(store: DurnRecorderStore,
                           seconds: TimeInterval,
                           phrase: String?,
                           voice: String = "Tingting") async -> DurnVoiceLiveReport {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        try? store.ensureDirectory()
        // 没有授权就不启动麦克风，也不弹系统授权框：报告里如实写缺什么。
        // 自动化验证必须用 Durn 这个责任进程的身份运行，CLI 代跑不算真实证据。
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        guard micStatus == .authorized, speechStatus == .authorized else {
            return DurnVoiceLiveReport(
                route: DurnASRRouter.resolve().route, recordingPath: "none",
                requestedSeconds: seconds, recordMilliseconds: 0, stopMilliseconds: 0,
                transcript: "", insertedCharacters: 0, asrStatus: "unauthorized",
                failureTitle: "麦克风或语音识别未授权", failureDetail:
                    "microphone=\(describe(micStatus)) speech=\(describe(speechStatus))",
                audioFileName: "", audioPath: "", audioBytes: 0, audioFrames: 0,
                audioSeconds: 0, historyCount: 0,
                microphoneStatus: describe(micStatus),
                speechStatus: describe(speechStatus),
                onDeviceModelAvailable: {
                    if #available(macOS 13.0, *) {
                        return SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?
                            .supportsOnDeviceRecognition == true
                    }
                    return false
                }(),
                ok: false)
        }
        session.recorderStore = store
        session.stopTimeout = 8
        session.enter()
        let recordStarted = Date()
        session.startRecording()
        let route = session.resolution.route
        DurnEventLog.record(
            "voice live probe recording start route=\(route) "
            + "isRecording=\(session.isRecording) asrStatus=\(session.asrStatus)")

        var sayProcess: Process?
        if let phrase, !phrase.isEmpty {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, phrase]
            sayProcess = process
            // 朗读失败不伪造音频：报告里音频帧数会如实为 0。
            try? process.run()
        }

        // 用 await sleep 让主 run loop 正常跑：识别回调与 helper 的流式事件都要它，
        // 同步 RunLoop 轮询会让 MainActor 任务在 AppKit 进程里得不到调度。
        try? await Task.sleep(nanoseconds: UInt64(max(1, seconds) * 1_000_000_000))
        let recordMilliseconds = Int(Date().timeIntervalSince(recordStarted) * 1000)
        DurnEventLog.record(
            "voice live probe recording end ms=\(recordMilliseconds) "
            + "level=\(session.level) preview=\(session.previewText.count)chars")

        let stopStarted = Date()
        await session.finish()
        let stopMilliseconds = Int(Date().timeIntervalSince(stopStarted) * 1000)
        DurnEventLog.record(
            "voice live probe finish ms=\(stopMilliseconds) chars=\(session.lastInsertedCount) "
            + "path=\(session.recordingPath) asr=\(session.asrStatus) "
            + "failure=\(session.failure?.title ?? "-")")
        sayProcess?.terminate()

        let audioURL = (try? FileManager.default.contentsOfDirectory(
            at: store.rootURL, includingPropertiesForKeys: [.fileSizeKey]))?
            .filter { ["caf", "wav"].contains($0.pathExtension) }
            .sorted { $0.path < $1.path }
            .last
        let bytes = (try? audioURL?.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        let frames = audioURL.flatMap { try? AVAudioFile(forReading: $0).length } ?? 0
        let audioSeconds = audioURL.flatMap { url -> Double in
            guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else {
                return 0
            }
            return Double(file.length) / file.processingFormat.sampleRate
        } ?? 0
        let failure = session.failure
        let report = DurnVoiceLiveReport(
            route: route,
            recordingPath: session.recordingPath,
            requestedSeconds: seconds,
            recordMilliseconds: recordMilliseconds,
            stopMilliseconds: stopMilliseconds,
            transcript: session.lastInsertedCount > 0 ? session.lastInsertedText : "",
            insertedCharacters: session.lastInsertedCount,
            asrStatus: session.asrStatus,
            failureTitle: failure?.title ?? "",
            failureDetail: failure?.detail ?? "",
            audioFileName: audioURL?.lastPathComponent ?? "",
            audioPath: audioURL?.path ?? "",
            audioBytes: Int64(bytes),
            audioFrames: Int64(frames),
            audioSeconds: audioSeconds,
            historyCount: store.load().count,
            microphoneStatus: describe(AVCaptureDevice.authorizationStatus(for: .audio)),
            speechStatus: describe(SFSpeechRecognizer.authorizationStatus()),
            onDeviceModelAvailable: {
                if #available(macOS 13.0, *) {
                    return SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?
                        .supportsOnDeviceRecognition == true
                }
                return false
            }(),
            ok: session.lastInsertedCount > 0 && frames > 0)
        session.exitVoiceMode()
        session.recorderStore = DurnRecorderStore()
        return report
    }

    private static func describe(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }

    private static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }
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
