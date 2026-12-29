import AVFoundation
import Foundation
import Speech
import DurnCore
import DurnProtocol

/// 系统语音识别的隔离实现：麦克风采集与 `SFSpeechRecognizer` 都在 `.voiceInput` helper 内执行。
///
/// 设计约束（与 `DurnASRBackend` 契约兼容）：
///  · `start` 必须同步返回录音 URL —— 主进程在调用前就分配好录音笔里的文件名，
///    因此这里不等 helper 启动，只把「开始」异步发过去；
///  · partial / level 走 helper 的流式事件，回到主线程后语义与进程内实现完全一致；
///  · helper 拿不到麦克风 / 语音识别授权，或没有设备端模型时，**回退进程内实现**，
///    功能不消失，只是失去这层崩溃隔离（并在事件日志里留下真实原因）；
///  · helper 在听写过程中崩溃：如实报错，不生成任何伪造文本。
public final class DurnVoiceHelperBackend: DurnASRBackend {
    public let identifier = "system"

    private let store: DurnRecorderStore
    private let sessionID = "voice-" + UUID().uuidString
    private var noteID = ""
    private var startTask: Task<Void, Never>?
    /// helperStarted / inProcess / cancelled / stopped 会被 helper 回调线程与主线程同时读写。
    private let stateLock = NSLock()
    private var helperStarted = false
    private var inProcess: DurnSystemASRBackend?
    /// 最终结论："helper" / "in-process" / "starting"；回退取走 inProcess 后仍可如实报告。
    private var lastPath = "starting"
    private var cancelled = false
    private var stopped = false
    /// 本次会话真正收到的音频证据：没有电平 = 隔离进程没采到帧。
    private var levelCount = 0
    private var didReceivePartial = false
    private var firstPartialAt: Date?
    private var startedAt: Date?
    /// 采音看门狗：helper 报告 started 之后一段时间仍没有任何电平，就退回进程内继续本次听写。
    private var noAudioWatchdog: DispatchWorkItem?
    /// 正在等待 helper 的停止请求；取消时用它把 await 真正打断。
    private var stopTask: Task<(transcript: String, asrStatus: String), Never>?

    /// helper 起麦克风后多久没有任何电平就判定「隔离进程没采到音频」。
    /// 真机 tap 在 48kHz/1024 帧下约 20ms 一帧，正常 100ms 内就有第一帧；
    /// 1.5s 仍为零只能是采集真的没起来（设备被占用 / 进程拿不到音频）。
    static let noAudioTimeout: TimeInterval = 1.5
    /// 停止请求上限。helper 自己 2.5s 内必回 final；6s 还没回就是 helper 侧卡住，
    /// 主进程不再陪着等 12s。
    static let stopTimeout: TimeInterval = 6
    /// helper 起步上限。正常设备端识别器 + 引擎在 1s 内就报 started；
    /// `AVAudioEngine.inputNode` 在 CoreAudio 设备绑定卡住时会一直不返回，
    /// 这里不陪着等，超时就杀 helper 并退回进程内（进程内搭建同样有 3s 看门狗）。
    static let startTimeout: TimeInterval = 4

    /// 诊断注入点：观测 helper 的原始语音事件，不改变生产行为。
    public var onDiagnosticEvent: ((DurnPluginWorkerVoiceEvent) -> Void)?

    private var onPartial: ((String) -> Void)?
    private var onFinal: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var onLevel: ((Float) -> Void)?
    /// 领域热词：随启动请求交给 helper，写进系统识别器的 contextualStrings。
    private var contextualStrings: [String] = []

    public func setContextualStrings(_ terms: [String]) {
        stateLock.lock(); contextualStrings = terms; stateLock.unlock()
    }

    public init(store: DurnRecorderStore = DurnRecorderStore()) {
        self.store = store
    }

    /// 诊断读取：本次实际走的是隔离进程还是进程内回退。
    /// 回退后 `inProcess` 会被 stop 取走，因此额外记住最终结论，避免报告成 "starting"。
    public var recognitionPath: String {
        stateLock.lock(); defer { stateLock.unlock() }
        if helperStarted { return "helper" }
        if inProcess != nil { return "in-process" }
        return lastPath
    }

    public var status: DurnASRBackendStatus {
        DurnSystemASRBackend(store: store).status
    }

    // MARK: - 启动

