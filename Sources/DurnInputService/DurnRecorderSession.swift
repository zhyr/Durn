import AVFoundation
import Foundation
import Speech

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
    private var currentTranscript = ""
    private var didReportTranscriptionError = false
    private(set) var isRunning = false
    private(set) var transcriptionEnabled = false

    /// 开始录音。返回音频文件 URL；失败时抛错，UI 必须显示具体原因。
    @discardableResult
    public func start(
        noteID: String,
        store: DurnRecorderStore = DurnRecorderStore(),
        capability: DurnRecorderCapability? = nil
    ) throws -> URL {
        guard !isRunning else { return store.audioURL(fileName: audioFileName) }
        let caps = capability ?? DurnRecorderEnvironment.probe(store: store)
        try store.ensureDirectory()

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DurnRecorderFailure.noInputDevice
        }

        audioFileName = "\(noteID).caf"
        let url = store.audioURL(fileName: audioFileName)
        try? FileManager.default.removeItem(at: url)
        audioFile = try? AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        if audioFile == nil { audioFileName = "" }

        currentTranscript = ""
        didReportTranscriptionError = false
        transcriptionEnabled = caps.canTranscribe
        if transcriptionEnabled {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            guard recognizer != nil else { throw DurnRecorderFailure.noRecognizer }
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
            request = bufferRequest
        }

        // 一帧 tap 同时做三件真事：喂给语音识别、写入音频文件、算真实电平。
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.request?.append(buffer)
            try? self.audioFile?.write(from: buffer)
            let rms = Self.rms(buffer)
            DispatchQueue.main.async { self.onLevel?(rms) }
        }

        if let request, let recognizer {
            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self = self else { return }
                if let result = result {
                    self.currentTranscript = result.bestTranscription.formattedString
                    let final = result.isFinal
                    let text = self.currentTranscript
                    DispatchQueue.main.async { self.onTranscript?(text, final) }
                }
                if let error = error, !self.didReportTranscriptionError {
                    self.didReportTranscriptionError = true
                    let message = error.localizedDescription
                    DispatchQueue.main.async { self.onError?("本机转写中断：\(message)") }
                }
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw DurnRecorderFailure.engineStart(error.localizedDescription)
        }
        startedAt = Date()
        isRunning = true
        return url
    }

    /// 停止录音并汇总本条笔记的真实结果。
    public func stop() -> (duration: TimeInterval, audioFileName: String, transcript: String, asrStatus: String) {
        guard isRunning else {
            return (0, "", currentTranscript, "manual")
        }
        let duration = Date().timeIntervalSince(startedAt ?? Date())
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognitionTask?.finish()
        audioFile = nil
        isRunning = false

        let status: String
        if !transcriptionEnabled {
            status = "unavailable"
        } else if didReportTranscriptionError {
            status = "partial"
        } else {
            status = "onDevice"
        }
        request = nil
        recognitionTask = nil
        recognizer = nil
        return (duration, audioFileName, currentTranscript, status)
    }

    /// 用户编辑后的文本要回填，避免下一帧 partial 结果覆盖手工修改。
    public func adoptManualTranscript(_ text: String) {
        currentTranscript = text
        transcriptionEnabled = false
        request = nil
        recognitionTask?.cancel()
        recognitionTask = nil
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
