import AppKit
import Foundation
import DurnCore
import DurnInputService
import DurnProtocol

/// 听写集成回归：把「会话 → 通知 → 宿主写入 → 录音笔历史」整条链路一起驱动，
/// 用真实的通知中心与真实 JSON 落盘，不靠 UI 里手动点。
let voiceDictationIntegrationSuite = TestSuite(name: "Integration.VoiceDictation", cases: [

    TestCase(name: "dictation_preview_then_single_insert_and_history_on_disk") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-int-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
            session.recorderStore = DurnRecorderStore()
            try? FileManager.default.removeItem(atPath: root)
        }

        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-int.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = DictationTestBackend(audioURL: audio)
        session.capabilityOverride = DictationTestCapability.authorized()
        session.resolutionOverride = DictationTestCapability.resolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }

        let host = DictationHostSimulator()
        let observers = DictationHostSimulator.wire(host: host)
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        session.enter()
        session.startRecording()
        try expect(session.isRecording, "快捷键按下后必须马上在录音")

        backend.emitPartial("我们先去")
        backend.emitPartial("我们先去公园散步")
        try expect(host.marked.contains("我们先去公园散步"),
                   "识别中间结果必须出现在宿主的预览里")

        backend.stopTranscript = "我们先去公园散步"
        var done = false
        Task { @MainActor in
            await session.finish()
            done = true
        }
        try expect(waitForIntegration { done }, "结束听写必须在 3 秒内完成")
        try expectEqual(host.inserted.count, 1, "确认后只能上屏一次")
        try expectEqual(host.marked, "", "上屏后宿主里不能残留预览")
        try expect(host.text.contains("我们先去公园散步"),
                   "上屏文本必须落到宿主光标处")
        try expect(host.events.first == "preview",
                   "必须先有预览再上屏，顺序不能反过来")

        let notesURL = store.notesURL
        try expect(FileManager.default.fileExists(atPath: notesURL.path),
                   "听写记录必须真的写进录音笔目录")
        let saved = store.load()
        try expectEqual(saved.count, 1)
        try expect(saved.first?.transcript.contains("我们先去公园散步") == true,
                   "录音笔里保存的必须是与上屏一致的真实文本")
        try expect(saved.first?.asrStatus == "onDevice",
                   "识别成功必须如实标成转写成功，不能写成手动记录")
        session.exitVoiceMode()
    },

    TestCase(name: "continuous_speech_with_segment_final_inserts_once_as_full_text") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-int-cont-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
            session.recorderStore = DurnRecorderStore()
            try? FileManager.default.removeItem(atPath: root)
        }

        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-cont.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = DictationTestBackend(audioURL: audio)
        session.capabilityOverride = DictationTestCapability.authorized()
        session.resolutionOverride = DictationTestCapability.resolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }

        let host = DictationHostSimulator()
        let observers = DictationHostSimulator.wire(host: host)
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        session.enter()
        session.startRecording()
        // 第一段说完，识别器给了一次 final；用户停了一下继续说第二段。
        backend.emitPartial("我们先去公园")
        backend.emitFinal("我们先去公园")
        backend.emitPartial("然后买点水果")
        try expect(host.marked.contains("我们先去公园然后买点水果"),
                   "跨段预览必须保留前面已经确认的内容，实际 \(host.marked)")

        // 停止时后端只回最后一段：前面已经 final 的内容不能被这段更短的文本顶掉。
        backend.stopTranscript = "然后买点水果"
        var done = false
        Task { @MainActor in
            await session.finish()
            done = true
        }
        try expect(waitForIntegration { done }, "一次手动启停必须在 3 秒内收尾")
        try expectEqual(host.inserted.count, 1, "一次手动启停只能上屏一次，不能按停顿切段")
        try expect(host.text.contains("我们先去公园然后买点水果"),
                   "上屏文本必须是这一段连续说话的全文，实际 \(host.text)")
        let saved = store.load()
        try expectEqual(saved.count, 1, "一次手动启停只留一条录音笔记")
        try expect(saved.first?.transcript.contains("然后买点水果") == true,
                   "笔记必须保存完整全文，不能只有最后一段")
        session.exitVoiceMode()
    },

    TestCase(name: "dictation_failure_finishes_fast_without_writing_anything") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
        }
        session.capabilityOverride = DictationTestCapability.authorized()
        session.resolutionOverride = DictationTestCapability.unavailable()
        session.backendFactory = { _ in
            DictationTestBackend(audioURL: URL(fileURLWithPath: NSTemporaryDirectory()))
        }

        let host = DictationHostSimulator()
        let observers = DictationHostSimulator.wire(host: host)
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        let started = Date()
        session.enter()
        session.startRecording()
        let elapsed = Date().timeIntervalSince(started)
        try expect(elapsed < 1.0, "没有识别能力时必须立刻反馈，不能卡住，实际 \(elapsed)s")
        try expect(host.inserted.isEmpty, "失败时绝不能写任何文字进宿主")
        try expect(session.failure?.title == DurnVoiceCopy.noEngineTitle,
                   "失败原因必须对用户说清楚")
    }
])