    public func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL {
        self.noteID = noteID
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onError = onError
        self.onLevel = onLevel
        try store.ensureDirectory()
        // 与进程内实现同名同格式：历史记录里的 audioFileName 不用区分执行位置。
        let url = store.audioURL(fileName: "\(noteID).caf")
        try? FileManager.default.removeItem(at: url)

        if let reason = Self.helperUnavailableReason() {
            // 授权 / 设备端模型 / helper 文件任一缺失：直接进程内，绝不让功能消失。
            DurnEventLog.record("voice dictation in-process reason=\(reason)")
            let backend = DurnSystemASRBackend(store: store)
            stateLock.lock(); inProcess = backend; lastPath = "in-process"; stateLock.unlock()
            return try backend.start(noteID: noteID, onPartial: onPartial,
                                     onFinal: onFinal, onError: onError, onLevel: onLevel)
        }

        startTask = Task { [weak self] in
            await self?.startInHelper(audioPath: url.path)
        }
        return url
    }

    private func startInHelper(audioPath: String) async {
        let host = DurnPluginWorkerHost.shared(.voiceInput)
        DurnEventLog.record("voice dictation helper start requested path=\(audioPath)")
        do {
            let event = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: audioPath,
                    contextualStrings: contextualStrings),
                sessionID: sessionID,
                onEvent: { [weak self] event in self?.handle(event) },
                timeout: Self.startTimeout)
            stateLock.lock()
            let aborted = cancelled || stopped
            if !aborted {
                helperStarted = true
                lastPath = "helper"
                startedAt = Date()
            }
            stateLock.unlock()
            if aborted {
                host.cancelVoice(sessionID: sessionID)
                return
            }
            DurnEventLog.record(
                "voice dictation in helper onDevice=\(event.onDevice) "
                + "micTCC=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) "
                + "speechTCC=\(SFSpeechRecognizer.authorizationStatus().rawValue)")
            armNoAudioWatchdog()
        } catch {
            await fallBackToInProcess(error)
        }
    }

    /// helper 说麦克风起来了，但一串电平都没有：这就是「隔离进程采不到音频」的可观测信号。
    /// 不猜测原因、不假装成功：取消 helper 会话，立刻用进程内实现继续这次听写。
    private func armNoAudioWatchdog() {
        noAudioWatchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldFallback = self.helperStarted && self.levelCount == 0
                && !self.didReceivePartial && !self.stopped && !self.cancelled
            if shouldFallback { self.helperStarted = false }
            let levels = self.levelCount
            self.stateLock.unlock()
            guard shouldFallback else { return }
            DurnEventLog.record(
                "voice dictation helper no audio levels=\(levels) "
                + "within \(Int(Self.noAudioTimeout * 1000))ms; falling back to in-process")
            Task { [weak self] in
                await self?.fallBackToInProcess(DurnPluginWorkerError.voiceUnavailable(
                    code: "noAudioFrames", message: "隔离进程没有采到音频帧"))
            }
        }
        noAudioWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.noAudioTimeout, execute: item)
    }

    private func handle(_ event: DurnPluginWorkerVoiceEvent) {
        onDiagnosticEvent?(event)
        stateLock.lock()
        let ignore = stopped || cancelled
        if event.kind == .level {
            levelCount += 1
        }
        let firstPartial = event.kind == .partial && !didReceivePartial
        if firstPartial {
            didReceivePartial = true
            firstPartialAt = Date()
        }
        let startedAt = self.startedAt
        stateLock.unlock()
        if firstPartial, let startedAt {
            DurnEventLog.record(
                "voice dictation first partial after "
                + "\(Int(Date().timeIntervalSince(startedAt) * 1000))ms")
        }
        switch event.kind {
        case .partial:
            guard let text = event.text, !ignore else { return }
            DispatchQueue.main.async { [weak self] in self?.onPartial?(text) }
        case .level:
            guard !ignore else { return }
            DispatchQueue.main.async { [weak self] in self?.onLevel?(event.level) }
        case .error:
            guard !ignore else { return }
            let message = event.message ?? "语音识别中断"
            DispatchQueue.main.async { [weak self] in self?.onError?(message) }
        case .started, .final, .stopped:
            break
        }
    }

    /// helper 起不来（授权 / 模型 / 启动失败）：回退到进程内实现，功能不消失。
    /// 插件被显式禁用时不回退——那是用户主动关掉的，回退会绕过这个决定。
    private func fallBackToInProcess(_ error: Error) async {
        stateLock.lock()
        let background = cancelled || stopped
        stateLock.unlock()
        guard !background else { return }
        if case DurnPluginWorkerError.disabled = error {
            await MainActor.run { [weak self] in
                self?.onError?("语音输入已关闭，本次听写已停止")
            }
            return
        }
        if case DurnPluginWorkerError.cancelled = error { return }
        let reason: String
        if case DurnPluginWorkerError.voiceUnavailable(let code, _) = error {
            reason = code
        } else if let workerError = error as? DurnPluginWorkerError {
            reason = workerError.localizedDescription
        } else {
            reason = error.localizedDescription
        }
        DurnEventLog.record("voice dictation falls back to in-process reason=\(reason)")
        // 先让 helper 丢掉这个已经失败的会话，避免它继续占着引擎对象。
        DurnPluginWorkerHost.shared(.voiceInput).cancelVoice(sessionID: sessionID)
        await MainActor.run { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let background = self.cancelled || self.stopped
            self.stateLock.unlock()
            guard !background else { return }
            let backend = DurnSystemASRBackend(store: self.store)
            self.stateLock.lock()
            self.inProcess = backend
            self.lastPath = "in-process"
            self.stateLock.unlock()
            do {
                _ = try backend.start(
                    noteID: self.noteID,
                    onPartial: { [weak self] text in self?.onPartial?(text) },
                    onFinal: { [weak self] text in self?.onFinal?(text) },
                    onError: { [weak self] message in self?.onError?(message) },
                    onLevel: { [weak self] level in self?.onLevel?(level) })
            } catch {
                self.stateLock.lock(); self.inProcess = nil; self.stateLock.unlock()
                self.onError?("没能开始听写：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 停止 / 取消

    @MainActor
    public func stop() async -> (transcript: String, asrStatus: String) {
        if let fallback = takeInProcess() {
            return await fallback.stop()
        }
        // 录音刚开始就按了停止：等 helper 真的把会话拉起来再停，避免「停了个不存在的会话」。
        await startTask?.value
        if let fallback = takeInProcess() {
            return await fallback.stop()
        }
        stateLock.lock()
        stopped = true
        let levels = levelCount
        let gotPartial = didReceivePartial
        stateLock.unlock()
        noAudioWatchdog?.cancel()
        noAudioWatchdog = nil
        // 停止请求放在独立 Task 里持有引用：用户 Esc 取消时能真正打断 await，
        // 而不是让界面陪着等满一个超时。
        let task = Task { @MainActor [weak self] () -> (transcript: String, asrStatus: String) in
            guard let self else { return ("", "error") }
            do {
                let event = try await DurnPluginWorkerHost.shared(.voiceInput)
                    .stopVoice(sessionID: self.sessionID, timeout: Self.stopTimeout)
                if Task.isCancelled { return ("", "cancelled") }
                DurnEventLog.record(
                    "voice dictation stop result kind=\(event.kind.rawValue) "
                    + "chars=\(event.text?.count ?? 0) code=\(event.code ?? "-") "
                    + "levels=\(levels) partial=\(gotPartial) "
                    + "detail=\(event.message ?? "-")")
                if event.kind == .error {
                    self.onError?(event.message ?? "语音识别失败")
                    return ("", "error")
                }
                if let code = event.code, code == "noAudioFrames" {
                    self.onError?("这次没有采到声音，录音已保存")
                    return ("", "error")
                }
                return (event.text ?? "", "onDevice")
            } catch {
                if Task.isCancelled { return ("", "cancelled") }
                DurnEventLog.record(
                    "voice dictation stop failed: \(String(describing: error))")
                self.onError?("语音识别提前中断：录音已保存，可手动编辑")
                return ("", "error")
            }
        }
        stopTask = task
        let result = await task.value
        stopTask = nil
        return result
    }

    @MainActor
    public func cancel() {
        stateLock.lock(); cancelled = true; stateLock.unlock()
        noAudioWatchdog?.cancel()
        noAudioWatchdog = nil
        // 正在等 helper 回 final 时取消：直接打断请求，helper 会话随请求终止。
        stopTask?.cancel()
        stopTask = nil
        if let fallback = takeInProcess() {
            fallback.cancel()
            return
        }
        DurnPluginWorkerHost.shared(.voiceInput).cancelVoice(sessionID: sessionID)
    }

    private func takeInProcess() -> DurnSystemASRBackend? {
        stateLock.lock(); defer { stateLock.unlock() }
        let backend = inProcess
        inProcess = nil
        return backend
    }

    // MARK: - 可用性

    /// nil 表示 helper 路径可用；返回字符串是如实原因，写进事件日志供诊断核对。
    static func helperUnavailableReason() -> String? {
        guard DurnPluginWorkerHost.defaultExecutableURL() != nil else {
            return "executableMissing"
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return "microphoneDenied"
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return "speechDenied"
        }
        if #available(macOS 13.0, *) {
            guard SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?
                .supportsOnDeviceRecognition == true else {
                return "onDeviceUnavailable"
            }
        } else {
            return "onDeviceUnavailable"
        }
        return nil
    }
}
