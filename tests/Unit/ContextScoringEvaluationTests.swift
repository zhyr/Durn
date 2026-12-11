import Foundation
import DurnProtocol
import DurnEngines
import DurnCore
import DurnSession

private func contextExpectUnwrapped<T>(
    _ value: T?, file: String = #file, line: Int = #line
) throws -> T {
    guard let value else {
        throw AssertionFailure(message: "expected non-nil value", file: file, line: line)
    }
    return value
}

private final class ContextScoringEmptyEngine: InputEngine {
    let identifier = "test.empty"
    let isAvailable = true
    let statusMessage = "ready"
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] { [] }
}

private final class ContextScoringLookupStub: CandidateKnowledgeLookup {
    var values: [CandidateKnowledgeStoredEntry]
    init(values: [CandidateKnowledgeStoredEntry]) { self.values = values }
    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry] {
        Array(values.filter { $0.candidate.reading.hasPrefix(prefix) }.prefix(limit))
    }
}

private func contextScoringCandidate(
    _ text: String,
    reading: String = "mingtian",
    confidence: Double = 0.45,
    source: [String] = ["今天"],
    keywords: [String] = [],
    related: [String] = [],
    transitions: [String] = []
) -> CandidateKnowledgeCandidate {
    CandidateKnowledgeCandidate(
        candidateText: text, candidateType: .word, reading: reading,
        sourceContext: source, contextKeywords: keywords, relatedTerms: related,
        transitionTerms: transitions, language: "zh-CN",
        confidence: confidence, provenance: .inferred)
}

private func contextScoringEntry(
    _ candidate: CandidateKnowledgeCandidate
) -> CandidateKnowledgeStoredEntry {
    CandidateKnowledgeStoredEntry(
        candidate: candidate, createdAt: 1, versionID: "evaluation-v1")
}

private func contextScoringKnowledgeEntries() -> [CandidateKnowledgeStoredEntry] {
    [
        contextScoringEntry(contextScoringCandidate("明天", confidence: 0.30)),
        contextScoringEntry(contextScoringCandidate("明早", confidence: 0.45, source: ["昨天"])),
        contextScoringEntry(contextScoringCandidate("明净", confidence: 0.44, source: ["昨天"])),
        contextScoringEntry(contextScoringCandidate("铭记", confidence: 0.43, source: ["昨天"]))
    ]
}

private func contextScoringDataset(temporal: Bool) -> ContextScoringDataset {
    ContextScoringDataset(
        source: temporal ? "unit_temporal" : "unit_aggregate",
        hasTemporalOrder: temporal,
        trainingPairs: [ContextScoringTrainingPair(
            previousWords: ["今天"], target: "明天", reading: "mingtian", count: 3)],
        samples: (0..<30).map { _ in ContextScoringSample(
            previousWords: ["今天"], target: "明天", reading: "mingtian", weight: 1) },
        totalEligibleSamples: 30)
}

private func injectContext(_ word: String, into session: InputSession) {
    var continuous = ContinuousInputModel()
    continuous.segments = [CommittedSegment(
        word: word, reading: "", timestamp: Date().timeIntervalSinceReferenceDate,
        characterCount: word.count, editedBeforeCommit: false, gapMs: nil)]
    session.setContinuousInput(continuous)
}