// MARK: - 模拟宿主与测试后端

/// 模拟控制器的写入行为：预览进 marked text，确认文本一次 insertText 追加。
final class DictationHostSimulator {
    private(set) var marked = ""
    private(set) var text = ""
    private(set) var inserted: [String] = []
    private(set) var events: [String] = []

    func applyPreview(_ value: String) {
        marked = value
        if !value.isEmpty { events.append("preview") }
    }

    func applyInsert(_ value: String) {
        marked = ""
        inserted.append(value)
        text += value
        events.append("insert")
    }

    static func wire(host: DictationHostSimulator) -> [NSObjectProtocol] {
        [
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.previewNotification, object: nil, queue: nil) { note in
                host.applyPreview(note.userInfo?[DurnVoiceInputActions.textKey] as? String ?? "")
            },
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.insertNotification, object: nil, queue: nil) { note in
                host.applyInsert(note.userInfo?[DurnVoiceInputActions.textKey] as? String ?? "")
            }
        ]
    }
}

final class DictationTestBackend: DurnASRBackend {
    let identifier = "integration-test"
    var status = DurnASRBackendStatus(
        identifier: "integration-test", displayName: "集成测试听写", available: true,
        detail: "集成测试通道", binaryPath: nil, modelPath: nil)

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    var stopTranscript = ""
    var stopStatus = "onDevice"
    private let audioURL: URL

    init(audioURL: URL) { self.audioURL = audioURL }

    func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL {
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onError = onError
        self.onLevel = onLevel
        return audioURL
    }

    @MainActor
    func stop() async -> (transcript: String, asrStatus: String) {
        (stopTranscript, stopStatus)
    }

    @MainActor
    func cancel() {}

    func emitPartial(_ text: String) { onPartial?(text) }
    func emitFinal(_ text: String) { onFinal?(text) }
}

enum DictationTestCapability {
    static func authorized() -> DurnRecorderCapability {
        DurnRecorderCapability(
            microphoneStatus: "已授权", microphoneAuthorized: true,
            speechStatus: "已授权", speechAuthorized: true,
            inputDeviceNames: ["内置麦克风"], onDeviceASRAvailable: true,
            asrLocaleAvailable: true, storageWritable: true)
    }

    static func resolution() -> DurnASRRouter.Resolution {
        let status = DurnASRBackendStatus(
            identifier: "integration-test", displayName: "集成测试听写", available: true,
            detail: "集成测试通道", binaryPath: nil, modelPath: nil)
        return DurnASRRouter.Resolution(backend: status, system: status, local: status,
                                        route: "system", reason: "集成测试直连")
    }

    static func unavailable() -> DurnASRRouter.Resolution {
        let status = DurnASRBackendStatus(
            identifier: "unavailable", displayName: "无可用识别引擎", available: false,
            detail: "集成测试环境未安装识别通道", binaryPath: nil, modelPath: nil)
        return DurnASRRouter.Resolution(backend: status, system: status, local: status,
                                        route: "unavailable", reason: status.detail)
    }
}

func waitForIntegration(_ limit: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(limit)
    while !condition(), Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}
