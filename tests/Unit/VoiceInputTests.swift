import AppKit
import Foundation
import DurnCore
import DurnInputService
import DurnProtocol

/// K-030 语音输入真实性回归：
/// 移植自 YueliLibrary asrInputSanitize.ts / asrInputMerge.ts 的算法必须在 Swift 侧同语义，
/// 10~15/20 字口语断句与标点护栏必须真的生效，本地兜底没装时必须如实报告而不是伪造。
let voiceInputSuite = TestSuite(name: "VoiceInput", cases: [

    TestCase(name: "parameters_keep_10_15_20_hard_cap_order") {
        let p = DurnASRParameters.default.normalized()
        try expect(p.softBreathChars == 10, "正常口语下限必须是 10 字")
        try expect(p.targetPhraseChars == 15, "目标断句必须是 15 字")
        try expect(p.maxPhraseChars == 20, "理论上最长句子必须是 20 字")
        try expect(p.hardCapChars == 22, "YueliLibrary 的 22 字硬护栏必须保留")
        try expect(p.softBreathChars < p.targetPhraseChars
                   && p.targetPhraseChars < p.maxPhraseChars
                   && p.maxPhraseChars < p.hardCapChars, "阈值必须严格递增")
    },

    TestCase(name: "sanitize_collapses_exact_repeats_and_noise_bigrams") {
        let noisy = "今天天气今天天气今天天气很好"
        let result = DurnASRTextSanitizer.sanitize(noisy)
        try expect(!result.text.contains("今天天气今天天气今天天气"), "连续重复必须折叠")
        try expect(result.reasons.contains("exact_repeat") || result.reasons.contains("near_duplicate"),
                   "清洗必须记录真实命中原因")

        let withNoise = "今天天气真的很好你它所以我们决定出门"
        let cleaned = DurnASRTextSanitizer.removeIsolatedNoiseBigrams(withNoise)
        try expect(!cleaned.contains("你它"), "孤立噪声双字必须被删除")
        try expect(cleaned.contains("今天天气"), "正文汉字不能被改写")

        // 中英混排必须保留空格，纯中文必须去掉 ASR 插入的空格。
        try expectEqual(DurnASRTextSanitizer.sanitize("今 天 天 气").text, "今天天气")
        try expect(DurnASRTextSanitizer.isMostlyCJK("今天天气") , "纯中文应判为 CJK")
        try expect(!DurnASRTextSanitizer.isMostlyCJK("hello world"), "英文不应判为 CJK")
    },

    TestCase(name: "stream_merger_folds_stutter_and_commits_only_on_final") {
        var state = DurnASRMergeState()
        state = DurnASRStreamMerger.merge(state, hypothesis: "语", isFinal: false)
        state = DurnASRStreamMerger.merge(state, hypothesis: "语音", isFinal: false)
        state = DurnASRStreamMerger.merge(state, hypothesis: "语音输入", isFinal: false)
        try expectEqual(state.displayText, "语音输入")
        try expectEqual(state.baseText, "", "partial 阶段不能提前写进 base")
        state = DurnASRStreamMerger.merge(state, hypothesis: "语音输入", isFinal: true)
        try expectEqual(state.baseText, "语音输入")
        try expectEqual(state.partialText, "")

        let stutter = DurnASRStreamMerger.pickMonotonicPartial("ABCD", "ABCDABCDABCD")
        try expectEqual(stutter, "ABCD")
    },

    TestCase(name: "flush_decision_respects_10_15_20_budget") {
        let p = DurnASRParameters.default
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 9, elapsedMs: 0, vadEnded: false, force: false,
            parameters: p).reason, "hold")
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 15, elapsedMs: 0, vadEnded: false, force: false,
            parameters: p).reason, "target_15_chars")
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 20, elapsedMs: 0, vadEnded: false, force: false,
            parameters: p).reason, "max_20_chars")
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 22, elapsedMs: 0, vadEnded: false, force: false,
            parameters: p).reason, "hard_cap_chars")
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 3, elapsedMs: 0, vadEnded: true, force: false,
            parameters: p).reason, "vad_end")
        try expectEqual(DurnASRPhraseFlusher.decide(
            liveCharCount: 0, elapsedMs: 20_000, vadEnded: true, force: true,
            parameters: p).shouldFlush, false)
    },

    TestCase(name: "punctuator_inserts_comma_period_and_segments_long_offline_text") {
        let phrase = DurnASRPunctuator.punctuate("今天天气很好我们去公园散步然后顺便买水果")
        try expect(phrase.contains("，") || phrase.contains("。"), "长句必须补标点")
        try expectEqual(DurnASRPunctuator.punctuate("你去哪里吗"), "你去哪里吗？")
        try expectEqual(DurnASRPunctuator.punctuate("太好了"), "太好了！")

        let raw = "今天天气很好我们去公园散步然后顺便买点水果回来再一起吃个晚饭聊聊天"
        let segments = DurnASRPunctuator.segment(raw)
        try expect(segments.count >= 2, "离线整段文本必须按口语节奏切成多个短句")
        for sentence in segments {
            let count = Array(sentence).filter { !"，。！？；：,.!?;:\n ".contains($0) }.count
            try expect(count <= DurnASRParameters.default.maxPhraseChars,
                       "每个短句不能超过 20 字上限：\(sentence)")
        }
        try expect(segments.contains { $0.hasSuffix("。") || $0.hasSuffix("，") },
                   "切出的短句必须带标点")
    },

    TestCase(name: "transcript_buffer_dedups_paragraphs_and_edits") {
        let buffer = DurnASRTranscriptBuffer()
        buffer.append(phrase: "今天天气很好")
        buffer.append(phrase: "今天天气很好我们去公园")
        let text = buffer.currentText
        try expect(!text.contains("今天天气很好今天天气很好"),
                   "跨句重叠前缀必须去重，不能把同一段重复两次")
        for phrase in ["然后我们继续往前走", "接着看见了湖边的长椅", "于是坐下来休息片刻"] {
            buffer.append(phrase: phrase)
        }
        try expect(buffer.currentText.contains("\n\n"), "每 4 句应插入段落空行")
        buffer.setEdited("用户自己改过的全文")
        try expectEqual(buffer.currentText, "用户自己改过的全文")
        buffer.clear()
        try expectEqual(buffer.currentText, "")
        try expectEqual(buffer.sentences, 0)
    },

    TestCase(name: "backend_router_is_honest_about_system_first_and_local_fallback") {
        let resolution = DurnASRRouter.resolve()
        try expect(resolution.route == "system"
                   || resolution.route == "local-fallback"
                   || resolution.route == "unavailable", "路由必须是三种真实状态之一")
        try expectEqual(resolution.backend.identifier,
                        resolution.route == "system" ? "system"
                        : resolution.route == "local-fallback" ? "local" : "unavailable")
        let local = DurnLocalASRBackend()
        try expectEqual(local.status.available, local.binaryURL != nil && local.modelURL != nil,
                        "本地兜底可用性与真实文件检测必须一致，不能凭状态字符串谎报")
        if !local.status.available {
            try expect(local.status.detail.contains("本地兜底未安装"),
                       "未安装时必须明确写出「本地兜底未安装」")
        }
    },

    TestCase(name: "asr_helper_runs_whisper_without_blocking_caller") {
        // 本地离线 ASR 的启动 / 等待现在都在 `.voiceInput` helper 内；这里用真实
        // 可执行桩证明：调用线程在推理期间仍持续运行 RunLoop，结果从 helper 返回。
        guard let executable = DurnPluginWorkerHost.defaultExecutableURL() else {
            try expect(false, "durn-plugin-worker 未构建；test-unit.sh 应产出 helper")
            return
        }
        let host = DurnPluginWorkerHost(pluginID: .voiceInput, executableURL: executable)
        defer { host.shutdown(reason: "test end") }
        let root = NSTemporaryDirectory() + "/durn-asr-helper-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let binary = root + "/fake-whisper.sh"
        let model = root + "/fake-model.bin"
        let audio = root + "/fake.wav"
        let prefix = root + "/out"
        try """
        #!/bin/bash
        of=""
        while [[ $# -gt 0 ]]; do
          case "$1" in
            -of) of="$2"; shift 2;;
            *) shift;;
          esac
        done
        sleep 1.0
        printf '测试文本' > "$of.txt"
        """.write(toFile: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: binary)
        FileManager.default.createFile(atPath: model, contents: Data())
        FileManager.default.createFile(atPath: audio, contents: Data())

        let started = Date()
        var result: DurnPluginWorkerASRResult?
        var failure: Error?
        var done = false
        var ticks = 0
        Task {
            do {
                result = try await host.transcribe(DurnPluginWorkerASRPayload(
                    binaryPath: binary, modelPath: model,
                    audioPath: audio, outputPrefix: prefix, language: "zh"))
            } catch { failure = error }
            done = true
        }
        let deadline = Date().addingTimeInterval(10)
        while !done && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            ticks += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        if let failure { throw failure }
        try expect(done, "helper ASR 必须在 10s 内返回")
        try expectEqual(result?.text, "测试文本")
        try expect(elapsed >= 0.5, "必须真实等待子进程，实际 \(elapsed)s")
        try expect(ticks >= 5, "ASR 推理期间调用线程必须可运行，实际 tick=\(ticks)")
    },

    TestCase(name: "voice_session_resets_state_between_sessions") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        session.enter()
        try expect(session.isActive, "进入听写后状态必须为真")
        try expectEqual(session.previewText, "")
        try expectEqual(session.lastInsertedCount, 0)
        session.exitVoiceMode()
        try expectEqual(session.previewText, "",
                        "退出后本次预览必须清空，不跨会话残留")
        try expect(!session.isActive, "退出后状态必须为假")
    },

    TestCase(name: "voice_copy_is_user_facing_and_says_what_the_shortcut_does") {
        let all = DurnVoiceCopy.allUserFacing
        for term in DurnVoiceCopy.forbiddenTerms {
            try expect(!all.contains { $0.contains(term) },
                       "文案不能出现开发者术语：\(term)")
        }
        try expect(DurnVoiceCopy.listeningHint.contains("⌃⌥V"),
                   "结束方式必须直接写按键")
        try expect(DurnVoiceCopy.listeningHint.contains("Esc"),
                   "取消方式必须直接写按键")
        try expectEqual(DurnVoiceCopy.insertedTitle(3), "已插入 3 个字")
        try expect(DurnVoiceCopy.microphoneDeniedDetail.contains("系统设置"),
                   "权限失败必须告诉用户去哪里打开")
        try expect(!DurnVoiceCopy.noEngineDetail.contains("模型"),
                   "缺少识别能力时不要用「模型」这类内部说法")
    },

    TestCase(name: "dictation_previews_then_inserts_once_and_keeps_history") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-unit-" + UUID().uuidString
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
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-test.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = VoiceTestBackend(audioURL: audio)
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }

        var previews: [String] = []
        var inserts: [String] = []
        var finished = 0
        let observers = [
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.previewNotification, object: nil, queue: nil) { note in
                if let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String {
                    previews.append(text)
                }
            },
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.insertNotification, object: nil, queue: nil) { note in
                if let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String {
                    inserts.append(text)
                }
            },
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.finishedNotification, object: nil, queue: nil) { _ in
                finished += 1
            }
        ]
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        session.enter()
        session.startRecording()
        try expect(session.isRecording, "按下快捷键后必须立刻进入录音态")
        try expectEqual(session.hudState.phase, .listening)
        try expectEqual(session.hudState.actionTitle, "完成")

        backend.emitPartial("今天天气")
        backend.emitPartial("今天天气很好")
        try expect(previews.contains(where: { $0.contains("今天天气很好") }),
                   "识别中间结果必须以预览形式发出，而不是直接上屏（实际收到 \(previews)）")
        try expect(inserts.isEmpty, "还没结束时不能先往宿主里写文字")

        backend.stopTranscript = "今天天气很好"
        var done = false
        Task { @MainActor in
            await session.finish()
            done = true
        }
        try expect(waitUntil { done }, "结束听写必须在 3 秒内收尾")
        try expectEqual(finished, 1, "一次听写只能收尾一次")
        try expectEqual(inserts.count, 1, "确认后只上屏一次，不能和后续结果互相覆盖")
        try expect(inserts.first?.contains("今天天气很好") == true,
                   "上屏内容必须就是刚才说的话")
        try expect(previews.last == "", "上屏前必须清掉 marked text 预览")

        let notes = store.load()
        try expectEqual(notes.count, 1, "每次听写都要在录音笔里留一条可回查的记录")
        try expect(notes.first?.transcript.contains("今天天气很好") == true,
                   "听写记录必须保存真实文本")
        session.exitVoiceMode()
    },

    TestCase(name: "dictation_cancel_inserts_nothing_and_saves_no_history") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-cancel-" + UUID().uuidString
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
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-test.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = VoiceTestBackend(audioURL: audio)
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }

        var inserts: [String] = []
        let token = NotificationCenter.default.addObserver(
            forName: DurnVoiceInputActions.insertNotification, object: nil, queue: nil) { note in
            if let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String {
                inserts.append(text)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        session.enter()
        session.startRecording()
        backend.emitPartial("这句话不该上屏")
        session.exitVoiceMode()
        try expect(inserts.isEmpty, "取消听写不能把没确认的文字写进宿主")
        try expectEqual(session.previewText, "", "取消后预览必须清空")
        try expectEqual(store.load().count, 0, "取消的听写不该留下记录")
    },

    TestCase(name: "unavailable_recognizer_refuses_with_actionable_copy") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
        }
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestUnavailableResolution()
        session.backendFactory = { _ in
            VoiceTestBackend(audioURL: URL(fileURLWithPath: NSTemporaryDirectory()))
        }
        var finished = 0
        let token = NotificationCenter.default.addObserver(
            forName: DurnVoiceInputActions.finishedNotification, object: nil, queue: nil) { _ in
            finished += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        session.enter()
        session.startRecording()
        try expect(!session.isRecording, "没有识别能力时不能假装开始录音")
        try expectEqual(finished, 1, "失败必须立刻给出收尾信号，不能长时间无响应")
        try expectEqual(session.failure?.title, DurnVoiceCopy.noEngineTitle)
        try expect(session.failure?.detail.contains("系统设置") != true,
                   "不是权限问题时不要误导用户去改权限")
    },

    TestCase(name: "menu_has_one_voice_input_entry_with_real_action") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func count(_ title: String, in source: NSMenu) -> Int {
            var total = 0
            for item in source.items {
                if item.title == title { total += 1 }
                if let sub = item.submenu { total += count(title, in: sub) }
            }
            return total
        }
        try expectEqual(count("语音输入", in: menu), 1,
                        "语音输入在整棵菜单树里只能出现一次，不能和插件清单重复")
        var voiceItem: NSMenuItem?
        func find(_ source: NSMenu) {
            for item in source.items {
                if item.title == "语音输入" { voiceItem = item }
                if let sub = item.submenu { find(sub) }
            }
        }
        find(menu)
        let item = voiceItem
        try expect(item != nil, "缺少语音输入菜单项")
        guard let entry = item else { return }
        try expect(entry.action != nil && entry.isEnabled,
                   "语音输入必须有真实 action")
        try expect((entry.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                   "诊断菜单树语音输入 target 必须指向进程内端点")
        try expectEqual(entry.representedObject as? String, "voiceMode:toggle")
    },
])

