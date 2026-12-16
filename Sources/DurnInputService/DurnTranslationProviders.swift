import AppKit
import Foundation
import NaturalLanguage
import Translation
import FoundationModels

// K-034「截图翻译」三条真实通道，全部在本机判定、失败如实报错：
//   ① Apple Translation 框架（macOS 15+ 语言可用性预检 / macOS 26+ 设备端 session）
//   ② OpenAI 兼容 LLM API（默认本机 Ollama，可填任意 URL + 本机保存的 API Key）
//   ③ Apple Foundation Models（macOS 26+ 设备端 LLM）
// 没有语言包 / 设备不合格 / 未配置 / 请求失败时返回明确 status，绝不回填原文或伪造译文。

public enum DurnTranslationChannel: String, Codable, Equatable, CaseIterable {
    case apple
    case llm
    case foundation

    public var displayName: String {
        switch self {
        case .apple: return "系统翻译"
        case .llm: return "LLM API"
        case .foundation: return "Apple 端侧模型"
        }
    }
}

public struct DurnLLMConfig: Codable, Equatable {
    public var endpoint: String
    public var model: String
    public var apiKey: String

    public init(endpoint: String = DurnCaptureConfig.defaultLLMEndpoint,
                model: String = DurnCaptureConfig.defaultLLMModel,
                apiKey: String = "") {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
    }

    public static let `default` = DurnLLMConfig()

    /// 只暴露给 UI / 诊断的安全摘要，绝不把 apiKey 写进日志或报告。
    public var safeSummary: String {
        let host = URL(string: endpoint)?.host ?? "无效 URL"
        return "\(host) · \(model) · \(apiKey.isEmpty ? "无密钥" : "已配置密钥")"
    }
}

public struct DurnLLMConfigStore {
    /// K-036：生产路径（默认 Application Support）从统一 AI 配置投影；
    /// K-034 / 单测用的隔离临时目录仍读写旧文件，保证诊断不污染用户数据。
    private static func usesUnifiedStore(_ paths: DurnCapturePaths) -> Bool {
        paths.root == DurnCaptureSaveSettingsStore.defaultRoot()
    }

    /// K-036 投影纯函数：统一配置 → K-034/K-035 旧结构，供单测与诊断直接断言。
    public static func project(_ config: DurnAIConfiguration) -> DurnLLMConfig {
        DurnLLMConfig(endpoint: config.endpoints.chatURLString,
                      model: config.model, apiKey: config.apiKey)
    }

    public static func load(paths: DurnCapturePaths = .applicationSupport()) -> DurnLLMConfig {
        if usesUnifiedStore(paths) {
            return project(DurnAIConfigStore.load())
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: paths.llmConfig)),
              let decoded = try? JSONDecoder().decode(DurnLLMConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    @discardableResult
    public static func save(_ config: DurnLLMConfig,
                            paths: DurnCapturePaths = .applicationSupport()) -> Bool {
        if !usesUnifiedStore(paths) {
            _ = paths.ensureDirectories()
            guard let data = try? JSONEncoder().encode(config) else { return false }
            let url = URL(fileURLWithPath: paths.llmConfig)
            do {
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                      ofItemAtPath: url.path)
                return true
            } catch { return false }
        }
        var unified = DurnAIConfigStore.load()
        let base = DurnAIEndpoint.base(fromLegacyEndpoint: config.endpoint)
        unified.vendor = DurnAIEndpoint.resolve(
            DurnAIConfiguration(vendor: "custom", apiBase: base)).vendorID
        unified.apiBase = base
        unified.model = config.model
        unified.apiKey = config.apiKey
        return DurnAIConfigStore.save(unified)
    }
}

public struct DurnTranslationOutcome: Codable, Equatable {
    public var channel: String
    public var status: String
    public var translated: String
    public var detail: String

    public init(channel: String, status: String, translated: String = "", detail: String = "") {
        self.channel = channel
        self.status = status
        self.translated = translated
        self.detail = detail
    }

    public var isSuccess: Bool { status == "ok" && !translated.isEmpty }
}

