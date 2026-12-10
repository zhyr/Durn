import Foundation

/// LLM 异步候选知识的数据契约。与 Runtime A 的 Candidate 分离：
/// 这些记录只有经过本地治理、发布到当前版本后，才会被实时 Provider 读取。
public enum CandidateKnowledgeType: String, Codable, Equatable {
    case word
    case phrase
    case sentenceFragment = "sentence_fragment"
    case expressionPattern = "expression_pattern"
}

public enum CandidateKnowledgeProvenance: String, Codable, Equatable {
    /// 候选文本和读音确实出现在本机已确认上屏统计中。
    case observed
    /// 模型根据上下文推断，尚未被用户实际使用确认。
    case inferred
}

public enum CandidateKnowledgeTrigger: String, Codable, Equatable {
    case manual
    case idle
}

public struct CandidateKnowledgeCandidate: Codable, Equatable {
    public var candidateText: String
    public var candidateType: CandidateKnowledgeType
    /// 供本地前缀召回使用；必须是纯 ASCII 拼音。
    public var reading: String
    public var sourceContext: [String]
    public var contextKeywords: [String]
    public var relatedTerms: [String]
    public var transitionTerms: [String]
    public var language: String
    public var domain: String
    public var confidence: Double
    public var provenance: CandidateKnowledgeProvenance

    public init(
        candidateText: String,
        candidateType: CandidateKnowledgeType,
        reading: String,
        sourceContext: [String] = [],
        contextKeywords: [String] = [],
        relatedTerms: [String] = [],
        transitionTerms: [String] = [],
        language: String = "zh-CN",
        domain: String = "",
        confidence: Double = 0,
        provenance: CandidateKnowledgeProvenance = .inferred
    ) {
        self.candidateText = candidateText
        self.candidateType = candidateType
        self.reading = reading
        self.sourceContext = sourceContext
        self.contextKeywords = contextKeywords
        self.relatedTerms = relatedTerms
        self.transitionTerms = transitionTerms
        self.language = language
        self.domain = domain
        self.confidence = confidence
        self.provenance = provenance
    }

    private enum CodingKeys: String, CodingKey {
        case candidateText = "candidate_text"
        case candidateType = "candidate_type"
        case reading
        case sourceContext = "source_context"
        case contextKeywords = "context_keywords"
        case relatedTerms = "related_terms"
        case transitionTerms = "transition_terms"
        case language, domain, confidence, provenance
    }
}

public struct CandidateKnowledgeStoredEntry: Equatable {
    public var candidate: CandidateKnowledgeCandidate
    public var hitCount: Int
    public var createdAt: TimeInterval
    public var lastHit: TimeInterval?
    public var versionID: String

    public init(
        candidate: CandidateKnowledgeCandidate,
        hitCount: Int = 0,
        createdAt: TimeInterval,
        lastHit: TimeInterval? = nil,
        versionID: String
    ) {
        self.candidate = candidate
        self.hitCount = hitCount
        self.createdAt = createdAt
        self.lastHit = lastHit
        self.versionID = versionID
    }
}

public struct CandidateKnowledgeVersion: Equatable {
    public var id: String
    public var createdAt: TimeInterval
    public var recordCount: Int
    public var trigger: CandidateKnowledgeTrigger

    public init(
        id: String,
        createdAt: TimeInterval,
        recordCount: Int,
        trigger: CandidateKnowledgeTrigger
    ) {
        self.id = id
        self.createdAt = createdAt
        self.recordCount = recordCount
        self.trigger = trigger
    }
}

/// 增量水位和失败退避状态。`analyzedCounts` 只在 LLM 请求成功且结果完成治理后推进，
/// 因此进程退出、断网或后台任务取消都不会静默跳过尚未分析的数据。
public struct CandidateKnowledgeState: Codable, Equatable {
    public var analyzedCounts: [String: Int]
    public var lastRunAt: TimeInterval?
    public var lastSuccessAt: TimeInterval?
    public var nextRetryAt: TimeInterval?
    public var failureCount: Int
    public var lastError: String?

    public init(
        analyzedCounts: [String: Int] = [:],
        lastRunAt: TimeInterval? = nil,
        lastSuccessAt: TimeInterval? = nil,
        nextRetryAt: TimeInterval? = nil,
        failureCount: Int = 0,
        lastError: String? = nil
    ) {
        self.analyzedCounts = analyzedCounts
        self.lastRunAt = lastRunAt
        self.lastSuccessAt = lastSuccessAt
        self.nextRetryAt = nextRetryAt
        self.failureCount = failureCount
        self.lastError = lastError
    }

    private enum Keys: String, CodingKey {
        case analyzedCounts, lastRunAt, lastSuccessAt, nextRetryAt, failureCount, lastError
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let base = CandidateKnowledgeState()
        self.init(
            analyzedCounts: (try container.decodeIfPresent([String: Int].self, forKey: .analyzedCounts)) ?? base.analyzedCounts,
            lastRunAt: try container.decodeIfPresent(TimeInterval.self, forKey: .lastRunAt),
            lastSuccessAt: try container.decodeIfPresent(TimeInterval.self, forKey: .lastSuccessAt),
            nextRetryAt: try container.decodeIfPresent(TimeInterval.self, forKey: .nextRetryAt),
            failureCount: (try container.decodeIfPresent(Int.self, forKey: .failureCount)) ?? base.failureCount,
            lastError: try container.decodeIfPresent(String.self, forKey: .lastError)
        )
    }
}
