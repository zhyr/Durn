import Foundation
import DurnCore
import DurnStorage
import DurnRuntime

// Task 5：AI 候选语料一键优化。
//
// 设计要点（对应 spec AC-1/AC-2/AC-6）：
// - 仅在用户点击时触发，不做任何闲时/后台自动调用；
// - 发送给 AI 的数据严格限定为「拼音串 reading + 可选现有候选词」，
//   绝不发送上屏文本 / 上下文 / 用户文档内容；落盘的 last_prompt 也只存 reading；
// - 复用 DurnAIService.chat（其内部复用 authorizedRequest / chatPayload /
//   parseChatText / resolveChatModel），不重写 HTTP 与鉴权，API Key 不入日志；
// - 异步执行不阻塞输入主线程，completion 回主线程；
// - 失败如实返回原因，不伪造成功、不写脏数据；
// - 同一 reading 在幂等窗口内重复触发不重复请求 AI。

/// 单条 reading 优化失败的可读记录（reason 不含 API Key）。
public struct AICorpusFailedReading: Equatable {
    public let reading: String
    public let reason: String

    public init(reading: String, reason: String) {
        self.reading = reading
        self.reason = reason
    }
}

/// 一次 optimize 的结果。部分成功时 `generated > 0` 且 `failedReadings` 非空；
/// 全部失败时 `optimize` 会抛出 `.allFailed`，不会返回本结构。
public struct AICorpusOptimizeOutcome: Equatable {
    /// 成功落盘的候选词条数。
    public var generated: Int
    /// 实际发起 AI 请求的 reading 数（已去重、已扣减幂等跳过）。
    public var requestedReadings: Int
    /// 请求失败或无产出的 reading 及原因。
    public var failedReadings: [AICorpusFailedReading]

    public init(generated: Int, requestedReadings: Int, failedReadings: [AICorpusFailedReading]) {
        self.generated = generated
        self.requestedReadings = requestedReadings
        self.failedReadings = failedReadings
    }
}

public enum AICorpusOptimizerError: Error, Equatable {
    /// 未配置可用端点（与 DurnAIService.optimizeInput 的 .unavailable 同口径）。
    case unavailable(String)
    /// 发起了请求但没有任何 reading 产出候选（全部失败 / 返回空）。
    case allFailed([AICorpusFailedReading])
}

/// 用户点「一键优化」时的协调器：收集当前组合串 + 最近失败记录的 reading，
/// 逐个请求 AI 生成分词候选并落盘到 ai_corpus。
///
/// 可测试设计：repository / session / 配置读取 / 取引擎 top 候选 全部可注入，
/// 默认值走真实 DurnRuntime 与 DurnAIConfigStore。单测用 mock URLSession + 临时库注入。
public final class AICorpusOptimizer {
    private let repository: AICorpusRepository
    private let session: URLSession
    private let configurationProvider: () -> DurnAIConfiguration
    /// 取当前引擎 top 候选的可注入入口；默认不查引擎（见取舍说明），只发 reading。
    private let topCandidatesProvider: (String) -> [String]

    private let recentFailuresDays: Int
    private let recentFailuresLimit: Int
    private let minReadingLength: Int
    private let maxCandidatesPerReading: Int
    private let maxWordLength: Int
    private let idempotencyWindow: TimeInterval

    private let idempotency = AICorpusRequestIdempotency()

    public init(
        repository: AICorpusRepository,
        session: URLSession = .shared,
        configuration: @escaping () -> DurnAIConfiguration = { DurnAIConfigStore.load() },
        topCandidates: @escaping (String) -> [String] = { _ in [] },
        recentFailuresDays: Int = 7,
        recentFailuresLimit: Int = 200,
        minReadingLength: Int = 4,
        maxCandidatesPerReading: Int = 20,
        maxWordLength: Int = 32,
        idempotencyWindow: TimeInterval = 60
    ) {
        self.repository = repository
        self.session = session
        self.configurationProvider = configuration
        self.topCandidatesProvider = topCandidates
        self.recentFailuresDays = max(0, recentFailuresDays)
        self.recentFailuresLimit = max(1, recentFailuresLimit)
        self.minReadingLength = max(1, minReadingLength)
        self.maxCandidatesPerReading = max(1, maxCandidatesPerReading)
        self.maxWordLength = max(1, maxWordLength)
        self.idempotencyWindow = max(0, idempotencyWindow)
    }

    // MARK: - 公开入口

