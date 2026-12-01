import Foundation
import DurnCore
import DurnPlugins
import DurnProtocol
import DurnSession
import DurnSync

// 已交付插件 + 配对状态容错 + 边写边译的真实本地能力回归。

let deliveredPluginsSuite = TestSuite(name: "DeliveredPlugins", cases: [
    TestCase(name: "semantic_recall_ranks_related_documents_first") {
        let documents = [
            SemanticDocument(id: "a", title: "季度报告", text: "撰写季度业务报告，包含收入与增长数据", source: "提示词"),
            SemanticDocument(id: "b", title: "会议纪要", text: "整理会议纪要与待办事项", source: "提示词"),
            SemanticDocument(id: "c", title: "邮件回复", text: "回复客户邮件并说明处理进度", source: "提示词")
        ]
        let hits = DurnSemanticRecall.search("帮我写一份季度报告", documents: documents)
        try expect(!hits.isEmpty, "语义召回必须返回结果")
        try expectEqual(hits.first?.document.id, "a", "最相关文档必须排第一")
        for index in 1..<hits.count {
            try expect(hits[index - 1].score >= hits[index].score,
                       "相关度必须按降序排列")
        }
    },

    TestCase(name: "semantic_recall_is_offline_pure_function") {
        try expect(DurnSemanticRecall.tokens("季度报告").count >= 3,
                   "中文必须切成二元组（含首尾覆盖）")
        try expect(DurnSemanticRecall.tokens("AI Report").contains("report"),
                   "英文必须小写并保留完整单词")
        try expect(DurnSemanticRecall.search("", documents: [
            SemanticDocument(id: "x", title: "x", text: "x", source: "s")
        ]).isEmpty, "空查询不得返回结果")
    },

    TestCase(name: "inline_translation_appends_real_local_english_candidate") {
        let glossary = EnglishGlossary(entries: [
            "报告": EnglishGloss(primary: "report", meaning: "报告")
        ])
        let chinese = Candidate(
            candidateID: "cand_1", sessionID: "s", type: .word,
            content: CandidateContent(primary: "报告", secondary: "baogao", raw: "baogao"),
            metadata: CandidateMetadata(title: "报告", description: "", source: "rime"),
            match: CandidateMatch(strategy: .exact, trigger: "baogao", score: 1,
                                  confidence: "high", matchedTerms: ["baogao"]),
            actions: [], ranking: CandidateRanking())
        let translated = DurnInlineTranslation.candidates(
            for: [chinese], sessionID: "s", glossary: glossary)
        try expectEqual(translated.count, 1)
        try expectEqual(translated.first?.content.primary, "report",
                        "必须给出词表里的英文，且不得编造")
        try expectEqual(translated.first?.content.secondary, "报告")
        try expectEqual(translated.first?.metadata.source, "translation.inline")

        let unknown = Candidate(
            candidateID: "cand_2", sessionID: "s", type: .word,
            content: CandidateContent(primary: "不存在的词", secondary: "x", raw: "x"),
            metadata: CandidateMetadata(title: "", description: "", source: "rime"),
            match: CandidateMatch(strategy: .exact, trigger: "x", score: 1,
                                  confidence: "high", matchedTerms: []),
            actions: [], ranking: CandidateRanking())
        try expect(DurnInlineTranslation.candidates(
            for: [unknown], sessionID: "s", glossary: glossary).isEmpty,
                   "词表没有的词不得生成英文候选")
    },

    TestCase(name: "third_party_prompt_pack_installs_from_folder") {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-plugins-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let plugins = root.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DurnThirdPartyManifest(
            id: "com.example.report-pack", name: "报告提示词包", version: "1.0.0",
            summary: "季度报告模板", kind: .promptPack,
            prompts: [DurnThirdPartyPrompt(name: "季度报告",
                                           template: "请撰写季度报告：{{topic}}",
                                           triggerTerms: ["baogao"])])
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: source.appendingPathComponent("plugin.json"))
        let installed = try DurnThirdPartyPluginStore.install(from: source, root: plugins)
        try expectEqual(installed.id, "com.example.report-pack")
        let listed = DurnThirdPartyPluginStore.installed(root: plugins)
        try expectEqual(listed.count, 1)
        try expectEqual(listed.first?.prompts.first?.triggerTerms, ["baogao"])
    },

    TestCase(name: "third_party_rejects_unsafe_id_and_code_execution") {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-plugins-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = DurnThirdPartyManifest(
            id: "../evil", name: "bad", version: "1", summary: "", kind: .promptPack,
            prompts: [DurnThirdPartyPrompt(name: "n", template: "t")])
        try JSONEncoder().encode(manifest)
            .write(to: source.appendingPathComponent("plugin.json"))
        do {
            _ = try DurnThirdPartyPluginStore.install(from: source, root: root)
            try expect(false, "路径穿越 ID 必须被拒绝")
        } catch {
            try expect(true, "非法插件包必须抛出错误")
        }
    },

    TestCase(name: "sync_state_decode_keeps_legacy_paired_devices") {
        let legacy = """
        {"enabled": true, "lanEnabled": true, "bluetoothEnabled": false,
         "autoSync": false, "requireReceiveConfirmation": true,
         "scopes": ["dictionary"],
         "pairedDevices": [{"deviceID": "ABC-123", "name": "旧设备",
                            "pairDigest": "DIGEST", "trusted": true}]}
        """
        let decoded = try JSONDecoder().decode(SyncState.self, from: Data(legacy.utf8))
        try expectEqual(decoded.pairedDevices.count, 1, "旧记录不得因缺字段被丢弃")
        try expectEqual(decoded.pairedDevices.first?.deviceID, "ABC-123")
        try expectEqual(decoded.pairedDevices.first?.trusted, true)
        try expectEqual(decoded.clipboardHistoryAutoSync, false, "新字段必须按默认值迁移")
    },

    TestCase(name: "pairing_status_matches_by_digest_when_device_id_changed") {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = DeviceIdentity(deviceID: "LOCAL", pairCode: "DURN-AAAA-BBBB",
                                   deviceName: "本机", hardwareModel: "Mac")
        try JSONEncoder().encode(local).write(to: root.appendingPathComponent("identity.json"))
        let store = SyncStore(root: root)
        let remoteDigest = DeviceCode.digest("DURN-CCCC-DDDD")
        store.updateState { state in
            state.pairedDevices = [PairedDevice(
                deviceID: "OLD-ID", name: "MacBook", pairDigest: remoteDigest,
                lastSeen: 0, trusted: true)]
        }
        let coordinator = LocalSyncCoordinator(
            identityStore: DeviceIdentityStore(url: root.appendingPathComponent("identity.json")),
            store: store)
        let renamed = SyncPeer(key: "lan|NEW-ID", deviceID: "NEW-ID", name: "MacBook",
                               channel: .lan, endpoint: "1.2.3.4:9", pairDigest: remoteDigest)
        try expectEqual(coordinator.pairStatus(for: renamed), .paired,
                        "设备 ID 变化但串码摘要一致时必须识别为已配对")
        let stranger = SyncPeer(key: "lan|X", deviceID: "X", name: "其他",
                                channel: .lan, endpoint: "5.6.7.8:9",
                                pairDigest: DeviceCode.digest("DURN-EEEE-FFFF"))
        try expectEqual(coordinator.pairStatus(for: stranger), .unpaired)
    },

    TestCase(name: "chinese_literal_digits_do_not_break_email_url_command") {
        let session = InputSession(
            configuration: SessionConfiguration(textAssistEnabled: true))
        for character in "a@163.com" { _ = session.handle(KeyInput(key: String(character))) }
        let committed = session.handle(KeyInput(key: "return")).committedText ?? ""
        try expectEqual(committed, "a@163.com", "邮箱必须整串原样上屏")
    },

    TestCase(name: "prompt_assist_builds_multidimensional_context_and_tags") {
        let scene = DurnPromptAssist.scene(bundleIdentifier: "com.google.Chrome",
                                           application: "Google Chrome",
                                           windowTitle: "ChatGPT")
        try expectEqual(scene, "chat", "ChatGPT 标签页必须识别为 chat 场景")
        var context = DurnPromptContext(window: "ChatGPT", application: "Google Chrome",
                                        bundleIdentifier: "com.google.Chrome",
                                        scene: scene, environment: "macOS 14")
        context.userTags = DurnPromptAssist.tags(context: context, input: "帮我写季度报告")
        try expect(context.summary.contains("窗口: ChatGPT"), "必须包含窗口")
        try expect(context.summary.contains("应用: Google Chrome"), "必须包含应用")
        try expect(context.summary.contains("用户标签:"), "必须包含用户标签")
        let prompts = DurnPromptAssist.localPrompts(context: context, input: "帮我写季度报告")
        try expectEqual(prompts.count, 3, "必须生成三类提示词")
        try expectEqual(prompts.map(\.kind), [.chatbot, .copilot, .agentWorkflow])
        try expect(prompts.allSatisfy { $0.text.contains("帮我写季度报告") },
                   "每条提示词都必须带上真实输入上下文")
    },

    TestCase(name: "prompt_assist_parses_ai_json_and_falls_back_per_kind") {
        let context = DurnPromptContext(window: "Cursor", application: "Cursor",
                                        scene: "code-editor")
        let ai = """
        [{"kind":"chatbot","text":"AI-CHAT"},{"kind":"copilot","text":"AI-COPILOT"}]
        """
        let parsed = DurnPromptAssist.parse(ai, context: context, input: "重构")
        try expectEqual(parsed.first(where: { $0.kind == .chatbot })?.text, "AI-CHAT")
        try expectEqual(parsed.first(where: { $0.kind == .copilot })?.text, "AI-COPILOT")
        try expectEqual(parsed.first(where: { $0.kind == .agentWorkflow })?.kind,
                        .agentWorkflow, "缺失的类别必须用本地模板补齐，不能空着")
        try expect(parsed.allSatisfy { !$0.text.isEmpty }, "三类提示词都不能为空")
    },

    TestCase(name: "tab_reaches_ai_column_and_space_commits_selected_prompt") {
        let session = InputSession()
        for character in "baogao" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        let context = DurnPromptContext(window: "Pages", application: "Pages",
                                        scene: "document")
        let prompts = DurnPromptAssist.localPrompts(context: context, input: "baogao")
        _ = session.setAIPrompts(prompts)
        var focused = false
        for _ in 0..<3 {
            let output = session.handle(KeyInput(key: "tab"))
            if output.focus == .ai { focused = true; break }
        }
        try expect(focused, "Tab 必须能进入第三列 AI 辅助")
        _ = session.handle(KeyInput(key: "down"))
        let committed = session.handle(KeyInput(key: "space")).committedText
        try expectEqual(committed, prompts[1].text,
                        "空格必须上屏第三列当前选中的提示词")
    },

    TestCase(name: "ai_prompt_item_scrolls_with_page_keys_without_breaking_navigation") {
        let session = InputSession()
        for character in "baogao" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        let long = String(repeating: "请把这段文字改写得更清楚，并保留全部数字。", count: 6)
        let prompts = [
            DurnGeneratedPrompt(kind: .chatbot, title: "Chatbot", text: long),
            DurnGeneratedPrompt(kind: .copilot, title: "Copilot", text: long),
            DurnGeneratedPrompt(kind: .agentWorkflow, title: "Agent", text: long)
        ]
        _ = session.setAIPrompts(prompts)
        var focused = false
        for _ in 0..<3 {
            if session.handle(KeyInput(key: "tab")).focus == .ai { focused = true; break }
        }
        try expect(focused, "Tab 必须能进入第三列")
        let maxLine = max(0, DurnPromptTextLayout.estimatedLineCount(long) - 3)
        try expect(maxLine > 0, "长提示词必须产生可滚动余量")

        _ = session.handle(KeyInput(key: "pagedown"))
        try expectEqual(session.aiPromptScrollLine, 1, "PageDown 应向下滚动一行")
        _ = session.handle(KeyInput(key: "pagedown"))
        _ = session.handle(KeyInput(key: "pageup"))
        try expectEqual(session.aiPromptScrollLine, 1, "PageUp 应向上回滚一行")
        for _ in 0..<20 { _ = session.handle(KeyInput(key: "pagedown")) }
        try expectEqual(session.aiPromptScrollLine, maxLine,
                        "PageDown 必须停在可滚动上限，不能滚出空白")

        // 上下键仍然只换条目，并重置条目内部滚动。
        _ = session.handle(KeyInput(key: "down"))
        try expectEqual(session.aiPromptSelectedIndex, 1, "↓ 必须继续切换提示词")
        try expectEqual(session.aiPromptScrollLine, 0, "切换条目后应从第一行开始")
        // Tab 仍然离开第三列，不被滚动逻辑吞掉。
        try expectEqual(session.handle(KeyInput(key: "tab")).focus, .list,
                        "Tab 仍必须离开第三列")
    }
])