// MARK: - 听写链路的最小假后端

/// 不碰麦克风，但完全走真实会话、通知与历史落库；用于验证交互顺序与去重。
final class VoiceTestBackend: DurnASRBackend {
    let identifier = "test"
    var status = DurnASRBackendStatus(
        identifier: "test", displayName: "测试听写", available: true,
        detail: "测试用识别通道", binaryPath: nil, modelPath: nil)

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    var stopTranscript = ""
    var stopStatus = "onDevice"
    private(set) var cancelled = false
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
    func cancel() { cancelled = true }

    func emitPartial(_ text: String) { onPartial?(text) }
    func emitFinal(_ text: String) { onFinal?(text) }
    func emitError(_ message: String) { onError?(message) }
}

func voiceTestCapability() -> DurnRecorderCapability {
    DurnRecorderCapability(
        microphoneStatus: "已授权", microphoneAuthorized: true,
        speechStatus: "已授权", speechAuthorized: true,
        inputDeviceNames: ["内置麦克风"], onDeviceASRAvailable: true,
        asrLocaleAvailable: true, storageWritable: true)
}

func voiceTestResolution() -> DurnASRRouter.Resolution {
    let status = DurnASRBackendStatus(
        identifier: "test", displayName: "测试听写", available: true,
        detail: "测试用识别通道", binaryPath: nil, modelPath: nil)
    return DurnASRRouter.Resolution(backend: status, system: status, local: status,
                                    route: "system", reason: "测试直连")
}

func voiceTestUnavailableResolution() -> DurnASRRouter.Resolution {
    let status = DurnASRBackendStatus(
        identifier: "unavailable", displayName: "无可用识别引擎", available: false,
        detail: "测试环境未安装任何识别通道", binaryPath: nil, modelPath: nil)
    return DurnASRRouter.Resolution(backend: status, system: status, local: status,
                                    route: "unavailable", reason: status.detail)
}

func waitUntil(_ limit: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(limit)
    while !condition(), Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}
