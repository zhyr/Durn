import Foundation

// K-036 统一 AI API 配置真源。
// 设计参考 /Users/yr.z/work/DocCraft（私有仓库 zhyr/DocCraft）的
// src/core/llmendpoint.h/.cpp 与 src/settingsdialog.cpp「推理服务」页：
//   · 厂商预设表 + 别名 + 本地/远程分类 + 关键词搜索
//   · base → chatURL / modelsURL 的自动拼接（含 /v1、/completions、/models 特例）
//   · API Key 密码态保存、留空时环境变量兜底
//   · 响应只取可见答案：content → output_text → choices[0].text，
//     reasoning / thinking 字段绝不当答案（与 K-035 Ollama 思考型模型呼应）
// 只借鉴设计语义，不复制 Qt/C++ 代码；DocCraft 代码不随 Durn 分发。
//
// 这里是**唯一真源**：K-034 三通道、K-035 兜底翻译、K-036 配置窗口
// 全部读同一份 ~/Library/Application Support/Durn/ai-config.json。

public enum DurnAIConfigActions {
    public static let didChangeNotification = Notification.Name("com.durn.aiConfig.didChange")
}

// MARK: - 厂商预设

public struct DurnAIVendor: Equatable, Codable {
    public var id: String
    public var title: String
    public var base: String
    public var defaultModel: String
    public var isLocal: Bool
    public var aliases: [String]

    public init(id: String, title: String, base: String,
                defaultModel: String, isLocal: Bool, aliases: [String] = []) {
        self.id = id
        self.title = title
        self.base = base
        self.defaultModel = defaultModel
        self.isLocal = isLocal
        self.aliases = aliases
    }
}

