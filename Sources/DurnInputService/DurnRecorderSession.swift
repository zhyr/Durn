import AVFoundation
import Foundation
import Speech
import DurnProtocol

public enum DurnRecorderFailure: Error, LocalizedError {
    case noInputDevice
    case engineStart(String)
    case noRecognizer

    public var errorDescription: String? {
        switch self {
        case .noInputDevice: return "未检测到可用的音频输入设备"
        case .engineStart(let message): return "音频引擎启动失败：\(message)"
        case .noRecognizer: return "系统未提供中文语音识别器"
        }
    }
}

/// 真实录音 + 本机语音转写会话（K-028）。
///
/// 实现口径：
///  · 采集用 AVAudioEngine 的 inputNode tap，波形 / 音量来自每帧真实 RMS；
///  · 转写用系统 SFSpeechRecognizer(zh-CN)，`requiresOnDeviceRecognition = true`，
///    **绝不启用在线识别**，音频不离开本机；
///  · 本机模型不可用时仍可录音并保存音频，转写文本留空供用户手动编辑，
///    不生成任何「AI 总结」或伪造的转写内容；
///  · 音频文件与笔记只写 `~/Library/Application Support/Durn/recorder/`。
public final class DurnRecorderSession {
    public var onTranscript: ((String, Bool) -> Void)?
    public var onLevel: ((Float) -> Void)?
    public var onError: ((String) -> Void)?

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioFile: AVAudioFile?
    private var recognizer: SFSpeechRecognizer?
    private var startedAt: Date?
    private var audioFileName = ""
    /// 一次手动启停 = 一条笔记：多段 final 合并成一份全文，不会按停顿切段。
    private let accumulator = DurnASRUtteranceAccumulator()
    private let stateLock = NSLock()
    private var isStopping = false
    private var didReportTranscriptionError = false
    private(set) var isRunning = false
    private(set) var transcriptionEnabled = false
    /// 领域热词：只影响系统识别器的召回提示，不参与后处理，不外传。
    private var contextualStrings: [String] = []

    /// 采集搭建放在专用串行队列：`AVAudioEngine.inputNode` 在 CoreAudio 设备绑定卡住时
    /// 会**一直阻塞**（真机样本：停在 AVAudioIOUnit BindToDevice → HALC mach_msg）。
    /// 这绝不能发生在主线程，否则悬浮条、停止按钮、收尾任务全部冻死。
    private let setupQueue = DispatchQueue(label: "com.durn.recorder.setup", qos: .userInitiated)
    private var setupToken = 0
    private var setupCompleted = false
    private var setupAbandoned = false
    /// 搭建超时上限：到点必须先给用户一个确定失败，而不是无限等设备响应。
    static let setupTimeout: TimeInterval = 3

