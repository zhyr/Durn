import AppKit
import Foundation
import DurnCore
import DurnProtocol

public enum DurnVoiceInputActions {
    /// 菜单「语音输入」点一次进入 / 再点一次退出 composer 语音模式。
    public static let toggleNotification = Notification.Name("com.durn.voiceInput.toggle")
    public static let exitNotification = Notification.Name("com.durn.voiceInput.exit")
    /// 任何状态变化都广播，控制器只做「刷新面板文本」，不重建整棵树。
    public static let stateDidChangeNotification = Notification.Name("com.durn.voiceInput.stateDidChange")
}

/// 语音输入会话：一次「打开语音输入」= 一次会话。
///
/// 真源约定：
///  · 标注 3 = `liveText`（当前这句的实时转译）+ 识别状态 / 波形；
///  · 标注 4 = `transcript`（**本次打开以来所有语音输入的转译结果**），
///    编辑 / 复制 / 发送 / 清空四处都读同一个 `DurnASRTranscriptBuffer`；
///  · 退出语音模式时会话清空，不跨会话保留（用户口径「此次打开」）。
///  · 系统 ASR 优先；系统不可用时走本机离线模型；都没有时只录音 + 手动编辑，
///    绝不生成占位文本冒充识别结果。
public final class DurnVoiceInputSession {
    public static let shared = DurnVoiceInputSession()

    public private(set) var isActive = false
    public private(set) var isRecording = false
    /// 已发出停止、正在等待 ASR 收尾（本地离线模型可能推理数秒）。
    public private(set) var isStopping = false
    /// 每次退出语音模式递增，用于丢弃旧 stop 任务/回调的迟到结果。
    private var sessionGeneration = 0
    public private(set) var liveText = ""
    public private(set) var level: Float = 0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var errorMessage = ""
    public private(set) var asrStatus = ""
    public private(set) var resolution: DurnASRRouter.Resolution
    public private(set) var flushReason = ""
    public private(set) var lastSanitizeReasons: [String] = []

    public let parameters = DurnASRParameters.default.normalized()
    public let transcript = DurnASRTranscriptBuffer()

    private var backend: DurnASRBackend?
    private var timer: Timer?
    private var recordingStartedAt: Date?
    private var phraseStartedAt = Date()
    private var lastPartialChangeAt = Date()
    /// 系统 ASR 的 partial 是「整段全文」；这里记录已经提交进右栏的字符数。
    private var fullHypothesis = ""
    private var committedChars = 0
    private var didAppendFinal = false
    private var engineKind: DurnASREngineKind = .streamingIncremental

    private init() {
        resolution = DurnASRRouter.resolve()
    }

    // MARK: - 会话生命周期

    public func enter() {
        guard !isActive else { return }
        isActive = true
        transcript.clear()
        liveText = ""
        errorMessage = ""
        asrStatus = ""
        flushReason = ""
        refreshResolution()
        notify()
    }

