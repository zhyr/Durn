import Foundation
import DurnCore
import DurnProtocol

private func coreCandidate(
    id: String = "cand_a",
    sessionID: String = "session_unit",
    primary: String = "你好",
    trigger: String = "nihao",
    score: Double = 1.0,
    priority: Int = 50,
    actions: [CandidateAction] = [.insertTextDefault]
) -> Candidate {
    Candidate(
        candidateID: id,
        sessionID: sessionID,
        type: .text,
        content: CandidateContent(primary: primary),
        metadata: CandidateMetadata(source: "unit"),
        match: CandidateMatch(strategy: .exact, trigger: trigger, score: score),
        actions: actions,
        ranking: CandidateRanking(priority: priority)
    )
}

private final class StaticProvider: CandidateProvider {
    let identifier: String
    private let values: [Candidate]

    init(identifier: String, values: [Candidate]) {
        self.identifier = identifier
        self.values = values
    }

    func match(_ request: MatchRequest) -> [Candidate] { values }
}

private final class StaticPromptLookup: PromptLookup {
    private let records: [PromptRecord]

    init(records: [PromptRecord]) {
        self.records = records
    }

    func lookupPrompts(input: String, limit: Int) -> [PromptRecord] { records }
}

let coreSuite = TestSuite(name: "Core", cases: [
    TestCase(name: "ranking_engine_prefers_higher_priority") {
        let ranked = RankingEngine().rank([
            coreCandidate(id: "low", primary: "低", priority: 10),
            coreCandidate(id: "high", primary: "高", priority: 90)
        ])
        try expectEqual(ranked.first?.candidateID, "high")
    },

    TestCase(name: "candidate_manager_dedupes_filters_and_expands") {
        let invalid = coreCandidate(id: "bad", primary: "坏", trigger: "")
        let providerA = StaticProvider(identifier: "a", values: [
            coreCandidate(id: "cand_a"),
            coreCandidate(id: "cand_a_dup"),
            invalid
        ])
        let providerB = StaticProvider(identifier: "b", values: [coreCandidate(id: "cand_b", primary: "世界", trigger: "shijie")])
        let manager = CandidateManager(providers: [providerA, providerB])
        let request = MatchRequest(sessionID: "session_unit", input: "nihao")
        let result = manager.query(request, limit: 9)

        try expectEqual(result.requestID, request.requestID)
        try expectEqual(result.candidates.count, 2)
        try expect(result.candidates.allSatisfy { CandidateValidator.isValid($0) }, "invalid candidate leaked")
        try expect(result.elapsedMs >= 0, "elapsed must not be negative")

        let detail = manager.expand(candidateID: "cand_a")
        try expect(detail != nil, "expand should find queried candidate")
        try expectEqual(detail?.candidate.content.primary, "你好")
        try expect(manager.expand(candidateID: "missing") == nil, "unknown candidate must return nil")
    },

    TestCase(name: "intent_matcher_supports_exact_prefix_and_fuzzy") {
        let lookup = StaticPromptLookup(records: [
            PromptRecord(id: "p1", name: "写作助手", triggerTerms: ["写作", "写"], template: "请帮我写作"),
            PromptRecord(id: "p2", name: "翻译助手", triggerTerms: ["翻译"], template: "请翻译"),
            PromptRecord(id: "p3", name: "English Prompt", triggerTerms: ["prompt"], template: "Do it")
        ])
        let matcher = IntentMatcher(lookup: lookup)

        let exact = matcher.match(request: MatchRequest(sessionID: "s", input: "写"), limit: 5)
        try expectEqual(exact.first?.content.primary, "写作助手")
        try expectEqual(exact.first?.match.strategy, MatchStrategy.exact)

        let prefix = matcher.match(request: MatchRequest(sessionID: "s", input: "写作方案"), limit: 5)
        try expectEqual(prefix.first?.content.primary, "写作助手")
        try expectEqual(prefix.first?.match.strategy, MatchStrategy.prefix)

        let fuzzy = matcher.match(request: MatchRequest(sessionID: "s", input: "promt"), limit: 5)
        try expectEqual(fuzzy.first?.content.primary, "English Prompt")
        try expectEqual(fuzzy.first?.match.strategy, MatchStrategy.fuzzy)
        try expect(fuzzy.allSatisfy { CandidateValidator.isValid($0) }, "prompt candidate invalid")
    },

    TestCase(name: "action_dispatcher_commits_but_requires_confirmation_for_agent") {
        let dispatcher = ActionDispatcher()
        let insert = CandidateAction.insertTextDefault
        let agent = CandidateAction(actionID: "agent", label: "Agent", kind: .invokeAgent, requiresConfirmation: false)
        let candidate = coreCandidate(actions: [insert, agent])

        let result = try dispatcher.execute(candidate: candidate, action: insert)
        try expectEqual(result.text, "你好")
        try expect(result.executed, "commit_text should execute")

        let preview = CandidateAction(actionID: "preview", label: "预览", kind: .preview)
        let previewCandidate = coreCandidate(actions: [insert, preview])
        let previewResult = try dispatcher.execute(candidate: previewCandidate, action: preview)
        try expect(previewResult.executed == false, "preview must not execute")

        try expectThrows(ActionDispatchError.self, "agent without confirmation") {
            _ = try dispatcher.execute(candidate: candidate, action: agent)
        }
        try expectThrows(ActionDispatchError.self, "unknown action") {
            _ = try dispatcher.execute(
                candidate: candidate,
                action: CandidateAction(actionID: "other", label: "Other", kind: .commitText)
            )
        }
    }
])
