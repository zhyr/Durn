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
    /// 裁剪区域（像素坐标）；nil 表示整屏。
    public var rect: DurnPluginWorkerRect?
    public var runOCR: Bool
    public var languages: [String]

    public init(outputPath: String? = nil,
                inputPath: String? = nil,
                rect: DurnPluginWorkerRect? = nil,
                runOCR: Bool = false,
                languages: [String] = ["zh-Hans", "en-US"]) {
        self.outputPath = outputPath
        self.inputPath = inputPath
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

public struct DurnPluginWorkerRequest: Codable, Sendable {
    public var id: String
    public var op: DurnPluginWorkerOp
    public var screenshot: DurnPluginWorkerScreenshotPayload?
    public var recording: DurnPluginWorkerRecordingStartPayload?
    public var asr: DurnPluginWorkerASRPayload?
    public var sleepMilliseconds: Int?

    public init(id: String = UUID().uuidString,
                op: DurnPluginWorkerOp,
                screenshot: DurnPluginWorkerScreenshotPayload? = nil,
                recording: DurnPluginWorkerRecordingStartPayload? = nil,
                asr: DurnPluginWorkerASRPayload? = nil,
                sleepMilliseconds: Int? = nil) {
        self.id = id
        self.op = op
        self.screenshot = screenshot
        self.recording = recording
        self.asr = asr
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
    /// 正在执行的子进程 PID。helper 用 progress 提前上报，崩溃后主进程可兜底强杀。
    public var childPID: Int32?

    public init(id: String? = nil,
                type: DurnPluginWorkerResponseType,
                message: String? = nil,
                screenshot: DurnPluginWorkerScreenshotResult? = nil,
                recording: DurnPluginWorkerRecordingResult? = nil,
                asr: DurnPluginWorkerASRResult? = nil,
                childPID: Int32? = nil) {
        self.id = id
        self.type = type
        self.message = message
        self.screenshot = screenshot
        self.recording = recording
        self.asr = asr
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
