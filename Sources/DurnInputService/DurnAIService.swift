import Foundation

// K-036 AI 服务联通：全部是真 HTTP 请求，不 mock、不伪造成功。
// 响应解析移植 DocCraft llmendpoint.cpp 的语义：只取可见答案
// （message.content → output_text → choices[0].text / content parts），
// reasoning / thinking / reasoning_content 一律不当答案。

public struct DurnAIConnectionResult: Codable, Equatable {
    public var ok: Bool
    public var status: String
    public var httpCode: Int
    public var elapsedMilliseconds: Int
    public var endpoint: String
    public var models: [String]
    public var detail: String
}

public struct DurnAIChatResult: Codable, Equatable {
    public var ok: Bool
    public var status: String
    public var httpCode: Int
    public var elapsedMilliseconds: Int
    public var answer: String
    public var endpoint: String
    public var detail: String

    public init(ok: Bool, status: String, httpCode: Int, elapsedMilliseconds: Int,
                answer: String, endpoint: String, detail: String) {
        self.ok = ok
        self.status = status
        self.httpCode = httpCode
        self.elapsedMilliseconds = elapsedMilliseconds
        self.answer = answer
        self.endpoint = endpoint
        self.detail = detail
    }
}

/// 第三列「AI 优化」的状态。输入法只在用户停手后请求一次，
/// 结果异步回填面板；任何失败都如实展示原因，不伪造成功。
public enum DurnAIOptimizationState: Equatable {
    /// 功能关闭 / 未配置有效服务地址。
    case unavailable(String)
    /// 还没有可优化的组合串。
    case idle
    /// 正在请求配置的模型（本地或云端）。
    case loading(model: String)
    /// 拿到可用结果。
    case ready(text: String, model: String)
    /// 请求失败，附本机可读原因。
    case failed(String)
}

public enum DurnAIService {
    /// 连通检测超时独立且更短：参考 DocCraft 的 8s，不要把「本机没起服务」
    /// 拖成用户等 90 秒。
    public static let probeTimeoutSeconds: Double = 8

    // MARK: - 请求体

    public static func chatPayload(messages: [[String: String]],
                                   config: DurnAIConfiguration,
                                   style: DurnAIRequestStyle) -> [String: Any] {
        switch style {
        case .ollamaNative:
            // K-035 实测：/v1/chat/completions 会忽略 think:false，思考型模型 100s 超时
            // 且 content 为空；原生 /api/chat 带 think:false 约 0.85s 返回真答案。
            return ["model": config.model, "messages": messages,
                    "stream": false, "think": false]
        case .openAI:
            return ["model": config.model, "messages": messages,
                    "stream": false,
                    "temperature": config.temperature,
                    "max_tokens": config.maxTokens]
        }
    }

    // MARK: - 响应解析（纯函数，单测可覆盖）

    /// 数组型 content：跳过 reasoning / thinking 段，只拼接可见文本。
    private static func visibleText(_ value: Any?) -> String {
        if let text = value as? String, !text.isEmpty { return text }
        guard let parts = value as? [[String: Any]] else { return "" }
        var result = ""
        for part in parts {
            if let type = part["type"] as? String,
               type == "reasoning" || type == "thinking" { continue }
            if let text = part["text"] as? String { result += text }
            else if let text = part["content"] as? String { result += text }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 与 DocCraft llmChatText 同口径。顶层 message（Ollama 原生）优先，
    /// 再 choices[0]，最后 output_text / choice.text。
    public static func parseChatText(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ""
        }
        if let message = json["message"] as? [String: Any] {
            let text = visibleText(message["content"])
            if !text.isEmpty { return text }
            let output = visibleText(message["output_text"])
            if !output.isEmpty { return output }
        }
        if let choices = json["choices"] as? [[String: Any]], let first = choices.first {
            if let message = first["message"] as? [String: Any] {
                let text = visibleText(message["content"])
                if !text.isEmpty { return text }
                // reasoning_content 是思考链，不是答案，绝不返回。
                let output = visibleText(message["output_text"])
                if !output.isEmpty { return output }
            }
            let choiceText = visibleText(first["text"])
            if !choiceText.isEmpty { return choiceText }
        }
        return visibleText(json["output_text"])
    }

    /// Ollama /api/tags 返回 models[].name，OpenAI /v1/models 返回 data[].id。
    public static func parseModels(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var names: [String] = []
        if let models = json["models"] as? [[String: Any]] {
            for item in models {
                if let name = item["name"] as? String, !name.isEmpty { names.append(name) }
                else if let name = item["id"] as? String, !name.isEmpty { names.append(name) }
            }
        }
        if let data = json["data"] as? [[String: Any]] {
            for item in data {
                if let name = item["id"] as? String, !name.isEmpty { names.append(name) }
            }
        }
        return names
    }

    public static func parseError(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] else { return "" }
        if let text = error as? String { return text }
        if let object = error as? [String: Any], let message = object["message"] as? String {
            return message
        }
        return ""
    }

