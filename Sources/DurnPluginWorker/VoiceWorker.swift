import AVFoundation
import Foundation
import Speech
import DurnProtocol

/// helper 内的语音会话：麦克风采集 + 设备端识别。
///
/// 与进程内实现的语义一一对应，只是执行位置换到了 helper：
///  · 采集用 AVAudioEngine 的 inputNode tap，录音文件与波形来自同一帧真实数据；
///  · 识别用 SFSpeechRecognizer(zh-CN)，默认强制设备端，音频不离开本机；
///  · partial / level 通过 stdout 的 `.progress` 实时回传，主进程据此更新 marked text；
///  · 停止时最多等 8s 让识别收尾；取消时立即收尾，绝不把结果写回已结束的会话。
///
/// 权限口径：helper 只读取 TCC 当前状态，**不在这里发起授权申请**。
/// 授权属于 Durn 这个责任进程，弹窗只应该出现在主进程；helper 拿不到授权时
/// 回一个带错误码的事件，由主进程降级到进程内实现，功能不会消失。
final class WorkerVoiceSession: @unchecked Sendable {
    private let sessionID: String
    private let payload: DurnPluginWorkerVoiceStartPayload
    private let send: (DurnPluginWorkerResponse) -> Void
    private let queue = DispatchQueue(label: "com.durn.worker.voice", qos: .userInitiated)

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var audioFile: AVAudioFile?
    private var recognizer: SFSpeechRecognizer?
    private var startedAt: Date?
    private var firstPartialAt: Date?
    /// 一次手动启停 = 一次输入：多段 final 合并成一份全文，不会按停顿切段。
    private let accumulator = DurnASRUtteranceAccumulator()
    /// 识别任务代号：新会话一开始就自增，旧会话的识别回调（包括迟到的 final）
    /// 一律丢弃。否则上一轮结尾会被并进新一轮的 accumulator，表现为「连说两轮，
    /// 第二轮开头重复上一轮结尾」。
    private var recognitionGeneration = 0
    private var isRunning = false
    private var isStopping = false
    private var didReportError = false
    private var lastLevelAt = Date.distantPast
    /// final 计数：停止时等待「基线之后的下一次 final」，不会误吃启动阶段的历史信号。
    private let finalCondition = NSCondition()
    private var finalCount = 0
    private var didSendFinal = false
    /// 真实采音统计：tap 帧数 / 发出的电平 / partial / 重开识别次数。
    private var tapBuffers = 0
    private var tapFrames = 0
    private var levelEvents = 0
    private var partialEvents = 0
    private var restarts = 0
    private var onDeviceInUse = false
    /// 记录识别回调是否真的到达过，用于区分「模型没出字」与「回调没被调度」。
    private var resultCallbacks = 0

    init(sessionID: String,
         payload: DurnPluginWorkerVoiceStartPayload,
         send: @escaping (DurnPluginWorkerResponse) -> Void) {
        self.sessionID = sessionID
        self.payload = payload
        self.send = send
    }

    var running: Bool {
        lock.lock(); defer { lock.unlock() }
        return isRunning
    }

    /// 启动放在自己的串行队列上：helper 主循环必须能继续读 stdin，
    /// 否则识别期间连「停止 / 取消」都送不进来。
    func start() {
        queue.async { [weak self] in self?.begin() }
    }

    // MARK: - 启动