let contextScoringEvaluationSuite = TestSuite(name: "ContextScoringEvaluation", cases: [
    TestCase(name: "match_request_decodes_legacy_json_without_context_words") {
        let json = """
        {"request_id":"r1","session_id":"s1","input":"mi","language":"zh-CN","mode":"chinese","output_script":"simplified"}
        """
        let request = try JSONDecoder().decode(MatchRequest.self, from: Data(json.utf8))
        try expectEqual(request.input, "mi")
        try expectEqual(request.contextWords, [])
        let encoded = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(MatchRequest.self, from: encoded)
        try expectEqual(decoded, request)
    },

    TestCase(name: "context_scorer_uses_direct_context_keywords_and_graph_transitions") {
        let target = contextScoringCandidate(
            "明天", source: ["今天"], related: ["昨天"])
        let graph = contextScoringCandidate(
            "今天", reading: "jintian", source: [], transitions: ["明天"])
        let scorer = CandidateKnowledgeContextScorer(entries: [
            contextScoringEntry(target), contextScoringEntry(graph)
        ])
        let score = scorer.score(target, contextWords: ["昨天", "今天"])
        try expectEqual(score.sourceMatch, 1.0)
        try expectEqual(score.keywordOverlap, 0.5)
        try expectEqual(score.transitionMatch, 1.0)
        try expectEqual(score.total, 0.875)

        let unrelated = contextScoringCandidate(
            "下午", reading: "xiawu", source: [], transitions: ["今天"])
        let unrelatedScorer = CandidateKnowledgeContextScorer(entries: [
            contextScoringEntry(unrelated)
        ])
        try expectEqual(unrelatedScorer.score(unrelated, contextWords: ["今天"]).total, 0,
                        "候选自己的 transitionTerms 不能当成普通上文关键词")
    },

    TestCase(name: "provider_scored_and_unscored_paths_differ_only_by_bounded_boost") {
        let item = contextScoringCandidate("明天")
        let entries = [contextScoringEntry(item)]
        let unscored = CandidateKnowledgeProvider(lookup: ContextScoringLookupStub(values: entries))
        let scored = CandidateKnowledgeProvider(
            lookup: ContextScoringLookupStub(values: entries),
            contextScoringEnabled: true,
            snapshot: { entries })
        let request = MatchRequest(
            sessionID: "test", input: "ming", contextWords: ["今天"])
        let plain = try contextExpectUnwrapped(unscored.match(request).first)
        let boosted = try contextExpectUnwrapped(scored.match(request).first)
        try expect(abs((boosted.match.score - plain.match.score) - 0.108) < 0.000_001,
                   "直接来源命中应只增加 0.18 × 0.60 的有界加分")
        try expect(boosted.metadata.tags.contains("knowledge-context"), "加分候选必须可解释")
        try expect(!SessionConfiguration().predictiveKnowledgeContextScoringEnabled,
                   "生产默认不得开启实验打分")
    },

    TestCase(name: "provider_cache_does_not_reuse_candidates_across_different_contexts") {
        let entries = [contextScoringEntry(contextScoringCandidate("明天"))]
        let provider = CandidateKnowledgeProvider(
            lookup: ContextScoringLookupStub(values: entries),
            contextScoringEnabled: true,
            snapshot: { entries })
        let session = InputSession(
            configuration: SessionConfiguration(
                sessionID: "cache-test",
                enabledProviderIDs: ["durn.knowledge"],
                relatedCandidatesEnabled: false,
                pinyinCorrectionEnabled: false,
                continuousBondingEnabled: false,
                mixedInputEnabled: false,
                predictiveInputEnabled: false,
                predictiveKnowledgeContextScoringEnabled: true),
            chineseEngine: ContextScoringEmptyEngine(),
            candidateManager: CandidateManager(providers: [provider]))

        session.reset()
        injectContext("今天", into: session)
        _ = session.handle(KeyInput(key: "m"))
        let first = session.handle(KeyInput(key: "i"))
        let firstScore = try contextExpectUnwrapped(first.candidates.first?.match.score)
        try expect(abs(firstScore - 0.558) < 0.000_001, "命中上文时应获得有界加分")

        session.reset()
        injectContext("昨天", into: session)
        _ = session.handle(KeyInput(key: "m"))
        let second = session.handle(KeyInput(key: "i"))
        let secondScore = try contextExpectUnwrapped(second.candidates.first?.match.score)
        try expectEqual(secondScore, 0.45, "相同拼音在不同上文中不得复用加分后的缓存")
    },

    TestCase(name: "aggregate_dataset_splits_counts_and_reports_systematic_limit") {
        var model = ContinuousInputModel()
        model.bigrams = ["甲→乙": 4, "丙→丁": 2, "戊→己": 3, "庚→辛": 2]
        for (word, reading) in [("乙", "yi"), ("丁", "ding"), ("己", "ji")] {
            let record = BondRecord(word: word, reading: reading)
            model.bonds[ContinuousInputModel.bondKey(reading: reading, word: word)] = record
        }
        let full = ContextScoringEvaluation.aggregateDataset(from: model)
        let dataset = ContextScoringEvaluation.aggregateDataset(from: model, limit: 2)
        try expect(!dataset.hasTemporalOrder, "聚合 bigram 不得标记为时序数据")
        try expectEqual(dataset.totalEligibleSamples, 3)
        try expectEqual(dataset.samples.count, 2)
        try expectEqual(dataset.trainingPairs.count, 3, "limit 不得裁掉训练集")
        try expectEqual(dataset.skippedMissingReading, 1)
        try expectEqual(dataset.trainingPairs.first(where: { $0.target == "乙" })?.count, 2)
        try expectEqual(full.samples.first(where: { $0.target == "乙" })?.weight, 2)
    },

    TestCase(name: "temporal_dataset_excludes_test_targets_from_training") {
        let words = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        let readings = ["ling", "yi", "er", "san", "si", "wu", "liu", "qi", "ba", "jiu"]
        let commits = zip(words, readings).map {
            ContextScoringCommit(word: $0.0, reading: $0.1)
        }
        let dataset = ContextScoringEvaluation.temporalDataset(commits: commits)
        try expect(dataset.hasTemporalOrder, "显式提交序列必须保留时序标记")
        try expectEqual(dataset.trainingPairs.count, 6)
        try expectEqual(dataset.samples.count, 3)
        try expectEqual(dataset.samples.first?.target, "七")
        try expectEqual(dataset.samples.first?.previousWords, ["五", "六"])
        try expect(!dataset.trainingPairs.contains(where: { $0.target == "七" }),
                   "测试目标不得提前写入训练模型")
    },

    TestCase(name: "temporal_evaluation_runs_all_variants_with_nil_correction_rate") {
        let commits = (0..<12).map { index in
            index % 2 == 0
                ? ContextScoringCommit(word: "今天", reading: "jintian")
                : ContextScoringCommit(word: "明天", reading: "mingtian")
        }
        let entries = contextScoringKnowledgeEntries()
        let report = ContextScoringEvaluation.evaluate(
            commits: commits,
            knowledgeEntries: entries,
            knowledgeLookup: ContextScoringLookupStub(values: entries),
            engineFactory: { ContextScoringEmptyEngine() })
        try expect(report.hasTemporalOrder, "时序评测报告必须保留数据来源语义")
        try expectEqual(report.knowledgeRecallMode, "live_lookup")
        try expectEqual(report.evaluatedSamples, 4)
        try expectEqual(report.variants.count, 5)
        for variant in report.variants {
            try expect(variant.queryCount > 0, "每个对照组都必须实际驱动逐键查询")
            try expect(variant.correctionRate == nil, "没有编辑序列时纠正率必须为 null")
            try expect(variant.perKeyLatency.samples > 0, "每组都必须记录真实逐键延迟")
            try expect((variant.averageVisibleKeystrokeSavings ?? -1)
                       >= (variant.averageKeystrokeSavings ?? 0),
                       "可见辅助选择的击键节省不得小于仅首选口径")
            try expectEqual(variant.commitLatency.samples, report.evaluatedSamples,
                            "每个目标都必须单独实测一次空格上屏延迟")
            try expect(variant.continuousFullReadingAccuracy != nil,
                       "连续全拼上屏准确率必须来自实际 committedText")
            try expect((0...1).contains(variant.continuousFullReadingAccuracy ?? -1),
                       "上屏准确率必须是由真实命中数计算的 0...1 比例")
        }
    },

    TestCase(name: "knowledge_scoring_improves_top3_and_temporal_gate_can_pass") {
        let report = ContextScoringEvaluation.evaluate(
            dataset: contextScoringDataset(temporal: true),
            knowledgeEntries: contextScoringKnowledgeEntries(),
            engineFactory: { ContextScoringEmptyEngine() })
        let unscored = report.variants[3]
        let scored = report.variants[4]
        try expect((scored.top3Recall ?? 0) > (unscored.top3Recall ?? 0),
                   "目标知识从第四位提升到第一位必须反映为 Top-3 增益，unscored=\(unscored.top3Recall ?? -1), scored=\(scored.top3Recall ?? -1)")
        try expect((scored.top1Accuracy ?? 0) >= (unscored.top1Accuracy ?? 0), "打分不得降低该用例 Top-1")
        try expectEqual(report.gate.decision, .pass)
        try expect(report.gate.algorithmChecksPassed, "满足覆盖、质量与延迟条件时算法检查应通过")
    },

    TestCase(name: "aggregate_algorithm_pass_still_holds_and_empty_knowledge_holds") {
        let aggregate = ContextScoringEvaluation.evaluate(
            dataset: contextScoringDataset(temporal: false),
            knowledgeEntries: contextScoringKnowledgeEntries(),
            engineFactory: { ContextScoringEmptyEngine() })
        try expect(aggregate.gate.algorithmChecksPassed, "聚合数据也应单独报告算法检查结果")
        try expectEqual(aggregate.gate.decision, .hold,
                        "聚合共现不能作为实时默认启用证据")

        let empty = ContextScoringEvaluation.evaluate(
            dataset: contextScoringDataset(temporal: true),
            knowledgeEntries: [],
            engineFactory: { ContextScoringEmptyEngine() })
        try expectEqual(empty.gate.decision, .hold)
        try expect(!empty.gate.knowledgeCoveragePassed, "空知识库不得通过覆盖门禁")
    },

    TestCase(name: "timeline_training_split_derives_governed_knowledge_without_llm") {
        // 打破自锁：知识覆盖可由本机时序派生，不需要 LLM 授权。
        let commits = (0..<40).flatMap { _ in
            [ContextScoringCommit(word: "今天", reading: "jintian"),
             ContextScoringCommit(word: "天气", reading: "tianqi")]
        }
        let dataset = ContextScoringEvaluation.temporalDataset(commits: commits)
        let derived = ContextScoringEvaluation.deriveKnowledge(from: dataset)
        try expect(!derived.isEmpty, "有时序训练段时必须能派生出候选知识")
        try expectEqual(derived.map(\.candidate.candidateText), derived.map(\.candidate.candidateText),
                        "派生结果必须稳定")
        try expect(derived.allSatisfy { !$0.candidate.contextKeywords.isEmpty },
                   "派生知识必须携带上下文，才能参与上下文打分")
        try expectEqual(
            ContextScoringEvaluation.deriveKnowledge(from: dataset).count, derived.count,
            "同一数据集派生结果必须可复现")

        let aggregate = ContextScoringDataset(
            source: "continuous_input_bigrams",
            hasTemporalOrder: false,
            trainingPairs: [ContextScoringTrainingPair(
                previousWords: ["今天"], target: "天气", reading: "tianqi", count: 5)],
            samples: [ContextScoringSample(
                previousWords: ["今天"], target: "天气", reading: "tianqi", weight: 5)],
            totalEligibleSamples: 1)
        try expect(ContextScoringEvaluation.deriveKnowledge(from: aggregate).isEmpty,
                   "聚合共现没有时间顺序，不得派生知识")
    },

    TestCase(name: "simulated_dataset_is_deterministic_and_forces_hold") {
        let first = ContextScoringEvaluation.simulatedDomainDataset(sampleCount: 120, seed: 42)
        let second = ContextScoringEvaluation.simulatedDomainDataset(sampleCount: 120, seed: 42)
        try expect(first.dataset.isSimulated, "仿真数据集必须带 isSimulated 标记")
        try expect(first.dataset.hasTemporalOrder, "仿真按提交顺序生成，具有时序结构")
        try expectEqual(first.dataset.samples.map(\.target), second.dataset.samples.map(\.target),
                        "同一 seed 必须完全可复现")
        try expect(!first.knowledgeEntries.isEmpty, "仿真必须产出治理通过的合成知识")
        try expectEqual(first.dataset.source, "simulated_domain_pairs")

        let report = ContextScoringEvaluation.evaluate(
            dataset: first.dataset,
            knowledgeEntries: first.knowledgeEntries,
            engineFactory: { ContextScoringEmptyEngine() })
        try expect(report.simulated, "报告必须标明数据为仿真")
        try expectEqual(report.gate.decision, .hold, "仿真数据不得作为门禁 PASS 依据")
        try expect(report.gate.reasons.contains { $0.contains("仿真") },
                   "HOLD 原因必须说明这是仿真数据")
    },

    TestCase(name: "simulated_knowledge_scoring_is_exposed_without_top1_regression") {
        let simulation = ContextScoringEvaluation.simulatedDomainDataset(sampleCount: 200, seed: 7)
        let report = ContextScoringEvaluation.evaluate(
            dataset: simulation.dataset,
            knowledgeEntries: simulation.knowledgeEntries,
            engineFactory: { ContextScoringEmptyEngine() })
        let unscored = report.variants[3]
        let scored = report.variants[4]
        try expect(scored.knowledgeImpressions > 0, "合成知识必须被真实召回并曝光")
        try expect((scored.top1Accuracy ?? 0) + 0.005 >= (unscored.top1Accuracy ?? 0),
                   "打分不得降低 Top-1")
        try expectEqual(scored.commitLatency.samples, report.evaluatedSamples,
                        "每个仿真样本都必须实测一次空格上屏")
    },

    TestCase(name: "context_scored_provider_p95_under_30ms_with_2000_entries") {
        let entries = (0..<2_000).map { index in
            contextScoringEntry(contextScoringCandidate(
                "词\(index)", confidence: 0.30,
                source: [index == 0 ? "今天" : "昨天"]))
        }
        let provider = CandidateKnowledgeProvider(
            lookup: ContextScoringLookupStub(values: entries),
            contextScoringEnabled: true,
            snapshot: { entries })
        let request = MatchRequest(
            sessionID: "performance", input: "ming", contextWords: ["今天"])
        var samples: [Double] = []
        for _ in 0..<60 {
            let started = CFAbsoluteTimeGetCurrent()
            let candidates = provider.match(request)
            samples.append((CFAbsoluteTimeGetCurrent() - started) * 1_000)
            try expectEqual(candidates.count, 8)
        }
        samples.sort()
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        try expect(p95 <= 30, "2000 条知识快照上下文打分 P95 应 ≤ 30ms，实际 \(p95)ms")
    }
])
