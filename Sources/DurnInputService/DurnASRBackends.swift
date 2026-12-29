import AVFoundation
import Foundation
import Speech
import DurnCore
import DurnProtocol

// MARK: - 后端状态（UI 与诊断都读这一份真源）

public struct DurnASRBackendStatus: Equatable, Codable {
    /// "system" | "local" | "unavailable"
    public var identifier: String
    public var displayName: String
    public var available: Bool
    /// 真实原因，直接展示给用户；不允许写「已启用」这类无依据的措辞。
    public var detail: String
    public var binaryPath: String?
    public var modelPath: String?

    public init(identifier: String, displayName: String, available: Bool,
                detail: String, binaryPath: String? = nil, modelPath: String? = nil) {
        self.identifier = identifier
        self.displayName = displayName
        self.available = available
        self.detail = detail
        self.binaryPath = binaryPath
        self.modelPath = modelPath
    }
}

public protocol DurnASRBackend: AnyObject {
    var identifier: String { get }
    var status: DurnASRBackendStatus { get }
    /// 开始一段录音 / 识别。返回真实写盘的音频 URL。
    /// `onPartial` 只有流式后端会触发；离线模型只在结束时给一次 `onFinal`。
    func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL
    /// 停止录音 / 识别。系统 ASR 很快；本地离线模型可能推理数秒，
    /// 因此统一改为 `async`，调用线程在等待期间不被阻塞。
    @MainActor
    func stop() async -> (transcript: String, asrStatus: String)
    /// 放弃本次输入：停止麦克风并真正终止正在进行的离线推理（helper 进程 + whisper 子进程）。
    @MainActor
    func cancel()
    /// 领域热词：识别器可用的召回提示。默认实现忽略，
    /// 只有系统听写（helper / 进程内）会真正写进 `contextualStrings`。
    func setContextualStrings(_ terms: [String])
}

public extension DurnASRBackend {
    func setContextualStrings(_ terms: [String]) {}
}

// MARK: - 系统 ASR 后端（macOS 首选）

/// 复用 K-028 的真实 `AVAudioEngine + SFSpeechRecognizer` 会话。
/// 与 YueliLibrary tools/rn-asr/Voice.m 一致的三个关键设置：
/// `shouldReportPartialResults`、`addsPunctuation`（macOS 13+）、`taskHint = .dictation`，
/// 并且直喂硬件采样率（不强制 48k→16k，否则 tap format 不匹配）。
public final class DurnSystemASRBackend: DurnASRBackend {
    public let identifier = "system"
    private let session = DurnRecorderSession()
    private let store: DurnRecorderStore
    private let capability: DurnRecorderCapability

    public init(store: DurnRecorderStore = DurnRecorderStore(),
                capability: DurnRecorderCapability? = nil) {
        self.store = store
        self.capability = capability ?? DurnRecorderEnvironment.probe(store: store)
    }

    public var status: DurnASRBackendStatus {
        let caps = DurnRecorderEnvironment.probe(store: store)
        let ok = caps.canTranscribe
        return DurnASRBackendStatus(
            identifier: "system",
            displayName: "macOS 系统语音识别",
            available: ok,
            detail: ok
                ? "麦克风已授权 · 中文识别器可用 · 仅设备端模型，音频不离开本机"
                : "系统 ASR 不可用：麦克风 \(caps.microphoneStatus)、语音识别 \(caps.speechStatus)、本机模型 \(caps.onDeviceASRAvailable ? "可用" : "不可用")",
            binaryPath: nil,
            modelPath: nil
        )
    }

    public func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL {
        session.onLevel = onLevel
        session.onError = onError
        session.onTranscript = { text, final in
            if final { onFinal(text) } else { onPartial(text) }
        }
        return try session.start(noteID: noteID, store: store, capability: capability,
                                 contextualStrings: contextualStrings)
    }

    /// 领域热词：只交给系统识别器，不影响采集与后处理。
    private var contextualStrings: [String] = []

    public func setContextualStrings(_ terms: [String]) {
        contextualStrings = terms
    }

    @MainActor
    public func stop() async -> (transcript: String, asrStatus: String) {
        let result = session.stop()
        return (result.transcript, result.asrStatus)
    }