/// 纯字符串语言对：Durn 部署目标仍是 macOS 12，而 `Locale.Language` 是 macOS 13+ 类型。
/// 只有真正调用 Translation / FoundationModels 的分支才把 identifier 转成 `Locale.Language`，
/// 否则整个翻译模块都会被 @available 抬到 13，旧系统直接不可用。
public struct DurnLanguagePair: Codable, Equatable {
    public var source: String
    public var target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }

    public var targetName: String { target.hasPrefix("zh") ? "简体中文" : "英文" }
}

/// 系统翻译（Translation.framework）的真实可用性。
/// 只描述本机事实：语言包是否已下载、语言对是否受支持、系统版本是否够用。
public enum DurnSystemTranslationStatus: String, Codable, Equatable {
    /// 语言包已安装，可以直接调用 TranslationSession。
    case ready
    /// 系统支持该语言对，但语言包还没下载；用户需要到系统设置里下载。
    case needsDownload
    /// 系统不支持该语言对。
    case unsupported
    /// 系统版本低于 macOS 15，没有 Translation.framework 的编程入口。
    case requiresNewerOS
    case unknown

    /// 面向使用者的简短状态说明（不出现框架名 / API 名）。
    public var shortMessage: String {
        switch self {
        case .ready: return "系统翻译可用"
        case .needsDownload: return "系统翻译语言包未下载"
        case .unsupported: return "系统翻译不支持该语言"
        case .requiresNewerOS: return "系统版本过低"
        case .unknown: return "系统翻译状态未知"
        }
    }
}

public enum DurnTranslationProviders {
    public static let systemTranslationSettingsURL =
        "x-apple.systempreferences:com.apple.Translation-Settings.extension"

    /// 源语言自动判定：中文 → 英文，其余 → 简体中文。
    public static func languagePair(for text: String) -> DurnLanguagePair {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let dominant = recognizer.dominantLanguage?.rawValue.lowercased() ?? "en"
        if dominant.hasPrefix("zh") {
            return DurnLanguagePair(source: "zh-Hans", target: "en")
        }
        return DurnLanguagePair(source: "en", target: "zh-Hans")
    }

