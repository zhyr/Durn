import Foundation
import DurnProtocol

/// 一次发给 Runtime B 的最小化统计批次。只包含已经由本地预测模型确认过的中文词、
/// 拼音、次数和上下文；不包含时间戳、原始按键、完整句子或宿主文本。
public struct CandidateKnowledgeBatch: Equatable {
    public var observations: [CandidateKnowledgeObservation]
    /// 本次成功处理后允许推进的增量水位。
    public var analyzedCounts: [String: Int]
    public var newOccurrences: Int

    public init(
        observations: [CandidateKnowledgeObservation],
        analyzedCounts: [String: Int],
        newOccurrences: Int
    ) {
        self.observations = observations
        self.analyzedCounts = analyzedCounts
        self.newOccurrences = newOccurrences
    }
}

public struct CandidateKnowledgeObservation: Codable, Equatable {
    public var word: String
    public var reading: String
    public var occurrences: Int
    public var contexts: [String]

    public init(word: String, reading: String, occurrences: Int, contexts: [String]) {
        self.word = word
        self.reading = reading
        self.occurrences = occurrences
        self.contexts = contexts
    }
}

public enum CandidateKnowledgeBatchBuilder {
    /// 敏感片段不进入上传批次。这里采用保守丢弃，而不是改写后假装仍是用户原词。
    static let sensitiveMarkers = [
        "密码", "口令", "身份证", "银行卡", "信用卡", "手机号", "电话号码",
        "密钥", "私钥", "访问令牌", "验证码"
    ]

    public static func containsSensitiveContent(_ text: String) -> Bool {
        sensitiveMarkers.contains(where: { text.localizedStandardContains($0) })
    }

    public static func makeBatch(
        model: ContextPredictionModel,
        state: CandidateKnowledgeState,
        trigger: CandidateKnowledgeTrigger,
        maxObservations: Int = 60,
        minimumIdleOccurrences: Int = 6
    ) -> CandidateKnowledgeBatch {
        var selected: [(stat: ContextWordStat, delta: Int, contexts: [String])] = []
        var totalNew = 0

        for stat in model.words.values {
            let previous = state.analyzedCounts[stat.word] ?? 0
            let delta = stat.count - previous
            guard delta > 0,
                  let reading = ContextPredictionModel.normalizedReading(stat.reading),
                  ContextPredictionModel.isPredictableWord(
                    stat.word, limit: 24),
                  !containsSensitiveContent(stat.word) else { continue }
            totalNew += delta

            var contexts: [(String, Int)] = []
            for (key, transitions) in model.transitions {
                guard let transition = transitions.first(where: { $0.next == stat.word }) else { continue }
                let parts = key.split(separator: "\u{1F}").map(String.init)
                let valid = parts.allSatisfy {
                    ContextPredictionModel.isPredictableWord($0, limit: 24)
                        && !containsSensitiveContent($0)
                }
                guard valid, !parts.isEmpty else { continue }
                contexts.append((parts.joined(separator: " / "), transition.count))
            }
            contexts.sort {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0 < $1.0
            }
            selected.append((stat, delta, Array(contexts.prefix(3).map(\.0))))
        }

        selected.sort {
            if $0.delta != $1.delta { return $0.delta > $1.delta }
            if $0.stat.lastUsed != $1.stat.lastUsed { return $0.stat.lastUsed > $1.stat.lastUsed }
            return $0.stat.word < $1.stat.word
        }
        let threshold = trigger == .manual ? 1 : max(1, minimumIdleOccurrences)
        guard totalNew >= threshold else {
            return CandidateKnowledgeBatch(observations: [], analyzedCounts: [:], newOccurrences: totalNew)
        }

        let chosen = selected.prefix(max(1, maxObservations))
        var counts: [String: Int] = [:]
        let observations = chosen.map { item -> CandidateKnowledgeObservation in
            counts[item.stat.word] = item.stat.count
            return CandidateKnowledgeObservation(
                word: item.stat.word,
                reading: item.stat.reading,
                occurrences: item.delta,
                contexts: item.contexts
            )
        }
        return CandidateKnowledgeBatch(
            observations: observations,
            analyzedCounts: counts,
            newOccurrences: totalNew
        )
    }
}

public enum CandidateKnowledgeParseError: Error, Equatable {
    case invalidJSON
}

/// 模型响应解析与提示词均为纯函数，便于验证结构化契约和隐私边界。
public enum CandidateKnowledgeResponseParser {
    private struct Envelope: Decodable {
        var candidates: [RawCandidate]?
    }