    @MainActor
    public func cancel() {
        _ = session.stop()
    }
}

// MARK: - 本地离线模型兜底（可插拔，不随包）

/// 真实实现：调用本机已安装的 whisper.cpp 风格 CLI + ggml 模型做离线推理。
///
/// **不随包分发模型**（用户在 K-030 明确选择「可插拔通道，不随包」）。
/// 缺少二进制或模型时 `status.available == false` 且 detail 给出安装入口，
/// `stop()` 返回空文本 + `localUnavailable`，绝不用占位字符串冒充转写结果。
///
/// 支持环境变量 `DURN_LOCAL_ASR_BINARY` / `DURN_LOCAL_ASR_MODEL` 覆盖，
/// 默认在 `~/Library/Application Support/Durn/{bin,models}` 与 PATH 里查找。
public final class DurnLocalASRBackend: DurnASRBackend {
    public let identifier = "local"

    private let fileManager = FileManager.default
    /// 进程内回退用的引擎；helper 路径下不会被启动。
    private var audioEngine = AVAudioEngine()
    private var audioFile: AVAudioFile?
    private var audioURL: URL?
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var isRunning = false
    private var startedAt: Date?
    private var onFinal: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var onLevel: ((Float) -> Void)?
    /// 正在 helper 中执行的 whisper 请求；退出语音模式时据此真正取消推理。
    private var activeRequestID: String?
    /// 录音采集当前在哪执行："starting" / "helper" / "in-process"。
    /// 采集搬进 helper 后，进程内只作为授权缺失或 helper 起不来时的回退。
    private var recordingLocation = "starting"
    /// 走进程内回退的真实原因；helper 路径下为 nil。诊断与事件日志都读这一份。
    private var fallbackReason: String?
    /// 本次录音的真实时长（毫秒），来自 helper final 事件或进程内计时。
    private var lastRecordingDurationMilliseconds = 0
    private var helperFailed = false
    private var cancelled = false
    private var stopped = false
    /// 进程内引擎是否真的起来了；只有它为 true 时才允许 stop/removeTap，
    /// 避免在「helper 启动失败、进程内又没起来」的路径上碰没有 tap 的 inputNode。
    private var inProcessActive = false
    /// 异步启动 helper 采集；`stop` 先等它收敛，避免「停了个还没起来的会话」。
    private var startTask: Task<Void, Never>?
    private let sessionID = "local-asr-" + UUID().uuidString
    private let recordingDirectory: URL?
    private let forceInProcess: Bool
    private let stateLock = NSLock()

    /// - Parameters:
    ///   - recordingDirectory: 诊断注入点：录音写到指定目录，便于核对落盘文件；
    ///     模型 / CLI 的查找仍走 `supportDirectory`，不被注入改变。
    ///   - forceInProcess: 诊断注入点：跳过 helper，强制走进程内采集。
    public init(recordingDirectory: URL? = nil, forceInProcess: Bool = false) {
        self.recordingDirectory = recordingDirectory
        self.forceInProcess = forceInProcess
    }