public enum DurnAIVendorCatalog {
    /// 与 DocCraft kVendors 完全对齐的 32 个预设（5 本地 / 27 远程）。本地优先，便于离线使用。
    public static let all: [DurnAIVendor] = [
        .init(id: "kgm", title: "阅粒本地", base: "http://127.0.0.1:58691",
              defaultModel: "auto", isLocal: true, aliases: ["阅粒网关", "网关", "yueli-kgm"]),
        .init(id: "ollama", title: "Ollama", base: "http://127.0.0.1:11434/v1",
              defaultModel: "qwen3.5", isLocal: true, aliases: ["ollama本地"]),
        .init(id: "llamacpp", title: "llama.cpp", base: "http://127.0.0.1:11435/v1",
              defaultModel: "auto", isLocal: true),
        .init(id: "vllm", title: "vLLM", base: "http://127.0.0.1:8000/v1",
              defaultModel: "auto", isLocal: true),
        .init(id: "sglang", title: "SGLang", base: "http://127.0.0.1:30000/v1",
              defaultModel: "auto", isLocal: true),
        .init(id: "yueli", title: "阅粒云", base: "https://yueli.com/api/yueliai/v1",
              defaultModel: "freemodel", isLocal: false, aliases: ["阅粒", "yueliai"]),
        .init(id: "deepseek", title: "DeepSeek", base: "https://api.deepseek.com/v1",
              defaultModel: "deepseek-chat", isLocal: false, aliases: ["深度求索"]),
        .init(id: "zhipu", title: "智谱", base: "https://open.bigmodel.cn/api/paas/v4",
              defaultModel: "glm-4-flash", isLocal: false, aliases: ["glm"]),
        .init(id: "qwen", title: "通义", base: "https://dashscope.aliyuncs.com/compatible-mode/v1",
              defaultModel: "qwen-plus", isLocal: false, aliases: ["阿里", "alibaba", "dashscope"]),
        .init(id: "moonshot", title: "Kimi", base: "https://api.moonshot.cn/v1",
              defaultModel: "moonshot-v1-8k", isLocal: false, aliases: ["kimi", "月之暗面"]),
        .init(id: "minimax", title: "MiniMax", base: "https://api.minimaxi.com/v1",
              defaultModel: "abab6.5s-chat", isLocal: false),
        .init(id: "doubao", title: "豆包", base: "https://ark.cn-beijing.volces.com/api/v3",
              defaultModel: "doubao-pro-32k", isLocal: false, aliases: ["豆包"]),
        .init(id: "hunyuan", title: "混元", base: "https://api.hunyuan.cloud.tencent.com/v1",
              defaultModel: "hunyuan-lite", isLocal: false, aliases: ["混元"]),
        .init(id: "siliconflow", title: "硅基流动", base: "https://api.siliconflow.cn/v1",
              defaultModel: "Qwen/Qwen2.5-7B-Instruct", isLocal: false, aliases: ["硅基流动"]),
        .init(id: "qianfan", title: "千帆", base: "https://qianfan.baidubce.com/v2",
              defaultModel: "ernie-4.0-8k", isLocal: false, aliases: ["百度", "baidu"]),
        .init(id: "mimo", title: "小米", base: "https://api.xiaomimimo.com/v1",
              defaultModel: "mimo-v2-flash", isLocal: false, aliases: ["小米"]),
        .init(id: "openai", title: "OpenAI", base: "https://api.openai.com/v1",
              defaultModel: "gpt-4o-mini", isLocal: false),
        .init(id: "anthropic", title: "Anthropic", base: "https://api.anthropic.com",
              defaultModel: "claude-3-5-sonnet-latest", isLocal: false, aliases: ["claude"]),
        .init(id: "google", title: "Gemini", base: "https://generativelanguage.googleapis.com/v1beta/openai",
              defaultModel: "gemini-2.0-flash", isLocal: false, aliases: ["gemini"]),
        .init(id: "openrouter", title: "OpenRouter", base: "https://openrouter.ai/api/v1",
              defaultModel: "openrouter/free", isLocal: false),
        .init(id: "groq", title: "Groq", base: "https://api.groq.com/openai/v1",
              defaultModel: "llama-3.3-70b-versatile", isLocal: false),
        .init(id: "mistral", title: "Mistral", base: "https://api.mistral.ai/v1",
              defaultModel: "mistral-small-latest", isLocal: false),
        .init(id: "xai", title: "Grok", base: "https://api.x.ai/v1",
              defaultModel: "grok-2-latest", isLocal: false, aliases: ["grok"]),
        .init(id: "together", title: "Together", base: "https://api.together.xyz/v1",
              defaultModel: "meta-llama/Meta-Llama-3.1-8B-Instruct-Turbo", isLocal: false),
        .init(id: "fireworks", title: "Fireworks", base: "https://api.fireworks.ai/inference/v1",
              defaultModel: "accounts/fireworks/models/llama-v3p1-8b-instruct", isLocal: false),
        .init(id: "nvidia", title: "NVIDIA", base: "https://integrate.api.nvidia.com/v1",
              defaultModel: "meta/llama-3.1-8b-instruct", isLocal: false),
        .init(id: "huggingface", title: "Hugging Face", base: "https://api-inference.huggingface.co",
              defaultModel: "Qwen/Qwen2.5-7B-Instruct", isLocal: false),
        .init(id: "perplexity", title: "Perplexity", base: "https://api.perplexity.ai",
              defaultModel: "sonar", isLocal: false),
        .init(id: "cerebras", title: "Cerebras", base: "https://api.cerebras.ai/v1",
              defaultModel: "llama3.1-8b", isLocal: false),
        .init(id: "modelscope", title: "魔搭", base: "https://api-inference.modelscope.cn/v1",
              defaultModel: "Qwen/Qwen2.5-7B-Instruct", isLocal: false, aliases: ["魔搭"]),
        .init(id: "huawei", title: "华为", base: "https://api-modelarts-maas.cn-southwest-2.myhuaweicloud.com/v1",
              defaultModel: "DeepSeek-V3", isLocal: false, aliases: ["华为"]),
        .init(id: "cohere", title: "Cohere", base: "https://api.cohere.com/compatibility/v1",
              defaultModel: "command-r", isLocal: false)
    ]