    public func exitVoiceMode() {
        let backend = self.backend
        let wasRecording = isRecording
        let wasStopping = isStopping
        sessionGeneration &+= 1
        isActive = false
        isRecording = false
        isStopping = false
        timer?.invalidate()
        timer = nil
        liveText = ""
        level = 0
        elapsed = 0
        transcript.clear()
        self.backend = nil
        // 退出是「丢弃本次输入」：停止麦克风，并真正取消 helper 中正在进行的离线推理。
        // 绝不阻塞菜单/面板主线程，也不把迟到的转写结果写进下一次会话。
        if wasRecording || wasStopping {
            Task { @MainActor in backend?.cancel() }
        }
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .idle, "语音输入已退出")
        notify()
    }

    public func refreshResolution() {
        resolution = DurnASRRouter.resolve()
        notify()
    }

    public func requestAuthorization() {
        DurnRecorderEnvironment.requestAuthorization { [weak self] _ in
            self?.refreshResolution()
            guard let self else { return }
            DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: self.statusLine),
                                                    title: "语音识别授权已更新",
                                                    detail: self.statusLine,
                                                    source: "voice-input"))
        }
    }

    // MARK: - 录音

    public func toggleRecording() {
        guard !isStopping else { return }
        if isRecording {
            // 停止等待 ASR 收尾（本地模型可能较慢），立即返回给菜单/面板。
            Task { @MainActor [weak self] in await self?.stopRecording() }
        } else {
            startRecording()
        }
    }

    public func startRecording() {
        guard isActive, !isRecording, !isStopping else { return }
        refreshResolution()
        errorMessage = ""
        didAppendFinal = false
        fullHypothesis = ""
        committedChars = 0
        liveText = ""
        asrStatus = "starting"
        phraseStartedAt = Date()
        lastPartialChangeAt = Date()
        recordingStartedAt = Date()
        elapsed = 0

        let selected: DurnASRBackend
        switch resolution.route {
        case "system":
            selected = DurnSystemASRBackend()
            engineKind = .streamingIncremental
        case "local-fallback":
            selected = DurnLocalASRBackend()
            engineKind = .localOfflineLine
        default:
            // 无识别引擎：仍用本地通道真实录音（不推理），UI 明确「本地兜底未安装」。
            selected = DurnLocalASRBackend()
            engineKind = .localOfflineLine
        }
        backend = selected

        let noteID = "voice-\(Int(Date().timeIntervalSince1970))"
        do {
            _ = try selected.start(
                noteID: noteID,
                onPartial: { [weak self] text in self?.handlePartial(text) },
                onFinal: { [weak self] text in self?.handleFinal(text) },
                onError: { [weak self] message in
                    self?.errorMessage = message
                    self?.asrStatus = "error"
                    self?.notify()
                    DurnNoticeCenter.shared.show(DurnNotice(kind: .error,
                                                            title: "语音识别出错",
                                                            detail: message,
                                                            source: "voice-input"))
                },
                onLevel: { [weak self] value in
                    self?.level = value
                    self?.notify()
                }
            )
            isRecording = true
            asrStatus = "recording"
            DurnPluginRuntimeCenter.shared.report(.voiceInput, .running, "语音录制中")
            startTimer()
        } catch {
            errorMessage = error.localizedDescription
            asrStatus = "error"
            backend = nil
            DurnPluginRuntimeCenter.shared.report(.voiceInput, .failed,
                                                  error.localizedDescription)
            DurnNoticeCenter.shared.show(DurnNotice(kind: .error,
                                                    title: "语音输入启动失败",
                                                    detail: error.localizedDescription,
                                                    source: "voice-input"))
        }
        notify()
    }

    @MainActor
    public func stopRecording() async {
        guard isRecording, let backend else { return }
        let generation = sessionGeneration
        isRecording = false
        isStopping = true
        timer?.invalidate()
        timer = nil
        level = 0
        flush(force: true)
        asrStatus = "stopping"
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .stopping, "正在等待语音转写收尾")
        notify()
        let result = await backend.stop()
        // 等待期间用户可能退出语音模式；旧任务不得再污染新会话状态。
        guard generation == sessionGeneration else { return }
        isStopping = false
        self.backend = nil
        guard isActive else { notify(); return }
        DurnPluginRuntimeCenter.shared.report(
            .voiceInput,
            result.asrStatus.hasPrefix("localFailed") || result.asrStatus == "error"
                ? .failed : .idle,
            result.asrStatus)
        // 系统 ASR 的 final 回调走主队列、可能晚于 stop()；此时 flush(force:) 已经把
        // 当前句写进右栏，不能再把整段全文 append 一次，否则会重复。
        // 离线后端在 stop() 内部同步给 onFinal，didAppendFinal 会先置位。
        if engineKind == .localOfflineLine, !didAppendFinal, !result.transcript.isEmpty {
            appendFinalText(result.transcript)
        }
        asrStatus = result.asrStatus
        notify()
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            self.elapsed = Date().timeIntervalSince(self.recordingStartedAt ?? Date())
            self.flushIfNeeded()
            self.notify()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - 流式结果处理

    private func handlePartial(_ hypothesis: String) {
        guard isActive, !isStopping else { return }
        let folded = DurnASRStreamMerger.pickMonotonicPartial(fullHypothesis, hypothesis)
        guard folded != fullHypothesis || !hypothesis.isEmpty else { return }
        fullHypothesis = folded
        let chars = Array(fullHypothesis)
        let live = committedChars < chars.count ? String(chars[committedChars...]) : ""
        if live != liveText { lastPartialChangeAt = Date() }
        liveText = live
        notify()
    }

    private func handleFinal(_ text: String) {
        guard isActive else { return }
        fullHypothesis = DurnASRStreamMerger.pickMonotonicPartial(fullHypothesis, text)
        flush(force: true)
        if !text.isEmpty {
            appendFinalText(text)
            didAppendFinal = true
        }
    }

    /// 离线模型整段返回：按 10~20 字口语节奏切句后逐句追加，避免一整坨无标点文本。
    private func appendFinalText(_ text: String) {
        let sentences = DurnASRPunctuator.segment(text, parameters: parameters)
        if sentences.isEmpty {
            let cleaned = DurnASRTextSanitizer.sanitize(text, engine: engineKind)
            lastSanitizeReasons = cleaned.reasons
            if !cleaned.text.isEmpty { transcript.append(phrase: cleaned.text, engine: engineKind) }
        } else {
            for sentence in sentences {
                transcript.append(phrase: sentence, engine: .localOfflineLine)
            }
            lastSanitizeReasons = ["segmented"] + DurnASRTextSanitizer.sanitize(text, engine: engineKind).reasons
        }
    }

    private func flushIfNeeded() {
        let count = liveText.filter { !"，。！？；：,.!?;:\n \t".contains($0) }.count
        let stableMs = Int(Date().timeIntervalSince(lastPartialChangeAt) * 1000)
        // macOS 没有鸿蒙那种 VAD 事件码；用「partial 稳定超过静音阈值」近似句末线索。
        let vadEnded = count >= parameters.softBreathChars && stableMs >= parameters.silenceBoundaryMs
        let elapsedMs = Int(Date().timeIntervalSince(phraseStartedAt) * 1000)
        let decision = DurnASRPhraseFlusher.decide(
            liveCharCount: count, elapsedMs: elapsedMs,
            vadEnded: vadEnded, force: false, parameters: parameters)
        guard decision.shouldFlush else { return }
        flush(force: false, reason: decision.reason)
    }

    private func flush(force: Bool, reason: String = "force") {
        let cleaned = DurnASRTextSanitizer.sanitize(liveText, engine: engineKind)
        if !cleaned.text.isEmpty {
            lastSanitizeReasons = cleaned.reasons
            transcript.append(phrase: cleaned.text, engine: engineKind)
            flushReason = reason.isEmpty ? "force" : reason
        }
        committedChars = Array(fullHypothesis).count
        liveText = ""
        phraseStartedAt = Date()
        lastPartialChangeAt = Date()
    }

    // MARK: - 结果窗口四个动作

    public func updateEdited(_ text: String) {
        transcript.setEdited(text)
        notify()
    }

    public func clearTranscript() {
        transcript.clear()
        liveText = ""
        fullHypothesis = ""
        committedChars = 0
        flushReason = "cleared"
        notify()
        DurnNoticeCenter.shared.show(DurnNotice(kind: .info, title: "已清空语音输入文本",
                                                source: "voice-input"))
    }

    @discardableResult
    public func copyTranscript() -> Bool {
        let text = transcript.currentText
        guard !text.isEmpty else {
            DurnNoticeCenter.shared.show(DurnNotice(kind: .warning, title: "没有可复制的语音文本",
                                                    source: "voice-input"))
            return false
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(text, forType: .string)
        DurnNoticeCenter.shared.show(DurnNotice(kind: copied ? .success : .error,
                                                title: copied ? "已复制语音文本" : "复制语音文本失败",
                                                detail: "\(text.count) 个字符",
                                                source: "voice-input"))
        return copied
    }

    @discardableResult
    public func sendTranscript() -> Bool {
        let text = transcript.currentText
        guard !text.isEmpty else {
            DurnNoticeCenter.shared.show(DurnNotice(kind: .warning, title: "没有可发送的语音文本",
                                                    source: "voice-input"))
            return false
        }
        // 复用 K-028 已验证的上屏链路：DurnInputController.insertText 到当前输入框。
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification,
            object: nil,
            userInfo: [DurnRecorderActions.textKey: text]
        )
        DurnEventLog.record("voice input transcript sent")
        DurnNoticeCenter.shared.show(DurnNotice(kind: .success, title: "已把语音文本发送到当前输入框",
                                                detail: "\(text.count) 个字符",
                                                source: "voice-input"))
        return true
    }

    public var statusLine: String {
        if isRecording {
            switch resolution.route {
            case "system": return "● 录音中 · macOS 系统语音识别，设备端"
            case "local-fallback": return "● 录音中 · 本地离线模型兜底"
            default: return "● 仅录音 · 无可用识别引擎，可手动编辑"
            }
        }
        if !errorMessage.isEmpty { return "错误：\(errorMessage)" }
        switch resolution.route {
        case "system": return "就绪 · 点红色麦克风开始语音输入"
        case "local-fallback": return "就绪 · 系统 ASR 不可用，将使用本地离线模型"
        default: return "本地兜底未安装 · 点「安装本地兜底」查看安装方式"
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: DurnVoiceInputActions.stateDidChangeNotification, object: nil)
    }
}
