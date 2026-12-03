import Foundation
import DurnProtocol

/// AI 候选语料查询边界：由 DurnStorage（AICorpusRepository）实现，
/// Core 不依赖 SQLite，与 DictionaryLookup / PhraseLookup 保持同一套分层。
public protocol AICorpusLookup {
    func entries(forReading reading: String) -> [AICorpusRecord]
}

public struct AICorpusRecord: Equatable {
    public var id: Int64
    public var word: String
    public var reading: String
    public var confidence: Double
    public var hitCount: Int

    public init(id: Int64, word: String, reading: String, confidence: Double, hitCount: Int) {
        self.id = id
        self.word = word
        self.reading = reading
        self.confidence = confidence
        self.hitCount = hitCount
    }
}

/// AI 一键优化生成候选的运行时叠加 Provider。
///
/// 设计约束（对应 AC-3 / FR-4）：
///   · `metadata.source = "ai.corpus"`，带 `ai-corpus` tag；
///   · priority 取低值（40），且 `CandidatePolicy` 强制把它归入 `extended` 层，
///     即便读音恰好等于当前输入，也绝不进入 personal / clicked / exact 抢首位；
///   · 同 primary 去重由 `CandidateManager` / `InputSession` 统一处理（原生召回先到先得）；
///   · 屏蔽由 `CandidateBanStore` 在会话层统一过滤，Provider 本身不重复过滤。
public final class AICorpusCandidateProvider: CandidateProvider {
    public let identifier = "ai.corpus"
    private let lookup: AICorpusLookup

    public init(lookup: AICorpusLookup) {
        self.lookup = lookup
    }

    public func match(_ request: MatchRequest) -> [Candidate] {
        guard request.mode == .chinese, !request.input.isEmpty else { return [] }
        let reading = request.input.lowercased()
        return lookup.entries(forReading: reading).map { entry in
            let base = min(max(entry.confidence, 0.0), 1.0)
            // 命中是强使用先验：被反复选中的词应压过模型初始置信度差，但有界（最多 +0.6）。
            // 该加成只影响同类 AI 候选的相对顺序；tier 仍强制 extended，绝不会越层抢首位。
            let hitBoost = min(Double(entry.hitCount) * 0.15, 0.6)
            let score = min(1.0, base + hitBoost)
            return Candidate(
                candidateID: "cand_ai_corpus_\(entry.id)",
                sessionID: request.sessionID,
                type: entry.word.count > 6 ? .sentence : .text,
                // 读音随候选走：与 DictionaryProvider 一致，供面板展示与部分上屏链路使用。
                content: CandidateContent(primary: entry.word,
                                          secondary: entry.reading,
                                          raw: request.input),
                metadata: CandidateMetadata(
                    title: entry.word,
                    source: "ai.corpus",
                    tags: ["ai-corpus"],
                    languages: ["zh-CN"]
                ),
                match: CandidateMatch(
                    // AI 候选是扩展召回，不是精确词典命中：用 prefix 在策略层之外也保持低调。
                    strategy: .prefix,
                    trigger: request.input,
                    score: score,
                    confidence: entry.confidence >= 0.5 ? "high" : "medium",
                    matchedTerms: [entry.reading]
                ),
                // priority 40 ≤ 60，落 extended；usageWeight 记录命中强度，作为同层内的弱先验。
                ranking: CandidateRanking(
                    priority: 40,
                    personalWeight: 0,
                    usageWeight: min(Double(entry.hitCount) / 10.0, 1.0)
                )
            )
        }
    }
}