    /// 精确解析：id / 中文标题 / 别名。标题也必须参与，否则用户输入「智谱」「Kimi」
    /// 这类预设显示名时选不中厂商，只能退回自定义地址（K-036 单测真实暴露过）。
    public static func find(_ keyword: String) -> DurnAIVendor? {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nil }
        if let exact = all.first(where: {
            $0.id.lowercased() == query || $0.title.lowercased() == query
        }) { return exact }
        return all.first { vendor in
            vendor.aliases.contains { $0.lowercased() == query }
        }
    }

    /// 参考 DocCraft llmVendorSearch：空关键词返回全表；「本地」/「远程」按位置过滤；
    /// 其余匹配 id / 标题 / 别名，精确与前缀命中排前面。
    public static func search(_ keyword: String) -> [DurnAIVendor] {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty { return all }
        if query == "本地" || query == "local" { return all.filter(\.isLocal) }
        if query == "远程" || query == "云端" || query == "remote" {
            return all.filter { !$0.isLocal }
        }
        let hits = all.filter { vendor in
            vendor.id.lowercased().contains(query)
                || vendor.title.lowercased().contains(query)
                || vendor.aliases.contains { $0.lowercased().contains(query) }
        }
        return hits.sorted { left, right in
            let rank = { (vendor: DurnAIVendor) -> Int in
                if vendor.id.lowercased() == query || vendor.title.lowercased() == query { return 0 }
                if vendor.id.lowercased().hasPrefix(query) { return 1 }
                return 2
            }
            if rank(left) != rank(right) { return rank(left) < rank(right) }
            return left.isLocal && !right.isLocal
        }
    }

    /// Anthropic 原生 /v1/messages 不是 OpenAI chat，必须如实提示，不能假装能通。
    public static func compatibilityNote(for vendor: String) -> String? {
        let id = find(vendor)?.id ?? vendor.lowercased()
        if id == "anthropic" {
            return "Anthropic 原生接口是 /v1/messages，不是 OpenAI chat；当前按 OpenAI 请求发送不会成功。"
        }
        return nil
    }
}

// MARK: - URL 拼接

public enum DurnAIRequestStyle: String, Codable, Equatable {
    case openAI
    /// 本机 Ollama 原生 /api/chat + /api/tags（K-035 实测 /v1 会忽略 think:false）
    case ollamaNative
}

public struct DurnAIEndpoints: Equatable, Codable {
    public var base: String
    public var chatURLString: String
    public var modelsURLString: String
    public var style: DurnAIRequestStyle
    public var isLocal: Bool
    public var vendorID: String

    public var chatURL: URL? { URL(string: chatURLString) }
    public var modelsURL: URL? { URL(string: modelsURLString) }
}

public enum DurnAIEndpoint {
    private static func stripSlash(_ value: String) -> String {
        var out = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasSuffix("/") { out.removeLast() }
        return out
    }

