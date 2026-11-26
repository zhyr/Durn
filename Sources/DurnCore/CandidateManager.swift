import Foundation
import DurnProtocol

public struct RankingEngine {
    public init() {}

    /// 排序分 = 显式优先级 + 匹配分 + 个人权重 + 使用权重。
    /// 分数只用于同一轮候选的相对排序，不代表概率或正确率。
    public func score(_ candidate: Candidate) -> Double {
        let priority = Double(candidate.ranking.priority) / 100.0
        return priority * 0.5
            + candidate.match.score * 0.35
            + candidate.ranking.personalWeight * 0.10
            + candidate.ranking.usageWeight * 0.05
    }

    public func rank(_ candidates: [Candidate]) -> [Candidate] {
        candidates.enumerated().sorted { lhs, rhs in
            let left = score(lhs.element)
            let right = score(rhs.element)
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }
}

public struct CandidateDetail: Codable, Equatable {
    public var candidate: Candidate
    public var availableActions: [CandidateAction]

    public init(candidate: Candidate, availableActions: [CandidateAction]) {
        self.candidate = candidate
        self.availableActions = availableActions
    }
}

public final class CandidateManager {
    private var providers: [CandidateProvider]
    private let rankingEngine: RankingEngine
    private var candidatesByID: [String: Candidate] = [:]
    private let lock = NSLock()

    public init(providers: [CandidateProvider] = [], rankingEngine: RankingEngine = RankingEngine()) {
        self.providers = providers
        self.rankingEngine = rankingEngine
    }

    public func register(_ provider: CandidateProvider) {
        lock.lock()
        providers.append(provider)
        lock.unlock()
    }

    public func query(
        _ request: MatchRequest,
        limit: Int = 30,
        allowedProviders: Set<String>? = nil
    ) -> CandidateResult {
        let started = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        let currentProviders = providers
        lock.unlock()

        var merged: [Candidate] = []
        for provider in currentProviders {
            // 设置页关闭的 Provider 不参与召回；nil 表示全部启用（单元测试默认路径）。
            if let allowed = allowedProviders, !allowed.contains(provider.identifier) { continue }
            merged.append(contentsOf: provider.match(request))
        }

        var seen = Set<String>()
        var deduped: [Candidate] = []
        for candidate in merged {
            let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
            if seen.contains(key) { continue }
            // 跨 Provider 的候选同样必须满足协议，非法候选不进入 UI。
            guard CandidateValidator.isValid(candidate) else { continue }
            seen.insert(key)
            deduped.append(candidate)
        }

        let ranked = Array(rankingEngine.rank(deduped).prefix(limit))
        lock.lock()
        for candidate in ranked {
            candidatesByID[candidate.candidateID] = candidate
        }
        lock.unlock()

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        return CandidateResult(requestID: request.requestID, candidates: ranked, elapsedMs: elapsed)
    }

    public func expand(candidateID: String) -> CandidateDetail? {
        lock.lock()
        defer { lock.unlock() }
        guard let candidate = candidatesByID[candidateID] else { return nil }
        return CandidateDetail(candidate: candidate, availableActions: candidate.actions)
    }

    public func reset() {
        lock.lock()
        candidatesByID.removeAll()
        lock.unlock()
    }
}
