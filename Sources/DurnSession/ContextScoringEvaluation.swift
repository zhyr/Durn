import Foundation
import DurnProtocol
import DurnEngines
import DurnCore

public struct ContextScoringCommit: Equatable {
    public var word: String
    public var reading: String

    public init(word: String, reading: String) {
        self.word = word
        self.reading = reading
    }
}

public struct ContextScoringTrainingPair: Equatable {
    public var previousWords: [String]
    public var target: String
    public var reading: String
    public var count: Int

    public init(previousWords: [String], target: String, reading: String, count: Int) {
        self.previousWords = previousWords
        self.target = target
        self.reading = reading
        self.count = count
    }
}

public struct ContextScoringSample: Equatable {
    public var previousWords: [String]
    public var target: String
    public var reading: String
    public var weight: Int

    public init(previousWords: [String], target: String, reading: String, weight: Int) {
        self.previousWords = previousWords
        self.target = target
        self.reading = reading
        self.weight = weight
    }
}

public struct ContextScoringDataset: Equatable {
    public var source: String
    public var hasTemporalOrder: Bool
    public var trainingPairs: [ContextScoringTrainingPair]
    public var samples: [ContextScoringSample]
    public var totalEligibleSamples: Int
    public var skippedMissingReading: Int

    public init(
        source: String,
        hasTemporalOrder: Bool,
        trainingPairs: [ContextScoringTrainingPair],
        samples: [ContextScoringSample],
        totalEligibleSamples: Int,
        skippedMissingReading: Int = 0
    ) {
        self.source = source
        self.hasTemporalOrder = hasTemporalOrder
        self.trainingPairs = trainingPairs
        self.samples = samples
        self.totalEligibleSamples = totalEligibleSamples
        self.skippedMissingReading = skippedMissingReading
    }
}

public enum ContextScoringVariant: String, Codable, CaseIterable {
    case baseline
    case frequency
    case context
    case contextKnowledge
    case contextKnowledgeScored
}

public struct ContextScoringLatency: Codable, Equatable {
    public var samples: Int
    public var p50Ms: Double
    public var p95Ms: Double
    public var p99Ms: Double
    public var maxMs: Double
    public var averageMs: Double
}

public struct ContextScoringMetrics: Codable, Equatable {
    public var variant: ContextScoringVariant
    public var engineIdentifier: String
    public var evaluatedSamples: Int
    public var testOccurrences: Int
    public var queryCount: Int
    public var weightedQueryCount: Int
    public var top1Accuracy: Double?
    public var top3Recall: Double?
    public var predictionImpressions: Int
    public var predictionAcceptances: Int
    public var suggestionAcceptanceRate: Double?
    public var falsePredictionRate: Double?
    public var knowledgeImpressions: Int
    public var averageKeystrokeSavings: Double?
    /// 没有逐键编辑序列时始终为 nil，不能从最终上屏词反推纠正率。
    public var correctionRate: Double?
    public var perKeyLatency: ContextScoringLatency
}

public enum ContextScoringGateDecision: String, Codable {
    case pass = "PASS"
    case hold = "HOLD"
}

public struct ContextScoringGate: Codable, Equatable {
    public var decision: ContextScoringGateDecision
    public var algorithmChecksPassed: Bool
    public var knowledgeCoveragePassed: Bool
    public var top3Improved: Bool
    public var top1Stable: Bool
    public var falsePredictionStable: Bool
    public var latencyPassed: Bool
    public var temporalOrderPassed: Bool
    public var minimumSamples: Int
    public var minimumKnowledgeImpressions: Int
    public var top1Tolerance: Double
    public var falsePredictionTolerance: Double
    public var maximumP95Ms: Double
    public var reasons: [String]
}

public struct ContextScoringEvaluationReport: Codable, Equatable {
    public var schemaVersion: String
    public var generatedAt: String
    public var dataSource: String
    public var hasTemporalOrder: Bool
    public var totalEligibleSamples: Int
    public var evaluatedSamples: Int
    public var skippedMissingReading: Int
    public var trainingPairCount: Int
    public var knowledgeEntryCount: Int
    public var knowledgeRecallMode: String
    public var variants: [ContextScoringMetrics]
    public var gate: ContextScoringGate
    public var notes: [String]
}

private final class ContextScoringKnowledgeLookup: CandidateKnowledgeLookup {
    let items: [CandidateKnowledgeStoredEntry]