    /// 异步优化：收集 readings → 逐个请求 AI → 落盘，返回生成条数等统计。
    /// 不在主线程执行；调用方负责在 MainActor 消费结果（或用 completion 重载）。
    public func optimize(
        currentComposition: String,
        recentFailuresFrom model: ContinuousInputModel
    ) async throws -> AICorpusOptimizeOutcome {
        let config = configurationProvider()
        let endpoints = config.endpoints
        guard endpoints.chatURL != nil, !endpoints.chatURLString.isEmpty else {
            throw AICorpusOptimizerError.unavailable(
                "模型地址无效，请先在 AI API 配置里填写服务地址")
        }

        // 与 optimizeInput 同口径：Ollama 常以 name:latest 存储，先解析一次真实模型名。
        var resolvedConfig = config
        let resolvedModel = await DurnAIService.resolveChatModel(config: config, session: session)
        if !resolvedModel.isEmpty { resolvedConfig.model = resolvedModel }

        // 仅 host，用于落盘 endpoint_host；不含 path / key。
        let endpointHost = endpoints.chatURL?.host ?? URL(string: endpoints.base)?.host

        let readings = collectReadings(currentComposition: currentComposition, model: model)

        var generated = 0
        var requested = 0
        var failed: [AICorpusFailedReading] = []
        let now = Date()

        for reading in readings {
            // 幂等：窗口内已请求过的 reading 直接跳过，不重复打 AI。
            if await idempotency.markAndShouldSkip(reading, now: now, window: idempotencyWindow) {
                continue
            }
            requested += 1

            let candidates = topCandidatesProvider(reading)
            let messages = Self.segmentationMessages(reading: reading, candidates: candidates)
            let result = await DurnAIService.chat(
                messages: messages, config: resolvedConfig, session: session)

            guard result.ok else {
                // detail 来自 chat：HTTP 状态 / 连接错误 / 解析错误，均不含 API Key。
                failed.append(AICorpusFailedReading(reading: reading, reason: result.detail))
                await idempotency.unmark(reading)
                continue
            }

            let parsed = Self.parseCandidates(
                result.answer, maxCount: maxCandidatesPerReading, maxWordLength: maxWordLength)
            guard !parsed.isEmpty else {
                failed.append(AICorpusFailedReading(
                    reading: reading, reason: "模型没有返回可用候选"))
                await idempotency.unmark(reading)
                continue
            }

            for item in parsed {
                // last_prompt 只存 reading（AC-6：绝不存上屏内容 / 上下文 / key）。
                if repository.upsert(
                    reading: reading, word: item.word, confidence: item.confidence,
                    endpointHost: endpointHost, prompt: reading) {
                    generated += 1
                }
            }
        }

        if requested > 0 && generated == 0 {
            throw AICorpusOptimizerError.allFailed(failed)
        }
        return AICorpusOptimizeOutcome(
            generated: generated, requestedReadings: requested, failedReadings: failed)
    }

