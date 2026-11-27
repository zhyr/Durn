import Foundation
import AppKit
import DurnInputService
import DurnProtocol

// K-036 回归：厂商预设 / URL 拼接 / 统一真源 / 0600 与密钥 /
// 响应解析（reasoning 绝不当答案）/ 旧配置兼容投影。

private func aiTempRoot() -> String {
    let root = NSTemporaryDirectory() + "durn-ai-config-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    return root
}

let aiConfigSuite = TestSuite(name: "AIConfig", cases: [
    TestCase(name: "vendor_catalog_matches_doccraft_32_presets") {
        let all = DurnAIVendorCatalog.all
        try expectEqual(all.count, 32, "与 DocCraft kVendors 完全一致")
        try expectEqual(all.filter(\.isLocal).count, 5, "5 个本地预设")
        try expectEqual(all.filter { !$0.isLocal }.count, 27, "27 个远程预设")
        try expectEqual(Set(all.map(\.id)).count, 32, "厂商 id 不能重复")
    },

    TestCase(name: "vendor_aliases_resolve_to_canonical_ids") {
        try expectEqual(DurnAIVendorCatalog.find("kimi")?.id, "moonshot")
        try expectEqual(DurnAIVendorCatalog.find("智谱")?.id, "zhipu")
        try expectEqual(DurnAIVendorCatalog.find("glm")?.id, "zhipu")
        try expectEqual(DurnAIVendorCatalog.find("claude")?.id, "anthropic")
        try expectEqual(DurnAIVendorCatalog.find("阅粒")?.id, "yueli")
        try expectEqual(DurnAIVendorCatalog.find("不存在的厂商")?.id, nil)
    },

    TestCase(name: "vendor_search_local_remote_and_keyword") {
        try expectEqual(DurnAIVendorCatalog.search("").count, 32)
        try expectEqual(DurnAIVendorCatalog.search("本地").count, 5)
        try expectEqual(DurnAIVendorCatalog.search("local").count, 5)
        try expectEqual(DurnAIVendorCatalog.search("远程").count, 27)
        try expectEqual(DurnAIVendorCatalog.search("云端").count, 27)
        try expectEqual(DurnAIVendorCatalog.search("智谱").first?.id, "zhipu")
        try expectEqual(DurnAIVendorCatalog.search("kimi").first?.id, "moonshot")
    },

    TestCase(name: "chat_url_rules_match_doccraft") {
        let r = DurnAIEndpoint.self
        try expectEqual(r.chatURL(forBase: "http://127.0.0.1:58691"),
                        "http://127.0.0.1:58691/v1/chat/completions")
        try expectEqual(r.chatURL(forBase: "https://api.deepseek.com/v1"),
                        "https://api.deepseek.com/v1/chat/completions")
        try expectEqual(r.chatURL(forBase: "https://yueli.com/api/yueliai/v1"),
                        "https://yueli.com/api/yueliai/v1/completions")
        try expectEqual(r.chatURL(forBase: "https://api.deepseek.com/v1/chat/completions"),
                        "https://api.deepseek.com/v1/chat/completions")
        try expectEqual(r.chatURL(forBase: ""), "")
    },

    TestCase(name: "models_url_rules_match_doccraft") {
        let r = DurnAIEndpoint.self
        try expectEqual(r.modelsURL(forBase: "https://api.deepseek.com/v1"),
                        "https://api.deepseek.com/v1/models")
        try expectEqual(r.modelsURL(forBase: "https://api.deepseek.com/v1/chat/completions"),
                        "https://api.deepseek.com/v1/models")
        try expectEqual(r.modelsURL(forBase: "https://yueli.com/api/yueliai/v1"),
                        "https://yueli.com/api/yueliai/v1/models")
        try expectEqual(r.modelsURL(forBase: "https://x.example/v1/models"),
                        "https://x.example/v1/models")
    },

    TestCase(name: "custom_url_and_local_detection") {
        let local = DurnAIConfiguration(vendor: "custom",
                                        apiBase: "http://localhost:8000/v1")
        let e = local.endpoints
        try expect(e.isLocal, "localhost 必须判为本机")
        try expectEqual(e.style, .openAI)
        try expectEqual(e.chatURLString, "http://localhost:8000/v1/chat/completions")
        let remote = DurnAIConfiguration(vendor: "custom",
                                        apiBase: "https://example.com/v1")
        try expect(!remote.endpoints.isLocal, "远程域名不能判成本机")
        let preset = DurnAIConfiguration(vendor: "deepseek")
        try expectEqual(preset.endpoints.base, "https://api.deepseek.com/v1")
        try expectEqual(preset.endpoints.vendorID, "deepseek")
    },

    TestCase(name: "local_ollama_uses_native_api_not_v1") {
        let config = DurnAIConfiguration(vendor: "ollama")
        let e = config.endpoints
        try expectEqual(e.style, .ollamaNative,
                       "本机 Ollama 必须走 /api/chat，否则思考型模型 100s 超时")
        try expectEqual(e.chatURLString, "http://127.0.0.1:11434/api/chat")
        try expectEqual(e.modelsURLString, "http://127.0.0.1:11434/api/tags")
        try expect(e.isLocal, "Ollama 是本地服务")
    },

    TestCase(name: "anthropic_incompatibility_is_reported_honestly") {
        let note = DurnAIVendorCatalog.compatibilityNote(for: "anthropic") ?? ""
        try expect(note.contains("不是 OpenAI chat"), "不能假装 Anthropic 原生接口能直连")
        try expectEqual(DurnAIVendorCatalog.compatibilityNote(for: "ollama"), nil)
    },

    TestCase(name: "default_config_and_endpoints") {
        let config = DurnAIConfiguration.default
        try expectEqual(config.vendor, "ollama")
        try expectEqual(config.model, "qwen3.5")
        try expectEqual(config.temperature, 0.3)
        try expectEqual(config.maxTokens, 512)
        try expectEqual(config.timeoutSeconds, 90)
        try expect(config.endpoints.chatURLString.hasSuffix("/api/chat"),
                   "默认本机 Ollama 必须走原生 /api/chat")
    },

    TestCase(name: "config_store_roundtrips_in_isolated_root_and_is_0600") {
        let root = aiTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        var config = DurnAIConfiguration.default
        config.vendor = "deepseek"
        config.apiKey = "SUPER_SECRET_AI_KEY"
        config.model = "deepseek-chat"
        config.temperature = 0.7
        try expect(DurnAIConfigStore.save(config, root: root), "配置必须真写盘")
        try expectEqual(DurnAIConfigStore.load(root: root), config)
        try expectEqual(DurnAIConfigStore.fileMode(root: root), "600",
                        "含密钥的文件必须是 0600")
        try expect(FileManager.default.fileExists(atPath: DurnAIConfigStore.path(root: root)),
                   "配置文件必须真实存在于隔离目录")
    },

    TestCase(name: "corrupt_config_falls_back_to_safe_default") {
        let root = aiTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "not-json".write(toFile: DurnAIConfigStore.path(root: root),
                            atomically: true, encoding: .utf8)
        try expectEqual(DurnAIConfigStore.load(root: root), .default)
    },

    TestCase(name: "safe_summary_and_stored_key_never_leak") {
        let config = DurnAIConfiguration(apiKey: "SUPER_SECRET_AI_KEY")
        try expect(!config.safeSummary.contains("SUPER_SECRET_AI_KEY"),
                   "安全摘要绝不能出现密钥明文")
        try expect(config.safeSummary.contains("已配置密钥"), "要如实提示已配置")
        try expectEqual(DurnAIConfigStore.effectiveAPIKey(stored: "abc"), "abc")
        try expectEqual(DurnAIConfigStore.effectiveAPIKey(stored: "  abc  "), "abc")
    },

    TestCase(name: "chat_payload_openai_and_ollama_native") {
        let messages: [[String: String]] = [["role": "user", "content": "hi"]]
        let config = DurnAIConfiguration(model: "m1", temperature: 0.2, maxTokens: 99)
        let openAI = DurnAIService.chatPayload(messages: messages, config: config,
                                                style: .openAI)
        try expectEqual(openAI["model"] as? String, "m1")
        try expectEqual(openAI["stream"] as? Bool, false)
        try expectEqual(openAI["temperature"] as? Double, 0.2)
        try expectEqual(openAI["max_tokens"] as? Int, 99)
        try expectEqual(openAI["think"] as? Bool, nil, "标准端点不应带 Ollama 扩展字段")
        let native = DurnAIService.chatPayload(messages: messages, config: config,
                                                style: .ollamaNative)
        try expectEqual(native["think"] as? Bool, false, "原生端点必须禁用思考链")
        try expectEqual(native["temperature"] as? Double, nil)
    },

    TestCase(name: "chat_text_parsing_never_returns_reasoning_as_answer") {
        func parse(_ s: String) -> String {
            DurnAIService.parseChatText(Data(s.utf8))
        }
        try expectEqual(parse("{\"message\":{\"content\":\"原生答案\"}}"), "原生答案")
        try expectEqual(parse("{\"choices\":[{\"message\":{\"content\":\"云端答案\"}}]}"), "云端答案")
        try expectEqual(parse("{\"output_text\":\"顶层答案\"}"), "顶层答案")
        try expectEqual(parse("{\"choices\":[{\"text\":\"补全答案\"}]}"), "补全答案")
        // reasoning_content 是思考链，不是答案。
        try expectEqual(parse("{\"choices\":[{\"message\":{\"content\":\"\",\"reasoning_content\":\"思考过程\"}}]}"), "")
        // 数组型 content 跳过 reasoning / thinking 段。
        try expectEqual(parse("{\"message\":{\"content\":[{\"type\":\"thinking\",\"text\":\"思考\"},{\"type\":\"text\",\"text\":\"可见答案\"}]}}"), "可见答案")
        try expectEqual(parse("not json"), "")
    },

    TestCase(name: "models_parsing_supports_ollama_and_openai_shapes") {
        let ollama = "{\"models\":[{\"name\":\"qwen3.5:latest\"},{\"name\":\"embeddinggemma:300m\"}]}"
        try expectEqual(DurnAIService.parseModels(Data(ollama.utf8)),
                        ["qwen3.5:latest", "embeddinggemma:300m"])
        let openai = "{\"data\":[{\"id\":\"gpt-4o-mini\"},{\"id\":\"gpt-4o\"}]}"
        try expectEqual(DurnAIService.parseModels(Data(openai.utf8)),
                        ["gpt-4o-mini", "gpt-4o"])
        try expectEqual(DurnAIService.parseModels(Data("{}".utf8)), [])
        let err = "{\"error\":{\"message\":\"invalid api key\"}}"
        try expectEqual(DurnAIService.parseError(Data(err.utf8)), "invalid api key")
    },

    TestCase(name: "legacy_endpoint_to_base_and_projection") {
        let base = DurnAIEndpoint.base(fromLegacyEndpoint:
            "http://localhost:11434/v1/chat/completions")
        try expectEqual(base, "http://localhost:11434/v1")
        let yueli = DurnAIEndpoint.base(fromLegacyEndpoint:
            "https://yueli.com/api/yueliai/v1/completions")
        try expectEqual(yueli, "https://yueli.com/api/yueliai/v1")
        let config = DurnAIConfiguration(vendor: "deepseek", model: "deepseek-chat",
                                         apiKey: "ABC")
        let projected = DurnLLMConfigStore.project(config)
        try expectEqual(projected.endpoint, config.endpoints.chatURLString)
        try expectEqual(projected.model, "deepseek-chat")
        try expectEqual(projected.apiKey, "ABC")
    },

    TestCase(name: "legacy_store_isolated_root_does_not_touch_unified_config") {
        let root = aiTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let paths = DurnCapturePaths(root: root + "/capture")
        let legacy = DurnLLMConfig(endpoint: "https://example.com/v1/chat/completions",
                                   model: "demo", apiKey: "legacy-secret")
        try expect(DurnLLMConfigStore.save(legacy, paths: paths), "隔离目录必须真写旧文件")
        try expectEqual(DurnLLMConfigStore.load(paths: paths), legacy,
                       "K-034 诊断的隔离配置读写不能被统一真源改坏")
        let attributes = try? FileManager.default.attributesOfItem(atPath: paths.llmConfig)
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        try expectEqual(String(format: "%o", mode & 0o777), "600")
    }
])