    private static func hasVersionSuffix(_ base: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "/v\\d+$") else { return false }
        let range = NSRange(base.startIndex..., in: base)
        return regex.firstMatch(in: base, range: range) != nil
    }

    private static func isYueliOfficial(_ base: String) -> Bool {
        base.contains("yueli.com") || base.contains("/yueliai")
    }

    /// 与 DocCraft chatUrlForBase 同口径。
    public static func chatURL(forBase raw: String) -> String {
        let base = stripSlash(raw)
        guard !base.isEmpty else { return "" }
        if base.hasSuffix("/chat/completions") { return base }
        if isYueliOfficial(base) {
            return base.hasSuffix("/completions") ? base : base + "/completions"
        }
        if hasVersionSuffix(base) { return base + "/chat/completions" }
        return base + "/v1/chat/completions"
    }

    /// 与 DocCraft modelsUrlForBase 同口径。
    public static func modelsURL(forBase raw: String) -> String {
        var base = stripSlash(raw)
        guard !base.isEmpty else { return "" }
        if base.hasSuffix("/chat/completions") {
            base.removeLast("/chat/completions".count)
            return base + "/models"
        }
        if base.hasSuffix("/models") { return base }
        if isYueliOfficial(base) {
            if base.hasSuffix("/completions") { base.removeLast("/completions".count) }
            return base + "/models"
        }
        if hasVersionSuffix(base) { return base + "/models" }
        return base + "/v1/models"
    }

    public static func isLocal(base: String) -> Bool {
        let host = URL(string: base)?.host?.lowercased() ?? ""
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private static func isLocalOllama(base: String) -> Bool {
        guard let url = URL(string: base),
              let host = url.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1",
              url.port == 11434 else { return false }
        return true
    }

    /// 唯一解析入口：预设 / 自定义 URL / 本机 Ollama 原生适配都在这里定案。
    public static func resolve(_ config: DurnAIConfiguration) -> DurnAIEndpoints {
        let vendor = DurnAIVendorCatalog.find(config.vendor)
        let rawBase = config.apiBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = stripSlash(rawBase.isEmpty ? (vendor?.base ?? config.vendor) : rawBase)
        let vendorID = vendor?.id ?? (base.hasPrefix("http") ? "custom" : config.vendor)
        let local = isLocal(base: base)
        if isLocalOllama(base: base) {
            guard let url = URL(string: base), let host = url.host, let port = url.port,
                  let scheme = url.scheme else {
                return DurnAIEndpoints(base: base, chatURLString: "", modelsURLString: "",
                                       style: .openAI, isLocal: local, vendorID: vendorID)
            }
            let root = "\(scheme)://\(host):\(port)"
            return DurnAIEndpoints(base: base,
                                   chatURLString: root + "/api/chat",
                                   modelsURLString: root + "/api/tags",
                                   style: .ollamaNative, isLocal: true, vendorID: "ollama")
        }
        return DurnAIEndpoints(base: base,
                               chatURLString: chatURL(forBase: base),
                               modelsURLString: modelsURL(forBase: base),
                               style: .openAI, isLocal: local, vendorID: vendorID)
    }

    /// 旧 K-034 配置里存的是完整 chat 端点，反推成 base 才能进统一真源。
    public static func base(fromLegacyEndpoint raw: String) -> String {
        var base = stripSlash(raw)
        if base.hasSuffix("/chat/completions") {
            base.removeLast("/chat/completions".count)
        } else if base.hasSuffix("/completions") && isYueliOfficial(base) {
            base.removeLast("/completions".count)
        }
        return base
    }
}

// MARK: - 配置真源

public struct DurnAIConfiguration: Codable, Equatable {
    /// 预设 id，或直接是一个 http(s) base URL（自定义）。
    public var vendor: String
    /// 覆盖预设 base；空串表示用预设地址。
    public var apiBase: String
    public var model: String
    public var apiKey: String
    public var embedModel: String
    public var temperature: Double
    public var maxTokens: Int
    public var timeoutSeconds: Double

    public init(vendor: String = "ollama", apiBase: String = "",
                model: String = "qwen3.5", apiKey: String = "",
                embedModel: String = "nomic-embed-text:latest",
                temperature: Double = 0.3, maxTokens: Int = 512,
                timeoutSeconds: Double = 90) {
        self.vendor = vendor
        self.apiBase = apiBase
        self.model = model
        self.apiKey = apiKey
        self.embedModel = embedModel
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.timeoutSeconds = timeoutSeconds
    }

    public static let `default` = DurnAIConfiguration()

    public var endpoints: DurnAIEndpoints { DurnAIEndpoint.resolve(self) }

    /// 只暴露给 UI / 诊断的安全摘要，绝不把 apiKey 写进日志或报告。
    public var safeSummary: String {
        let host = URL(string: endpoints.base)?.host ?? "无效地址"
        let keyState = DurnAIConfigStore.effectiveAPIKey(self).isEmpty ? "无密钥" : "已配置密钥"
        return "\(host) · \(model) · \(keyState)"
    }