    // MARK: - 真 HTTP 联通

    private static func authorizedRequest(url: URL, config: DurnAIConfiguration,
                                          timeout: Double) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = DurnAIConfigStore.effectiveAPIKey(config)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// GET modelsURL，真请求、真计时、真状态码；失败如实返回原因。
    public static func testConnection(config: DurnAIConfiguration,
                                      session: URLSession = .shared) async -> DurnAIConnectionResult {
        let endpoints = config.endpoints
        guard let url = endpoints.modelsURL, !endpoints.modelsURLString.isEmpty else {
            return DurnAIConnectionResult(
                ok: false, status: "invalidURL", httpCode: 0, elapsedMilliseconds: 0,
                endpoint: endpoints.modelsURLString, models: [],
                detail: "模型列表地址无效，请检查服务地址")
        }
        var request = authorizedRequest(url: url, config: config,
                                        timeout: probeTimeoutSeconds)
        request.httpMethod = "GET"
        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
                return DurnAIConnectionResult(
                    ok: false, status: "httpError", httpCode: code,
                    elapsedMilliseconds: elapsed, endpoint: url.absoluteString,
                    models: [], detail: "HTTP \(code)：\(snippet)")
            }
            let models = parseModels(data)
            return DurnAIConnectionResult(
                ok: true, status: "ok", httpCode: code, elapsedMilliseconds: elapsed,
                endpoint: url.absoluteString, models: models,
                detail: models.isEmpty
                    ? "服务可达，但没有返回模型列表，接口可能不提供 /models"
                    : "服务可达，发现 \(models.count) 个模型")
        } catch {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            return DurnAIConnectionResult(
                ok: false, status: "requestFailed", httpCode: 0,
                elapsedMilliseconds: elapsed, endpoint: url.absoluteString,
                models: [], detail: "连接失败：\(error.localizedDescription)")
        }
    }

    /// 真 POST 一次极短对话，验证「配置能不能真的出答案」，而不只是端口通不通。
    public static func sendTestChat(config: DurnAIConfiguration,
                                   prompt: String = "请只回复两个字：正常",
                                   session: URLSession = .shared) async -> DurnAIChatResult {
        let endpoints = config.endpoints
        guard let url = endpoints.chatURL, !endpoints.chatURLString.isEmpty else {
            return DurnAIChatResult(
                ok: false, status: "invalidURL", httpCode: 0, elapsedMilliseconds: 0,
                answer: "", endpoint: endpoints.chatURLString,
                detail: "对话地址无效，请检查服务地址")
        }
        let messages: [[String: String]] = [
            ["role": "system", "content": "你是连通性测试器。只输出用户要求的内容，不解释。"],
            ["role": "user", "content": prompt]
        ]
        // 本机 Ollama 的模型名可能带 :latest，或用户换了模型但配置里仍是旧名字。
        // 连通性测试必须优先用本机真实存在的模型，不能因为「模型名不存在」把
        // 整个打包门禁判死；真正的失败原因会写进 detail。
        var effective = config
        if endpoints.style == .ollamaNative {
            let resolved = await resolveChatModel(config: config, session: session)
            if !resolved.isEmpty {
                effective.model = resolved
            }
        }
        let body = chatPayload(messages: messages, config: effective, style: endpoints.style)
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return DurnAIChatResult(ok: false, status: "requestFailed", httpCode: 0,
                                    elapsedMilliseconds: 0, answer: "",
                                    endpoint: url.absoluteString, detail: "请求体构造失败")
        }
        var request = authorizedRequest(url: url, config: config,
                                        timeout: config.timeoutSeconds)
        request.httpMethod = "POST"
        request.httpBody = payload
        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
                return DurnAIChatResult(
                    ok: false, status: "httpError", httpCode: code,
                    elapsedMilliseconds: elapsed, answer: "",
                    endpoint: url.absoluteString, detail: "HTTP \(code)：\(snippet)")
            }
            let answer = parseChatText(data)
            guard !answer.isEmpty else {
                let reason = parseError(data)
                return DurnAIChatResult(
                    ok: false, status: "emptyAnswer", httpCode: code,
                    elapsedMilliseconds: elapsed, answer: "",
                    endpoint: url.absoluteString,
                    detail: reason.isEmpty
                        ? "服务有响应但没解析出答案，思考型模型可能只返回 reasoning"
                        : "服务返回错误：\(reason)")
            }
            return DurnAIChatResult(
                ok: true, status: "ok", httpCode: code, elapsedMilliseconds: elapsed,
                answer: answer, endpoint: url.absoluteString,
                detail: "真实对话成功 · \(endpoints.style.rawValue) · \(config.safeSummary)")
        } catch {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            return DurnAIChatResult(
                ok: false, status: "requestFailed", httpCode: 0,
                elapsedMilliseconds: elapsed, answer: "",
                endpoint: url.absoluteString, detail: "对话请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 通用对话（插件窗口共用）

    /// 供 AI 助手改写 / Prompt 执行 / 第三方连接器复用的真实对话入口。
    /// 与连通测试完全同一条 HTTP / 解析路径，成功才返回文本，失败带可读原因。
    public static func chat(
        messages: [[String: String]],
        config: DurnAIConfiguration,
        session: URLSession = .shared
    ) async -> DurnAIChatResult {
        let endpoints = config.endpoints
        guard let url = endpoints.chatURL, !endpoints.chatURLString.isEmpty else {
            return DurnAIChatResult(
                ok: false, status: "invalidURL", httpCode: 0, elapsedMilliseconds: 0,
                answer: "", endpoint: endpoints.chatURLString,
                detail: "对话地址无效，请先在 AI API 配置里填写服务地址")
        }
        let body = chatPayload(messages: messages, config: config, style: endpoints.style)
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return DurnAIChatResult(ok: false, status: "requestFailed", httpCode: 0,
                                    elapsedMilliseconds: 0, answer: "",
                                    endpoint: url.absoluteString, detail: "请求体构造失败")
        }
        var request = authorizedRequest(url: url, config: config,
                                        timeout: config.timeoutSeconds)
        request.httpMethod = "POST"
        request.httpBody = payload
        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
                return DurnAIChatResult(
                    ok: false, status: "httpError", httpCode: code,
                    elapsedMilliseconds: elapsed, answer: "",
                    endpoint: url.absoluteString, detail: "HTTP \(code)：\(snippet)")
            }
            let answer = parseChatText(data)
            guard !answer.isEmpty else {
                let reason = parseError(data)
                return DurnAIChatResult(
                    ok: false, status: "emptyAnswer", httpCode: code,
                    elapsedMilliseconds: elapsed, answer: "",
                    endpoint: url.absoluteString,
                    detail: reason.isEmpty ? "服务有响应但没解析出答案" : "服务返回错误：\(reason)")
            }
            return DurnAIChatResult(
                ok: true, status: "ok", httpCode: code, elapsedMilliseconds: elapsed,
                answer: answer, endpoint: url.absoluteString,
                detail: "真实对话成功 · \(endpoints.style.rawValue)")
        } catch {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            return DurnAIChatResult(
                ok: false, status: "requestFailed", httpCode: 0,
                elapsedMilliseconds: elapsed, answer: "",
                endpoint: url.absoluteString, detail: "对话请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 候选面板第三列：AI 模型优化

    /// 候选优化的请求超时：用户正在打字，不能让面板等太久。
    public static let optimizationTimeoutSeconds: Double = 20

    /// 用「第一列选中词 + 第二列同音短语」请求模型，返回面板可直接展示的状态。
    ///
    /// 端点策略与 `chat` 对齐：使用用户在 AI API 配置里填写的端点（本地或云端），
    /// 不再只允许本机地址；只有未配置 / 地址无效时才提前返回 `.unavailable`。
    /// prompt 来自用户偏好里的「AI 助手提示词」，`{text}` 会被替换成候选组合；
    /// 任何失败都返回 `.failed` 并带上可读原因，面板不会显示假的成功结果。
    public static func optimizeInput(
        word: String,
        phrase: String,
        promptTemplate: String,
        config: DurnAIConfiguration,
        session: URLSession = .shared
    ) async -> DurnAIOptimizationState {
        let endpoints = config.endpoints
        // 与 chat 同口径：仅在没有可用端点时提前返回，不拒绝云端地址。
        guard let url = endpoints.chatURL, !endpoints.chatURLString.isEmpty else {
            return .unavailable("模型地址无效，请先在 AI API 配置里填写服务地址")
        }
        let model = await resolveChatModel(config: config, session: session)
        guard !model.isEmpty else { return .failed("没有可用对话模型") }

        let payload = phrase.isEmpty || phrase == word
            ? "选中词：\(word)"
            : "选中词：\(word)\n同音短语：\(phrase)"
        let instruction = promptTemplate
            .replacingOccurrences(of: "{text}", with: payload)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let messages: [[String: String]] = [
            ["role": "system",
             "content": "你是中文输入法的候选优化助手。只输出优化后的短语本身，最多 20 个汉字，不要解释、不要加引号。"],
            ["role": "user",
             "content": instruction.isEmpty
                ? "请把下面两个候选组合成更自然的高频短语：\(payload)"
                : instruction]
        ]
        var body = chatPayload(messages: messages, config: config, style: endpoints.style)
        body["model"] = model
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .failed("请求体构造失败")
        }
        var request = authorizedRequest(url: url, config: config,
                                        timeout: optimizationTimeoutSeconds)
        request.httpMethod = "POST"
        request.httpBody = data
        do {
            let (responseData, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let reason = parseError(responseData)
                return .failed(reason.isEmpty ? "HTTP \(code)" : reason)
            }
            let answer = parseChatText(responseData)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { return .failed("模型没有返回可用文本") }
            return .ready(text: answer, model: model)
        } catch {
            return .failed("连接失败：\(error.localizedDescription)")
        }
    }

    /// 本机 Ollama 常以 `name:latest` 存储模型，而配置里可能只写了 `qwen3.5`。
    /// 这里读一次 /api/tags，优先匹配用户配置的模型，其次取第一个非 embedding 模型，
    /// 避免「模型名差一个 :latest 就 404」。
    public static func resolveChatModel(
        config: DurnAIConfiguration, session: URLSession = .shared
    ) async -> String {
        let endpoints = config.endpoints
        guard endpoints.style == .ollamaNative, let url = endpoints.modelsURL else {
            return config.model
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "GET"
        guard let (data, _) = try? await session.data(for: request) else { return config.model }
        let names = parseModels(data).filter { !$0.lowercased().contains("embed") }
        let configured = config.model
        if let hit = names.first(where: { $0 == configured || $0.hasPrefix(configured + ":") }) {
            return hit
        }
        return names.first ?? configured
    }
}
