import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// MARK: - 测试替身

/// 固定映射引擎：让上下文预测的召回与排序断言不受真实词库波动影响。
private final class PredictionMappingEngine: InputEngine {
    let identifier = "test.prediction"
    let isAvailable = true
    var statusMessage: String { "prediction mapping test engine" }
    private let table: [String: [String]]

    init(_ table: [String: [String]]) { self.table = table }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard let words = table[request.input.lowercased()] else { return [] }
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_predmap_\(request.input)_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: request.input),
                metadata: CandidateMetadata(source: "test.mapping", languages: ["zh-CN"]),
                match: CandidateMatch(
                    strategy: .exact, trigger: request.input,
                    score: max(0.5, 0.95 - Double(index) * 0.01)),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

private func typePredictionKeys(_ session: InputSession, _ text: String) -> SessionOutput {
    var last = SessionOutput.ignored
    for character in text { last = session.handle(KeyInput(key: String(character))) }
    return last
}

private func recentSegment(_ word: String, _ reading: String, at offset: TimeInterval = 0) -> CommittedSegment {
    CommittedSegment(
        word: word, reading: reading,
        timestamp: Date().timeIntervalSinceReferenceDate + offset,
        characterCount: word.count, editedBeforeCommit: false, gapMs: nil)
}

private func seededModel() -> ContextPredictionModel {
    var model = ContextPredictionModel()
    let now = Date()
    model.recordCommit(word: "今天", reading: "jintian", previousWords: [], now: now)
    model.recordCommit(word: "天气", reading: "tianqi", previousWords: ["今天"], now: now)
    return model
}

