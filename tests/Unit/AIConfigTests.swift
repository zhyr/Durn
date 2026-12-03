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

// MARK: - Task 6：optimizeInput 端点守卫回归（mock HTTP，不真联网）

/// 把任意 URL 请求截到本地，记录请求并返回预置响应，断言「请求是否发出 / 发往哪」。
private final class AIOptimizationMockProtocol: URLProtocol {
    private static let lock = NSLock()
    static var capturedRequests: [URLRequest] = []
    static var capturedBodies: [Data] = []
    static var cannedResponse: (Data, Int)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession 启动任务后会把 request.httpBody 置空并改用内部流，
        // 必须同时兼容 httpBody / httpBodyStream，否则请求体断言会静默空转。
        let body = AIOptimizationMockProtocol.captureBody(request)
        AIOptimizationMockProtocol.lock.lock()
        AIOptimizationMockProtocol.capturedRequests.append(request)
        AIOptimizationMockProtocol.capturedBodies.append(body)
        let canned = AIOptimizationMockProtocol.cannedResponse
        AIOptimizationMockProtocol.lock.unlock()
        guard let client = self.client, let url = request.url else { return }
        let (body2, code) = canned ?? (Data(), 200)
        if let http = HTTPURLResponse(url: url, statusCode: code,
                                      httpVersion: "HTTP/1.1",
                                      headerFields: ["Content-Type": "application/json"]) {
            client.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        }
        client.urlProtocol(self, didLoad: body2)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func captureBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody, !body.isEmpty { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let size = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static func reset(_ response: (Data, Int)?) {
        lock.lock()
        capturedRequests.removeAll()
        capturedBodies.removeAll()
        cannedResponse = response
        lock.unlock()
    }

    static func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests
    }

    static func snapshotBodies() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return capturedBodies
    }
}

private final class AIOptimizationBox<T> {
    var value: T?
}

/// 测试运行器是同步的，这里用信号量桥接 async 结果，不改运行器、不真联网。
private func runOptimizeInput(
    config: DurnAIConfiguration,
    response: (Data, Int),
    word: String = "测试",
    phrase: String = "测试"
) -> DurnAIOptimizationState {
    AIOptimizationMockProtocol.reset(response)
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.protocolClasses = [AIOptimizationMockProtocol.self]
    let session = URLSession(configuration: sessionConfig)
    let box = AIOptimizationBox<DurnAIOptimizationState>()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        box.value = await DurnAIService.optimizeInput(
            word: word, phrase: phrase,
            promptTemplate: "请优化：{text}",
            config: config, session: session)
        semaphore.signal()
    }
    semaphore.wait()
    return box.value ?? .idle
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
    },

    // Task 6：放开 optimizeInput 的 isLocal 限制，与 chat 通道对齐。
    TestCase(name: "optimize_input_cloud_endpoint_is_reachable") {
        var config = DurnAIConfiguration(vendor: "deepseek")
        config.model = "deepseek-chat"
        config.apiKey = "SUPER_SECRET_AI_KEY"
        let body = "{\"choices\":[{\"message\":{\"content\":\"云端优化\"}}]}"
        let state = runOptimizeInput(config: config, response: (Data(body.utf8), 200))
        try expectEqual(state, .ready(text: "云端优化", model: "deepseek-chat"),
                        "配置云端端点后不能再被 isLocal 守卫拒绝")
        let requests = AIOptimizationMockProtocol.snapshot()
        try expectEqual(requests.count, 1, "云端路径只发一次对话请求")
        try expectEqual(requests.first?.url?.host ?? "", "api.deepseek.com",
                        "请求必须发往配置的云端 host")
        let bodies = AIOptimizationMockProtocol.snapshotBodies()
        try expectEqual(bodies.count, 1, "必须捕获到唯一一次请求体")
        guard let text = String(data: bodies.first ?? Data(), encoding: .utf8) else {
            try expect(false, "请求体应为 UTF-8")
            return
        }
        try expect(!text.isEmpty, "请求体不能为空")
        try expect(!text.contains("SUPER_SECRET_AI_KEY"),
                   "请求体不能明文携带 apiKey")
        try expect(!config.safeSummary.contains("SUPER_SECRET_AI_KEY"),
                   "安全摘要不能泄露 apiKey")
    },

    TestCase(name: "optimize_input_missing_endpoint_returns_unavailable") {
        let config = DurnAIConfiguration(vendor: "", apiBase: "")
        let state = runOptimizeInput(config: config, response: (Data(), 200))
        guard case .unavailable = state else {
            throw AssertionFailure(message: "未配置端点必须返回 .unavailable，实际 \(state)",
                                   file: #file, line: #line)
        }
        try expect(AIOptimizationMockProtocol.snapshot().isEmpty,
                   "未配置端点时不能发起请求")
    },

    TestCase(name: "optimize_input_invalid_endpoint_returns_unavailable") {
        let config = DurnAIConfiguration(vendor: "custom", apiBase: "http://[坏地址")
        let state = runOptimizeInput(config: config, response: (Data(), 200))
        guard case .unavailable = state else {
            throw AssertionFailure(message: "无效 URL 必须返回 .unavailable，实际 \(state)",
                                   file: #file, line: #line)
        }
    },

    TestCase(name: "optimize_input_local_endpoint_still_works") {
        let config = DurnAIConfiguration(vendor: "custom",
                                         apiBase: "http://127.0.0.1:8000/v1")
        let body = "{\"choices\":[{\"message\":{\"content\":\"本地优化\"}}]}"
        let state = runOptimizeInput(config: config, response: (Data(body.utf8), 200))
        try expectEqual(state, .ready(text: "本地优化", model: "qwen3.5"),
                        "本地端点路径行为不能回归")
        try expectEqual(AIOptimizationMockProtocol.snapshot().first?.url?.host ?? "",
                        "127.0.0.1", "本地请求必须发往 127.0.0.1")
    }
])
