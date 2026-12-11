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
    /// 仿真数据只验证机制方向与性能，永不作为门禁 PASS 依据。
    public var isSimulated: Bool

    public init(
        source: String,
        hasTemporalOrder: Bool,
        trainingPairs: [ContextScoringTrainingPair],
        samples: [ContextScoringSample],
        totalEligibleSamples: Int,
        skippedMissingReading: Int = 0,
        isSimulated: Bool = false
    ) {
        self.source = source
        self.hasTemporalOrder = hasTemporalOrder
        self.trainingPairs = trainingPairs
        self.samples = samples
        self.totalEligibleSamples = totalEligibleSamples
        self.skippedMissingReading = skippedMissingReading
        self.isSimulated = isSimulated
    }
}

/// 仿真用的受控「上文 → 目标词」对，全部是真实中文域内词，读音为纯小写拼音。
public struct ContextScoringDomainPair: Equatable {
    public var context: String
    public var contextReading: String
    public var target: String
    public var targetReading: String

    public init(context: String, contextReading: String, target: String, targetReading: String) {
        self.context = context
        self.contextReading = contextReading
        self.target = target
        self.targetReading = targetReading
    }
}

/// 一次仿真的输入：时序数据集 + 治理通过的合成知识 + 当时使用的种子。
public struct ContextScoringSimulation: Equatable {
    public var dataset: ContextScoringDataset
    public var knowledgeEntries: [CandidateKnowledgeStoredEntry]
    public var seed: UInt64
    public var pairCount: Int

    public init(
        dataset: ContextScoringDataset,
        knowledgeEntries: [CandidateKnowledgeStoredEntry],
        seed: UInt64,
        pairCount: Int
    ) {
        self.dataset = dataset
        self.knowledgeEntries = knowledgeEntries
        self.seed = seed
        self.pairCount = pairCount
    }
}

