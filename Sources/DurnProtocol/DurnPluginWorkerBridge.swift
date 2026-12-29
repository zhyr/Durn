import Foundation

/// 主进程 ↔ 插件 helper 的桥接协议（JSON Lines）。
/// 主进程只负责请求、取消、超时和结果展示；抓屏 / OCR / 录屏 / 本地推理等
/// 真实执行都在 helper 进程内，helper 崩溃或被终止不会带走输入法主进程。
public enum DurnPluginWorkerOp: String, Codable, Sendable {
    case ping
    case screenshot
    case testSleep
    case recordingStart
    case recordingStop
    case recordingCancel
    case asr
    /// 语音采集 + 识别在 helper 内执行：主进程只发开始/停止/取消并接收流式事件。
    case voiceStart
    case voiceStop
    case voiceCancel
}

public enum DurnPluginWorkerResponseType: String, Codable, Sendable {
    case ready
    case progress
    case result
    case error
    case cancelled
}

public struct DurnPluginWorkerRect: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct DurnPluginWorkerScreenshotPayload: Codable, Equatable, Sendable {
    /// 抓屏输出路径；做纯 OCR 时可为空。
    public var outputPath: String?
    /// 已有 PNG 路径；填写时直接 OCR 该文件，不再抓屏。
    public var inputPath: String?
    /// 抓哪块屏幕；nil 表示主屏。框选可能落在外接屏，必须显式传入。
    public var displayID: UInt32?
    /// 裁剪区域（像素坐标）；nil 表示整屏。
    public var rect: DurnPluginWorkerRect?
    public var runOCR: Bool
    public var languages: [String]

    public init(outputPath: String? = nil,
                inputPath: String? = nil,
                displayID: UInt32? = nil,
                rect: DurnPluginWorkerRect? = nil,
                runOCR: Bool = false,
                languages: [String] = ["zh-Hans", "en-US"]) {
        self.outputPath = outputPath
        self.inputPath = inputPath
        self.displayID = displayID
        self.rect = rect
        self.runOCR = runOCR
        self.languages = languages
    }
}

public struct DurnPluginWorkerRecordingStartPayload: Codable, Equatable, Sendable {
    public var outputPath: String
    public var rect: DurnPluginWorkerRect?
    public var includeAudio: Bool
    /// 测试注入用；生产为 nil，helper 使用 /usr/sbin/screencapture。
    public var recorderPath: String?

    public init(outputPath: String,
                rect: DurnPluginWorkerRect? = nil,
                includeAudio: Bool = false,
                recorderPath: String? = nil) {
        self.outputPath = outputPath
        self.rect = rect
        self.includeAudio = includeAudio
        self.recorderPath = recorderPath
    }
}

public struct DurnPluginWorkerRecordingResult: Codable, Equatable, Sendable {
    public var path: String?
    public var exists: Bool
    public var bytes: Int64
    /// screencapture 子进程 PID；helper 崩溃后主进程据此兜底强杀。
    public var childPID: Int32?
    public var diagnostic: String
    public var forcedTermination: Bool
    public var durationMilliseconds: Int