    /// 中文占比判定：用于「原文已经是中文就不要再硬翻成中文」。
    /// 只统计汉字与拉丁字母，数字 / 标点不参与，避免一整片符号被当成中文。
    public static func isPredominantlyChinese(_ text: String) -> Bool {
        var han = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                han += 1
            case 0x41...0x5A, 0x61...0x7A:
                latin += 1
            default:
                break
            }
        }
        let total = han + latin
        guard total > 0 else { return false }
        return Double(han) / Double(total) >= 0.5
    }

    // MARK: 系统翻译可用性（真实查询语言包）

    public static func systemStatus(for text: String) async -> DurnSystemTranslationStatus {
        await systemStatus(for: languagePair(for: text))
    }

    public static func systemStatus(for pair: DurnLanguagePair) async
        -> DurnSystemTranslationStatus {
        guard #available(macOS 15.0, *) else { return .requiresNewerOS }
        let availability = LanguageAvailability()
        let status = await availability.status(
            from: Locale.Language(identifier: pair.source),
            to: Locale.Language(identifier: pair.target))
        switch status {
        case .installed: return .ready
        case .supported: return .needsDownload
        case .unsupported: return .unsupported
        @unknown default: return .unknown
        }
    }

    /// 语言包下载入口：系统设置 → 通用 → 语言与地区 → 翻译语言。
    public static func openSystemTranslationSettings() {
        guard let url = URL(string: systemTranslationSettingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    /// 系统翻译失败时给使用者看的一句话（不带状态码 / 框架名）。
    public static func failureMessage(_ outcome: DurnTranslationOutcome) -> String {
        switch outcome.status {
        case "emptyInput": return "没有可翻译的文字"
        case "languagePackMissing": return "系统翻译语言包未下载，请到系统设置下载后再试"
        case "unsupportedPair": return "系统翻译不支持这个语言对"
        case "requiresOS15", "requiresOS26": return "当前系统版本不支持系统翻译"
        case "unknownAvailability": return "暂时无法确认系统翻译是否可用"
        case "emptyResult": return "系统翻译没有返回内容"
        default: return "系统翻译失败"
        }
    }

    // MARK: ① Apple 系统翻译

    /// 分段送给系统翻译的一段文字，以及它与下一段之间的原始分隔符。
    /// 段落结构（空行 / 换行）在译文里原样保留，不做「一刀切截断」。
    public struct DurnTranslationChunk: Equatable {
        public var text: String
        public var separatorAfter: String

        public init(text: String, separatorAfter: String) {
            self.text = text
            self.separatorAfter = separatorAfter
        }
    }

    public enum DurnTextChunker {
        /// 单段上限：系统翻译对长句质量会下降，按段落 / 行 / 句切开更稳。
        public static let defaultLimit = 800
        /// 单次翻译的原文上限：超过就明确告诉用户缩小选区，不静默截断。
        public static let maxCharacters = 6000

        public static func chunks(_ text: String, limit: Int = defaultLimit) -> [DurnTranslationChunk] {
            let normalized = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let blocks = normalized.components(separatedBy: "\n\n")
            var result: [DurnTranslationChunk] = []
            for (index, block) in blocks.enumerated() {
                let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let pieces = splitBlock(trimmed, limit: max(80, limit))
                let blockSeparator = index < blocks.count - 1 ? "\n\n" : ""
                for (pieceIndex, piece) in pieces.enumerated() {
                    let separator = pieceIndex == pieces.count - 1 ? blockSeparator : "\n"
                    result.append(DurnTranslationChunk(text: piece, separatorAfter: separator))
                }
            }
            return result
        }

        /// 先按行装箱；单行本身超长时再按句号切，最后才按字符切（兜底）。
        static func splitBlock(_ block: String, limit: Int) -> [String] {
            if block.count <= limit { return [block] }
            var pieces: [String] = []
            var current = ""
            func flush() {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { pieces.append(trimmed) }
                current = ""
            }
            for line in block.components(separatedBy: "\n") {
                if line.count > limit {
                    flush()
                    pieces.append(contentsOf: splitLongLine(line, limit: limit))
                    continue
                }
                let candidate = current.isEmpty ? line : current + "\n" + line
                if candidate.count > limit {
                    flush()
                    current = line
                } else {
                    current = candidate
                }
            }
            flush()
            return pieces
        }

        static func splitLongLine(_ line: String, limit: Int) -> [String] {
            var pieces: [String] = []
            var current = ""
            for character in line {
                current.append(character)
                let isSentenceEnd = "。！？；.!?;".contains(character)
                if isSentenceEnd, current.count >= limit / 2 {
                    pieces.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                } else if current.count >= limit {
                    pieces.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            }
            let tail = current.trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { pieces.append(tail) }
            return pieces
        }
    }

    public struct AppleAvailability: Codable, Equatable {
        public var osSupported: Bool
        public var supportedLanguageCount: Int
        public var pairStatus: String
        public var ready: Bool
    }

    @available(macOS 15.0, *)
    public static func appleAvailability(for text: String) async -> AppleAvailability {
        let pair = languagePair(for: text)
        let availability = LanguageAvailability()
        let languages = await availability.supportedLanguages
        // 只有 macOS 15+ 分支里才把字符串转成 Locale.Language（macOS 13+ 类型）。
        let status = await availability.status(
            from: Locale.Language(identifier: pair.source),
            to: Locale.Language(identifier: pair.target))
        let label: String
        switch status {
        case .installed: label = "installed"
        case .supported: label = "supported"
        case .unsupported: label = "unsupported"
        @unknown default: label = "unknown"
        }
        var ready = false
        if #available(macOS 26.0, *) {
            ready = label == "installed"
        }
        return AppleAvailability(osSupported: true, supportedLanguageCount: languages.count,
                                 pairStatus: label, ready: ready)
    }

    /// 系统翻译：先查语言包，再调用设备端翻译会话。
    /// 语言包缺失 / 语言对不支持 / 系统太旧都返回明确状态，绝不回填原文。
    public static func appleTranslate(_ text: String) async -> DurnTranslationOutcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DurnTranslationOutcome(channel: "apple", status: "emptyInput", detail: "没有可翻译的文字")
        }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.count <= DurnTextChunker.maxCharacters else {
            return DurnTranslationOutcome(
                channel: "apple", status: "tooLong",
                detail: "选中的文字有 \(normalized.count) 字，超过单次上限 "
                    + "\(DurnTextChunker.maxCharacters) 字；请缩小选区后再试")
        }
        switch await systemStatus(for: text) {
        case .requiresNewerOS:
            return DurnTranslationOutcome(channel: "apple", status: "requiresOS15",
                                          detail: "系统翻译需要 macOS 15 或更新版本")
        case .unsupported:
            return DurnTranslationOutcome(
                channel: "apple", status: "unsupportedPair",
                detail: "系统翻译不支持这个语言对；请改用其它翻译方式")
        case .needsDownload:
            return DurnTranslationOutcome(
                channel: "apple", status: "languagePackMissing",
                detail: "系统翻译语言包未下载：到「系统设置 → 通用 → 语言与地区 → 翻译语言」下载后重试")
        case .unknown:
            return DurnTranslationOutcome(channel: "apple", status: "unknownAvailability",
                                          detail: "暂时无法确认系统翻译是否可用，请稍后重试")
        case .ready:
            break
        }
        guard #available(macOS 26.0, *) else {
            return DurnTranslationOutcome(
                channel: "apple", status: "requiresOS26",
                detail: "系统翻译会话需要 macOS 26 或更新版本；当前系统请用系统翻译浮层")
        }
        let pair = languagePair(for: text)
        do {
            // TranslationSession(installedSource:target:) 只在语言包已安装、
            // 且系统为 macOS 26+ 时可用，构造参数同样要在这里才转成 Locale.Language。
            let session = TranslationSession(
                installedSource: Locale.Language(identifier: pair.source),
                target: Locale.Language(identifier: pair.target))
            let chunks = DurnTextChunker.chunks(normalized)
            var pieces: [String] = []
            for chunk in chunks {
                let response = try await session.translate(chunk.text)
                let part = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !part.isEmpty else {
                    return DurnTranslationOutcome(channel: "apple", status: "emptyResult",
                                                  detail: "系统翻译没有返回内容")
                }
                pieces.append(part + chunk.separatorAfter)
            }
            let translated = pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translated.isEmpty else {
                return DurnTranslationOutcome(channel: "apple", status: "emptyResult",
                                              detail: "系统翻译没有返回内容")
            }
            let segmented = chunks.count > 1 ? "，分 \(chunks.count) 段保留段落" : ""
            return DurnTranslationOutcome(channel: "apple", status: "ok",
                                          translated: translated,
                                          detail: "系统翻译（设备端）\(segmented)，不联网")
        } catch let error as TranslationError where TranslationError.notInstalled ~= error {
            // 语言包在查询与调用之间被移除：同样如实报「未下载」，不冒充成功。
            return DurnTranslationOutcome(
                channel: "apple", status: "languagePackMissing",
                detail: "系统翻译语言包未下载：到「系统设置 → 通用 → 语言与地区 → 翻译语言」下载后重试")
        } catch {
            return DurnTranslationOutcome(channel: "apple", status: "requestFailed",
                                          detail: "系统翻译失败：\(error.localizedDescription)")
        }
    }

    // MARK: ② OpenAI 兼容 LLM API

    public static func llmTranslate(_ text: String, config: DurnLLMConfig,
                                    session: URLSession = .shared) async -> DurnTranslationOutcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DurnTranslationOutcome(channel: "llm", status: "emptyInput", detail: "没有可翻译的文字")
        }
        guard let url = URL(string: config.endpoint),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            return DurnTranslationOutcome(channel: "llm", status: "notConfigured",
                                          detail: "LLM 端点无效或未配置")
        }
        let targetName = languagePair(for: text).targetName
        let messages: [[String: String]] = [
            ["role": "system", "content": "你是翻译器。把用户给出的文字翻译成\(targetName)，只输出译文，不要解释、不要加引号。"],
            ["role": "user", "content": text]
        ]

        // 统一配置的 endpoint 可能已经是原生 /api/chat（K-036 投影），
        // 也可能仍是旧的 /v1/chat/completions；两条都归一到同一套 payload / 解析。
        let nativeURL: URL? = url.path.hasSuffix("/api/chat") ? url : ollamaNativeURL(from: url)
        let aiConfig = DurnAIConfiguration(model: config.model)
        if let target = nativeURL {
            let body = DurnAIService.chatPayload(messages: messages, config: aiConfig,
                                                  style: .ollamaNative)
            return await requestLLM(body: body, url: target, config: config, session: session,
                                     parse: { data in
                let text = DurnAIService.parseChatText(data)
                return text.isEmpty ? nil : text
            }, channelDetail: "Ollama 原生 /api/chat，think 关闭，本机推理")
        }

        let body = DurnAIService.chatPayload(messages: messages, config: aiConfig,
                                             style: .openAI)
        return await requestLLM(body: body, url: url, config: config, session: session,
                                 parse: { data in
            let text = DurnAIService.parseChatText(data)
            return text.isEmpty ? nil : text
        }, channelDetail: "OpenAI 兼容 chat/completions")
    }

    private static func ollamaNativeURL(from url: URL) -> URL? {
        guard url.path.hasSuffix("/v1/chat/completions") else { return nil }
        let host = url.host?.lowercased() ?? ""
        guard host == "localhost" || host == "127.0.0.1" || host == "::1",
              (url.port ?? 80) == 11434,
              let scheme = url.scheme, let port = url.port else { return nil }
        return URL(string: "\(scheme)://\(host):\(port)/api/chat")
    }

    private static func requestLLM(body: [String: Any], url: URL, config: DurnLLMConfig,
                                   session: URLSession,
                                   parse: (Data) -> String?,
                                   channelDetail: String) async -> DurnTranslationOutcome {
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return DurnTranslationOutcome(channel: "llm", status: "requestFailed", detail: "请求体构造失败")
        }
        var request = URLRequest(url: url, timeoutInterval: DurnCaptureConfig.llmTimeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // K-036：API Key 留空时按统一配置口径回退到环境变量，但环境变量值
        // 绝不写回配置文件、也不出现在任何摘要 / 报告里。
        let key = DurnAIConfigStore.effectiveAPIKey(stored: config.apiKey)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = payload
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
                return DurnTranslationOutcome(channel: "llm", status: "requestFailed",
                                              detail: "HTTP \(code)：\(snippet)")
            }
            guard let content = parse(data) else {
                return DurnTranslationOutcome(channel: "llm", status: "requestFailed",
                                              detail: "响应里没有可用的译文内容")
            }
            return DurnTranslationOutcome(channel: "llm", status: "ok", translated: content,
                                          detail: "\(config.safeSummary) · \(channelDetail) · 真实 HTTP 响应")
        } catch {
            return DurnTranslationOutcome(channel: "llm", status: "requestFailed",
                                          detail: "LLM 请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: ③ Apple Foundation Models

    @available(macOS 26.0, *)
    public static func foundationTranslate(_ text: String) async -> DurnTranslationOutcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DurnTranslationOutcome(channel: "foundation", status: "emptyInput", detail: "没有可翻译的文字")
        }
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            let targetName = languagePair(for: text).targetName
            do {
                let session = LanguageModelSession(model: model)
                let response = try await session.respond(
                    to: "把下面文字翻译成\(targetName)，只输出译文：\n\(text)")
                return DurnTranslationOutcome(channel: "foundation", status: "ok",
                                              translated: response.content,
                                              detail: "Apple Foundation Models 设备端推理，不联网")
            } catch {
                return DurnTranslationOutcome(channel: "foundation", status: "requestFailed",
                                              detail: "端侧模型推理失败：\(error.localizedDescription)")
            }
        case .unavailable(let reason):
            return DurnTranslationOutcome(channel: "foundation", status: "deviceNotEligible",
                                          detail: "本机 Apple Intelligence 不可用，原因：\(reason)；此通道在当前设备上无法使用。")
        @unknown default:
            return DurnTranslationOutcome(channel: "foundation", status: "unavailable",
                                          detail: "端侧模型状态未知")
        }
    }

    public static func foundationTranslateChecked(_ text: String) async -> DurnTranslationOutcome {
        if #available(macOS 26.0, *) {
            return await foundationTranslate(text)
        }
        return DurnTranslationOutcome(channel: "foundation", status: "requiresOS26",
                                      detail: "Apple Foundation Models 需要 macOS 26 或更新版本")
    }

    /// 三通道一次跑完：用户能同时看到系统 / LLM / 端侧模型的真实结果或真实失败原因。
    public static func translateAll(_ text: String, config: DurnLLMConfig) async -> [DurnTranslationOutcome] {
        async let apple = appleTranslate(text)
        async let llm = llmTranslate(text, config: config)
        async let foundation = foundationTranslateChecked(text)
        return await [apple, llm, foundation]
    }
}