private struct ContextScoringSplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func index(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(next() % UInt64(upperBound))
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
    /// 目标进入可见页后，用空格 / 数字键确认相对完整全拼 + 空格的平均节省。
    public var averageVisibleKeystrokeSavings: Double?
    /// 连续输入目标全拼后按空格，实际上屏文本与目标完全一致的比例。
    public var continuousFullReadingAccuracy: Double?
    /// 没有逐键编辑序列时始终为 nil，不能从最终上屏词反推纠正率。
    public var correctionRate: Double?
    public var perKeyLatency: ContextScoringLatency
    /// 只测最后一次空格选词上屏，不包含前面逐键计算。
    public var commitLatency: ContextScoringLatency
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
    /// 仿真数据只验证机制与性能，不构成真实收益证据，也不参与门禁判定。
    public var simulated: Bool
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

    /// 从同一时序数据的训练部分派生候选知识，并走与 LLM 知识完全相同的治理。
    ///
    /// 目的：知识覆盖不再依赖「LLM 知识生产」授权，从而打破
    /// 「默认关闭 → 没有知识 → 无法通过门禁 → 永远默认关闭」的自锁。
    /// 派生只使用本机时序训练段，不上传、不联网；仍然只是评测输入，
    /// 不等于自动开启生产打分。
    public static func deriveKnowledge(
        from dataset: ContextScoringDataset,
        maximumCandidates: Int = 200
    ) -> [CandidateKnowledgeStoredEntry] {
        guard dataset.hasTemporalOrder, !dataset.trainingPairs.isEmpty else { return [] }
        var aggregates: [String: (reading: String, count: Int, contexts: [String])] = [:]
        for pair in dataset.trainingPairs {
            guard let reading = ContextPredictionModel.normalizedReading(pair.reading) else { continue }
            var entry = aggregates[pair.target] ?? (reading, 0, [])
            entry.count += max(1, pair.count)
            for word in pair.previousWords.reversed() where !word.isEmpty {
                if entry.contexts.count < 3 && !entry.contexts.contains(word) {
                    entry.contexts.append(word)
                }
            }
            aggregates[pair.target] = entry
        }
        let observations = aggregates.keys.sorted().map { word in
            let entry = aggregates[word]!
            return CandidateKnowledgeObservation(
                word: word, reading: entry.reading,
                occurrences: entry.count, contexts: entry.contexts)
        }
        // temporalDataset 的每条训练对 count 都是 1，必须先按「上文 + 目标」聚合，
        // 才能用出现次数过滤一次性噪声搭配。
        var pairCounts: [String: (context: String, target: String, reading: String, count: Int)] = [:]
        for pair in dataset.trainingPairs {
            guard let reading = ContextPredictionModel.normalizedReading(pair.reading),
                  let context = pair.previousWords.last, !context.isEmpty else { continue }
            let key = context + "\u{1F}" + pair.target
            var item = pairCounts[key] ?? (context, pair.target, reading, 0)
            item.count += max(1, pair.count)
            pairCounts[key] = item
        }
        var proposed: [CandidateKnowledgeCandidate] = []
        for key in pairCounts.keys.sorted() {
            guard let item = pairCounts[key], item.count >= 2 else { continue }
            proposed.append(CandidateKnowledgeCandidate(
                candidateText: item.target, candidateType: .word, reading: item.reading,
                sourceContext: [item.context], contextKeywords: [item.context],
                transitionTerms: [item.target], language: "zh-CN", domain: "local-derived",
                confidence: 0.7, provenance: .observed))
        }
        guard !proposed.isEmpty else { return [] }
        let batch = CandidateKnowledgeBatch(
            observations: observations, analyzedCounts: [:],
            newOccurrences: observations.reduce(0) { $0 + $1.occurrences })
        let governed = CandidateKnowledgeGovernance.review(
            proposed, batch: batch, existingKeys: [], maxCandidates: maximumCandidates)
        return governed.accepted.map { candidate in
            CandidateKnowledgeStoredEntry(
                candidate: candidate, hitCount: 0,
                createdAt: Date().timeIntervalSinceReferenceDate,
                versionID: "local_derived")
        }
    }

    /// 用来做机制仿真的域内搭配；全部为真实中文词，读音为纯小写拼音。
    public static func simulatedDomainPairs() -> [ContextScoringDomainPair] {
        [
            // 目标刻意使用域内长尾复合词：原生词库通常不收录，
            // 才能观察知识召回与上下文打分是否真的把它们带到前面。
            .init(context: "电力", contextReading: "dianli",
                  target: "电力交易", targetReading: "dianlijiaoyi"),
            .init(context: "市场", contextReading: "shichang",
                  target: "市场出清", targetReading: "shichangchuqing"),
            .init(context: "偏差", contextReading: "piancha",
                  target: "偏差考核", targetReading: "pianchakaohe"),
            .init(context: "负荷", contextReading: "fuhe",
                  target: "负荷预测", targetReading: "fuheyuce"),
            .init(context: "结算", contextReading: "jiesuan",
                  target: "结算周期", targetReading: "jiesuanzhouqi"),
            .init(context: "辅助", contextReading: "fuzhu",
                  target: "辅助服务", targetReading: "fuzhufuwu"),
            .init(context: "调频", contextReading: "tiaopin",
                  target: "调频容量", targetReading: "tiaopinrongliang"),
            .init(context: "备用", contextReading: "beiyong",
                  target: "备用裕度", targetReading: "beiyongyudu"),
            .init(context: "边际", contextReading: "bianji",
                  target: "边际成本", targetReading: "bianjichengben"),
            .init(context: "零售", contextReading: "lingshou",
                  target: "零售套餐", targetReading: "lingshoutaocan"),
            .init(context: "安全", contextReading: "anquan",
                  target: "安全校核", targetReading: "anquanjiaohe"),
            .init(context: "新能源", contextReading: "xinnengyuan",
                  target: "新能源消纳", targetReading: "xinnengyuanxiana"),
            .init(context: "绿证", contextReading: "lvzheng",
                  target: "绿证核发", targetReading: "lvzhenghefa"),
            .init(context: "中长期", contextReading: "zhongchangqi",
                  target: "中长期合约", targetReading: "zhongchangqiheyue"),
            .init(context: "现货", contextReading: "xianhuo",
                  target: "现货市场", targetReading: "xianhuoshichang"),
            .init(context: "断面", contextReading: "duanmian",
                  target: "断面约束", targetReading: "duanmianyueshu")
        ]
    }

    /// 固定种子的受控仿真：按「上文 → 目标词」生成时序提交序列，
    /// 并按同一批训练样本构造治理通过的合成知识。
    ///
    /// 只用于验证 prefill / 知识上下文打分的方向与性能，不能代表真实用户收益；
    /// 数据集标记 `isSimulated`，门禁强制 HOLD。
    public static func simulatedDomainDataset(
        sampleCount: Int = 1000,
        seed: UInt64 = 20_261_211,
        noisePercent: Int = 30,
        pairs: [ContextScoringDomainPair] = simulatedDomainPairs()
    ) -> ContextScoringSimulation {
        // 词面合法性由治理与 recordCommit 再校验一次，这里只要求读音是纯小写拼音。
        let usablePairs = pairs.filter {
            ContextPredictionModel.normalizedReading($0.contextReading) != nil
                && ContextPredictionModel.normalizedReading($0.targetReading) != nil
        }
        guard !usablePairs.isEmpty, sampleCount > 0 else {
            return ContextScoringSimulation(
                dataset: ContextScoringDataset(
                    source: "simulated_domain_pairs", hasTemporalOrder: true,
                    trainingPairs: [], samples: [], totalEligibleSamples: 0,
                    isSimulated: true),
                knowledgeEntries: [], seed: seed, pairCount: 0)
        }
        let boundedNoise = min(90, max(0, noisePercent))
        // 每对「上文 + 目标」产生 2 条提交；70% 训练后约 60% 的提交成为测试样本。
        // sampleCount 表示期望的测试样本数（预测机会），内部据此补足提交量。
        let pairRuns = max(1, Int((Double(sampleCount) / 0.6).rounded(.up)))
        var rng = ContextScoringSplitMix64(seed: seed)
        var commits: [ContextScoringCommit] = []
        commits.reserveCapacity(pairRuns * 2)
        // (上文词, 上文读音, 实际上屏词, 上屏读音, 该词在提交序列中的下标, 是否为主搭配)
        var records: [(context: String, target: String, index: Int, dominant: Bool)] = []
        for _ in 0..<pairRuns {
            let pair = usablePairs[rng.index(usablePairs.count)]
            var target = pair.target
            var dominant = true
            if rng.index(100) < boundedNoise {
                let others = usablePairs.filter { $0.target != pair.target }
                if !others.isEmpty {
                    target = others[rng.index(others.count)].target
                    dominant = false
                }
            }
            commits.append(ContextScoringCommit(word: pair.context, reading: pair.contextReading))
            records.append((pair.context, target, commits.count, dominant))
            commits.append(ContextScoringCommit(
                word: target,
                reading: dominant
                    ? pair.targetReading
                    : (usablePairs.first { $0.target == target }?.targetReading ?? pair.targetReading)))
        }

        var dataset = temporalDataset(commits: commits)
        dataset.source = "simulated_domain_pairs"
        dataset.isSimulated = true

        let split = min(commits.count - 1, max(2, Int((Double(commits.count) * 0.70).rounded(.down))))
        var aggregates: [String: (reading: String, count: Int, contexts: [String])] = [:]
        for index in 1..<split {
            let word = commits[index].word
            let reading = commits[index].reading
            var entry = aggregates[word] ?? (reading, 0, [])
            entry.reading = reading
            entry.count += 1
            for offset in 1...2 where index - offset >= 0 {
                let context = commits[index - offset].word
                if !entry.contexts.contains(context) && entry.contexts.count < 3 {
                    entry.contexts.append(context)
                }
            }
            aggregates[word] = entry
        }
        let observations = aggregates.keys.sorted().map { word in
            let entry = aggregates[word]!
            return CandidateKnowledgeObservation(
                word: word, reading: entry.reading,
                occurrences: entry.count, contexts: entry.contexts)
        }
        var seenPairs = Set<String>()
        var proposed: [CandidateKnowledgeCandidate] = []
        for record in records where record.index < split && record.dominant {
            guard seenPairs.insert(record.context + "\u{1F}" + record.target).inserted,
                  let pair = usablePairs.first(where: {
                      $0.context == record.context && $0.target == record.target
                  }) else { continue }
            proposed.append(CandidateKnowledgeCandidate(
                candidateText: pair.target, candidateType: .word, reading: pair.targetReading,
                sourceContext: [pair.context], contextKeywords: [pair.context],
                transitionTerms: [pair.target], language: "zh-CN", domain: "simulated",
                confidence: 0.7, provenance: .observed))
        }
        let batch = CandidateKnowledgeBatch(
            observations: observations,
            analyzedCounts: [:],
            newOccurrences: observations.reduce(0) { $0 + $1.occurrences })
        let governed = CandidateKnowledgeGovernance.review(
            proposed, batch: batch, existingKeys: [], maxCandidates: 400)
        let stored = governed.accepted.map { candidate in
            CandidateKnowledgeStoredEntry(
                candidate: candidate, hitCount: 0,
                createdAt: Date().timeIntervalSinceReferenceDate,
                versionID: "simulated_v1")
        }
        return ContextScoringSimulation(
            dataset: dataset, knowledgeEntries: stored, seed: seed,
            pairCount: usablePairs.count)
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
        // 只预热引擎 / 动态库，不预热任何对照组的 Provider 或输入前缀缓存。
        let warmupEngine = engineFactory()
        _ = warmupEngine.candidates(for: MatchRequest(
            sessionID: "context_eval_warmup", input: "ce"), limit: 9)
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
            "可见辅助击键节省允许目标进入当前页后用一次空格 / 数字键确认；未进入可见页记 0。",
            "连续全拼准确率逐目标输入完整读音后按空格，以实际上屏文本完全匹配计命中；commitLatency 只计空格上屏。",
            "逐键前预热引擎，每组另行预热固定 ce 的空格上屏路径；均不预热评测前缀。",
            "没有逐键编辑序列，Correction Rate 不计算。"
        ]
        if !dataset.hasTemporalOrder {
            notes.append("聚合 bigram 不含时间顺序；即使算法检查通过，也不能据此开启实时默认上下文打分。")
        }
        if dataset.isSimulated {
            notes.append("数据为受控仿真（固定种子 + 合成搭配），只验证 prefill 与知识打分的方向和性能，不代表真实用户收益。")
        }
        if dataset.samples.count < dataset.totalEligibleSamples {
            notes.append("limit 使用排序后的等距系统抽样；训练仍使用全部合格训练对，报告同时保留总数与实际评测数。")
        }
        return ContextScoringEvaluationReport(
            schemaVersion: "context-scoring-v1",
            generatedAt: ISO8601DateFormatter().string(from: now),
            dataSource: dataset.source,
            simulated: dataset.isSimulated,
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
        // 每组分别预热一次完整组合与空格上屏路径，避免 baseline 独占一次性 commit 成本。
        // 仅使用固定 ce，评测前缀与 Provider 结果仍由后续真实样本首次计算。
        _ = session.handle(KeyInput(key: "c"))
        _ = session.handle(KeyInput(key: "e"))
        _ = session.handle(KeyInput(key: "space"))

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
        var visibleKeystrokeSavings = 0
        var testOccurrences = 0
        var commitHits = 0
        var durations: [Double] = []
        var commitDurations: [Double] = []

        for sample in dataset.samples where sample.weight > 0 {
            session.reset()
            // 上一条样本的空格上屏会产生学习反馈；下一指标样本必须恢复训练快照，避免测试泄漏。
            session.setContextPrediction(contextModel)
            session.setSelectionPolicy(SelectionRankingPolicy())
            var context = frequencyModel
            context.segments = sample.previousWords.enumerated().map { index, word in
                CommittedSegment(
                    word: word, reading: "", timestamp: Date().timeIntervalSinceReferenceDate + Double(index),
                    characterCount: word.count, editedBeforeCommit: false, gapMs: nil)
            }
            session.setContinuousInput(context)
            testOccurrences += sample.weight
            var earliestTop1Prefix: Int?
            var earliestVisiblePrefix: Int?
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
                if earliestVisiblePrefix == nil,
                   candidates.contains(where: { $0.content.primary == sample.target }) {
                    earliestVisiblePrefix = prefixLength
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
            let commitStarted = DispatchTime.now().uptimeNanoseconds
            let committed = session.handle(KeyInput(key: "space"))
            commitDurations.append(
                Double(DispatchTime.now().uptimeNanoseconds - commitStarted) / 1_000_000)
            if committed.committedText == sample.target { commitHits += sample.weight }
            if let earliestTop1Prefix {
                keystrokeSavings += max(0, sample.reading.count - earliestTop1Prefix) * sample.weight
            }
            if let earliestVisiblePrefix {
                visibleKeystrokeSavings += max(
                    0, sample.reading.count - earliestVisiblePrefix) * sample.weight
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
            averageVisibleKeystrokeSavings: testOccurrences > 0
                ? Double(visibleKeystrokeSavings) / Double(testOccurrences) : nil,
            continuousFullReadingAccuracy: ratio(commitHits, testOccurrences),
            correctionRate: nil,
            perKeyLatency: latency(durations),
            commitLatency: latency(commitDurations))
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
        // 仿真数据即使算法检查通过也强制 HOLD：它不能替代真实时序与真实知识覆盖。
        let decision: ContextScoringGateDecision =
            algorithmPassed && dataset.hasTemporalOrder && !dataset.isSimulated ? .pass : .hold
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
        if dataset.isSimulated {
            reasons.append("仿真数据只验证机制方向与性能，不作为门禁 PASS 依据。")
        }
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
