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

    TestCase(name: "voice_session_scopes_transcript_to_one_open_session") {
        let session = DurnVoiceInputSession.shared
        session.exitVoiceMode()
        session.enter()
        try expect(session.isActive, "进入语音模式后状态必须为真")
        session.updateEdited("本次会话的转译结果")
        try expectEqual(session.transcript.currentText, "本次会话的转译结果")
        session.exitVoiceMode()
        try expectEqual(session.transcript.currentText, "",
                        "退出语音模式后本次会话结果必须清空，不跨会话残留")
        try expect(!session.isActive, "退出后状态必须为假")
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