    public var supportDirectory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn", isDirectory: true)
    }

    /// 本次录音的落盘目录：默认与历史记录一致（`Durn/voice`）。
    private var audioOutputDirectory: URL {
        recordingDirectory ?? supportDirectory.appendingPathComponent("voice", isDirectory: true)
    }

    /// 诊断读取：本次录音实际在 helper 还是进程内完成。
    public var recordingPath: String {
        stateLock.lock(); defer { stateLock.unlock() }
        return recordingLocation
    }

    /// 诊断读取：走进程内回退的真实原因；nil 表示采集在 helper 内。
    public var recordingFallbackReason: String? {
        stateLock.lock(); defer { stateLock.unlock() }
        return fallbackReason
    }

    /// 诊断读取：本次录音的真实时长（毫秒）。
    public var recordingDurationMilliseconds: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return lastRecordingDurationMilliseconds
    }

    /// nil 表示 helper 采集可用。纯录音只要求麦克风授权，与识别授权无关。
    public static func helperUnavailableReason(forceInProcess: Bool = false) -> String? {
        if forceInProcess { return "forcedInProcess" }
        guard DurnPluginWorkerHost.defaultExecutableURL() != nil else {
            return "executableMissing"
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return "microphoneDenied"
        }
        return nil
    }

    private func existingFile(_ path: String) -> URL? {
        let expanded = NSString(string: path).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory),
              !isDirectory.boolValue, fileManager.isReadableFile(atPath: expanded) else { return nil }
        return URL(fileURLWithPath: expanded)
    }

    private func executableOnPATH(_ names: [String]) -> URL? {
        let env = ProcessInfo.processInfo.environment
        let paths = (env["PATH"] ?? "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin").split(separator: ":")
        for name in names {
            for dir in paths {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(name)
                if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        return nil
    }

    public var binaryURL: URL? {
        if let override = ProcessInfo.processInfo.environment["DURN_LOCAL_ASR_BINARY"],
           let url = existingFile(override), fileManager.isExecutableFile(atPath: url.path) { return url }
        let bundled = supportDirectory.appendingPathComponent("bin/whisper-cli", isDirectory: false)
        if fileManager.isExecutableFile(atPath: bundled.path) { return bundled }
        let legacy = supportDirectory.appendingPathComponent("bin/main", isDirectory: false)
        if fileManager.isExecutableFile(atPath: legacy.path) { return legacy }
        return executableOnPATH(["whisper-cli", "whisper-cpp", "main"])
    }

    public var modelURL: URL? {
        if let override = ProcessInfo.processInfo.environment["DURN_LOCAL_ASR_MODEL"],
           let url = existingFile(override) { return url }
        let dir = supportDirectory.appendingPathComponent("models", isDirectory: true)
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names.sorted() where name.hasSuffix(".bin") || name.hasSuffix(".ggml") {
            return dir.appendingPathComponent(name, isDirectory: false)
        }
        if let bundled = Bundle.main.url(forResource: "models", withExtension: nil) {
            let names = (try? fileManager.contentsOfDirectory(atPath: bundled.path)) ?? []
            for name in names.sorted() where name.hasSuffix(".bin") {
                return bundled.appendingPathComponent(name, isDirectory: false)
            }
        }
        return nil
    }

    public var status: DurnASRBackendStatus {
        let binary = binaryURL
        let model = modelURL
        let available = binary != nil && model != nil
        let detail: String
        if available {
            detail = "本机离线模型可用：\((model?.lastPathComponent) ?? "")；系统 ASR 失败时由 \((binary?.lastPathComponent) ?? "") 在设备端推理，不联网"
        } else if binary == nil && model == nil {
            detail = "本地兜底未安装：缺少 whisper.cpp CLI 与 ggml 中文模型。运行 scripts/install-local-asr.sh 后可启用"
        } else if binary == nil {
            detail = "本地兜底未安装：模型已在 \(model?.lastPathComponent ?? "")，但缺少 whisper.cpp CLI。运行 scripts/install-local-asr.sh"
        } else {
            detail = "本地兜底未安装：CLI 已就绪，但缺少 ggml 中文模型。运行 scripts/install-local-asr.sh"
        }
        return DurnASRBackendStatus(
            identifier: "local", displayName: "本地离线模型",
            available: available, detail: detail,
            binaryPath: binary?.path, modelPath: model?.path
        )
    }

    public func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL {
        stateLock.lock()
        let alreadyRunning = isRunning
        let existing = audioURL
        stateLock.unlock()
        if alreadyRunning { return existing ?? audioOutputDirectory }
        // 缺 CLI / 模型时**仍然真实录音**（录音不依赖模型），但停止时明确返回
        // localUnavailable、不产出任何伪造文本；悬浮条会显示「暂时没法转写」。

        let directory = audioOutputDirectory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(noteID).wav", isDirectory: false)
        try? fileManager.removeItem(at: url)

        self.onFinal = onFinal
        self.onError = onError
        self.onLevel = onLevel
        stateLock.lock()
        audioURL = url
        isRunning = true
        cancelled = false
        stopped = false
        helperFailed = false
        inProcessActive = false
        startedAt = nil
        lastRecordingDurationMilliseconds = 0
        recordingLocation = "starting"
        fallbackReason = nil
        stateLock.unlock()

        if let reason = Self.helperUnavailableReason(forceInProcess: forceInProcess) {
            // 授权 / helper 文件缺失：进程内采集（保留原有行为），原因照实记录。
            stateLock.lock(); fallbackReason = reason; stateLock.unlock()
            DurnEventLog.record("local asr capture in-process reason=\(reason)")
            do {
                try startInProcess(url: url)
            } catch {
                stateLock.lock()
                isRunning = false
                audioURL = nil
                stateLock.unlock()
                throw error
            }
            return url
        }

        startTask = Task { [weak self] in await self?.startInHelper(audioPath: url.path) }
        return url
    }

    /// helper 采集：只录音不识别。16kHz 单声道 WAV 由 helper 写盘，
    /// 停止后主进程再走既有 whisper 推理流程，识别语义与之前完全一致。
    private func startInHelper(audioPath: String) async {
        do {
            _ = try await DurnPluginWorkerHost.shared(.voiceInput).startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: audioPath, requiresOnDevice: false, transcribe: false),
                sessionID: sessionID,
                onEvent: { [weak self] event in self?.handle(event) },
                timeout: 8)
            stateLock.lock()
            let aborted = cancelled || stopped
            if !aborted {
                recordingLocation = "helper"
                startedAt = Date()
            }
            stateLock.unlock()
            if aborted {
                DurnPluginWorkerHost.shared(.voiceInput).cancelVoice(sessionID: sessionID)
                return
            }
            DurnEventLog.record("local asr capture in helper path=\(audioPath)")
        } catch {
            await fallBackToInProcess(error)
        }
    }

    private func handle(_ event: DurnPluginWorkerVoiceEvent) {
        switch event.kind {
        case .level:
            stateLock.lock(); let ignore = cancelled || stopped; stateLock.unlock()
            guard !ignore else { return }
            DispatchQueue.main.async { [weak self] in self?.onLevel?(event.level) }
        case .error:
            stateLock.lock()
            let ignore = cancelled || stopped
            if !ignore {
                helperFailed = true
                fallbackReason = event.code
            }
            stateLock.unlock()
            guard !ignore else { return }
            let message = event.message ?? "隔离进程录音中断"
            DispatchQueue.main.async { [weak self] in
                self?.onError?("隔离进程录音中断：\(message)；已保存的录音仍会尝试转写")
            }
        case .started, .partial, .final, .stopped:
            break
        }
    }

    /// helper 起不来（授权 / 启动失败 / 被禁用）：回退进程内采集，功能不消失，
    /// 真实原因写进事件日志与诊断字段。
    private func fallBackToInProcess(_ error: Error) async {
        stateLock.lock()
        let background = cancelled || stopped
        stateLock.unlock()
        guard !background else { return }
        if case DurnPluginWorkerError.disabled = error {
            await MainActor.run { [weak self] in
                self?.onError?("本地兜底已关闭，本次录音已停止")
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
        DurnEventLog.record("local asr capture falls back to in-process reason=\(reason)")
        DurnPluginWorkerHost.shared(.voiceInput).cancelVoice(sessionID: sessionID)
        await MainActor.run { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let background = self.cancelled || self.stopped
            let url = self.audioURL
            self.fallbackReason = reason
            self.stateLock.unlock()
            guard !background, let url else { return }
            do {
                try self.startInProcess(url: url)
            } catch {
                self.stateLock.lock()
                self.isRunning = false
                self.recordingLocation = "in-process"
                self.stateLock.unlock()
                self.onError?("没能开始录音：\(error.localizedDescription)")
            }
        }
    }

    /// 进程内采集（回退路径）：与搬迁前完全同格式、同电平口径。
    private func startInProcess(url: URL) throws {
        // whisper.cpp 要求 16kHz / 单声道 PCM；麦克风硬件通常是 48kHz，
        // 必须用 AVAudioConverter 真实重采样，直接写硬件格式会得到无法识别的 wav。
        let input = audioEngine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                        sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: target) else {
            throw DurnLocalASRFailure.noInputDevice
        }
        self.converter = converter
        self.outputFormat = target
        audioFile = try? AVAudioFile(forWriting: url, settings: target.settings,
                                    commonFormat: .pcmFormatInt16, interleaved: true)
        guard audioFile != nil else { throw DurnLocalASRFailure.audioFile(url.path) }

        let started = Date()
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self, let target = self.outputFormat,
                  let converter = self.converter else { return }
            let ratio = 16_000 / inputFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var conversionError: NSError?
            converter.convert(to: converted, error: &conversionError) { _, outStatus in
                if supplied { outStatus.pointee = .noDataNow; return nil }
                supplied = true
                outStatus.pointee = .haveData
                return buffer
            }
            if conversionError == nil, converted.frameLength > 0 {
                try? self.audioFile?.write(from: converted)
            }
            let rms = DurnRecorderSession.rms(buffer)
            DispatchQueue.main.async { self.onLevel?(rms) }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            audioFile = nil
            throw DurnLocalASRFailure.engineStart(error.localizedDescription)
        }
        stateLock.lock()
        recordingLocation = "in-process"
        startedAt = started
        inProcessActive = true
        stateLock.unlock()
    }

    @MainActor
    public func stop() async -> (transcript: String, asrStatus: String) {
        stateLock.lock()
        let running = isRunning
        stateLock.unlock()
        guard running else { return ("", "localUnavailable") }
        // 录音刚开始就按了停止：等 helper 真的把会话拉起来再停。
        await startTask?.value
        startTask = nil
        stateLock.lock()
        stopped = true
        let location = recordingLocation
        let failed = helperFailed
        stateLock.unlock()

        switch location {
        case "helper":
            if !failed {
                do {
                    let event = try await DurnPluginWorkerHost.shared(.voiceInput)
                        .stopVoice(sessionID: sessionID)
                    stateLock.lock()
                    lastRecordingDurationMilliseconds = event.durationMilliseconds
                    stateLock.unlock()
                } catch {
                    // helper 已经不在（崩溃 / 超时）：录音可能不完整，仍然尝试转写，
                    // 失败时由下面既有分支如实报错，不伪造文本。
                    DurnEventLog.record(
                        "local asr stop voice failed: \(error.localizedDescription)")
                }
            }
        default:
            stopAudioEngine()
        }

        if location == "starting" {
            // 采集从未真正开始（helper 被禁用 / 启动即失败）：没有录音可转写。
            stateLock.lock()
            isRunning = false
            audioURL = nil
            stateLock.unlock()
            return ("", "localUnavailable")
        }

        stateLock.lock()
        let url = audioURL
        isRunning = false
        audioURL = nil
        stateLock.unlock()
        let binary = binaryURL
        let model = modelURL

        guard let url, let binary, let model else {
            onError?("本地兜底未安装，本次只保存了录音")
            return ("", "localUnavailable")
        }
        let outputPrefix = url.deletingPathExtension().appendingPathExtension("local").path
        let requestID = UUID().uuidString
        activeRequestID = requestID
        defer { if activeRequestID == requestID { activeRequestID = nil } }
        do {
            // whisper 的启动 / 推理 / 超时 / 强杀全部在 `.voiceInput` helper 内完成，
            // 主进程只 await 一个可取消的请求；推理期间输入法主线程保持可响应。
            let result = try await DurnPluginWorkerHost.shared(.voiceInput).transcribe(
                DurnPluginWorkerASRPayload(
                    binaryPath: binary.path, modelPath: model.path,
                    audioPath: url.path, outputPrefix: outputPrefix, language: "zh"))
            let cleaned = DurnASRTextSanitizer.sanitizeOfflineLine(result.text).text
            if cleaned.isEmpty {
                onError?("本地模型未输出可识别文本；录音已保存，可手动编辑")
                return ("", "localEmpty")
            }
            onFinal?(cleaned)
            return (cleaned, "localOnDevice")
        } catch {
            guard let workerError = error as? DurnPluginWorkerError else {
                onError?("本地模型推理失败：\(error.localizedDescription)")
                return ("", "localFailed")
            }
            switch workerError {
            case .cancelled:
                onError?("已取消本地识别")
                return ("", "localCancelled")
            case .disabled:
                onError?("本地 ASR 插件已禁用；录音已保存，可手动编辑")
                return ("", "localUnavailable")
            case .timeout:
                onError?("本地模型推理超时（120s）未退出，已强制终止；录音已保存，可手动编辑")
                return ("", "localFailed")
            case .executableMissing:
                onError?("缺少 durn-plugin-worker，本地识别无法执行；录音已保存，可手动编辑")
                return ("", "localFailed")
            case .helperError(let message):
                onError?("本地模型推理失败：\(message)")
                return ("", "localFailed")
            case .helperCrashed(let message):
                onError?("本地识别进程异常退出：\(message)；录音已保存，可手动编辑")
                return ("", "localFailed")
            default:
                onError?("本地模型推理失败：\(workerError.localizedDescription)")
                return ("", "localFailed")
            }
        }
    }

    /// 放弃本次输入：先关 helper 里的采集，再终止正在进行的 whisper 推理。
    @MainActor
    public func cancel() {
        stateLock.lock()
        cancelled = true
        let location = recordingLocation
        stateLock.unlock()
        if location == "helper" {
            DurnPluginWorkerHost.shared(.voiceInput).cancelVoice(sessionID: sessionID)
        }
        stopAudioEngine()
        stateLock.lock()
        audioURL = nil
        isRunning = false
        stateLock.unlock()
        if let requestID = activeRequestID {
            DurnPluginWorkerHost.shared(.voiceInput).cancel(requestID: requestID)
            activeRequestID = nil
        }
    }

    private func stopAudioEngine() {
        stateLock.lock()
        let active = inProcessActive
        let started = startedAt
        inProcessActive = false
        isRunning = false
        stateLock.unlock()
        guard active else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioFile = nil           // 关闭 wav，确保 header 与数据完整落盘
        stateLock.lock()
        lastRecordingDurationMilliseconds = started.map {
            Int(Date().timeIntervalSince($0) * 1000)
        } ?? 0
        stateLock.unlock()
    }
}