    init(items: [CandidateKnowledgeStoredEntry]) {
        self.items = items
    }

    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry] {
        let matched = items.filter { $0.candidate.reading.hasPrefix(prefix) }.sorted {
            if $0.hitCount != $1.hitCount { return $0.hitCount > $1.hitCount }
            if $0.candidate.confidence != $1.candidate.confidence {
                return $0.candidate.confidence > $1.candidate.confidence
            }
            return $0.candidate.candidateText < $1.candidate.candidateText
        }
        return Array(matched.prefix(limit))
    }
}

public enum ContextScoringEvaluation {
    /// 聚合 bigram 没有发生顺序，只能拆分共现次数，不能伪装成时间序列回放。
    public static func aggregateDataset(
        from model: ContinuousInputModel,
        limit: Int? = nil
    ) -> ContextScoringDataset {
        var readingsByWord: [String: String] = [:]
        for key in model.bonds.keys.sorted() {
            guard let record = model.bonds[key],
                  ContextPredictionModel.normalizedReading(record.reading) != nil,
                  readingsByWord[record.word] == nil else { continue }
            readingsByWord[record.word] = record.reading.lowercased()
        }

        var training: [ContextScoringTrainingPair] = []
        var samples: [ContextScoringSample] = []
        var skipped = 0
        for key in model.bigrams.keys.sorted() {
            guard let count = model.bigrams[key], count >= 2 else { continue }
            let parts = key.components(separatedBy: "→")
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let left = parts[0]
            let right = parts[1]
            guard let reading = readingsByWord[right],
                  let normalized = ContextPredictionModel.normalizedReading(reading),
                  normalized.count >= 2 else {
                skipped += 1
                continue
            }
            let trainCount = max(1, Int((Double(count) * 0.70).rounded(.down)))
            let testCount = count - trainCount
            guard testCount > 0 else { continue }
            training.append(ContextScoringTrainingPair(
                previousWords: [left], target: right, reading: normalized, count: trainCount))
            samples.append(ContextScoringSample(
                previousWords: [left], target: right, reading: normalized, weight: testCount))
        }
        let total = samples.count
        return ContextScoringDataset(
            source: "continuous_aggregate_bigrams",
            hasTemporalOrder: false,
            trainingPairs: training,
            samples: evenlySample(samples, limit: limit),
            totalEligibleSamples: total,
            skippedMissingReading: skipped
        )
    }

    /// 显式时序提交：前 70% 只用于训练，后 30% 的目标词用于测试；
    /// 测试上文可以引用训练尾部，但不会把测试目标写回模型。
    public static func temporalDataset(
        commits: [ContextScoringCommit]
    ) -> ContextScoringDataset {
        guard commits.count >= 3 else {
            return ContextScoringDataset(
                source: "explicit_temporal_commits", hasTemporalOrder: true,
                trainingPairs: [], samples: [], totalEligibleSamples: 0)
        }
        let split = min(commits.count - 1, max(2, Int((Double(commits.count) * 0.70).rounded(.down))))
        var training: [ContextScoringTrainingPair] = []
        if split >= 2 {
            for index in 1..<split {
                let previous = index >= 2 ? [commits[index - 2].word, commits[index - 1].word]
                    : [commits[index - 1].word]
                training.append(ContextScoringTrainingPair(
                    previousWords: previous,
                    target: commits[index].word,
                    reading: commits[index].reading,
                    count: 1))
            }
        }
        var samples: [ContextScoringSample] = []
        for index in split..<commits.count {
            let start = max(0, index - 2)
            let previous = commits[start..<index].map(\.word)
            samples.append(ContextScoringSample(
                previousWords: previous,
                target: commits[index].word,
                reading: commits[index].reading,
                weight: 1))
        }
        return ContextScoringDataset(
            source: "explicit_temporal_commits",
            hasTemporalOrder: true,
            trainingPairs: training,
            samples: samples,
            totalEligibleSamples: samples.count
        )
    }

    public static func evaluate(
        commits: [ContextScoringCommit],
        knowledgeEntries: [CandidateKnowledgeStoredEntry] = [],
        knowledgeLookup: CandidateKnowledgeLookup? = nil,
        engineFactory: () -> InputEngine = { PinyinEngine() },
        now: Date = Date()
    ) -> ContextScoringEvaluationReport {
        evaluate(
            dataset: temporalDataset(commits: commits),
            knowledgeEntries: knowledgeEntries,
            knowledgeLookup: knowledgeLookup,
            engineFactory: engineFactory,
            now: now)
    }