    /// 开始录音。返回音频文件 URL；失败时抛错，UI 必须显示具体原因。
    ///
    /// 注意：麦克风 / 识别器的搭建是异步的。本方法只做同步的合法性与命名，
    /// 设备响应慢或卡死不会拖住调用方线程；搭建失败通过 `onError` 确定地回传。
    @discardableResult
    public func start(
        noteID: String,
        store: DurnRecorderStore = DurnRecorderStore(),
        capability: DurnRecorderCapability? = nil,
        contextualStrings: [String] = []
    ) throws -> URL {
        guard !isRunning else { return store.audioURL(fileName: audioFileName) }
        let caps = capability ?? DurnRecorderEnvironment.probe(store: store)
        try store.ensureDirectory()

        audioFileName = "\(noteID).caf"
        let url = store.audioURL(fileName: audioFileName)
        try? FileManager.default.removeItem(at: url)

        accumulator.reset()
        self.contextualStrings = contextualStrings
        stateLock.lock()
        isStopping = false
        didReportTranscriptionError = false
        isRunning = true
        startedAt = Date()
        setupCompleted = false
        setupAbandoned = false
        setupToken += 1
        let token = setupToken
        stateLock.unlock()
        transcriptionEnabled = caps.canTranscribe
        DurnEventLog.record("recorder setup begin note=\(noteID) transcribe=\(caps.canTranscribe)")

        setupQueue.async { [weak self] in
            self?.performSetup(token: token, url: url, caps: caps)
        }
        // 搭建看门狗：设备绑定卡住时 `inputNode` 不会返回，必须在超时后收口。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.setupTimeout) { [weak self] in
            self?.setupWatchdog(token: token)
        }
        return url
    }

    /// 在 setupQueue 上真正搭引擎；任何一步失败都通过 `onError` 给 UI 一个终点。
    private func performSetup(token: Int, url: URL, caps: DurnRecorderCapability) {
        stateLock.lock()
        let alive = token == setupToken && !setupAbandoned && isRunning
        stateLock.unlock()
        guard alive else { return }

        // 这一步是已知的卡点：CoreAudio 设备绑定可能长时间不返回。
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            failSetup(token: token, reason: "未检测到可用的音频输入设备")
            return
        }
        stateLock.lock()
        let stillAlive = token == setupToken && !setupAbandoned && isRunning
        stateLock.unlock()
        guard stillAlive else { return }

        let file = try? AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        stateLock.lock()
        audioFile = file
        if file == nil { audioFileName = "" }
        stateLock.unlock()
        if file == nil {
            failSetup(token: token, reason: "无法写入录音文件：\(url.path)")
            return
        }

        var bufferRequest: SFSpeechAudioBufferRecognitionRequest?
        if caps.canTranscribe {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
                failSetup(token: token, reason: DurnRecorderFailure.noRecognizer.localizedDescription)
                return
            }
            let request = makeRequest()
            stateLock.lock()
            self.recognizer = recognizer
            self.request = request
            stateLock.unlock()
            bufferRequest = request
        }

        // 一帧 tap 同时做三件真事：喂给语音识别、写入音频文件、算真实电平。
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.stateLock.lock()
            let request = self.request
            let file = self.audioFile
            self.stateLock.unlock()
            request?.append(buffer)
            try? file?.write(from: buffer)
            let rms = Self.rms(buffer)
            DispatchQueue.main.async { self.onLevel?(rms) }
        }

        if let bufferRequest {
            let task = recognizer?.recognitionTask(with: bufferRequest) { [weak self] result, error in
                self?.handleRecognition(result: result, error: error)
            }
            stateLock.lock(); recognitionTask = task; stateLock.unlock()
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            failSetup(token: token, reason: DurnRecorderFailure
                .engineStart(error.localizedDescription).localizedDescription)
            return
        }

        stateLock.lock()
        let abandoned = token != setupToken || setupAbandoned || !isRunning
        if !abandoned {
            setupCompleted = true
            startedAt = Date()
        }
        stateLock.unlock()
        if abandoned {
            // 用户已经停止 / 超时放弃：立刻拆掉刚起来的引擎，不留后台采集。
            audioEngine.stop()
            input.removeTap(onBus: 0)
            stateLock.lock()
            request = nil
            recognitionTask = nil
            recognizer = nil
            audioFile = nil
            stateLock.unlock()
            DurnEventLog.record("recorder setup abandoned after engine start")
            return
        }
        DurnEventLog.record(
            "recorder setup ready format=\(Int(format.sampleRate))Hz/\(format.channelCount)ch "
            + "transcribe=\(caps.canTranscribe)")
    }

    private func failSetup(token: Int, reason: String) {
        stateLock.lock()
        let alive = token == setupToken && !setupAbandoned && isRunning
        if alive {
            setupCompleted = false
            isRunning = false
        }
        stateLock.unlock()
        guard alive else { return }
        DurnEventLog.record("recorder setup failed reason=\(reason)")
        DispatchQueue.main.async { [weak self] in self?.onError?(reason) }
    }

    /// 搭建超时：`inputNode` 卡住时不会再有任何回调，必须由这里给确定性失败。
    private func setupWatchdog(token: Int) {
        stateLock.lock()
        let pending = token == setupToken && isRunning && !setupCompleted && !setupAbandoned
        if pending {
            setupAbandoned = true
            isRunning = false
        }
        stateLock.unlock()
        guard pending else { return }
        DurnEventLog.record(
            "recorder setup timed out after \(Int(Self.setupTimeout))s; audio device did not respond")
        DispatchQueue.main.async { [weak self] in
            self?.onError?("麦克风没有响应：音频设备被占用或系统音频服务无响应")
        }
    }

    /// 系统的 `SFSpeechRecognizer` 在一段话结束后会回一次 `isFinal` 并结束当前任务。
    /// 只覆盖 `currentTranscript` 会让「停顿后继续说」的前半段被后一段顶掉，
    /// 一次手动录音就变成残缺或被切开的文本。正确口径：final 并入累积器，
    /// partial 只覆盖当前句，对外始终是整段全文。
    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let merged = accumulator.consume(
                result.bestTranscription.formattedString, isFinal: result.isFinal)
            stateLock.lock()
            let stopping = isStopping
            let reportedError = didReportTranscriptionError
            stateLock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onTranscript?(merged, false) }
            // 接着说：换一个新识别任务继续听，文字仍然并入同一份全文。
            if result.isFinal, !stopping, !reportedError {
                restartRecognition()
            }
        }
        if let error {
            stateLock.lock()
            let already = didReportTranscriptionError
            didReportTranscriptionError = true
            stateLock.unlock()
            guard !already else { return }
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in
                self?.onError?("本机转写中断：\(message)")
            }
        }
    }

    private func restartRecognition() {
        stateLock.lock()
        let stopping = isStopping
        let active = isRunning
        let recognizer = self.recognizer
        stateLock.unlock()
        guard !stopping, active, let recognizer else { return }
        let next = makeRequest()
        let task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            self?.handleRecognition(result: result, error: error)
        }
        stateLock.lock()
        let abandoned = isStopping || !isRunning
        if !abandoned {
            request = next
            recognitionTask = task
        }
        stateLock.unlock()
        if abandoned { task.cancel() }
    }

    /// 启动与「一句 final 后继续听」共用同一套请求参数。
    private func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let bufferRequest = SFSpeechAudioBufferRecognitionRequest()
        bufferRequest.shouldReportPartialResults = true
        // 与 YueliLibrary tools/rn-asr/Voice.m 的 iOS 实现对齐：
        // 让系统自己恢复标点（macOS 13+），并用听写 taskHint 优化口语句式。
        // 仍强制仅设备端识别，绝不启用在线识别。
        if #available(macOS 13.0, *) {
            bufferRequest.requiresOnDeviceRecognition = true
            bufferRequest.addsPunctuation = true
        }
        bufferRequest.taskHint = .dictation
        // 领域热词：识别器据此提高专名召回。空数组时保持系统默认行为，
        // 后处理层的正规化不依赖这里是否生效。
        if !contextualStrings.isEmpty {
            bufferRequest.contextualStrings = contextualStrings
        }
        return bufferRequest
    }

    /// 停止录音并汇总本条笔记的真实结果。
    ///
    /// 拆除同样放在 setupQueue：`inputNode.removeTap` 也可能卡在 CoreAudio，
    /// 绝不能占住调用方线程；调用方拿到的文本与状态来自即时快照。
    public func stop() -> (duration: TimeInterval, audioFileName: String, transcript: String, asrStatus: String) {
        stateLock.lock()
        let wasRunning = isRunning
        isStopping = true
        isRunning = false
        let completed = setupCompleted
        if !completed { setupAbandoned = true }
        let duration = Date().timeIntervalSince(startedAt ?? Date())
        let fileName = audioFileName
        let text = accumulator.text
        let status: String
        if !transcriptionEnabled {
            status = "unavailable"
        } else if didReportTranscriptionError {
            status = "partial"
        } else {
            status = "onDevice"
        }
        if completed {
            setupQueue.async { [weak self] in
                guard let self else { return }
                self.audioEngine.stop()
                self.audioEngine.inputNode.removeTap(onBus: 0)
                self.stateLock.lock()
                let request = self.request
                let task = self.recognitionTask
                self.request = nil
                self.recognitionTask = nil
                self.recognizer = nil
                self.audioFile = nil
                self.stateLock.unlock()
                request?.endAudio()
                task?.finish()
            }
        } else {
            let task = recognitionTask
            request = nil
            recognitionTask = nil
            recognizer = nil
            audioFile = nil
            stateLock.unlock()
            task?.cancel()
            return wasRunning ? (duration, fileName, text, status) : (0, "", text, "manual")
        }
        stateLock.unlock()
        guard wasRunning else { return (0, "", text, "manual") }
        // 一次手动启停只交一份全文：已 final 的多段 + 最后还没 final 的当前句。
        return (duration, fileName, text, status)
    }

    /// 用户编辑后的文本要回填，避免下一帧 partial 结果覆盖手工修改。
    public func adoptManualTranscript(_ text: String) {
        accumulator.reset()
        accumulator.consume(text, isFinal: true)
        transcriptionEnabled = false
        stateLock.lock()
        let task = recognitionTask
        request = nil
        recognitionTask = nil
        stateLock.unlock()
        task?.cancel()
    }

    /// 真实 RMS 电平；本地离线后端也复用它绘制波形，避免两套口径。
    static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let samples = channels[0]
        var sum: Float = 0
        for index in 0..<frames {
            let value = samples[index]
            sum += value * value
        }
        return min(1, sqrtf(sum / Float(frames)) * 8)
    }
}
