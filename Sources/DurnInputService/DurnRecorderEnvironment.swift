import AVFoundation
import Foundation
import Speech

/// 界面 1 的「检测权限 / 设备 / 可用性」结果。
/// 每一项都来自系统 API 的真实状态，不做任何乐观假设。
public struct DurnRecorderCapability: Equatable, Codable {
    public var microphoneStatus: String
    public var microphoneAuthorized: Bool
    public var speechStatus: String
    public var speechAuthorized: Bool
    public var inputDeviceNames: [String]
    public var onDeviceASRAvailable: Bool
    public var asrLocaleAvailable: Bool
    public var storageWritable: Bool

    public init(
        microphoneStatus: String,
        microphoneAuthorized: Bool,
        speechStatus: String,
        speechAuthorized: Bool,
        inputDeviceNames: [String],
        onDeviceASRAvailable: Bool,
        asrLocaleAvailable: Bool,
        storageWritable: Bool
    ) {
        self.microphoneStatus = microphoneStatus
        self.microphoneAuthorized = microphoneAuthorized
        self.speechStatus = speechStatus
        self.speechAuthorized = speechAuthorized
        self.inputDeviceNames = inputDeviceNames
        self.onDeviceASRAvailable = onDeviceASRAvailable
        self.asrLocaleAvailable = asrLocaleAvailable
        self.storageWritable = storageWritable
    }

    public var hasInputDevice: Bool { !inputDeviceNames.isEmpty }

    /// 可以开始录音的最低条件：麦克风授权 + 有输入设备 + 目录可写。
    /// 语音识别授权 / 本机模型只决定「有没有自动转写」，不阻塞录音频本身。
    public var canRecord: Bool {
        microphoneAuthorized && hasInputDevice && storageWritable
    }

    public var canTranscribe: Bool {
        canRecord && speechAuthorized && asrLocaleAvailable && onDeviceASRAvailable
    }

    /// 不能开始录音时给用户看的具体原因；不吞错、不泛泛说「不可用」。
    public var blockingReason: String {
        if !microphoneAuthorized { return "麦克风未授权：\(microphoneStatus)" }
        if !hasInputDevice { return "未检测到任何音频输入设备" }
        if !storageWritable { return "本机录音目录不可写" }
        return ""
    }

    /// 录音可用但转写不可用时的诚实说明。
    public var transcriptionNotice: String {
        if canTranscribe { return "本机语音转写可用 · 全程不联网" }
        if !speechAuthorized { return "语音识别未授权，当前状态 \(speechStatus)，将只保存音频与手动文本" }
        if !asrLocaleAvailable { return "系统未提供中文语音识别器：将只保存音频与手动文本" }
        if !onDeviceASRAvailable { return "本机中文语音模型未就绪：将只保存音频与手动文本，不使用在线识别" }
        return "转写不可用：将只保存音频与手动文本"
    }

    /// 四行检测清单，供 UI 直接渲染。
    public var checklist: [(String, Bool, String)] {
        [
            ("麦克风权限", microphoneAuthorized, microphoneStatus),
            ("音频输入设备", hasInputDevice,
             inputDeviceNames.isEmpty ? "未检测到" : inputDeviceNames.joined(separator: " · ")),
            ("本机中文转写模型", canTranscribe,
             onDeviceASRAvailable ? (speechAuthorized ? "已就绪 · 不联网" : speechStatus) : "未就绪"),
            ("本机存储目录", storageWritable, storageWritable ? "可写" : "不可写")
        ]
    }
}

public enum DurnRecorderEnvironment {
    /// 同步探测：不弹系统授权框，只读取当前状态，供窗口每次显示时刷新。
    public static func probe(store: DurnRecorderStore = DurnRecorderStore()) -> DurnRecorderCapability {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        // .microphone / .external 设备类型是 macOS 14+；部署基线 12.0 用内建麦克风兜底，
        // 两个分支都来自真实系统枚举，不硬编码设备名。
        let deviceNames: [String]
        if #available(macOS 14.0, *) {
            deviceNames = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external],
                mediaType: .audio,
                position: .unspecified
            ).devices.map(\.localizedName)
        } else {
            deviceNames = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInMicrophone],
                mediaType: .audio,
                position: .unspecified
            ).devices.map(\.localizedName)
        }
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        var onDevice = false
        if #available(macOS 13.0, *) {
            onDevice = recognizer?.supportsOnDeviceRecognition ?? false
        }
        return DurnRecorderCapability(
            microphoneStatus: describe(mic),
            microphoneAuthorized: mic == .authorized,
            speechStatus: describe(speech),
            speechAuthorized: speech == .authorized,
            inputDeviceNames: deviceNames,
            onDeviceASRAvailable: onDevice,
            asrLocaleAvailable: recognizer != nil,
            storageWritable: store.canWrite()
        )
    }

    /// 异步申请麦克风 + 语音识别授权。两者都只向系统申请，不发起任何网络请求。
    /// 申请完成后重新探测，回调一定在主线程执行。
    public static func requestAuthorization(
        store: DurnRecorderStore = DurnRecorderStore(),
        completion: @escaping (DurnRecorderCapability) -> Void
    ) {
        let group = DispatchGroup()
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            group.enter()
            AVCaptureDevice.requestAccess(for: .audio) { _ in group.leave() }
        }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            group.enter()
            SFSpeechRecognizer.requestAuthorization { _ in group.leave() }
        }
        group.notify(queue: .main) { completion(probe(store: store)) }
    }

    public static func describe(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝，请到系统设置开启"
        case .restricted: return "受系统限制"
        @unknown default: return "未知状态"
        }
    }

    public static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝，请到系统设置开启"
        case .restricted: return "受系统限制"
        @unknown default: return "未知状态"
        }
    }
}
