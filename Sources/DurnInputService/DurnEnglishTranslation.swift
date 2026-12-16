import Foundation

// 第二列「英文翻译」的唯一链路与状态：
//   ① 系统翻译（Translation.framework）优先，语言包就绪才调用；
//   ② 系统确实不可用时，才允许 AI 作为补充；
//   ③ 每一级都有硬超时，任何失败都落到可展示的终止态，绝不长期停在「生成中」。

/// 候选面板第二列的下半部分状态。面板只读这一份，避免 loading / 失败 / 结果互相打架。
public enum DurnEnglishTranslationState: Equatable {
    case idle
    case loading
    case ready([String])
    case unavailable(String)
}

public enum DurnEnglishTranslationSource: String, Codable, Equatable {
    case system
    case ai
    case none

    /// 面板标题里展示的来源，让用户分得清「系统翻译」和「AI 补充」。
    public var shortLabel: String {
        switch self {
        case .system: return "系统"
        case .ai: return "AI"
        case .none: return ""
        }
    }
}

public struct DurnEnglishTranslationResult: Equatable {
    public var rows: [String]
    public var source: DurnEnglishTranslationSource
    /// 没有结果时的简短原因（面向使用者，不出现框架名 / HTTP 细节）。
    public var message: String?
    public var detail: String
    public var elapsedMilliseconds: Int