    private func begin() {
        let started = Date()
        lock.lock()
        recognitionGeneration &+= 1
        let generation = recognitionGeneration
        accumulator.reset()
        firstPartialAt = nil
        didReportError = false
        didSendFinal = false
        finalCount = 0
        tapBuffers = 0
        levelEvents = 0
        partialEvents = 0
        restarts = 0
        resultCallbacks = 0
        // 上一轮若没拆干净（停止失败 / 卡在拆除），音频引擎还占着麦克风，
        // 新一轮会一帧都拿不到（日志里的 tap=0 帧 → 「这次没听清」）。
        // 新会话开始前强制收掉旧引擎与旧识别任务。
        let previousEngine = engine
        let previousTask = task
        engine = nil
        task = nil
        request = nil
        audioFile = nil
        lock.unlock()
        if let previousEngine {
            previousEngine.stop()
            Self.log("force stopped previous audio engine before new session=\(sessionID)")
        }
        previousTask?.cancel()
        Self.log(
            "start session=\(sessionID) transcribe=\(payload.transcribe) "
            + "micTCC=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) "
            + "speechTCC=\(SFSpeechRecognizer.authorizationStatus().rawValue)")
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        guard microphone == .authorized else {
            fail(code: "microphoneDenied",
                 message: "助手进程拿不到麦克风授权（\(Self.describe(microphone))）")
            return
        }
        // 纯录音模式（transcribe == false）：只采麦克风，不做识别，
        // 因此不要求语音识别授权，也不创建识别器。离线模型由主进程在本机推理。
        if !payload.transcribe {
            beginRecordingOnly(started: started)
            return
        }
        let speech = SFSpeechRecognizer.authorizationStatus()
        guard speech == .authorized else {
            fail(code: "speechDenied",
                 message: "助手进程拿不到语音识别授权（\(Self.describe(speech))）")
            return
        }
        guard let recognizer = Self.makeRecognizer(locale: payload.locale) else {
            fail(code: "recognizerUnavailable",
                 message: "系统未提供 \(payload.locale) 语音识别器")
            return
        }
        // 与系统听写同一口径：服务当前不可用时如实报错，由主进程降级到进程内实现。
        guard recognizer.isAvailable else {
            fail(code: "recognizerUnavailable", message: "系统语音识别服务当前不可用")
            return
        }
        var onDevice = false
        if #available(macOS 13.0, *) {
            onDevice = recognizer.supportsOnDeviceRecognition
            if payload.requiresOnDevice, !onDevice {
                fail(code: "onDeviceUnavailable",
                     message: "本机没有 \(payload.locale) 设备端识别模型，不在隔离进程里改为联网识别")
                return
            }
        } else if payload.requiresOnDevice {
            fail(code: "onDeviceUnavailable", message: "当前系统不支持设备端识别")
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail(code: "noInputDevice", message: "未检测到可用的音频输入设备")
            return
        }