    private struct RawCandidate: Decodable {
        var candidateText: String?
        var candidateType: String?
        var reading: String?
        var sourceContext: [String]?
        var contextKeywords: [String]?
        var relatedTerms: [String]?
        var transitionTerms: [String]?
        var language: String?
        var domain: String?
        var confidence: Double?
        var provenance: String?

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

    public static func parse(_ text: String) throws -> [CandidateKnowledgeCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CandidateKnowledgeParseError.invalidJSON }
        var payload = trimmed
        if payload.hasPrefix("```") {
            var lines = payload.components(separatedBy: .newlines)
            if !lines.isEmpty { lines.removeFirst() }
            if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                lines.removeLast()
            }
            payload = lines.joined(separator: "\n")
        }
        if !payload.hasPrefix("{"), !payload.hasPrefix("[") {
            if let start = payload.firstIndex(of: "{"), let end = payload.lastIndex(of: "}") {
                payload = String(payload[start...end])
            } else if let start = payload.firstIndex(of: "["), let end = payload.lastIndex(of: "]") {
                payload = String(payload[start...end])
            }
        }
        guard let data = payload.data(using: .utf8) else {
            throw CandidateKnowledgeParseError.invalidJSON
        }
        let decoder = JSONDecoder()
        let raw: [RawCandidate]
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            raw = envelope.candidates ?? []
        } else if let array = try? decoder.decode([RawCandidate].self, from: data) {
            raw = array
        } else {
            throw CandidateKnowledgeParseError.invalidJSON
        }
        return raw.compactMap { item in
            guard let text = item.candidateText,
                  let type = CandidateKnowledgeType(rawValue: item.candidateType ?? "") else {
                return nil
            }
            return CandidateKnowledgeCandidate(
                candidateText: text,
                candidateType: type,
                reading: item.reading ?? "",
                sourceContext: item.sourceContext ?? [],
                contextKeywords: item.contextKeywords ?? [],
                relatedTerms: item.relatedTerms ?? [],
                transitionTerms: item.transitionTerms ?? [],
                language: item.language ?? "zh-CN",
                domain: item.domain ?? "",
                confidence: item.confidence ?? 0,
                provenance: CandidateKnowledgeProvenance(
                    rawValue: item.provenance ?? "inferred") ?? .inferred
            )
        }
    }

    public static func requestPayload(_ batch: CandidateKnowledgeBatch) -> String {
        let object: [String: Any] = [
            "schema_version": "candidate-knowledge-v1",
            "observations": batch.observations.map { item in
                [
                    "word": item.word,
                    "reading": item.reading,
                    "occurrences": item.occurrences,
                    "contexts": item.contexts
                ] as [String: Any]
            }
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    public static func messages(for batch: CandidateKnowledgeBatch) -> [[String: String]] {
        let system = """
        你是中文输入法的异步候选知识生产器。根据用户已确认的最小化词频与上下文统计，提取有长期价值的词、短语、句子片段和表达组合，并推断可能的后续表达。只输出一个 JSON 对象，不要 Markdown、解释或思考过程。格式为 {"candidates":[...]}。每项必须含 candidate_text、candidate_type(word/phrase/sentence_fragment/expression_pattern)、reading(纯小写拼音)、source_context(只能引用输入中的 word 或 contexts)、context_keywords、related_terms、transition_terms、language(zh-CN)、domain、confidence(0~1)、provenance(observed/inferred)。只有 candidate_text 与 reading 同时精确出现在输入 observations 中才可标 observed，其余一律 inferred。不得编造密码、证件、联系方式等敏感信息。
        """
        return [
            ["role": "system", "content": system],
            ["role": "user", "content": requestPayload(batch)]
        ]
    }
}

public struct CandidateKnowledgeGovernanceResult: Equatable {
    public var accepted: [CandidateKnowledgeCandidate]
    public var rejected: Int

    public init(accepted: [CandidateKnowledgeCandidate], rejected: Int) {
        self.accepted = accepted
        self.rejected = rejected
    }
}

public enum CandidateKnowledgeGovernance {
    public static func key(reading: String, text: String) -> String {
        reading + "\u{1F}" + text
    }

    public static func review(
        _ candidates: [CandidateKnowledgeCandidate],
        batch: CandidateKnowledgeBatch,
        existingKeys: Set<String>,
        maxCandidates: Int = 40,
        maxLength: Int = 24
    ) -> CandidateKnowledgeGovernanceResult {
        var observedReadings: [String: String] = [:]
        var allowedContexts = Set<String>()
        for item in batch.observations {
            observedReadings[item.word] = item.reading
            allowedContexts.insert(item.word)
            allowedContexts.formUnion(item.contexts)
        }
        var seen = existingKeys
        var accepted: [CandidateKnowledgeCandidate] = []
        var rejected = 0

        func cleanTerms(_ terms: [String]) -> [String] {
            var result: [String] = []
            var unique = Set<String>()
            for term in terms {
                let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count <= 12,
                      ContextPredictionModel.isPredictableWord(value, limit: 12),
                      !CandidateKnowledgeBatchBuilder.containsSensitiveContent(value),
                      unique.insert(value).inserted else { continue }
                result.append(value)
                if result.count == 6 { break }
            }
            return result
        }

        for original in candidates {
            var item = original
            item.candidateText = item.candidateText.trimmingCharacters(in: .whitespacesAndNewlines)
            item.reading = item.reading.lowercased()
            let language = item.language.lowercased()
            guard ContextPredictionModel.isPredictableWord(item.candidateText, limit: maxLength),
                  !CandidateKnowledgeBatchBuilder.containsSensitiveContent(item.candidateText),
                  let reading = ContextPredictionModel.normalizedReading(item.reading),
                  reading.count <= 64,
                  ["zh-cn", "zh", "zh-hans", "zh-hans-cn"].contains(language) else {
                rejected += 1
                continue
            }
            item.reading = reading
            item.language = "zh-CN"
            item.sourceContext = Array(Set(item.sourceContext.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { allowedContexts.contains($0) })).sorted()
            // 上下文适用性：模型必须给出真实批次里的依据，禁止无来源候选入库。
            guard !item.sourceContext.isEmpty else {
                rejected += 1
                continue
            }
            let identity = key(reading: reading, text: item.candidateText)
            guard seen.insert(identity).inserted else {
                rejected += 1
                continue
            }
            item.contextKeywords = cleanTerms(item.contextKeywords)
            item.relatedTerms = cleanTerms(item.relatedTerms)
            item.transitionTerms = cleanTerms(item.transitionTerms)
            item.domain = String(item.domain.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))

            // provenance 由本地证据决定，不能信任模型自报。
            let isObserved = observedReadings[item.candidateText] == reading
            item.provenance = isObserved ? .observed : .inferred
            let cap = isObserved ? 0.85 : 0.45
            item.confidence = min(cap, max(0, item.confidence))
            accepted.append(item)
            if accepted.count >= max(1, maxCandidates) { break }
        }
        rejected = candidates.count - accepted.count
        return CandidateKnowledgeGovernanceResult(accepted: accepted, rejected: rejected)
    }
}

