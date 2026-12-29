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

    TestCase(name: "continuous_speech_merges_across_finals_into_one_text") {
        // 一次手动启停里说了多句：系统识别每段都会给一次 final。
        // 正确口径是 final 并入 committed、当前句 partial 只覆盖 live，全文单调增长。
        let accumulator = DurnASRUtteranceAccumulator()
        try expectEqual(accumulator.consume("我们今天下午", isFinal: false), "我们今天下午")
        _ = accumulator.consume("我们今天下午三点", isFinal: false)
        try expectEqual(accumulator.consume("我们今天下午三点", isFinal: true), "我们今天下午三点")
        // 停顿后继续说：新的一段识别任务从空 partial 开始，不能覆盖前面已经 final 的内容。
        try expectEqual(accumulator.consume("开会讨论方案", isFinal: false),
                        "我们今天下午三点开会讨论方案")
        _ = accumulator.consume("开会讨论方案和排期", isFinal: false)
        try expectEqual(accumulator.consume("开会讨论方案和排期", isFinal: true),
                        "我们今天下午三点开会讨论方案和排期")
        try expectEqual(accumulator.committedText, "我们今天下午三点开会讨论方案和排期")
        try expectEqual(accumulator.liveText, "")

        // 两段 final 的边界有重叠时只保留一份，不能叠成「讨论排期讨论排期」。
        let overlap = DurnASRUtteranceAccumulator()
        _ = overlap.consume("我们先讨论排期", isFinal: true)
        try expectEqual(overlap.consume("讨论排期然后分工", isFinal: true), "我们先讨论排期然后分工")
        try expect(!overlap.text.contains("讨论排期讨论排期"), "跨段重叠不能重复：\(overlap.text)")
        accumulator.reset()
        try expectEqual(accumulator.text, "", "reset 后必须真的清空，不跨会话残留")
    },

    TestCase(name: "dictation_stop_timeout_ends_with_explicit_failure") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-timeout-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
            session.recorderStore = DurnRecorderStore()
            session.stopTimeout = 8
            try? FileManager.default.removeItem(atPath: root)
        }
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-timeout.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = HangingStopBackend(audioURL: audio)
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }
        session.stopTimeout = 0.4

        var inserts: [String] = []
        var finished = 0
        let observers = [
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
        let started = Date()
        var done = false
        Task { @MainActor in
            await session.finish()
            done = true
        }
        try expect(waitUntil { done }, "后端 stop 永不返回时，会话也必须在超时内收尾")
        let elapsed = Date().timeIntervalSince(started)
        try expect(elapsed < 3, "收尾必须由硬超时终结，实际 \(elapsed)s")
        try expectEqual(finished, 1, "超时也要且只能收尾一次")
        try expect(inserts.isEmpty, "没拿到最终文本时绝不能上屏半截内容")
        try expectEqual(session.failure?.title, DurnVoiceCopy.recognitionTimeoutTitle)
        try expect(!session.isStopping, "超时后不能停留在等待态，否则悬浮条会一直转")
        try expectEqual(session.hudState.phase, .failed)
        try expectEqual(store.load().count, 0, "没有文本就不该留下空的历史记录")
    },

    TestCase(name: "dictation_stop_timeout_keeps_visible_preview_instead_of_dropping_speech") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-timeout-preview-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
            session.recorderStore = DurnRecorderStore()
            session.stopTimeout = 8
            try? FileManager.default.removeItem(atPath: root)
        }
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-timeout-preview.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = HangingStopBackend(audioURL: audio)
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in backend }
        session.stopTimeout = 0.4

        var inserts: [String] = []
        var finished = 0
        let observers = [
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
        backend.emitPartial("这句话已经出现在预览里")
        var done = false
        Task { @MainActor in
            await session.finish()
            done = true
        }
        try expect(waitUntil { done }, "超时也必须收尾")
        try expectEqual(finished, 1)
        try expectEqual(inserts.count, 1, "用户已经看见的预览不能因为收尾超时被丢掉")
        try expect(inserts.first?.contains("这句话已经出现在预览里") == true,
                   "上屏的必须就是刚才预览里的真实识别结果")
        try expectEqual(store.load().count, 1, "上屏过的内容必须留一条可回查记录")
    },

    TestCase(name: "note_audio_names_unique_within_same_second") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-noteid-" + UUID().uuidString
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
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-noteid.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let box = NoteIDBox()
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in
            let backend = VoiceTestBackend(audioURL: audio)
            backend.stopTranscript = "测试文本"
            backend.onStart = { noteID in box.append(noteID) }
            return backend
        }

        session.enter()
        session.startRecording()
        var done = false
        Task { @MainActor in await session.finish(); done = true }
        try expect(waitUntil { done }, "第一次听写必须收尾")
        session.startRecording()
        done = false
        Task { @MainActor in await session.finish(); done = true }
        try expect(waitUntil { done }, "第二次听写必须收尾")
        let ids = box.values
        try expectEqual(ids.count, 2, "两次手动听写应各自开始一次")
        try expect(Set(ids).count == 2, "同一秒内的两次听写不能共用音频文件名：\(ids)")
        try expectEqual(store.load().count, 2, "两次听写各留一条记录，不能合并也不能丢失")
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

    TestCase(name: "mixed_spacing_only_collapses_spaces_between_chinese") {
        // 中文语音会在每个字之间插空格：汉字之间的空格必须去掉。
        try expectEqual(DurnASRTextSanitizer.sanitize("今 天 天 气").text, "今天天气")
        // 中文句子里夹英文术语时，术语内部的空格是语义，不能被中文占比一起吞掉。
        try expectEqual(
            DurnASRTextSanitizer.sanitize("我们 今天 用 Claude Code 写代码").text,
            "我们今天用 Claude Code 写代码")
        try expectEqual(
            DurnASRTextSanitizer.sanitize("把 foo bar 改成 fooBar").text,
            "把 foo bar 改成 fooBar")
        try expectEqual(
            DurnASRTextSanitizer.sanitize("请 把 main.ts 里的 getUserID 改掉").text,
            "请把 main.ts 里的 getUserID 改掉")
        // 连续空白折叠成一个，首尾空白去掉。
        try expectEqual(DurnASRTextMerge.normalizeSpacing("  Claude   Code  "), "Claude Code")
        try expectEqual(DurnASRTextMerge.normalizeSpacing("通 过 MCP 调 用"), "通过 MCP 调用")
        try expectEqual(DurnASRTextMerge.normalizeSpacing("第一段\n\n第二段"), "第一段\n第二段")
    },

    TestCase(name: "late_finish_from_cancelled_session_never_touches_new_session") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        let root = NSTemporaryDirectory() + "/durn-voice-generation-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer {
            session.exitVoiceMode()
            session.capabilityOverride = nil
            session.resolutionOverride = nil
            session.backendFactory = nil
            session.recorderStore = DurnRecorderStore()
            session.stopTimeout = 8
            try? FileManager.default.removeItem(atPath: root)
        }
        let audio = URL(fileURLWithPath: root).appendingPathComponent("voice-generation.wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())

        let first = DeferredStopBackend(audioURL: audio)
        let second = DeferredStopBackend(audioURL: audio)
        var current = first
        session.capabilityOverride = voiceTestCapability()
        session.resolutionOverride = voiceTestResolution()
        session.recorderStore = store
        session.backendFactory = { _ in current }
        session.stopTimeout = 5

        var finished = 0
        var inserts: [String] = []
        let observers = [
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.finishedNotification, object: nil, queue: nil) { _ in
                finished += 1
            },
            NotificationCenter.default.addObserver(
                forName: DurnVoiceInputActions.insertNotification, object: nil, queue: nil) { note in
                if let text = note.userInfo?[DurnVoiceInputActions.textKey] as? String {
                    inserts.append(text)
                }
            }
        ]
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        // 旧会话：停止挂起在识别中
        session.enter()
        session.startRecording()
        first.emitPartial("旧会话内容")
        var oldFinishDone = false
        Task { @MainActor in await session.finish(); oldFinishDone = true }
        try expect(waitUntil { first.hasPendingStop }, "旧会话必须停在等待识别结果")

        // 取消旧会话，立刻开始新会话
        session.exitVoiceMode()
        current = second
        session.enter()
        session.startRecording()
        try expect(session.isRecording, "新会话必须真的在录音")

        // 旧识别结果此时才回来：不得结束 / 污染新会话
        first.release("旧会话迟到结果")
        _ = waitUntil(0.3) { oldFinishDone }
        try expect(session.isActive, "旧会话的迟到收尾不能退出新会话")
        try expect(session.isRecording, "旧会话的迟到收尾不能停止新会话的录音")
        try expectEqual(finished, 0, "旧会话的迟到收尾不能再发一次 finished")
        try expect(inserts.isEmpty, "旧会话的迟到结果不能上屏")

        // 新会话自己正常收尾一次
        second.stopResult = "新会话内容"
        var newFinishDone = false
        Task { @MainActor in await session.finish(); newFinishDone = true }
        try expect(waitUntil { newFinishDone }, "新会话必须能正常收尾")
        try expectEqual(finished, 1, "只有新会话可以发一次 finished")
        try expectEqual(inserts.count, 1, "只有新会话可以上屏一次")
        try expect(inserts.first?.contains("新会话内容") == true, "上屏的必须是新会话内容")
    },

    TestCase(name: "voice_terms_restore_known_spelling_without_touching_identifiers") {
        let lexicon = DurnVoiceTermLexicon.default
        // 词典里声明过的专名：恢复标准大小写与写法。
        try expectEqual(
            lexicon.normalize("通过 codex agent 调用 mcp 服务和 rag 引擎").text,
            "通过 Codex Agent 调用 MCP 服务和 RAG 引擎")
        try expectEqual(lexicon.normalize("用 graph rag 做检索").text, "用 GraphRAG 做检索")
        try expectEqual(lexicon.normalize("提一个 pr 再 merge").text, "提一个 pull request 再 merge")
        // 文件名 / 路径不能被按后缀误伤：main.swift 里的 swift 不是语言名。
        try expectEqual(lexicon.normalize("打开 main.swift 和 main.ts").text, "打开 main.swift 和 main.ts")
        try expectEqual(lexicon.normalize("把 /src/main.ts 打开").text, "把 /src/main.ts 打开")
        // 未知标识符不猜大小写：getuserid / foo_bar / camelCase 原样保留。
        try expectEqual(lexicon.normalize("把 getuserid 改成 foo_bar").text,
                        "把 getuserid 改成 foo_bar")
        try expectEqual(lexicon.normalize("fooBar 不动").text, "fooBar 不动")
        // 已声明过的词不重复替换，也不扩写。
        try expectEqual(lexicon.normalize("MCP 和 MCP").text, "MCP 和 MCP")
    },

    TestCase(name: "voice_terms_load_from_local_hotword_file") {
        let lexicon = DurnVoiceTermLexicon.default.merging([
            DurnVoiceTerm(canonical: "getUserID", aliases: ["盖特油泽ID"]),
            DurnVoiceTerm(canonical: "Durn", aliases: ["德恩"])
        ])
        try expectEqual(lexicon.normalize("把盖特油泽ID改成德恩").text, "把getUserID改成Durn")
        // 别名只作为字面串命中，不做同音扩展。
        try expectEqual(lexicon.normalize("把盖特改成别的").text, "把盖特改成别的")
        // contextualStrings 只给标准写法，路径类项不进识别提示。
        let strings = lexicon.contextualStrings()
        try expect(strings.contains("MCP"), "热词必须包含标准写法")
        try expect(strings.contains("getUserID"), "用户热词必须参与识别提示")
        try expect(!strings.contains { $0.contains("/") }, "路径不该进识别热词")

        let parsed = DurnVoiceHotwordParser.parse("""
        # 注释行
        MCP
        getUserID=>盖特油泽ID
        GraphRAG=>Graph RAG|graph rag
        """)
        try expectEqual(parsed.count, 3, "热词文件解析必须跳过注释与空行")
        try expectEqual(parsed[1].canonical, "getUserID")
        try expectEqual(parsed[1].aliases, ["盖特油泽ID"])
        try expectEqual(parsed[2].aliases, ["Graph RAG", "graph rag"])
    },

    TestCase(name: "asr_sanitizer_never_rewrites_ascii_identifiers") {
        // v0.1.41 的近重复折叠会把 xcode 当成 code 的重复、把 javascript 当成 script 的重复。
        try expectEqual(
            DurnASRTextSanitizer.sanitize("在 vs code 和 xcode 里都试过").text,
            "在 vs code 和 xcode 里都试过")
        try expectEqual(
            DurnASRTextSanitizer.sanitize("前端是 typescript 加 javascript").text,
            "前端是 typescript 加 javascript")
        // 中文口语重复与噪声仍然要收掉。
        try expectEqual(
            DurnASRTextSanitizer.sanitize("这个接口这个接口有点慢你它所以先跳过").text,
            "这个接口有点慢所以先跳过")
        // 纯英文句子不补中文标点，代码片段原样保留。
        let punctuated = DurnASRPunctuator.punctuate(
            "please rename the function and update the readme file")
        try expectEqual(punctuated, "please rename the function and update the readme file")
        try expectEqual(
            DurnASRPunctuator.punctuate("let users = fetch ()"),
            "let users = fetch ()")
    },

    TestCase(name: "voice_hud_never_hides_newest_words") {
        // 听写悬浮条超宽时必须头部截断（保留刚说出的字），不能尾巴截断。
        try expectEqual(DurnVoiceHUDMetrics.detailTruncation, .byTruncatingHead)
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
    var onStart: ((String) -> Void)?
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
        onStart?(noteID)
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

/// `stop()` 永不返回的后端：验证会话不会无限停在「正在把刚才的话变成文字」。
final class HangingStopBackend: DurnASRBackend {
    let identifier = "hanging"
    var status = DurnASRBackendStatus(
        identifier: "hanging", displayName: "超时测试", available: true,
        detail: "用于验证停止超时终结", binaryPath: nil, modelPath: nil)
    var onPartial: ((String) -> Void)?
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
        return audioURL
    }

    @MainActor
    func stop() async -> (transcript: String, asrStatus: String) {
        // 远超会话的停止上限：模拟 helper 卡死、识别服务没有任何回调。
        try? await Task.sleep(nanoseconds: 60_000_000_000)
        return ("", "error")
    }

    @MainActor
    func cancel() {}

    func emitPartial(_ text: String) { onPartial?(text) }
}

