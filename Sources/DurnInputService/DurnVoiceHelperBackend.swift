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
    private var cancelled = false
    private var stopped = false

    /// 诊断注入点：观测 helper 的原始语音事件，不改变生产行为。
    public var onDiagnosticEvent: ((DurnPluginWorkerVoiceEvent) -> Void)?

    private var onPartial: ((String) -> Void)?
    private var onFinal: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var onLevel: ((Float) -> Void)?

    public init(store: DurnRecorderStore = DurnRecorderStore()) {
        self.store = store
    }

    /// 诊断读取：本次实际走的是隔离进程还是进程内回退。
    /// 启动中的短暂窗口报 "starting"，不把「还没开始」伪装成任一结论。
    public var recognitionPath: String {
        stateLock.lock(); defer { stateLock.unlock() }
        if helperStarted { return "helper" }
        if inProcess != nil { return "in-process" }
        return "starting"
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
            stateLock.lock(); inProcess = backend; stateLock.unlock()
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
        do {
            let event = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: audioPath),
                sessionID: sessionID,
                onEvent: { [weak self] event in self?.handle(event) },
                timeout: 8)
            stateLock.lock()
            let aborted = cancelled
            if !aborted { helperStarted = true }
            stateLock.unlock()
            if aborted {
                host.cancelVoice(sessionID: sessionID)
                return
            }
            DurnEventLog.record(
                "voice dictation in helper onDevice=\(event.onDevice) "
                + "firstPartial=\(event.firstPartialMilliseconds)ms")
        } catch {
            await fallBackToInProcess(error)
        }
    }

    private func handle(_ event: DurnPluginWorkerVoiceEvent) {
        onDiagnosticEvent?(event)
        stateLock.lock()
        let ignore = stopped || cancelled
        stateLock.unlock()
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
            self.stateLock.lock(); self.inProcess = backend; self.stateLock.unlock()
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
        stateLock.lock(); stopped = true; stateLock.unlock()
        do {
            let event = try await DurnPluginWorkerHost.shared(.voiceInput)
                .stopVoice(sessionID: sessionID)
            if event.kind == .error {
                onError?(event.message ?? "语音识别失败")
                return ("", "error")
            }
            return (event.text ?? "", "onDevice")
        } catch {
            DurnEventLog.record(
                "voice dictation stop failed: \(error.localizedDescription)")
            onError?("语音识别提前中断：录音已保存，可手动编辑")
            return ("", "error")
        }
    }

    @MainActor
    public func cancel() {
        stateLock.lock(); cancelled = true; stateLock.unlock()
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