// MARK: - Runtime A 只读 Provider

public protocol CandidateKnowledgeLookup {
    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry]
}

public struct CandidateKnowledgeContextScore: Equatable {
    public var sourceMatch: Double
    public var keywordOverlap: Double
    public var transitionMatch: Double
    public var total: Double

    public init(sourceMatch: Double, keywordOverlap: Double, transitionMatch: Double) {
        self.sourceMatch = sourceMatch
        self.keywordOverlap = keywordOverlap
        self.transitionMatch = transitionMatch
        self.total = min(1.0, max(0.0,
            0.60 * sourceMatch + 0.25 * keywordOverlap + 0.15 * transitionMatch))
    }
}

/// 可解释的知识上下文特征。transitionTerms 只通过全知识快照里的图边使用：
/// 上文词对应的知识条目声明了当前候选为后续词，才记一次转移命中。
public struct CandidateKnowledgeContextScorer {
    private let transitionsByText: [String: Set<String>]

    public init(entries: [CandidateKnowledgeStoredEntry]) {
        var graph: [String: Set<String>] = [:]
        for entry in entries {
            let item = entry.candidate
            graph[item.candidateText, default: []].formUnion(item.transitionTerms)
        }
        transitionsByText = graph
    }

    public func score(
        _ candidate: CandidateKnowledgeCandidate,
        contextWords: [String]
    ) -> CandidateKnowledgeContextScore {
        let recent = Array(contextWords.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }.suffix(2))
        guard !recent.isEmpty else {
            return CandidateKnowledgeContextScore(
                sourceMatch: 0, keywordOverlap: 0, transitionMatch: 0)
        }