/// 识别结果返回时机由用例显式决定的真实后端替身：
/// `stopResult` 为 nil 时挂起，`release` 才放行，用来构造「旧会话迟到回调」。
final class DeferredStopBackend: DurnASRBackend {
    let identifier = "deferred"
    var status = DurnASRBackendStatus(
        identifier: "deferred", displayName: "可控收尾", available: true,
        detail: "用于验证会话 generation", binaryPath: nil, modelPath: nil)
    /// 非 nil 时停止立刻返回；nil 时挂起等待 `release`。
    var stopResult: String?
    private(set) var hasPendingStop = false

    private var onPartial: ((String) -> Void)?
    private var onFinal: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var continuation: CheckedContinuation<(transcript: String, asrStatus: String), Never>?
    private let lock = NSLock()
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
        return audioURL
    }

    @MainActor
    func stop() async -> (transcript: String, asrStatus: String) {
        if let stopResult { return (stopResult, "onDevice") }
        lock.lock(); hasPendingStop = true; lock.unlock()
        return await withCheckedContinuation { continuation in
            lock.lock(); self.continuation = continuation; lock.unlock()
        }
    }

    @MainActor
    func cancel() {}

    func release(_ transcript: String) {
        lock.lock()
        hasPendingStop = false
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: (transcript, "onDevice"))
    }

    func emitPartial(_ text: String) { onPartial?(text) }
    func emitFinal(_ text: String) { onFinal?(text) }
    func emitError(_ message: String) { onError?(message) }
}

private final class NoteIDBox: @unchecked Sendable {    private let lock = NSLock()
    private var items: [String] = []
    func append(_ value: String) { lock.lock(); items.append(value); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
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
