import Foundation
import DurnCore
import DurnProtocol
import DurnRuntime
import DurnStorage

public struct CandidateKnowledgeProduceOutcome: Equatable {
    public var observations: Int
    public var generated: Int
    public var rejected: Int
    public var newOccurrences: Int
    public var requested: Bool
    public var versionID: String?

    public init(
        observations: Int,
        generated: Int,
        rejected: Int,
        newOccurrences: Int,
        requested: Bool,
        versionID: String?
    ) {
        self.observations = observations
        self.generated = generated
        self.rejected = rejected
        self.newOccurrences = newOccurrences
        self.requested = requested
        self.versionID = versionID
    }

    public var noNewData: Bool { observations == 0 && !requested }
}

public enum CandidateKnowledgeProducerError: Error, Equatable {
    case disabled
    case unavailable(String)
    case failed(String)
}

/// Runtime B：增量采样 → 真 LLM 请求 → 结构化解析 → 本地治理 → 原子发布。
/// 本类不被 CandidateProvider 或 InputSession 引用，无法进入实时输入关键路径。
public final class CandidateKnowledgeProducer {
    private let repository: CandidateKnowledgeRepository
    private let session: URLSession
    private let configurationProvider: () -> DurnAIConfiguration
    private let enabledProvider: () -> Bool
    private let lock = NSLock()
    private var running = false

    public init(
        repository: CandidateKnowledgeRepository,
        session: URLSession = .shared,
        configuration: @escaping () -> DurnAIConfiguration = { DurnAIConfigStore.load() },
        enabled: @escaping () -> Bool = { DurnSettingsStore().load().predictiveKnowledgeEnabled }
    ) {
        self.repository = repository
        self.session = session
        self.configurationProvider = configuration
        self.enabledProvider = enabled
    }

    /// 异步启动；同一时间只允许一个生产任务，重复点击或多次失活不会并发打 LLM。
    @discardableResult
    public func start(
        model: ContextPredictionModel,
        trigger: CandidateKnowledgeTrigger,
        completion: @escaping (Result<CandidateKnowledgeProduceOutcome, CandidateKnowledgeProducerError>) -> Void
    ) -> Bool {
        lock.lock()
        guard !running else {
            lock.unlock()
            return false
        }
        running = true
        lock.unlock()

        Task(priority: .utility) {
            let result: Result<CandidateKnowledgeProduceOutcome, CandidateKnowledgeProducerError>
            do {
                result = .success(try await produce(model: model, trigger: trigger))
            } catch let error as CandidateKnowledgeProducerError {
                result = .failure(error)
            } catch {
                result = .failure(.failed(error.localizedDescription))
            }
            self.lock.lock()
            self.running = false
            self.lock.unlock()
            await MainActor.run { completion(result) }
        }
        return true
    }