        let url = URL(fileURLWithPath: payload.audioPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        // 录音文件与进程内实现同一格式（硬件采样率 Float32 非交错 .caf）；
        // 写不出文件不阻断识别，转写结果仍然真实回传。
        let file = try? AVAudioFile(forWriting: url, settings: format.settings,
                                    commonFormat: .pcmFormatFloat32, interleaved: false)

        let bufferRequest = Self.makeRequest(
            onDevice: payload.requiresOnDevice && onDevice,
            contextualStrings: payload.contextualStrings)
        let recognitionTask = recognizer.recognitionTask(with: bufferRequest) { [weak self] result, error in
            self?.handleRecognition(result: result, error: error, generation: generation)
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock()
            let request = self.request
            let file = self.audioFile
            self.tapBuffers += 1
            let frames = Int(buffer.frameLength)
            self.tapFrames += frames
            let now = Date()
            let shouldEmitLevel = now.timeIntervalSince(self.lastLevelAt) >= 0.1
            if shouldEmitLevel {
                self.lastLevelAt = now
                self.levelEvents += 1
            }
            self.lock.unlock()
            request?.append(buffer)
            try? file?.write(from: buffer)
            guard shouldEmitLevel else { return }
            self.emitStream(DurnPluginWorkerVoiceEvent(
                kind: .level, sessionID: self.sessionID,
                level: Self.rms(buffer), onDevice: onDevice,
                emittedEpochMilliseconds: Self.epochMilliseconds()))
        }

        lock.lock()
        self.engine = engine
        self.recognizer = recognizer
        self.request = bufferRequest
        self.task = recognitionTask
        self.audioFile = file
        self.startedAt = started
        self.onDeviceInUse = onDevice
        lock.unlock()

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            fail(code: "engineStart", message: "音频引擎启动失败：\(error.localizedDescription)")
            return
        }
        lock.lock()
        let aborted = isStopping
        if !aborted { isRunning = true }
        lock.unlock()
        // 停止请求可能先于启动完成到达：不能再把引擎留在运行态。
        if aborted {
            engine.stop()
            input.removeTap(onBus: 0)
            lock.lock(); self.audioFile = nil; lock.unlock()
            Self.log("start aborted by pending stop session=\(sessionID)")
            return
        }
        Self.log("engine started session=\(sessionID) format=\(Int(format.sampleRate))Hz/"
                 + "\(format.channelCount)ch onDevice=\(onDevice)")
        send(DurnPluginWorkerResponse(
            id: sessionID, type: .result,
            voice: DurnPluginWorkerVoiceEvent(
                kind: .started, sessionID: sessionID, onDevice: onDevice,
                durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                emittedEpochMilliseconds: Self.epochMilliseconds())))
    }

    /// 纯录音：用 AVAudioConverter 把硬件采样率重采样成 16kHz / 单声道 / int16 WAV，
    /// 与旧进程内离线实现同一格式（whisper.cpp 只认这个格式）。
    /// 电平来自硬件 buffer 的真实 RMS，与识别路径同一口径、同样 ≤10Hz。
    private func beginRecordingOnly(started: Date) {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                         sampleRate: 16_000, channels: 1, interleaved: true) else {
            fail(code: "noInputDevice", message: "无法创建 16kHz 单声道录音格式")
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail(code: "noInputDevice", message: "未检测到可用的音频输入设备")
            return
        }
        guard let converter = AVAudioConverter(from: format, to: target) else {
            fail(code: "audioFile", message: "无法把硬件音频转换成 16kHz 单声道 PCM")
            return
        }

        let url = URL(fileURLWithPath: payload.audioPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let file = try? AVAudioFile(forWriting: url, settings: target.settings,
                                    commonFormat: .pcmFormatInt16, interleaved: true)
        guard file != nil else {
            fail(code: "audioFile", message: "无法写入 16kHz 录音文件：\(url.path)")
            return
        }

        let ratio = 16_000 / format.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock(); self.tapBuffers += 1; self.lock.unlock()
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            if let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) {
                var supplied = false
                var conversionError: NSError?
                converter.convert(to: converted, error: &conversionError) { _, outStatus in
                    if supplied { outStatus.pointee = .noDataNow; return nil }
                    supplied = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if conversionError == nil, converted.frameLength > 0 {
                    try? file?.write(from: converted)
                }
            }
            self.lock.lock()
            let now = Date()
            let shouldEmitLevel = now.timeIntervalSince(self.lastLevelAt) >= 0.1
            if shouldEmitLevel { self.lastLevelAt = now }
            self.lock.unlock()
            guard shouldEmitLevel else { return }
            self.emitStream(DurnPluginWorkerVoiceEvent(
                kind: .level, sessionID: self.sessionID,
                level: Self.rms(buffer), onDevice: false,
                emittedEpochMilliseconds: Self.epochMilliseconds()))
        }

        lock.lock()
        self.engine = engine
        self.audioFile = file
        self.startedAt = started
        lock.unlock()

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            fail(code: "engineStart", message: "音频引擎启动失败：\(error.localizedDescription)")
            return
        }
        lock.lock()
        let aborted = isStopping
        if !aborted { isRunning = true }
        lock.unlock()
        if aborted {
            engine.stop()
            input.removeTap(onBus: 0)
            lock.lock(); self.audioFile = nil; lock.unlock()
            Self.log("recording start aborted by pending stop session=\(sessionID)")
            return
        }
        send(DurnPluginWorkerResponse(
            id: sessionID, type: .result,
            voice: DurnPluginWorkerVoiceEvent(
                kind: .started, sessionID: sessionID, onDevice: false,
                durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                emittedEpochMilliseconds: Self.epochMilliseconds())))
    }

    // MARK: - 识别回调

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?,
                                   generation: Int) {
        lock.lock()
        let isCurrentSession = generation == recognitionGeneration
        lock.unlock()
        guard isCurrentSession else {
            Self.log("drop stale recognition callback generation=\(generation) "
                     + "current=\(recognitionGeneration)")
            return
        }
        var partial: String?
        var failure: String?
        var firstPartialMilliseconds = 0
        var signalFinal = false
        var shouldRestart = false
        var textLength = 0
        lock.lock()
        if let result {
            resultCallbacks += 1
            let hypothesis = result.bestTranscription.formattedString
            let merged = accumulator.consume(hypothesis, isFinal: result.isFinal)
            textLength = merged.count
            if !hypothesis.isEmpty, firstPartialAt == nil { firstPartialAt = Date() }
            if let first = firstPartialAt, let started = startedAt {
                firstPartialMilliseconds = Int(first.timeIntervalSince(started) * 1000)
            }
            if result.isFinal {
                // 一句说完：final 已经并入 committed。会话还没停止时必须重开一个识别任务，
                // 否则用户停顿后再说的话会整段丢失，一条手动启停就变成「只有第一段」。
                shouldRestart = !isStopping && !didReportError
            } else if !merged.isEmpty {
                partialEvents += 1
                partial = merged
            }
        }
        if let error, !didReportError {
            didReportError = true
            failure = error.localizedDescription
            signalFinal = true
        }
        if result?.isFinal == true { signalFinal = true }
        lock.unlock()

        if let partial {
            emitStream(DurnPluginWorkerVoiceEvent(
                kind: .partial, sessionID: sessionID, text: partial,
                isFinal: false, onDevice: onDeviceInUse,
                firstPartialMilliseconds: firstPartialMilliseconds,
                emittedEpochMilliseconds: Self.epochMilliseconds()))
        }
        if let failure {
            // 识别中断是「这次没转写完」，不是启动失败：如实回传，由主进程收尾时给提示。
            emitStream(DurnPluginWorkerVoiceEvent(
                kind: .error, sessionID: sessionID, isFinal: true,
                onDevice: false, code: "asrFailed",
                message: "本机转写中断：\(failure)",
                emittedEpochMilliseconds: Self.epochMilliseconds()))
        }
        if signalFinal { notifyFinal() }
        if shouldRestart {
            Self.log("segment final session=\(sessionID) chars=\(textLength); restarting recognizer")
            restartRecognition()
        }
    }

    /// 一句 final 之后接着听：同一会话内换一个新的识别任务，tap 下一帧自动喂给新 request。
    /// 这样「手动开始 → 连续说 → 手动结束」只产生一份全文，不会按停顿切段。
    private func restartRecognition() {
        lock.lock()
        guard !isStopping, isRunning, let recognizer else { lock.unlock(); return }
        let bufferRequest = Self.makeRequest(
            onDevice: payload.requiresOnDevice && onDeviceInUse)
        self.request = bufferRequest
        restarts += 1
        let generation = recognitionGeneration
        lock.unlock()
        let recognitionTask = recognizer.recognitionTask(with: bufferRequest) { [weak self] result, error in
            self?.handleRecognition(result: result, error: error, generation: generation)
        }
        lock.lock()
        if isStopping {
            lock.unlock()
            recognitionTask.cancel()
            return
        }
        task = recognitionTask
        lock.unlock()
    }

    // MARK: - 停止 / 取消

    /// 非阻塞：helper 主循环立刻回去读下一行，结果通过 `send` 异步回传。
    ///
    /// 收尾拆成两条互不依赖的路径：
    ///  · 回传：独立队列上最多等 `finalWaitSeconds`，无论音频引擎 / 识别任务是否卡住，
    ///    都会回一条确定的 final（空文本也带真实时长与统计），主进程不会被挂到超时；
    ///  · 拆除：串行语音队列上停止引擎、摘 tap、结束音频、关文件。
    /// 旧实现把等待 final 放在拆除之后，一旦 `engine.stop()` / `removeTap` 卡住，
    /// 回传永远发不出去，主进程只能等 12s 超时后杀进程——就是用户看到的无限等待。
    func stop(stopRequestID: String, cancel: Bool) {
        lock.lock()
        guard !isStopping else {
            // 已经收尾过：回一条确定的 final，绝不发两条不同结果。
            let duration = Self.millisecondsSince(startedAt)
            lock.unlock()
            sendFinalOnce(requestID: stopRequestID, cancel: cancel,
                          text: "", duration: duration, code: "alreadyStopping")
            return
        }
        isStopping = true
        isRunning = false
        let engine = self.engine
        let request = self.request
        let task = self.task
        var file = self.audioFile
        let started = self.startedAt
        let baseline = finalCount
        self.engine = nil
        self.request = nil
        self.task = nil
        self.audioFile = nil
        lock.unlock()

        let duration = Self.millisecondsSince(started)
        let transcribe = payload.transcribe
        let waitSeconds = (cancel || !transcribe) ? 0 : Self.finalWaitSeconds
        let fileClosed = DispatchSemaphore(value: 0)

        // 回传路径：与拆除解耦。等待期间到达的 final 会并入 accumulator。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var waitedFinal = false
            if waitSeconds > 0 {
                waitedFinal = self.waitForFinal(after: baseline, timeout: waitSeconds)
            }
            // 文件 header 必须落盘后再回传；拆除若卡住，最多再等 1s，绝不无限等。
            _ = fileClosed.wait(timeout: .now() + 1)
            let snapshot = self.snapshot()
            if cancel {
                self.sendFinalOnce(requestID: stopRequestID, cancel: true,
                                   text: "", duration: duration)
                return
            }
            if !transcribe {
                self.sendFinalOnce(requestID: stopRequestID, cancel: false,
                                   text: "", duration: duration)
                return
            }
            var code: String?
            if snapshot.tapBuffers == 0 {
                code = "noAudioFrames"
            } else if !waitedFinal {
                code = "finalTimeout"
            }
            self.sendFinalOnce(
                requestID: stopRequestID, cancel: false,
                text: snapshot.text, duration: duration, code: code,
                detail: snapshot.detail)
        }

        // 拆除路径：任何一步卡住都不影响上面的回传。
        queue.async {
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            request?.endAudio()
            if cancel { task?.cancel() } else { task?.finish() }
            // 关闭 wav / caf，确保 header 与数据完整落盘。
            Self.close(&file)
            fileClosed.signal()
        }
    }

    private struct Snapshot {
        var text: String
        var tapBuffers: Int
        var detail: String
    }

    private func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(
            text: accumulator.text,
            tapBuffers: tapBuffers,
            detail: "tap=\(tapBuffers)/\(tapFrames)帧 level=\(levelEvents) "
                + "partial=\(partialEvents) restart=\(restarts) callback=\(resultCallbacks)")
    }

    /// 等待「基线之后的下一次 final」。返回 false 表示等到上限也没有新的 final。
    private func waitForFinal(after baseline: Int, timeout: TimeInterval) -> Bool {
        finalCondition.lock()
        defer { finalCondition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while finalCount <= baseline {
            if !finalCondition.wait(until: deadline) { break }
        }
        return finalCount > baseline
    }

    private func notifyFinal() {
        finalCondition.lock()
        finalCount += 1
        finalCondition.broadcast()
        finalCondition.unlock()
    }

    private func sendFinalOnce(requestID: String, cancel: Bool, text: String,
                               duration: Int, code: String? = nil, detail: String? = nil) {
        lock.lock()
        let already = didSendFinal
        didSendFinal = true
        lock.unlock()
        guard !already else { return }
        let event = DurnPluginWorkerVoiceEvent(
            kind: cancel ? .stopped : .final, sessionID: sessionID, text: text,
            isFinal: true, onDevice: onDeviceInUse, code: code, message: detail,
            durationMilliseconds: duration,
            emittedEpochMilliseconds: Self.epochMilliseconds())
        Self.log("stop session=\(sessionID) cancel=\(cancel) text=\(text.count)chars "
                 + "duration=\(duration)ms code=\(code ?? "-") detail=\(detail ?? "-")")
        send(DurnPluginWorkerResponse(id: requestID, type: .result, voice: event))
    }

    // MARK: - 事件与工具

    private func emitStream(_ event: DurnPluginWorkerVoiceEvent) {
        send(DurnPluginWorkerResponse(id: sessionID, type: .progress, voice: event))
    }

    private func fail(code: String, message: String) {
        lock.lock()
        let alreadyFailed = isStopping
        isStopping = true
        isRunning = false
        lock.unlock()
        guard !alreadyFailed else { return }
        send(DurnPluginWorkerResponse(
            id: sessionID, type: .error, message: message,
            voice: DurnPluginWorkerVoiceEvent(
                kind: .error, sessionID: sessionID, isFinal: true,
                onDevice: false, code: code, message: message,
                emittedEpochMilliseconds: Self.epochMilliseconds())))
    }

    /// 仅诊断：用真实录好的音频文件走系统 ASR（设备端），证明识别器与模型真的能出字。
    /// 不启动麦克风——用来在麦克风被系统占用 / CoreAudio 卡住时区分「模型不可用」与「采不到音频」。
    static func fileSelftestReport(path: String, timeout: TimeInterval = 25) -> [String: Any] {
        var report: [String: Any] = [
            "path": path,
            "exists": FileManager.default.fileExists(atPath: path),
            "microphoneTCC": AVCaptureDevice.authorizationStatus(for: .audio).rawValue,
            "speechTCC": SFSpeechRecognizer.authorizationStatus().rawValue,
            "ok": false,
        ]
        guard FileManager.default.fileExists(atPath: path) else {
            report["error"] = "audioFileMissing"
            return report
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            report["error"] = "speechNotAuthorized"
            return report
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
            report["error"] = "recognizerUnavailable"
            return report
        }
        // 识别回调绝不能排到 main：这里 main 正在同步等结果，排 main 会永远等不到。
        let callbackQueue = OperationQueue()
        callbackQueue.name = "com.durn.worker.voice.fileselftest"
        callbackQueue.maxConcurrentOperationCount = 1
        recognizer.queue = callbackQueue
        if #available(macOS 13.0, *) {
            report["supportsOnDevice"] = recognizer.supportsOnDeviceRecognition
        }
        let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13.0, *) {
            request.requiresOnDeviceRecognition = true
            request.addsPunctuation = true
        }
        let condition = NSCondition()
        var text = ""
        var partials = 0
        var finished = false
        var failure: String?
        let started = Date()
        let task = recognizer.recognitionTask(with: request) { result, error in
            condition.lock()
            if let result {
                partials += 1
                text = result.bestTranscription.formattedString
                if result.isFinal { finished = true }
            }
            if let error, text.isEmpty {
                failure = error.localizedDescription
                finished = true
            }
            condition.broadcast()
            condition.unlock()
        }
        condition.lock()
        let deadline = Date().addingTimeInterval(timeout)
        while !finished, condition.wait(until: deadline) {}
        condition.unlock()
        task.cancel()
        report["elapsedMilliseconds"] = Int(Date().timeIntervalSince(started) * 1000)
        report["partials"] = partials
        report["text"] = text
        if let failure { report["error"] = failure }
        report["ok"] = !text.isEmpty
        return report
    }

    private static func epochMilliseconds() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    /// 设备端识别收尾通常在 1s 内；给 2.5s 硬上限，绝不把主进程挂到 12s 超时。
    static let finalWaitSeconds: TimeInterval = 2.5

    /// 识别请求的统一构造入口：启动与「一句 final 后继续听」必须是同一套参数。
    private static func makeRequest(onDevice: Bool, contextualStrings: [String] = [])
        -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13.0, *) {
            request.requiresOnDeviceRecognition = onDevice
            request.addsPunctuation = true
        }
        // 领域热词只提高召回，`nil` 与空数组等价，保持系统默认行为。
        if !contextualStrings.isEmpty {
            request.contextualStrings = contextualStrings
        }
        return request
    }

    /// helper 的诊断证据写到 stderr：主进程只在崩溃时整段带回，
    /// 正常路径的停止统计会随 final 事件的 message 一并回传。
    private static func log(_ message: String) {
        let line = "[durn-voice] \(message)\n"
        if let data = line.data(using: .utf8) {
            writeLockForStderr.lock()
            FileHandle.standardError.write(data)
            writeLockForStderr.unlock()
        }
    }

    private static let writeLockForStderr = NSLock()

    /// 识别回调队列。
    ///
    /// `SFSpeechRecognizer.queue` 默认是「App 的主队列」，而 helper 的主线程一直在阻塞读
    /// stdin（见 main.swift 的 readLine 循环），主队列永远不会执行：结果是 partial / level
    /// 之外的识别结果一条都收不到，停止时也等不到 final，只能等主进程超时。
    /// 固定到独立串行队列后，识别回调不再依赖主线程。
    private static let resultQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.durn.worker.voice.result"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    /// 生产与自检共用同一个构造入口，保证自检看到的就是真实回调队列。
    static func makeRecognizer(locale: String) -> SFSpeechRecognizer? {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) else {
            return nil
        }
        recognizer.queue = resultQueue
        return recognizer
    }

    /// 仅诊断使用：不碰麦克风与识别授权，只报告识别器真实的回调队列与可用性，
    /// 供 `durn-plugin-worker --voice-selftest` 与单测核对。
    static func selftestReport() -> [String: Any] {
        let recognizer = makeRecognizer(locale: "zh-CN")
        return [
            "recognizerAvailable": recognizer != nil,
            "supportsOnDevice": recognizer?.supportsOnDeviceRecognition ?? false,
            "serviceAvailable": recognizer?.isAvailable ?? false,
            "callbackQueueIsMain": recognizer.map { $0.queue === OperationQueue.main } ?? false,
            "callbackQueueName": recognizer?.queue.name ?? "",
            "microphoneStatus": Int(AVCaptureDevice.authorizationStatus(for: .audio).rawValue),
            "speechStatus": Int(SFSpeechRecognizer.authorizationStatus().rawValue)
        ]
    }

    /// 显式释放 `AVAudioFile`：它在 deinit 时才写 WAV header，
    /// 只置 nil 会被编译器判成「写了没读」，这里统一收口并留下原因。
    private static func close(_ file: inout AVAudioFile?) {
        file = nil
    }

    private static func millisecondsSince(_ date: Date?) -> Int {
        guard let date else { return 0 }
        return Int(Date().timeIntervalSince(date) * 1000)
    }

    private static func describe(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        @unknown default: return "未知状态"
        }
    }

    private static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        @unknown default: return "未知状态"
        }
    }

    /// 真实 RMS 电平；与主进程 `DurnRecorderSession.rms` 同一口径。
    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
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