        var expectedSources = Set(recent)
        expectedSources.insert(recent.joined(separator: " / "))
        let sourceMatch = Set(candidate.sourceContext).isDisjoint(with: expectedSources) ? 0.0 : 1.0
        let keywords = Set(candidate.contextKeywords + candidate.relatedTerms)
        let overlapCount = keywords.intersection(Set(recent)).count
        let keywordOverlap = min(1.0, Double(overlapCount) / Double(recent.count))
        let transitionMatch = recent.last.flatMap { transitionsByText[$0] }?
            .contains(candidate.candidateText) == true ? 1.0 : 0.0
        return CandidateKnowledgeContextScore(
            sourceMatch: sourceMatch,
            keywordOverlap: keywordOverlap,
            transitionMatch: transitionMatch)
    }
}

/// 已发布候选知识的本地召回。只读当前 SQLite 版本，不触发任何 LLM 任务。
public final class CandidateKnowledgeProvider: CandidateProvider {
    public let identifier = "durn.knowledge"
    private let lookup: CandidateKnowledgeLookup
    private var contextScoringEnabled: Bool
    private let contextWeight: Double
    private var contextScorer: CandidateKnowledgeContextScorer?
    private let scoringLock = NSLock()

    public init(
        lookup: CandidateKnowledgeLookup,
        contextScoringEnabled: Bool = false,
        contextWeight: Double = 0.18,
        snapshot: @escaping () -> [CandidateKnowledgeStoredEntry] = { [] }
    ) {
        self.lookup = lookup
        self.contextScoringEnabled = contextScoringEnabled
        self.contextWeight = min(1.0, max(0.0, contextWeight))
        self.contextScorer = contextScoringEnabled
            ? CandidateKnowledgeContextScorer(entries: snapshot()) : nil
    }

    /// 偏好设置与知识版本发布共用同一更新入口；查询只读锁内快照，不阻塞 SQLite。
    public func setContextScoringEnabled(
        _ enabled: Bool,
        entries: [CandidateKnowledgeStoredEntry]
    ) {
        let scorer = enabled ? CandidateKnowledgeContextScorer(entries: entries) : nil
        scoringLock.lock()
        contextScoringEnabled = enabled
        contextScorer = scorer
        scoringLock.unlock()
    }

    public func match(_ request: MatchRequest) -> [Candidate] {
        scoringLock.lock()
        let scorer = contextScoringEnabled ? contextScorer : nil
        scoringLock.unlock()
        let prefix = request.input.lowercased()
        guard request.mode == .chinese, prefix.count >= 2,
              ContextPredictionModel.normalizedReading(prefix) != nil else { return [] }
        return lookup.entries(forReadingPrefix: prefix, limit: 8).map { entry in
            let item = entry.candidate
            let hitBoost = min(0.30, Double(entry.hitCount) * 0.06)
            let contextScore = scorer?.score(item, contextWords: request.contextWords).total ?? 0
            let score = min(1.0, item.confidence + hitBoost + contextWeight * contextScore)
            let type: CandidateType
            switch item.candidateType {
            case .word: type = .word
            case .phrase, .expressionPattern: type = .phrase
            case .sentenceFragment: type = .sentence
            }
            let inferred = item.provenance == .inferred
            return Candidate(
                candidateID: "cand_knowledge_\(item.reading)_\(item.candidateText)",
                sessionID: request.sessionID,
                type: type,
                content: CandidateContent(
                    primary: item.candidateText,
                    secondary: item.reading,
                    raw: request.input),
                metadata: CandidateMetadata(
                    title: item.candidateText,
                    description: inferred ? "LLM 推断 · 采纳后才提升权重" : "本地观测 · LLM 整理",
                    source: "durn.knowledge",
                    tags: ["candidate-knowledge", inferred ? "knowledge-inferred" : "knowledge-observed"]
                        + (contextScore > 0 ? ["knowledge-context"] : []),
                    languages: [item.language]),
                match: CandidateMatch(
                    strategy: .prefix,
                    trigger: request.input,
                    score: score,
                    confidence: !inferred && item.confidence >= 0.6 ? "high" : "medium",
                    matchedTerms: [item.reading]),
                ranking: CandidateRanking(
                    priority: inferred ? 34 : 42,
                    personalWeight: 0,
                    usageWeight: min(1.0, Double(entry.hitCount) / 10.0))
            )
        }
    }
}