    public init(rows: [String] = [], source: DurnEnglishTranslationSource = .none,
                message: String? = nil, detail: String = "",
                elapsedMilliseconds: Int = 0) {
        self.rows = rows
        self.source = source
        self.message = message
        self.detail = detail
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public enum DurnEnglishTranslationChain {
    /// 系统翻译是设备端调用，正常在 1s 内返回；8s 仍未返回就按失败处理。
    public static let systemDeadlineSeconds: Double = 8
    /// AI 替补的硬上限（含本机模型名解析）。超过就终止，面板不再转圈。
    public static let aiDeadlineSeconds: Double = 10
    public static let maxRows = 3

    // MARK: - 纯函数（单测直接覆盖）

    /// 只有含汉字的候选才需要翻译；英文 / 数字 / 符号串不发请求，也不硬翻。
    public static func shouldTranslate(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }

    /// 解析模型输出：按行取前 3 条，去掉编号 / 引号 / 项目符号。
    public static func parseRows(_ answer: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in answer.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            line = line.replacingOccurrences(
                of: #"^\s*(?:\d+[\.\)、:：]|[-*•])\s*"#,
                with: "", options: .regularExpression)
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))
            guard !line.isEmpty, line.rangeOfCharacter(from: .letters) != nil else { continue }
            guard seen.insert(line.lowercased()).inserted else { continue }
            result.append(line)
            if result.count == maxRows { break }
        }
        return result
    }

    /// 系统翻译通常只给一条译文；按行拆分并去掉空行，最多 3 条。
    public static func rows(fromSystemTranslation text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.rangeOfCharacter(from: .letters) != nil else { continue }
            guard seen.insert(line.lowercased()).inserted else { continue }
            result.append(line)
            if result.count == maxRows { break }
        }
        return result
    }

    public static func conciseSystemMessage(_ status: DurnSystemTranslationStatus) -> String {
        switch status {
        case .ready: return "系统翻译失败"
        case .needsDownload: return "系统语言包未下载，到系统设置下载"
        case .unsupported: return "系统翻译不支持该语言"
        case .requiresNewerOS: return "系统版本过低"
        case .unknown: return "系统翻译状态未知"
        }
    }

    public static func conciseAIMessage(_ result: DurnAIChatResult) -> String {
        if result.httpCode == 404 { return "AI 模型未安装，请在设置更换" }
        switch result.status {
        case "invalidURL": return "AI 服务地址无效"
        case "emptyAnswer": return "AI 没有返回译文"
        case "requestFailed":
            let detail = result.detail.lowercased()
            if detail.contains("timeout") || detail.contains("timed out")
                || detail.contains("超时") || detail.contains("cancelled") {
                return "AI 响应超时"
            }
            return "AI 服务不可用"
        default:
            return "AI 翻译失败"
        }
    }

    /// 两级原因合并成一句短的展示文案（最多两个短语）。
    public static func combinedMessage(_ system: String?, _ ai: String?) -> String {
        let parts = [system, ai].compactMap { $0 }.filter { !$0.isEmpty }
        if parts.isEmpty { return "翻译暂不可用" }
        return parts.prefix(2).joined(separator: " · ")
    }

    // MARK: - 链路

    /// 系统优先、AI 补充。`system` 只在语言包就绪时调用；`ai` 只在确实没有译文时调用。
    /// 任意一级阻塞都受硬超时约束，函数一定在有限时间内返回一个可展示的结果。
    public static func resolve(
        text: String,
        systemStatus: DurnSystemTranslationStatus,
        system: @escaping () async -> DurnTranslationOutcome,
        aiConfigured: Bool,
        ai: @escaping () async -> DurnAIChatResult,
        systemDeadline: Double = systemDeadlineSeconds,
        aiDeadline: Double = aiDeadlineSeconds
    ) async -> DurnEnglishTranslationResult {
        let started = Date()
        var systemReason: String?
        if systemStatus == .ready {
            let outcome = await withDeadline(seconds: systemDeadline) { await system() }
            if let outcome, outcome.isSuccess {
                let rows = rows(fromSystemTranslation: outcome.translated)
                if !rows.isEmpty {
                    return result(rows: rows, source: .system, message: nil,
                                  detail: outcome.detail, started: started)
                }
            }
            systemReason = outcome == nil
                ? "系统翻译超时"
                : conciseSystemMessage(.ready)
        } else {
            // 未就绪时不发无意义的调用，直接记下原因。
            systemReason = conciseSystemMessage(systemStatus)
        }
        guard aiConfigured else {
            return result(rows: [], source: .none, message: systemReason,
                          detail: "AI 未配置", started: started)
        }
        guard let chat = await withDeadline(seconds: aiDeadline, { await ai() }) else {
            return result(rows: [], source: .none,
                          message: combinedMessage(systemReason, "AI 响应超时"),
                          detail: "AI 硬超时 \(Int(aiDeadline))s", started: started)
        }
        if chat.ok {
            let rows = parseRows(chat.answer)
            if !rows.isEmpty {
                return result(rows: rows, source: .ai, message: nil,
                              detail: chat.detail, started: started)
            }
            return result(rows: [], source: .none,
                          message: combinedMessage(systemReason, "AI 没有返回译文"),
                          detail: chat.detail, started: started)
        }
        return result(rows: [], source: .none,
                      message: combinedMessage(systemReason, conciseAIMessage(chat)),
                      detail: chat.detail, started: started)
    }

    /// 真实 AI 请求：先解析本机可用模型名（避免「配置写了但没安装」直接 404），
    /// 再用硬上限作为本次请求的超时。
    public static func aiChat(text: String,
                              promptTemplate: String,
                              config: DurnAIConfiguration) async -> DurnAIChatResult {
        var effective = config
        effective.timeoutSeconds = aiDeadlineSeconds
        if effective.endpoints.style == .ollamaNative {
            let resolved = await DurnAIService.resolveChatModel(config: effective)
            if !resolved.isEmpty { effective.model = resolved }
        }
        let instruction = promptTemplate.isEmpty
            ? "把下面这段中文翻译为英文：\(text)"
            : promptTemplate.replacingOccurrences(of: "{text}", with: text)
        let messages: [[String: String]] = [
            ["role": "system",
             "content": "你是中文输入法的英译助手。把用户给出的中文翻译成 3 条不同表达的地道英文，每行一条；不要编号、不要解释、不要引号。"],
            ["role": "user", "content": instruction]
        ]
        return await DurnAIService.chat(messages: messages, config: effective)
    }

    // MARK: - 硬超时

    /// 在指定时间后一定返回 nil，即使 `operation` 不响应取消。
    /// 用一次性 continuation + 独立计时任务实现，不依赖被调用方配合取消。
    public static func withDeadline<T>(seconds: Double,
                                       _ operation: @escaping () async -> T) async -> T? {
        let work = Task { await operation() }
        return await withCheckedContinuation { continuation in
            let once = DurnDeadlineOnce(continuation)
            Task {
                let value = await work.value
                once.finish(value)
            }
            Task {
                let nanos = UInt64(max(seconds, 0.05) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                work.cancel()
                once.finish(nil)
            }
        }
    }

    private static func result(rows: [String],
                               source: DurnEnglishTranslationSource,
                               message: String?,
                               detail: String,
                               started: Date) -> DurnEnglishTranslationResult {
        DurnEnglishTranslationResult(
            rows: rows, source: source, message: message, detail: detail,
            elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
    }
}

/// 只允许第一个完成者恢复 continuation，避免超时与结果同时到达时二次 resume。
private final class DurnDeadlineOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<T?, Never>

    init(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: T?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: value)
    }
}