    public static func evaluate(
        continuousModel: ContinuousInputModel,
        knowledgeEntries: [CandidateKnowledgeStoredEntry] = [],
        knowledgeLookup: CandidateKnowledgeLookup? = nil,
        limit: Int? = nil,
        engineFactory: () -> InputEngine = { PinyinEngine() },
        now: Date = Date()
    ) -> ContextScoringEvaluationReport {
        evaluate(
            dataset: aggregateDataset(from: continuousModel, limit: limit),
            knowledgeEntries: knowledgeEntries,
            knowledgeLookup: knowledgeLookup,
            engineFactory: engineFactory,
            now: now)
    }

    public static func evaluate(
        dataset: ContextScoringDataset,
        knowledgeEntries: [CandidateKnowledgeStoredEntry] = [],
        knowledgeLookup: CandidateKnowledgeLookup? = nil,
        engineFactory: () -> InputEngine = { PinyinEngine() },
        now: Date = Date()
    ) -> ContextScoringEvaluationReport {
        let contextModel = trainContextModel(dataset: dataset, now: now)
        let frequencyModel = trainFrequencyModel(dataset: dataset, now: now)
        var variants: [ContextScoringMetrics] = []
        for variant in ContextScoringVariant.allCases {
            variants.append(evaluate(
                variant: variant,
                dataset: dataset,
                contextModel: contextModel,
                frequencyModel: frequencyModel,
                knowledgeEntries: knowledgeEntries,
                knowledgeLookup: knowledgeLookup,
                engine: engineFactory()))
        }
        let gate = makeGate(
            dataset: dataset,
            knowledgeEntryCount: knowledgeEntries.count,
            unscored: variants[3],
            scored: variants[4])
        var notes = [
            "baseline 禁用个人习惯与上下文；frequency 叠加个人习惯；context 叠加本地转移；最后两组再叠加知识召回，仅 scored 组开启知识上下文加分。",
            "Top-1 / Top-3 在每个读音前缀（2...全拼）按测试共现次数加权。",
            "采纳率采用保守口径：预测候选成为 Top-1 且等于目标词才记一次模拟采纳。",
            "False Prediction Rate = 错误预测 Top-1 / 全部预测 Top-1；没有预测 Top-1 时为 nil（JSON 省略字段）。",
            "击键节省按目标词首次成为 Top-1 的最短前缀计算；未成为 Top-1 记 0。",
            "没有逐键编辑序列，Correction Rate 不计算。"
        ]
        if !dataset.hasTemporalOrder {
            notes.append("聚合 bigram 不含时间顺序；即使算法检查通过，也不能据此开启实时默认上下文打分。")
        }
        if dataset.samples.count < dataset.totalEligibleSamples {
            notes.append("limit 使用排序后的等距系统抽样；训练仍使用全部合格训练对，报告同时保留总数与实际评测数。")
        }
        return ContextScoringEvaluationReport(
            schemaVersion: "context-scoring-v1",
            generatedAt: ISO8601DateFormatter().string(from: now),
            dataSource: dataset.source,
            hasTemporalOrder: dataset.hasTemporalOrder,
            totalEligibleSamples: dataset.totalEligibleSamples,
            evaluatedSamples: dataset.samples.count,
            skippedMissingReading: dataset.skippedMissingReading,
            trainingPairCount: dataset.trainingPairs.count,
            knowledgeEntryCount: knowledgeEntries.count,
            knowledgeRecallMode: knowledgeLookup == nil ? "preloaded_snapshot" : "live_lookup",
            variants: variants,
            gate: gate,
            notes: notes)
    }

    private static func evenlySample(
        _ samples: [ContextScoringSample], limit: Int?
    ) -> [ContextScoringSample] {
        guard let limit, limit > 0, samples.count > limit else { return samples }
        return (0..<limit).map { index in
            samples[(index * samples.count) / limit]
        }
    }

    private static func trainContextModel(
        dataset: ContextScoringDataset, now: Date
    ) -> ContextPredictionModel {
        var model = ContextPredictionModel()
        for pair in dataset.trainingPairs {
            for _ in 0..<max(0, pair.count) {
                model.recordCommit(
                    word: pair.target, reading: pair.reading,
                    previousWords: pair.previousWords, now: now)
            }
        }
        return model
    }

    private static func trainFrequencyModel(
        dataset: ContextScoringDataset, now: Date
    ) -> ContinuousInputModel {
        var model = ContinuousInputModel()
        let stamp = now.timeIntervalSinceReferenceDate
        for pair in dataset.trainingPairs where pair.count > 0 {
            let key = ContinuousInputModel.bondKey(reading: pair.reading, word: pair.target)
            var record = model.bonds[key] ?? BondRecord(
                word: pair.target, reading: pair.reading, lastUpdated: stamp)
            record.confirmations = min(9_999, record.confirmations + pair.count)
            record.score = min(1.0, 0.32 + 0.22 * Double(record.confirmations))
            record.lastUpdated = stamp
            model.bonds[key] = record
            if let left = pair.previousWords.last {
                let bigramKey = left + "→" + pair.target
                model.bigrams[bigramKey] = min(9_999, (model.bigrams[bigramKey] ?? 0) + pair.count)
            }
        }
        return model
    }