    /// 第三列标题：真实目标，而不是笼统的「AI 优化」。
    /// 本地 → `AI localhost：<模型>`；云端 → `AI <推理服务商>：<模型>`。
    public var displayTarget: String {
        let endpoints = self.endpoints
        let name: String
        if endpoints.isLocal {
            name = "localhost"
        } else if let vendor = DurnAIVendorCatalog.find(vendor) {
            name = vendor.title
        } else {
            name = URL(string: endpoints.base)?.host ?? "自定义服务"
        }
        return "AI \(name)：\(model)"
    }
}

public enum DurnAIConfigStore {
    public static func path(root: String? = nil) -> String {
        let base = root ?? ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return base + "/ai-config.json"
    }

    /// 面板渲染是逐键高频路径：文件未变化时复用上次解析结果，
    /// 避免每个按键都做一次磁盘读取 + JSON 解码。
    private static let cacheLock = NSLock()
    private static var cachedToken: String?
    private static var cachedConfig: DurnAIConfiguration?

    public static func cached(root: String? = nil) -> DurnAIConfiguration {
        let filePath = path(root: root)
        let attributes = try? FileManager.default.attributesOfItem(atPath: filePath)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let token = "\(filePath)|\(modified)|\(size)"
        cacheLock.lock()
        if token == cachedToken, let cachedConfig {
            cacheLock.unlock()
            return cachedConfig
        }
        cacheLock.unlock()
        let config = load(root: root)
        cacheLock.lock()
        cachedToken = token
        cachedConfig = config
        cacheLock.unlock()
        return config
    }

    /// 旧 K-034 配置文件只用于首次迁移，迁移后统一真源生效。
    public static var legacyPath: String {
        DurnCapturePaths.applicationSupport().llmConfig
    }

    public static func load(root: String? = nil) -> DurnAIConfiguration {
        let url = URL(fileURLWithPath: path(root: root))
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(DurnAIConfiguration.self, from: data) {
            return decoded
        }
        if root == nil,
           let old = try? Data(contentsOf: URL(fileURLWithPath: legacyPath)),
           let legacy = try? JSONDecoder().decode(DurnAIConfiguration.LegacyLLMConfig.self, from: old) {
            let migrated = DurnAIConfiguration(
                vendor: "custom",
                apiBase: DurnAIEndpoint.base(fromLegacyEndpoint: legacy.endpoint),
                model: legacy.model, apiKey: legacy.apiKey)
            _ = save(migrated)
            return migrated
        }
        return .default
    }

    @discardableResult
    public static func save(_ config: DurnAIConfiguration, root: String? = nil) -> Bool {
        let url = URL(fileURLWithPath: path(root: root))
        do {
            try FileManager.default.createDirectory(atPath: url.deletingLastPathComponent().path,
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(config)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: url.path)
            cacheLock.lock()
            cachedToken = nil
            cachedConfig = nil
            cacheLock.unlock()
            NotificationCenter.default.post(name: DurnAIConfigActions.didChangeNotification,
                                            object: nil)
            return true
        } catch { return false }
    }

    /// API Key 留空时按 DocCraft 口径回退到环境变量；环境变量值绝不出现在摘要 / 日志。
    public static func effectiveAPIKey(stored: String) -> String {
        let stored = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        let env = ProcessInfo.processInfo.environment
        for key in ["DURN_AI_API_KEY", "YUELIAI_API_KEY", "VITE_YUELIAI_API_KEY"] {
            if let value = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty { return value }
        }
        return ""
    }

    public static func effectiveAPIKey(_ config: DurnAIConfiguration) -> String {
        effectiveAPIKey(stored: config.apiKey)
    }

    public static func fileMode(root: String? = nil) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path(root: root)),
              let mode = attrs[.posixPermissions] as? NSNumber else { return "" }
        return String(format: "%o", mode.uint16Value & 0o777)
    }
}

extension DurnAIConfiguration {
    /// 仅用于读旧 K-034 配置做迁移，不对外暴露为配置真源。
    public struct LegacyLLMConfig: Codable {
        public var endpoint: String
        public var model: String
        public var apiKey: String
    }
}