    /// 便利重载：内部在后台 Task 执行，完成后在主线程回调 completion。
    public func optimize(
        currentComposition: String,
        recentFailuresFrom model: ContinuousInputModel,
        completion: @escaping (Result<AICorpusOptimizeOutcome, AICorpusOptimizerError>) -> Void
    ) {
        Task {
            // 每次一键优化顺便做衰减清理：删 30 天未命中(hit=0)的过期记录，并裁到 5000 条上限。
            _ = repository.purge(olderThanDays: 30, minHitCount: 0)
            _ = repository.trim(toMax: 5000)
            let outcome: Result<AICorpusOptimizeOutcome, AICorpusOptimizerError>
            do {
                outcome = .success(try await optimize(
                    currentComposition: currentComposition, recentFailuresFrom: model))
            } catch let error as AICorpusOptimizerError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.allFailed([
                    AICorpusFailedReading(reading: "", reason: error.localizedDescription)
                ]))
            }
            await MainActor.run { completion(outcome) }
        }
    }

    // MARK: - 候选解析（纯函数，便于单测）

    /// 把模型返回文本切成候选词列表。
    /// 规则：按换行 / 逗号（中英文）/ 顿号切分；每行可在词后用 `|` 或制表符带置信度，
    /// 解析失败则置信度为 0；去空、去重、限长、限量。AI 没给置信度时默认 0（仍落盘）。
    public static func parseCandidates(
        _ text: String, maxCount: Int = 20, maxWordLength: Int = 32
    ) -> [(word: String, confidence: Double)] {
        guard maxCount > 0, maxWordLength > 0 else { return [] }
        let normalized = text
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
        let rawTokens = normalized.split { $0 == "\n" || $0 == "\r" || $0 == "," }
        var result: [(word: String, confidence: Double)] = []
        var seen = Set<String>()
        for token in rawTokens {
            let raw = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let word: String
            let confidence: Double
            if let splitIndex = raw.firstIndex(where: { $0 == "\t" || $0 == "|" }) {
                let left = String(raw[..<splitIndex]).trimmingCharacters(in: .whitespaces)
                let right = String(raw[raw.index(after: splitIndex)...])
                    .trimmingCharacters(in: .whitespaces)
                word = left
                confidence = Double(right) ?? 0
            } else {
                word = raw
                confidence = 0
            }
            guard !word.isEmpty, word.count <= maxWordLength else { continue }
            guard seen.insert(word).inserted else { continue }
            result.append((word: word, confidence: confidence))
            if result.count >= maxCount { break }
        }
        return result
    }

    // MARK: - 内部

    /// 构造发给 AI 的消息：只含 reading + 可选现有候选词，绝不带上屏内容（AC-6）。
    private static func segmentationMessages(reading: String, candidates: [String]) -> [[String: String]] {
        let userContent: String
        if candidates.isEmpty {
            userContent = "拼音串：\(reading)\n请输出更自然的中文分词候选词。"
        } else {
            let list = candidates.joined(separator: "、")
            userContent = "拼音串：\(reading)\n现有候选：\(list)\n请在此基础上输出更自然的中文分词候选词。"
        }
        return [
            ["role": "system",
             "content": "你是中文输入法分词助手。只输出候选词，每行一个，不要解释、不要引号、不要标点。可在词后用 | 加置信度（0~1），不给也行。"],
            ["role": "user", "content": userContent]
        ]
    }

    /// 收集待优化的 reading：当前组合串（若非空且够长）+ 最近失败记录，去重、限量。
    private func collectReadings(
        currentComposition: String, model: ContinuousInputModel
    ) -> [String] {
        let nowRef = Date().timeIntervalSinceReferenceDate
        let cutoff = nowRef - TimeInterval(recentFailuresDays) * 86_400
        var ordered: [String] = []
        var seen = Set<String>()

        func append(_ reading: String) {
            let r = reading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard r.count >= minReadingLength else { return }
            guard seen.insert(r).inserted else { return }
            ordered.append(r)
        }

        append(currentComposition)

        // 失败来源 ①：编辑后才上屏的片段（editedBeforeCommit == true）。
        for seg in model.segments {
            guard seg.editedBeforeCommit else { continue }
            guard seg.timestamp >= cutoff else { continue }
            append(seg.reading)
            if ordered.count >= recentFailuresLimit { break }
        }
        // 失败来源 ②：重输计数 > 0 的粘接词。
        for record in model.bonds.values {
            guard record.reinputCount > 0 else { continue }
            guard record.lastUpdated >= cutoff else { continue }
            append(record.reading)
            if ordered.count >= recentFailuresLimit { break }
        }

        return Array(ordered.prefix(recentFailuresLimit))
    }
}

/// 幂等键存储：actor 保证并发安全，记录最近请求过的 reading 及时间戳。
private actor AICorpusRequestIdempotency {
    private var requested: [String: Date] = [:]

    /// 返回 true 表示该 reading 仍在窗口内、应跳过本次请求；false 表示放行并已记录。
    func markAndShouldSkip(_ reading: String, now: Date, window: TimeInterval) -> Bool {
        if let last = requested[reading] {
            let elapsed = now.timeIntervalSince(last)
            if elapsed >= 0 && elapsed < window { return true }
        }
        requested[reading] = now
        // 防止字典无限膨胀：超过阈值时清理已过期条目。
        if requested.count > 1024 {
            let cutoff = now.addingTimeInterval(-window)
            requested = requested.filter { $0.value > cutoff }
        }
        return false
    }

    /// 请求失败时解除标记：允许用户立即重试，而不是在窗口内被静默跳过、
    /// 让面板误报「已生成 0 条」。
    func unmark(_ reading: String) {
        requested.removeValue(forKey: reading)
    }
}

// MARK: - 进程级共享实例

public extension AICorpusOptimizer {
    /// 面板与偏好设置两个「一键优化」入口共用同一实例，
    /// 保证 60s 幂等窗口跨点击去重（幂等状态是实例级的）。
    /// 懒加载一个常驻 DurnRuntime 取 aiCorpus 仓库；与各控制器自有的 runtime
    /// 连接同一个 SQLite 文件，写入对其它连接的后续查询可见。
    /// 首次失败（如后台预热时与迁移瞬时竞争）不缓存 nil：下次访问重试，
    /// 避免「一次瞬时失败 → 进程内永久不可用」；本机存储真不可用时调用方如实提示。
    static var shared: AICorpusOptimizer? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let existing = sharedInstance { return existing }
        guard let runtime = DurnRuntime.shared else { return nil }
        let optimizer = AICorpusOptimizer(repository: runtime.aiCorpus)
        sharedInstance = optimizer
        return optimizer
    }
}

private let sharedLock = NSLock()
private var sharedInstance: AICorpusOptimizer?