public enum DurnLocalASRFailure: Error, LocalizedError {
    case notInstalled(String)
    case noInputDevice
    case audioFile(String)
    case engineStart(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let detail): return detail
        case .noInputDevice: return "未检测到可用的音频输入设备"
        case .audioFile(let path): return "无法写入 16kHz 录音文件：\(path)"
        case .engineStart(let message): return "音频引擎启动失败：\(message)"
        }
    }
}

// MARK: - 路由：系统优先，失败回本地，都不可用则如实降级

public enum DurnASRRouter {
    public struct Resolution: Equatable {
        public var backend: DurnASRBackendStatus
        public var system: DurnASRBackendStatus
        public var local: DurnASRBackendStatus
        /// "system" | "local-fallback" | "unavailable"
        public var route: String
        public var reason: String

        public init(backend: DurnASRBackendStatus,
                    system: DurnASRBackendStatus,
                    local: DurnASRBackendStatus,
                    route: String,
                    reason: String) {
            self.backend = backend
            self.system = system
            self.local = local
            self.route = route
            self.reason = reason
        }
    }

    /// 只做能力解析，不启动麦克风；UI / 诊断共用同一份判定。
    public static func resolve(store: DurnRecorderStore = DurnRecorderStore()) -> Resolution {
        let system = DurnSystemASRBackend(store: store).status
        let local = DurnLocalASRBackend().status
        if system.available {
            return Resolution(backend: system, system: system, local: local, route: "system",
                              reason: "macOS 系统语音识别可用，优先走设备端识别")
        }
        if local.available {
            return Resolution(backend: local, system: system, local: local, route: "local-fallback",
                              reason: "系统 ASR 不可用，改走本机离线模型兜底：\(local.detail)")
        }
        let unavailable = DurnASRBackendStatus(
            identifier: "unavailable", displayName: "无可用识别引擎", available: false,
            detail: "\(system.detail)；\(local.detail)。本次仍可录音并手动编辑文本，不生成伪造转写。",
            binaryPath: nil, modelPath: nil)
        return Resolution(backend: unavailable, system: system, local: local, route: "unavailable",
                          reason: unavailable.detail)
    }
}
