import Foundation
import DurnCore
import DurnProtocol

/// 端到端逐键延迟治理回归：批量提权必须与逐个调用语义完全一致，
/// 否则「把 130ms 降到 5ms」就会悄悄改变候选排序。
private func latencyCandidate(_ word: String, reading: String?, id: String) -> Candidate {
    Candidate(
        candidateID: id,
        sessionID: "latency-test",
        type: .word,
        content: CandidateContent(primary: word, secondary: reading),
        metadata: CandidateMetadata(source: "test", languages: ["zh-CN"]),
        match: CandidateMatch(strategy: .exact, trigger: reading ?? word, score: 0.9),
        ranking: CandidateRanking(priority: 50)
    )
}

private func latencyPolicy(
    records: [String: SelectionRankingPolicy.Record],
    parameters: SelectionRankingPolicy.Parameters = SelectionRankingPolicy.Parameters()
) -> SelectionRankingPolicy {
    SelectionRankingPolicy(parameters: parameters, records: records)
}

private func latencyRecord(_ score: Double, _ updated: TimeInterval) -> SelectionRankingPolicy.Record {
    SelectionRankingPolicy.Record(score: score, hits: 1, lastUpdated: updated)
}

let inputLatencySuite = TestSuite(name: "InputLatency", cases: [
    TestCase(name: "batch_boosts_equal_per_candidate_calls") {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var policy = latencyPolicy(records: [
            "nihao|你好": latencyRecord(3.0, now.timeIntervalSince1970 - 100),
            "niho|你号": latencyRecord(2.0, now.timeIntervalSince1970 - 5000),
            "ni|你": latencyRecord(1.0, now.timeIntervalSince1970 - 9000),
            "hao|好": latencyRecord(-4.0, now.timeIntervalSince1970 - 200)
        ])
        let candidates = [
            latencyCandidate("你好", reading: "ni hao", id: "c1"),
            latencyCandidate("你号", reading: "ni hao", id: "c2"),
            latencyCandidate("尼豪", reading: "ni hao", id: "c3"),
            latencyCandidate("你好吗", reading: "ni hao ma", id: "c4"),
            latencyCandidate("拟好", reading: nil, id: "c5")
        ]
        for input in ["nihao", "niho", "ni", "nihaoma", "nih"] {
            let batch = policy.selectionBoosts(for: candidates, input: input, now: now)
            for candidate in candidates {
                let single = policy.selectionBoost(for: candidate, input: input, now: now)
                try expectEqual(batch[candidate.candidateID], single)
            }
        }
    },

    TestCase(name: "batch_boosts_pick_same_tie_break_record") {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let base = now.timeIntervalSince1970
        // 两条同幅值的同音记录：只能按 lastUpdated 更新、再按 recordKey 升序取一条。
        var policy = latencyPolicy(records: [
            "niho|你号": latencyRecord(2.0, base - 400),
            "niha|你哈": latencyRecord(2.0, base - 400)
        ])
        let candidates = [latencyCandidate("你号", reading: "ni hao", id: "c1")]
        let batch = policy.selectionBoosts(for: candidates, input: "nihao", now: now)
        let single = policy.selectionBoost(for: candidates[0], input: "nihao", now: now)
        try expectEqual(batch["c1"], single)
        try expect(batch["c1"] != nil, "batch 必须给出与逐个调用一致的键")
    },

    TestCase(name: "batch_boosts_zero_without_homophone_generalization") {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var parameters = SelectionRankingPolicy.Parameters()
        parameters.homophoneGeneralization = 0
        var policy = latencyPolicy(records: [
            "niho|你号": latencyRecord(2.0, now.timeIntervalSince1970 - 100)
        ], parameters: parameters)
        let candidates = [latencyCandidate("你号", reading: "ni hao", id: "c1")]
        let batch = policy.selectionBoosts(for: candidates, input: "nihao", now: now)
        try expectEqual(batch["c1"], 0)
        try expectEqual(policy.selectionBoost(for: candidates[0], input: "nihao", now: now), 0)
    },

    TestCase(name: "batch_boosts_handle_duplicate_words_with_distinct_ids") {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var policy = latencyPolicy(records: [
            "niho|你号": latencyRecord(2.0, now.timeIntervalSince1970 - 100)
        ])
        // 同一个词出现在多个数据源里：每个候选都要拿到同一个提权值。
        let candidates = [
            latencyCandidate("你号", reading: "ni hao", id: "c1"),
            latencyCandidate("你号", reading: "ni hao", id: "c2"),
            latencyCandidate("你号", reading: "ni hao", id: "c3")
        ]
        let batch = policy.selectionBoosts(for: candidates, input: "nihao", now: now)
        for candidate in candidates {
            try expectEqual(batch[candidate.candidateID],
                            policy.selectionBoost(for: candidate, input: "nihao", now: now))
        }
        try expectEqual(batch["c1"], batch["c2"])
    },

    TestCase(name: "pending_injections_respect_threshold_and_run_once") {
        var model = ContinuousInputModel()
        model.parameters.minConfirmationsForDictionary = 2
        model.bonds = [
            "ni|你": BondRecord(word: "你", reading: "ni", confirmations: 2,
                                lastUpdated: 1, injected: false),
            "hao|好": BondRecord(word: "好", reading: "hao", confirmations: 1,
                                 lastUpdated: 1, injected: false),
            "ma|吗": BondRecord(word: "吗", reading: "ma", confirmations: 5,
                                lastUpdated: 1, injected: true)
        ]
        let first = model.takePendingInjections()
        try expectEqual(first.map(\.word), ["你"])
        // 已注入的词不会重复返回；未达门槛的词继续等待确认。
        try expectEqual(model.takePendingInjections().count, 0)
    }
])