let contextPredictionSuite = TestSuite(name: "ContextPrediction", cases: [
    // MARK: 模型层

    TestCase(name: "bigram_predicts_next_word_from_context") {
        let model = seededModel()
        let suggestions = model.suggestions(prefix: "tian", after: ["今天"], limit: 3)
        try expectEqual(suggestions.first?.word, "天气", "上文「今天」后应预测出「天气」")
        try expect((suggestions.first?.confidence ?? 0) > 0.3,
                   "转移概率应给出可用的置信度，实际 \(suggestions.first?.confidence ?? -1)")
        try expectEqual(suggestions.first?.isContextConditioned, true)

        let withoutContext = model.suggestions(prefix: "tian", after: [], limit: 3)
        try expect((withoutContext.first?.confidence ?? 0) < (suggestions.first?.confidence ?? 0),
                   "有上文时置信度必须高于无上文")
    },

    TestCase(name: "suggestions_respect_min_prefix_length") {
        let model = seededModel()
        try expect(model.suggestions(prefix: "t", after: ["今天"], limit: 3).isEmpty,
                   "单字母前缀不应触发预测")
    },

    TestCase(name: "recent_usage_outranks_stale_usage") {
        var model = ContextPredictionModel()
        let now = Date()
        model.recordCommit(word: "今天", reading: "jintian", previousWords: [], now: now)
        model.recordCommit(
            word: "天气", reading: "tianqi", previousWords: ["今天"],
            now: now.addingTimeInterval(-14 * 86_400))
        model.recordCommit(
            word: "天空", reading: "tiankong", previousWords: ["今天"], now: now)
        let suggestions = model.suggestions(prefix: "tian", after: ["今天"], limit: 3)
        try expectEqual(suggestions.first?.word, "天空", "近期使用的词应优先")
    },

    TestCase(name: "accept_and_reject_shift_ranking") {
        var model = ContextPredictionModel()
        let now = Date()
        model.recordCommit(word: "今天", reading: "jintian", previousWords: [], now: now)
        model.recordCommit(word: "天气", reading: "tianqi", previousWords: ["今天"], now: now)
        model.recordCommit(word: "天空", reading: "tiankong", previousWords: ["今天"], now: now)
        model.recordPredictionAccepted(word: "天空", now: now)
        model.recordPredictionRejected(word: "天气")
        model.recordPredictionRejected(word: "天气")

        let suggestions = model.suggestions(prefix: "tian", after: ["今天"], limit: 3)
        try expectEqual(suggestions.first?.word, "天空", "采纳过的预测应排到前面")
        try expect(model.isRejected("天气"), "两次否认后该词应被视为已否认")
    },

    TestCase(name: "model_codable_roundtrip") {
        var model = seededModel()
        model.recordPredictionAccepted(word: "天气")
        let data = try JSONEncoder().encode(model)
        let decoded = try JSONDecoder().decode(ContextPredictionModel.self, from: data)
        try expectEqual(decoded, model, "Codable 往返必须无损")
        try expectEqual(decoded.words["天气"]?.accepted, 1)
    },

    TestCase(name: "legacy_json_without_new_keys_decodes") {
        let legacy = Data(#"{"words":{},"transitions":{}}"#.utf8)
        let decoded = try JSONDecoder().decode(ContextPredictionModel.self, from: legacy)
        try expectEqual(decoded.parameters, ContextPredictionParameters(), "缺省参数应回落到默认值")
        try expect(decoded.words.isEmpty, "旧版空模型应解码为空词表")
    },

    // MARK: 层级门禁

    TestCase(name: "prediction_candidate_stays_in_extended_tier") {
        let candidate = Candidate(
            candidateID: "cand_predict_tianqi_天气",
            sessionID: "test",
            type: .word,
            content: CandidateContent(primary: "天气", secondary: "tianqi", raw: "tian"),
            metadata: CandidateMetadata(source: "durn.predict", tags: ["prediction"]),
            match: CandidateMatch(strategy: .engine, trigger: "tian", score: 0.7),
            ranking: CandidateRanking(priority: 90)
        )
        try expectEqual(CandidatePolicy.tier(for: candidate, input: "tian"), .extended,
                       "预测候选不得因读音匹配进入完全匹配层")

        let exact = Candidate(
            candidateID: "cand_exact_tian",
            sessionID: "test",
            type: .word,
            content: CandidateContent(primary: "天", secondary: "tian"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .exact, trigger: "tian", score: 0.95),
            ranking: CandidateRanking(priority: 50)
        )
        try expectEqual(CandidatePolicy.tier(for: exact, input: "tian"), .exact,
                       "普通词库完全匹配仍然进入完全匹配层")
    },

    // MARK: 会话集成

    TestCase(name: "session_surfaces_prediction_after_completed_word") {
        let configuration = SessionConfiguration()
        let continuous = ContinuousInputModel(segments: [recentSegment("今天", "jintian")])
        let session = InputSession(
            configuration: configuration,
            chineseEngine: PredictionMappingEngine(["tian": ["天"]]),
            englishEngine: PredictionMappingEngine([:]),
            continuousInput: continuous,
            contextPrediction: seededModel()
        )
        _ = typePredictionKeys(session, "tian")

        let prediction = session.allCandidates.first(where: { $0.metadata.source == "durn.predict" })
        try expect(prediction != nil, "上文「今天」+ 输入 tian 应召回「天气」")
        try expectEqual(prediction?.content.primary, "天气")
        try expectEqual(
            prediction.map { CandidatePolicy.tier(for: $0, input: "tian") }, .extended,
            "预测候选必须留在扩展层")

        let exactIndex = session.allCandidates.firstIndex(where: { $0.content.primary == "天" })
        let predictionIndex = session.allCandidates.firstIndex(where: {
            $0.metadata.source == "durn.predict"
        })
        try expect(exactIndex != nil && predictionIndex != nil, "两类候选都应存在")
        try expect((exactIndex ?? 0) < (predictionIndex ?? 0),
                   "完全匹配候选必须排在预测候选之前")
    },

    TestCase(name: "session_skips_predictions_when_disabled") {
        var configuration = SessionConfiguration()
        configuration.predictiveInputEnabled = false
        let continuous = ContinuousInputModel(segments: [recentSegment("今天", "jintian")])
        let session = InputSession(
            configuration: configuration,
            chineseEngine: PredictionMappingEngine(["tian": ["天"]]),
            englishEngine: PredictionMappingEngine([:]),
            continuousInput: continuous,
            contextPrediction: seededModel()
        )
        _ = typePredictionKeys(session, "tian")
        try expect(!session.allCandidates.contains(where: {
            $0.metadata.source == "durn.predict"
        }), "关闭上下文预测后不得再追加预测候选")
    },

    TestCase(name: "commit_learns_transition_for_next_input") {
        let configuration = SessionConfiguration()
        let session = InputSession(
            configuration: configuration,
            chineseEngine: PredictionMappingEngine(["jintian": ["今天"]]),
            englishEngine: PredictionMappingEngine([:])
        )
        _ = typePredictionKeys(session, "jintian")
        guard let today = session.allCandidates.first(where: { $0.content.primary == "今天" }) else {
            throw AssertionFailure(message: "缺少「今天」候选", file: #file, line: #line)
        }
        _ = session.commit(today)
        try expectEqual(session.contextPrediction.words["今天"]?.count, 1,
                        "显式上屏必须写入预测模型的词表")

        // 第二轮：上屏「天气」后应形成 今天 → 天气 的转移。
        let second = InputSession(
            configuration: configuration,
            chineseEngine: PredictionMappingEngine(["tianqi": ["天气"]]),
            englishEngine: PredictionMappingEngine([:]),
            continuousInput: session.continuousInput,
            contextPrediction: session.contextPrediction
        )
        _ = typePredictionKeys(second, "tianqi")
        guard let weather = second.allCandidates.first(where: { $0.content.primary == "天气" }) else {
            throw AssertionFailure(message: "缺少「天气」候选", file: #file, line: #line)
        }
        _ = second.commit(weather)
        let transitions = second.contextPrediction.transitions[
            ContextPredictionModel.contextKey(for: ["今天"])] ?? []
        try expectEqual(transitions.first?.next, "天气", "应记录 今天 → 天气 的转移")
    },

    // MARK: 性能

    TestCase(name: "suggestion_latency_p95_under_30ms") {
        var model = ContextPredictionModel()
        let now = Date()
        func suffixLetters(_ value: Int) -> String {
            var remaining = value
            var text = ""
            for _ in 0..<4 {
                text.append(Character(UnicodeScalar(97 + remaining % 26)!))
                remaining /= 26
            }
            return text
        }
        for index in 0..<4_000 {
            guard let scalar = UnicodeScalar(0x4E00 + index) else { continue }
            let word = "词" + String(Character(scalar))
            model.recordCommit(
                word: word, reading: "ce" + suffixLetters(index),
                previousWords: ["上文\(index % 2_000)"], now: now)
        }
        try expect(model.words.count >= 4_000, "性能夹具应包含 4000 个词")
        try expect(model.transitions.count >= 2_000, "性能夹具应包含 2000 个上下文")

        var samples: [Double] = []
        for iteration in 0..<40 {
            let start = CFAbsoluteTimeGetCurrent()
            _ = model.suggestions(
                prefix: "ce", after: ["上文\(iteration % 2_000)"], limit: 3, now: now)
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
        }
        samples.sort()
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        try expect(p95 < 30, "预测召回 P95 应 ≤ 30ms，实际 \(String(format: "%.2f", p95))ms")
    }
])