    /// 可注入 URLSession 的真实生产实现；单测用 URLProtocol 截获 HTTP，不伪造模型结果。
    public func produce(
        model: ContextPredictionModel,
        trigger: CandidateKnowledgeTrigger,
        now: Date = Date()
    ) async throws -> CandidateKnowledgeProduceOutcome {
        guard enabledProvider() else { throw CandidateKnowledgeProducerError.disabled }
        let state = repository.loadState()
        let stamp = now.timeIntervalSinceReferenceDate
        if trigger == .idle, let retry = state.nextRetryAt, retry > stamp {
            return CandidateKnowledgeProduceOutcome(
                observations: 0, generated: 0, rejected: 0,
                newOccurrences: 0, requested: false, versionID: nil)
        }

        let batch = CandidateKnowledgeBatchBuilder.makeBatch(
            model: model, state: state, trigger: trigger)
        guard !batch.observations.isEmpty else {
            return CandidateKnowledgeProduceOutcome(
                observations: 0, generated: 0, rejected: 0,
                newOccurrences: batch.newOccurrences, requested: false, versionID: nil)
        }

        var config = configurationProvider()
        guard config.endpoints.chatURL != nil, !config.endpoints.chatURLString.isEmpty else {
            let message = "模型地址无效，请先在 AI API 配置里填写服务地址"
            try persistFailure(message, state: state, model: model, now: stamp)
            throw CandidateKnowledgeProducerError.unavailable(message)
        }
        let resolvedModel = await DurnAIService.resolveChatModel(config: config, session: session)
        if !resolvedModel.isEmpty { config.model = resolvedModel }

        let result = await DurnAIService.chat(
            messages: CandidateKnowledgeResponseParser.messages(for: batch),
            config: config,
            session: session)
        guard result.ok else {
            try persistFailure(result.detail, state: state, model: model, now: stamp)
            throw CandidateKnowledgeProducerError.failed(result.detail)
        }

        let parsed: [CandidateKnowledgeCandidate]
        do {
            parsed = try CandidateKnowledgeResponseParser.parse(result.answer)
        } catch {
            let message = "模型没有返回有效的候选知识 JSON"
            try persistFailure(message, state: state, model: model, now: stamp)
            throw CandidateKnowledgeProducerError.failed(message)
        }

        var successState = state
        successState.analyzedCounts = successState.analyzedCounts.filter {
            model.words[$0.key] != nil
        }
        for (word, count) in batch.analyzedCounts {
            successState.analyzedCounts[word] = count
        }
        successState.lastRunAt = stamp
        successState.lastSuccessAt = stamp
        successState.nextRetryAt = nil
        successState.failureCount = 0
        successState.lastError = nil

        let existing = Set(repository.currentEntries().map {
            CandidateKnowledgeGovernance.key(
                reading: $0.candidate.reading, text: $0.candidate.candidateText)
        })
        let reviewed = CandidateKnowledgeGovernance.review(
            parsed, batch: batch, existingKeys: existing)

        let versionID: String?
        if reviewed.accepted.isEmpty {
            try repository.saveState(successState)
            versionID = nil
        } else {
            do {
                let version = try repository.publish(
                    newCandidates: reviewed.accepted,
                    state: successState,
                    trigger: trigger,
                    now: now)
                versionID = version.id
            } catch {
                try persistFailure(
                    "候选知识发布失败：\(error.localizedDescription)",
                    state: state, model: model, now: stamp)
                throw CandidateKnowledgeProducerError.failed("候选知识发布失败")
            }
        }
        return CandidateKnowledgeProduceOutcome(
            observations: batch.observations.count,
            generated: reviewed.accepted.count,
            rejected: reviewed.rejected,
            newOccurrences: batch.newOccurrences,
            requested: true,
            versionID: versionID)
    }

    /// 失败只保存退避状态，不推进 analyzedCounts；恢复后会重试同一批增量。
    private func persistFailure(
        _ message: String,
        state: CandidateKnowledgeState,
        model: ContextPredictionModel,
        now stamp: TimeInterval
    ) throws {
        var next = state
        next.analyzedCounts = next.analyzedCounts.filter { model.words[$0.key] != nil }
        next.lastRunAt = stamp
        next.failureCount = min(20, state.failureCount + 1)
        let exponent = max(0, min(6, next.failureCount - 1))
        next.nextRetryAt = stamp + min(3600, 60 * pow(2, Double(exponent)))
        next.lastError = String(message.prefix(300))
        try repository.saveState(next)
    }

    /// 设置页与 IMK 失活调度共用一个实例，保证进程内任务互斥。
    public static var shared: CandidateKnowledgeProducer? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let sharedInstance { return sharedInstance }
        guard let runtime = DurnRuntime.shared else { return nil }
        let producer = CandidateKnowledgeProducer(repository: runtime.candidateKnowledge)
        sharedInstance = producer
        return producer
    }
}

private let sharedLock = NSLock()
private var sharedInstance: CandidateKnowledgeProducer?