    private static func evaluate(
        variant: ContextScoringVariant,
        dataset: ContextScoringDataset,
        contextModel: ContextPredictionModel,
        frequencyModel: ContinuousInputModel,
        knowledgeEntries: [CandidateKnowledgeStoredEntry],
        knowledgeLookup: CandidateKnowledgeLookup?,
        engine: InputEngine
    ) -> ContextScoringMetrics {
        let includesKnowledge = variant == .contextKnowledge || variant == .contextKnowledgeScored
        let scored = variant == .contextKnowledgeScored
        var configuration = SessionConfiguration(
            sessionID: "context_eval_\(variant.rawValue)",
            maxCandidates: 9,
            pageSize: 9,
            enabledProviderIDs: includesKnowledge ? ["durn.knowledge"] : [],
            relatedCandidatesEnabled: false,
            pinyinCorrectionEnabled: false,
            continuousBondingEnabled: variant != .baseline,
            mixedInputEnabled: false,
            predictiveInputEnabled: variant != .baseline && variant != .frequency,
            predictiveKnowledgeContextScoringEnabled: scored)
        configuration.fuzzyMatchEnabled = true

        let manager: CandidateManager
        if includesKnowledge {
            let lookup = knowledgeLookup ?? ContextScoringKnowledgeLookup(items: knowledgeEntries)
            manager = CandidateManager(providers: [CandidateKnowledgeProvider(
                lookup: lookup,
                contextScoringEnabled: scored,
                snapshot: { knowledgeEntries })])
        } else {
            manager = CandidateManager()
        }
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            candidateManager: manager,
            continuousInput: frequencyModel,
            contextPrediction: contextModel,
            candidateBans: CandidateBanStore(url: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("durn-context-eval-bans-\(UUID().uuidString).tsv")))

        var queryCount = 0
        var weightedQueryCount = 0
        var top1Hits = 0
        var top3Hits = 0
        var predictionImpressions = 0
        var predictionAcceptances = 0
        var falsePredictions = 0
        var predictionTop1Count = 0
        var knowledgeImpressions = 0
        var keystrokeSavings = 0
        var testOccurrences = 0
        var durations: [Double] = []

        for sample in dataset.samples where sample.weight > 0 {
            session.reset()
            var context = frequencyModel
            context.segments = sample.previousWords.enumerated().map { index, word in
                CommittedSegment(
                    word: word, reading: "", timestamp: Date().timeIntervalSinceReferenceDate + Double(index),
                    characterCount: word.count, editedBeforeCommit: false, gapMs: nil)
            }
            session.setContinuousInput(context)
            testOccurrences += sample.weight
            var earliestTop1Prefix: Int?
            for (offset, character) in sample.reading.enumerated() {
                let started = DispatchTime.now().uptimeNanoseconds
                let output = session.handle(KeyInput(key: String(character)))
                durations.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                let prefixLength = offset + 1
                guard prefixLength >= 2 else { continue }
                let weight = sample.weight
                queryCount += 1
                weightedQueryCount += weight
                let candidates = output.candidates
                if candidates.first?.content.primary == sample.target {
                    top1Hits += weight
                    if earliestTop1Prefix == nil { earliestTop1Prefix = prefixLength }
                }
                if candidates.prefix(3).contains(where: { $0.content.primary == sample.target }) {
                    top3Hits += weight
                }
                let hasPrediction = candidates.contains {
                    $0.metadata.source == "durn.predict" || $0.metadata.source == "durn.knowledge"
                }
                if hasPrediction { predictionImpressions += weight }
                if candidates.contains(where: { $0.metadata.source == "durn.knowledge" }) {
                    knowledgeImpressions += weight
                }
                if let first = candidates.first,
                   first.metadata.source == "durn.predict" || first.metadata.source == "durn.knowledge" {
                    predictionTop1Count += weight
                    if first.content.primary == sample.target {
                        predictionAcceptances += weight
                    } else {
                        falsePredictions += weight
                    }
                }
            }
            if let earliestTop1Prefix {
                keystrokeSavings += max(0, sample.reading.count - earliestTop1Prefix) * sample.weight
            }
        }

