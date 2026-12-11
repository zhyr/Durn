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

    TestCase(name: "observability_is_content_free_and_suppression_is_real") {
        var model = seededModel()
        model.recordPredictionShown(word: "天气")
        model.recordPredictionShown(word: "天气")
        model.recordPredictionModified(words: ["天气", "未观测"])
        model.recordPredictionSkipped(word: "天气")
        model.recordPredictionRejected(word: "天气")
        model.recordPredictionRejected(word: "天气")

        var summary = model.observabilitySummary
        try expectEqual(summary.shown, 2)
        try expectEqual(summary.accepted, 0)
        try expectEqual(summary.rejected, 2)
        try expectEqual(summary.modified, 1, "未观测词不得计入修改")
        try expectEqual(summary.skipped, 1)
        try expectEqual(summary.currentlySuppressed, 1)
        try expect(!summary.displayText.contains("天气") && !summary.displayText.contains("tian"),
                   "可观测摘要只能包含聚合计数，不能泄漏词或拼音")

        let visible = model.observableSuggestions(prefix: "tian", after: ["今天"], limit: 3)
        try expect(visible.isEmpty, "达到抑制条件的预测不得再次进入候选")
        try expectEqual(model.observability.suppressed, 1, "实际抑制次数必须可观测")
        summary = model.observabilitySummary
        try expectEqual(summary.suppressed, 1)

        let data = try JSONEncoder().encode(model)
        let decoded = try JSONDecoder().decode(ContextPredictionModel.self, from: data)
        try expectEqual(decoded.observability, model.observability, "聚合计数必须随本机模型持久化")
    },

    TestCase(name: "session_counts_visible_prediction_and_first_edit_only") {
        let continuous = ContinuousInputModel(segments: [recentSegment("今天", "jintian")])
        let session = InputSession(
            chineseEngine: PredictionMappingEngine(["tian": ["天"], "tia": ["天"], "ti": ["天"]]),
            englishEngine: PredictionMappingEngine([:]),
            continuousInput: continuous,
            contextPrediction: seededModel()
        )
        _ = typePredictionKeys(session, "tian")
        try expectEqual(session.contextPrediction.observability.shown, 1,
                        "预测持续可见时逐键刷新不得重复计展示")
        _ = session.handle(KeyInput(key: "backspace"))
        _ = session.handle(KeyInput(key: "backspace"))
        try expectEqual(session.contextPrediction.observability.modified, 1,
                        "同一组合的连续退格只计一次预测修改")
        try expectEqual(session.contextPrediction.observabilitySummary.rejected, 0,
                        "退格修改不是显式拒绝")
    },

    TestCase(name: "session_retraction_is_explicit_rejection_not_unselected") {
        let continuous = ContinuousInputModel(segments: [recentSegment("今天", "jintian")])
        let session = InputSession(
            chineseEngine: PredictionMappingEngine(["tian": ["天"]]),
            englishEngine: PredictionMappingEngine([:]),
            continuousInput: continuous,
            contextPrediction: seededModel()
        )
        _ = typePredictionKeys(session, "tian")
        guard let prediction = session.allCandidates.first(where: {
            $0.metadata.source == "durn.predict"
        }) else {
            throw AssertionFailure(message: "缺少预测候选", file: #file, line: #line)
        }
        try expectEqual(session.contextPrediction.observabilitySummary.rejected, 0,
                        "仅展示但未选择不得计拒绝")
        _ = session.commit(prediction)
        try expectEqual(session.contextPrediction.observabilitySummary.accepted, 1)
        session.recordRetraction(input: "tian", word: "天气")
        let summary = session.contextPrediction.observabilitySummary
        try expectEqual(summary.accepted, 0, "撤回必须抵消本次预测采纳")
        try expectEqual(summary.rejected, 1, "整词撤回必须计一次显式拒绝")
        session.recordRetraction(input: "other", word: "天气")
        try expectEqual(session.contextPrediction.observabilitySummary.rejected, 1,
                        "其他组合的撤回不得误伤这次预测")
    },

    TestCase(name: "english_model_is_language_isolated") {
        var model = ContextPredictionModel()
        let now = Date()
        model.recordEnglishCommit(word: "use", reading: "use", previousWords: [], now: now)
        model.recordEnglishCommit(word: "prompt", reading: "prompt", previousWords: ["use"], now: now)
        model.recordCommit(word: "提示", reading: "tishi", previousWords: [], now: now)

        let english = model.englishSuggestions(prefix: "pr", after: ["use"], limit: 3, now: now)
        try expectEqual(english.first?.word, "prompt")
        try expectEqual(model.words["prompt"]?.language, .english)
        try expect(model.suggestions(prefix: "pr", after: ["use"], limit: 3, now: now).isEmpty,
                   "英文词不得进入中文预测召回")
        try expect(model.englishSuggestions(prefix: "ti", after: [], limit: 3, now: now).isEmpty,
                   "中文词不得进入英文预测召回")
        try expect(model.words["use"] == nil || model.words["use"]?.language == .english,
                   "英文词条应使用归一化英文键")

        model.recordEnglishCommit(word: "report.md", reading: "report", previousWords: [], now: now)
        try expectEqual(model.words["report"], nil, "路径 / 网址类片段不得进入英文模型")
        let batch = CandidateKnowledgeBatchBuilder.makeBatch(
            model: model, state: CandidateKnowledgeState(), trigger: .manual,
            minimumIdleOccurrences: 0)
        try expect(!batch.observations.contains(where: {
            $0.word == "use" || $0.word == "prompt"
        }), "英文实验词不得进入中文 LLM 知识采样")
        let data = try JSONEncoder().encode(model)
        let decoded = try JSONDecoder().decode(ContextPredictionModel.self, from: data)
        try expectEqual(decoded.words["prompt"]?.language, .english, "语言标记必须持久化")
    },

    TestCase(name: "session_english_prediction_is_opt_in_and_extended") {
        var configuration = SessionConfiguration(mode: .english, outputScript: .english)
        configuration.predictiveEnglishInputEnabled = true
        let engine = PredictionMappingEngine([
            "use": ["use"], "prompt": ["prompt"], "pr": ["private"]
        ])
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            englishEngine: engine
        )
        for word in ["use", "prompt", "use"] {
            _ = typePredictionKeys(session, word)
            guard let candidate = session.allCandidates.first(where: {
                $0.content.primary == word && $0.metadata.source == "test.mapping"
            }) else {
                throw AssertionFailure(message: "缺少英文训练候选 \(word)", file: #file, line: #line)
            }
            _ = session.commit(candidate)
        }
        _ = typePredictionKeys(session, "pr")
        guard let prediction = session.allCandidates.first(where: {
            $0.metadata.source == "durn.predict.english"
        }) else {
            throw AssertionFailure(message: "英文 use → prompt 预测未召回", file: #file, line: #line)
        }
        try expectEqual(prediction.content.primary, "prompt")
        try expectEqual(CandidatePolicy.tier(for: prediction, input: "pr"), .extended)
        let exactIndex = session.allCandidates.firstIndex(where: { $0.content.primary == "private" })
        let predictionIndex = session.allCandidates.firstIndex(where: {
            $0.candidateID == prediction.candidateID
        })
        try expect(exactIndex != nil && predictionIndex != nil && exactIndex! < predictionIndex!,
                   "英文预测不得越过完全匹配候选")
        _ = session.commit(prediction)
        try expectEqual(session.contextPrediction.words["prompt"]?.accepted, 1)
    },

    TestCase(name: "session_mixed_english_prediction_is_opt_in") {
        var configuration = SessionConfiguration(mode: .chinese)
        configuration.predictiveMixedInputEnabled = true
        configuration.mixedInputEnabled = true
        let engine = PredictionMappingEngine([
            "use": ["use"], "prompt": ["prompt"], "pr": ["private"]
        ])
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            englishEngine: PredictionMappingEngine([:])
        )
        for word in ["use", "prompt", "use"] {
            _ = typePredictionKeys(session, word)
            guard let candidate = session.allCandidates.first(where: {
                $0.content.primary == word && $0.metadata.source == "test.mapping"
            }) else {
                throw AssertionFailure(message: "缺少混输训练候选 \(word)", file: #file, line: #line)
            }
            _ = session.commit(candidate)
        }
        _ = typePredictionKeys(session, "pr")
        try expect(session.allCandidates.contains(where: {
            $0.metadata.source == "durn.predict.english" && $0.content.primary == "prompt"
        }), "中文模式里的英文片段应使用同一隔离英文 bigram")
        try expectEqual(session.contextPrediction.words["prompt"]?.language, .english)
    },

    TestCase(name: "english_and_mixed_default_off_do_not_learn") {
        let engine = PredictionMappingEngine(["use": ["use"]])
        let english = InputSession(
            configuration: SessionConfiguration(mode: .english, outputScript: .english),
            chineseEngine: engine, englishEngine: engine)
        _ = typePredictionKeys(english, "use")
        _ = english.commit(english.allCandidates.first { $0.content.primary == "use" }!)

        var chineseConfiguration = SessionConfiguration(mode: .chinese)
        chineseConfiguration.mixedInputEnabled = true
        let mixed = InputSession(
            configuration: chineseConfiguration,
            chineseEngine: engine, englishEngine: PredictionMappingEngine([:]))
        _ = typePredictionKeys(mixed, "use")
        _ = mixed.commit(mixed.allCandidates.first { $0.content.primary == "use" }!)
        try expect(english.contextPrediction.words.isEmpty, "英文实验默认关闭时不得学习")
        try expect(mixed.contextPrediction.words.isEmpty, "混输实验默认关闭时不得学习")
    },

    TestCase(name: "english_bigram_synthetic_recall_and_latency_smoke") {
        var model = ContextPredictionModel()
        let now = Date()
        func letters(_ value: Int) -> String {
            var remaining = value
            var result = ""
            for _ in 0..<3 {
                result.append(Character(UnicodeScalar(97 + remaining % 26)!))
                remaining /= 26
            }
            return result
        }
        var contexts: [String] = []
        var targets: [String] = []
        for index in 0..<100 {
            let context = "ctx" + letters(index)
            let target = "target" + letters(index)
            contexts.append(context)
            targets.append(target)
            model.recordEnglishCommit(word: context, reading: context, previousWords: [], now: now)
            model.recordEnglishCommit(word: target, reading: target, previousWords: [context], now: now)
        }
        var top1 = 0
        var samples: [Double] = []
        for (context, target) in zip(contexts, targets) {
            let started = CFAbsoluteTimeGetCurrent()
            let result = model.englishSuggestions(
                prefix: String(target.prefix(2)), after: [context], limit: 3, now: now)
            samples.append((CFAbsoluteTimeGetCurrent() - started) * 1_000)
            if result.first?.word == target { top1 += 1 }
        }
        samples.sort()
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        try expectEqual(top1, 100, "100 对隔离合成英文 bigram 应全部 Top-1 召回")
        try expect(p95 < 30, "英文合成烟测 P95 应 ≤ 30ms，实际 \(p95)ms")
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