    public init(path: String?, exists: Bool, bytes: Int64,
                childPID: Int32? = nil, diagnostic: String = "",
                forcedTermination: Bool = false,
                durationMilliseconds: Int = 0) {
        self.path = path
        self.exists = exists
        self.bytes = bytes
        self.childPID = childPID
        self.diagnostic = diagnostic
        self.forcedTermination = forcedTermination
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct DurnPluginWorkerASRPayload: Codable, Equatable, Sendable {
    public var binaryPath: String
    public var modelPath: String
    public var audioPath: String
    /// whisper 的 `-of` 前缀；helper 读取 `<prefix>.txt`。
    public var outputPrefix: String
    public var language: String

    public init(binaryPath: String, modelPath: String, audioPath: String,
                outputPrefix: String, language: String = "zh") {
        self.binaryPath = binaryPath
        self.modelPath = modelPath
        self.audioPath = audioPath
        self.outputPrefix = outputPrefix
        self.language = language
    }
}

public struct DurnPluginWorkerASRResult: Codable, Equatable, Sendable {
    /// whisper 写出的原始文本；清洗由主进程按既有 sanitizer 语义完成。
    public var text: String
    public var exitStatus: Int32
    public var diagnostic: String
    public var childPID: Int32?
    public var durationMilliseconds: Int

    public init(text: String, exitStatus: Int32, diagnostic: String = "",
                childPID: Int32? = nil, durationMilliseconds: Int = 0) {
        self.text = text
        self.exitStatus = exitStatus
        self.diagnostic = diagnostic
        self.childPID = childPID
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct DurnPluginWorkerVoiceStartPayload: Codable, Equatable, Sendable {
    /// helper 直接写这个路径；主进程在调用前就把录音笔里的文件名分配好，
    /// 因此 `start` 可以同步返回确定的音频 URL，不必等 helper 启动完。
    public var audioPath: String
    public var locale: String
    /// 是否只接受设备端识别。默认 true：与「音频不离开本机」的对外承诺一致，
    /// helper 拿不到设备端模型时如实报错，由主进程降级，而不是偷偷改成联网识别。
    public var requiresOnDevice: Bool
    /// 是否在 helper 内做识别。false 表示只采集：跳过识别器与语音识别授权，
    /// 由主进程拿录音文件走离线模型（`DurnLocalASRBackend` 的 whisper 推理）。
    public var transcribe: Bool
    /// 领域热词：helper 写进系统识别器的 `contextualStrings`，只影响召回提示。
    public var contextualStrings: [String]

    public init(audioPath: String, locale: String = "zh-CN",
                requiresOnDevice: Bool = true, transcribe: Bool = true,
                contextualStrings: [String] = []) {
        self.audioPath = audioPath
        self.locale = locale
        self.requiresOnDevice = requiresOnDevice
        self.transcribe = transcribe
        self.contextualStrings = contextualStrings
    }

    /// 缺字段按默认值解码：旧 helper / 桩进程不会因为新增开关被判成协议损坏。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        audioPath = try container.decode(String.self, forKey: .audioPath)
        locale = try container.decodeIfPresent(String.self, forKey: .locale) ?? "zh-CN"
        requiresOnDevice =
            try container.decodeIfPresent(Bool.self, forKey: .requiresOnDevice) ?? true
        transcribe = try container.decodeIfPresent(Bool.self, forKey: .transcribe) ?? true
        contextualStrings =
            try container.decodeIfPresent([String].self, forKey: .contextualStrings) ?? []
    }
}

public enum DurnPluginWorkerVoiceEventKind: String, Codable, Sendable {
    case started
    case partial
    case level
    case final
    case error
    case stopped
}

/// 语音事件：helper 只在真实发生时上报，不产生心跳或占位文本。
public struct DurnPluginWorkerVoiceEvent: Codable, Equatable, Sendable {
    public var kind: DurnPluginWorkerVoiceEventKind
    public var sessionID: String
    /// 整段识别文本（设备端识别给的是全文，不是增量）。
    public var text: String?
    public var isFinal: Bool
    public var level: Float
    /// 是否真的用了设备端模型；helper 不伪造 true。
    public var onDevice: Bool
    /// 机器可读错误码，主进程据此决定「降级进程内」还是「如实报错」：
    /// permissionDenied / onDeviceUnavailable / noInputDevice / engineStart /
    /// recognizerUnavailable / asrFailed / helperCrashed / helperDisabled。
    public var code: String?
    public var message: String?
    public var firstPartialMilliseconds: Int
    public var durationMilliseconds: Int
    /// helper 发出该事件时的毫秒时间戳（wall clock）。同一台机器上可直接用主进程的
    /// 到达时刻相减，测算「helper 发出 → 主进程收到」的跨进程投递延迟。
    public var emittedEpochMilliseconds: Double

    public init(kind: DurnPluginWorkerVoiceEventKind,
                sessionID: String,
                text: String? = nil,
                isFinal: Bool = false,
                level: Float = 0,
                onDevice: Bool = true,
                code: String? = nil,
                message: String? = nil,
                firstPartialMilliseconds: Int = 0,
                durationMilliseconds: Int = 0,
                emittedEpochMilliseconds: Double = 0) {
        self.kind = kind
        self.sessionID = sessionID
        self.text = text
        self.isFinal = isFinal
        self.level = level
        self.onDevice = onDevice
        self.code = code
        self.message = message
        self.firstPartialMilliseconds = firstPartialMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.emittedEpochMilliseconds = emittedEpochMilliseconds
    }

    /// 缺字段按默认值解码：桩 helper / 后续版本新增字段不能被当成协议损坏。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(DurnPluginWorkerVoiceEventKind.self, forKey: .kind)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text)
        isFinal = try container.decodeIfPresent(Bool.self, forKey: .isFinal) ?? false
        level = try container.decodeIfPresent(Float.self, forKey: .level) ?? 0
        onDevice = try container.decodeIfPresent(Bool.self, forKey: .onDevice) ?? true
        code = try container.decodeIfPresent(String.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        firstPartialMilliseconds =
            try container.decodeIfPresent(Int.self, forKey: .firstPartialMilliseconds) ?? 0
        durationMilliseconds =
            try container.decodeIfPresent(Int.self, forKey: .durationMilliseconds) ?? 0
        emittedEpochMilliseconds =
            try container.decodeIfPresent(Double.self, forKey: .emittedEpochMilliseconds) ?? 0
    }
}

public struct DurnPluginWorkerRequest: Codable, Sendable {
    public var id: String
    public var op: DurnPluginWorkerOp
    public var screenshot: DurnPluginWorkerScreenshotPayload?
    public var recording: DurnPluginWorkerRecordingStartPayload?
    public var asr: DurnPluginWorkerASRPayload?
    public var voice: DurnPluginWorkerVoiceStartPayload?
    /// voiceStop / voiceCancel 要作用的会话；voiceStart 用请求 id 作为会话 id。
    public var sessionID: String?
    public var sleepMilliseconds: Int?

    public init(id: String = UUID().uuidString,
                op: DurnPluginWorkerOp,
                screenshot: DurnPluginWorkerScreenshotPayload? = nil,
                recording: DurnPluginWorkerRecordingStartPayload? = nil,
                asr: DurnPluginWorkerASRPayload? = nil,
                voice: DurnPluginWorkerVoiceStartPayload? = nil,
                sessionID: String? = nil,
                sleepMilliseconds: Int? = nil) {
        self.id = id
        self.op = op
        self.screenshot = screenshot
        self.recording = recording
        self.asr = asr
        self.voice = voice
        self.sessionID = sessionID
        self.sleepMilliseconds = sleepMilliseconds
    }
}

public struct DurnPluginWorkerScreenshotResult: Codable, Equatable, Sendable {
    public var path: String?
    public var width: Int
    public var height: Int
    public var ocrText: String
    public var ocrLines: [String]
    public var durationMilliseconds: Int

    public init(path: String?, width: Int, height: Int,
                ocrText: String, ocrLines: [String],
                durationMilliseconds: Int) {
        self.path = path
        self.width = width
        self.height = height
        self.ocrText = ocrText
        self.ocrLines = ocrLines
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct DurnPluginWorkerResponse: Codable, Sendable {
    public var id: String?
    public var type: DurnPluginWorkerResponseType
    public var message: String?
    public var screenshot: DurnPluginWorkerScreenshotResult?
    public var recording: DurnPluginWorkerRecordingResult?
    public var asr: DurnPluginWorkerASRResult?
    public var voice: DurnPluginWorkerVoiceEvent?
    /// 正在执行的子进程 PID。helper 用 progress 提前上报，崩溃后主进程可兜底强杀。
    public var childPID: Int32?

    public init(id: String? = nil,
                type: DurnPluginWorkerResponseType,
                message: String? = nil,
                screenshot: DurnPluginWorkerScreenshotResult? = nil,
                recording: DurnPluginWorkerRecordingResult? = nil,
                asr: DurnPluginWorkerASRResult? = nil,
                voice: DurnPluginWorkerVoiceEvent? = nil,
                childPID: Int32? = nil) {
        self.id = id
        self.type = type
        self.message = message
        self.screenshot = screenshot
        self.recording = recording
        self.asr = asr
        self.voice = voice
        self.childPID = childPID
    }
}

public enum DurnPluginWorkerError: Error, Equatable, Sendable {
    case executableMissing
    case launchFailed(String)
    case timeout
    case cancelled
    case disabled
    case helperCrashed(String)
    case helperError(String)
    case invalidResponse(String)
    /// helper 内的语音能力拿不到（权限 / 设备端模型 / 输入设备）：带机器可读错误码，
    /// 主进程据此决定降级到进程内实现，而不是让功能消失。
    case voiceUnavailable(code: String, message: String)

    public var localizedDescription: String {
        switch self {
        case .executableMissing: return "插件隔离进程不存在"
        case .launchFailed(let message): return "插件进程启动失败：\(message)"
        case .timeout: return "插件请求超时，已终止后台工作"
        case .cancelled: return "插件请求已取消"
        case .disabled: return "插件已禁用"
        case .helperCrashed(let message): return "插件进程崩溃：\(message)"
        case .helperError(let message): return "插件执行失败：\(message)"
        case .invalidResponse(let message): return "插件返回无效结果：\(message)"
        case .voiceUnavailable(let code, let message): return "语音隔离进程不可用（\(code)）：\(message)"
        }
    }
}

/// JSON Lines 编解码：主进程与 helper 共用，避免协议漂移。
public enum DurnPluginWorkerCodec {
    public static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = try? encoder.encode(value)
        data?.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        try? JSONDecoder().decode(type, from: line)
    }
}
