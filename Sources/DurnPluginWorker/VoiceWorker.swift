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
    private var transcript = ""
    private var isRunning = false
    private var isStopping = false
    private var didReportError = false
    private var lastLevelAt = Date.distantPast
    private let finalSignal = DispatchSemaphore(value: 0)
    private var didSignalFinal = false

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

        let bufferRequest = SFSpeechAudioBufferRecognitionRequest()
        bufferRequest.shouldReportPartialResults = true
        bufferRequest.taskHint = .dictation
        if #available(macOS 13.0, *) {
            bufferRequest.requiresOnDeviceRecognition = payload.requiresOnDevice && onDevice
            bufferRequest.addsPunctuation = true
        }

        let recognitionTask = recognizer.recognitionTask(with: bufferRequest) { [weak self] result, error in
            self?.handleRecognition(result: result, error: error)
        }

        // 一帧 tap 同时做三件真事：喂识别、写音频文件、算真实 RMS。
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock()
            let request = self.request
            let file = self.audioFile
            let now = Date()
            let shouldEmitLevel = now.timeIntervalSince(self.lastLevelAt) >= 0.1
            if shouldEmitLevel { self.lastLevelAt = now }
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
        isRunning = true
        lock.unlock()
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
        guard let file = try? AVAudioFile(forWriting: url, settings: target.settings,
                                         commonFormat: .pcmFormatInt16, interleaved: true) else {
            fail(code: "audioFile", message: "无法写入 16kHz 录音文件：\(url.path)")
            return
        }

        let ratio = 16_000 / format.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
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
                    try? file.write(from: converted)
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
        isRunning = true
        lock.unlock()
        send(DurnPluginWorkerResponse(
            id: sessionID, type: .result,
            voice: DurnPluginWorkerVoiceEvent(
                kind: .started, sessionID: sessionID, onDevice: false,
                durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                emittedEpochMilliseconds: Self.epochMilliseconds())))
    }

    // MARK: - 识别回调

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?) {
        var partial: String?
        var failure: String?
        var firstPartialMilliseconds = 0
        var finalArrived = false
        lock.lock()
        if let result {
            transcript = result.bestTranscription.formattedString
            if !transcript.isEmpty, firstPartialAt == nil { firstPartialAt = Date() }
            if let first = firstPartialAt, let started = startedAt {
                firstPartialMilliseconds = Int(first.timeIntervalSince(started) * 1000)
            }
            if result.isFinal { finalArrived = true }
            else if !transcript.isEmpty { partial = transcript }
        }
        if let error, !didReportError {
            didReportError = true
            failure = error.localizedDescription
            finalArrived = true
        }
        lock.unlock()

        if let partial {
            emitStream(DurnPluginWorkerVoiceEvent(
                kind: .partial, sessionID: sessionID, text: partial,
                isFinal: false, onDevice: payload.requiresOnDevice,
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
        if finalArrived { signalFinal() }
    }

    // MARK: - 停止 / 取消

    /// 非阻塞：helper 主循环立刻回去读下一行，结果通过 `send` 异步回传。
    func stop(stopRequestID: String, cancel: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.isRunning = false
            let wasStopping = self.isStopping
            self.isStopping = true
            let engine = self.engine
            let request = self.request
            let task = self.task
            var file = self.audioFile
            let started = self.startedAt
            self.engine = nil
            self.request = nil
            self.task = nil
            self.audioFile = nil
            self.lock.unlock()
            _ = wasStopping

            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            request?.endAudio()
            if cancel { task?.cancel() } else { task?.finish() }
            // 关闭 wav / caf，确保 header 与数据完整落盘；必须在回传 final 之前完成，
            // 否则主进程读到的是还缺 header 的半成品文件。
            Self.close(&file)

            let duration = Self.millisecondsSince(started)
            if cancel {
                self.send(DurnPluginWorkerResponse(
                    id: stopRequestID, type: .result,
                    voice: DurnPluginWorkerVoiceEvent(
                        kind: .stopped, sessionID: self.sessionID, isFinal: true,
                        durationMilliseconds: duration,
                        emittedEpochMilliseconds: Self.epochMilliseconds())))
                return
            }
            // 纯录音模式没有识别结果可收尾：立即回传空文本与真实录音时长，
            // 由主进程拿落盘的 16kHz WAV 走离线模型。
            if !self.payload.transcribe {
                self.send(DurnPluginWorkerResponse(
                    id: stopRequestID, type: .result,
                    voice: DurnPluginWorkerVoiceEvent(
                        kind: .final, sessionID: self.sessionID, text: "",
                        isFinal: true, onDevice: false,
                        durationMilliseconds: duration,
                        emittedEpochMilliseconds: Self.epochMilliseconds())))
                return
            }
            // 设备端识别收尾通常在 1s 内；给 8s 硬上限，绝不把主进程挂住。
            _ = self.finalSignal.wait(timeout: .now() + 8)
            self.lock.lock()
            let text = self.transcript
            self.lock.unlock()
            self.send(DurnPluginWorkerResponse(
                id: stopRequestID, type: .result,
                voice: DurnPluginWorkerVoiceEvent(
                    kind: .final, sessionID: self.sessionID, text: text,
                    isFinal: true, onDevice: self.payload.requiresOnDevice,
                    durationMilliseconds: duration,
                    emittedEpochMilliseconds: Self.epochMilliseconds())))
        }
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

    private func signalFinal() {
        lock.lock()
        let already = didSignalFinal
        didSignalFinal = true
        lock.unlock()
        if !already { finalSignal.signal() }
    }

    private static func epochMilliseconds() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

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