        return ContextScoringMetrics(
            variant: variant,
            engineIdentifier: engine.identifier,
            evaluatedSamples: dataset.samples.count,
            testOccurrences: testOccurrences,
            queryCount: queryCount,
            weightedQueryCount: weightedQueryCount,
            top1Accuracy: ratio(top1Hits, weightedQueryCount),
            top3Recall: ratio(top3Hits, weightedQueryCount),
            predictionImpressions: predictionImpressions,
            predictionAcceptances: predictionAcceptances,
            suggestionAcceptanceRate: ratio(predictionAcceptances, predictionImpressions),
            falsePredictionRate: predictionTop1Count > 0
                ? Double(falsePredictions) / Double(predictionTop1Count) : nil,
            knowledgeImpressions: knowledgeImpressions,
            averageKeystrokeSavings: testOccurrences > 0
                ? Double(keystrokeSavings) / Double(testOccurrences) : nil,
            correctionRate: nil,
            perKeyLatency: latency(durations))
    }

    private static func ratio(_ numerator: Int, _ denominator: Int) -> Double? {
        guard denominator > 0 else { return nil }
        return Double(numerator) / Double(denominator)
    }

    private static func latency(_ values: [Double]) -> ContextScoringLatency {
        let sorted = values.sorted()
        func percentile(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
            return sorted[min(max(0, index), sorted.count - 1)]
        }
        return ContextScoringLatency(
            samples: sorted.count,
            p50Ms: percentile(0.50),
            p95Ms: percentile(0.95),
            p99Ms: percentile(0.99),
            maxMs: sorted.last ?? 0,
            averageMs: sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count))
    }

    private static func makeGate(
        dataset: ContextScoringDataset,
        knowledgeEntryCount: Int,
        unscored: ContextScoringMetrics,
        scored: ContextScoringMetrics
    ) -> ContextScoringGate {
        let minimumSamples = 30
        let minimumKnowledgeImpressions = 10
        let top1Tolerance = 0.005
        let falseTolerance = 0.005
        let coverage = knowledgeEntryCount > 0
            && dataset.samples.count >= minimumSamples
            && scored.knowledgeImpressions >= minimumKnowledgeImpressions
        let top3Improved = (scored.top3Recall ?? 0) > (unscored.top3Recall ?? 0)
        let top1Stable = (scored.top1Accuracy ?? 0) + top1Tolerance >= (unscored.top1Accuracy ?? 0)
        let falseStable = (scored.falsePredictionRate ?? 0)
            <= (unscored.falsePredictionRate ?? 0) + falseTolerance
        let latencyPassed = scored.queryCount > 0 && scored.perKeyLatency.p95Ms <= 30
        let algorithmPassed = coverage && top3Improved && top1Stable && falseStable && latencyPassed
        let decision: ContextScoringGateDecision = algorithmPassed && dataset.hasTemporalOrder ? .pass : .hold
        var reasons: [String] = []
        if knowledgeEntryCount == 0 {
            reasons.append("当前知识库为空，无法验证知识上下文打分，保持 HOLD。")
        } else if !coverage {
            reasons.append("知识覆盖不足：至少需要 \(minimumSamples) 个样本和 \(minimumKnowledgeImpressions) 次加权知识展示。")
        }
        if knowledgeEntryCount > 0 && !top3Improved { reasons.append("Top-3 Recall 未高于未打分知识组。") }
        if knowledgeEntryCount > 0 && !top1Stable { reasons.append("Top-1 Accuracy 退化超过 0.5 个百分点。") }
        if knowledgeEntryCount > 0 && !falseStable { reasons.append("False Prediction Rate 恶化超过 0.5 个百分点。") }
        if knowledgeEntryCount > 0 && !latencyPassed { reasons.append("知识上下文打分组 P95 未达标或没有有效查询。") }
        if !dataset.hasTemporalOrder { reasons.append("数据只有聚合共现，没有真实时序，默认启用门禁保持 HOLD。") }
        if decision == .pass { reasons.append("全部算法检查通过，且数据具有真实时序。") }
        return ContextScoringGate(
            decision: decision,
            algorithmChecksPassed: algorithmPassed,
            knowledgeCoveragePassed: coverage,
            top3Improved: top3Improved,
            top1Stable: top1Stable,
            falsePredictionStable: falseStable,
            latencyPassed: latencyPassed,
            temporalOrderPassed: dataset.hasTemporalOrder,
            minimumSamples: minimumSamples,
            minimumKnowledgeImpressions: minimumKnowledgeImpressions,
            top1Tolerance: top1Tolerance,
            falsePredictionTolerance: falseTolerance,
            maximumP95Ms: 30,
            reasons: reasons)
    }
}
