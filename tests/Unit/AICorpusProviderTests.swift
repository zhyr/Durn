import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession
import DurnStorage

// MARK: - 测试夹具

private func makeProviderTestRoot(_ label: String) -> String {
    let path = NSTemporaryDirectory() + "/durn-unit-aiprovider-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

private func removeProviderTestRoot(_ path: String) {
    try? FileManager.default.removeItem(atPath: path)
}

private func makeIsolatedBanStore() -> (CandidateBanStore, URL) {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-unit-aiprovider-bans-" + UUID().uuidString + ".tsv")
    return (CandidateBanStore(url: url), url)
}

private func typeText(_ session: InputSession, _ text: String) {
    for character in text {
        _ = session.handle(KeyInput(key: String(character)))
    }
}

/// 可控原生引擎：只为指定输入返回一组「完全匹配」候选，其余输入返回空。
/// 用来在不依赖真实 DDB 的情况下，稳定复现「原生 exact 存在」的排序场景。
private final class FixedExactEngine: InputEngine {
    let identifier = "test.fixed-exact"
    let isAvailable = true
    var statusMessage: String { "fixed exact test engine" }
    private let table: [String: [String]]

    init(_ table: [String: [String]]) { self.table = table }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard let words = table[request.input.lowercased()] else { return [] }
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_native_\(request.input)_\(index)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: request.input),
                metadata: CandidateMetadata(source: "test.native", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: request.input, score: 0.95),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }
}

/// 测试本地的 AICorpusLookup 实现：直接调用真实 AICorpusRepository，
/// 映射成 Core 层的 AICorpusRecord（DurnRuntime 里的 AICorpusStorageLookup 是
/// internal，测试模块不可见；这里复刻同一映射以端到端验证 Provider 行为）。
private struct TestAICorpusLookup: AICorpusLookup {
    let repository: AICorpusRepository
    func entries(forReading reading: String) -> [AICorpusRecord] {
        repository.entries(forReading: reading).map {
            AICorpusRecord(
                id: $0.id, word: $0.word, reading: $0.reading,
                confidence: $0.confidence, hitCount: $0.hitCount
            )
        }
    }
}

/// 构造一条隔离的 AI 语料链路：临时库 → Repository → Lookup → Provider → Manager。
private func makeAICorpusManager(root: String) throws -> (AICorpusRepository, CandidateManager) {
    let database = try DurnDatabase(path: root + "/durn.sqlite")
    try SchemaMigrator.migrate(database)
    let repository = AICorpusRepository(database: database)
    let provider = AICorpusCandidateProvider(lookup: TestAICorpusLookup(repository: repository))
    let manager = CandidateManager(providers: [provider])
    return (repository, manager)
}

private func makeSession(
    manager: CandidateManager,
    engine: InputEngine,
    banStore: CandidateBanStore,
    enabledProviderIDs: Set<String>? = nil
) -> InputSession {
    InputSession(
        configuration: SessionConfiguration(
            sessionID: "ai_provider_test",
            mode: .chinese,
            maxCandidates: 30,
            pageSize: 9,
            enabledProviderIDs: enabledProviderIDs
        ),
        chineseEngine: engine,
        candidateManager: manager,
        candidateBans: banStore
    )
}

// MARK: - 套件

let aiCorpusProviderSuite = TestSuite(name: "AICorpusProvider", cases: [
    // TR-4.1：注入 ai_corpus 记录后查询，候选出现且 metadata.source == "ai.corpus"。
    TestCase(name: "injected_ai_corpus_entry_is_recalled_with_ai_source") {
        let root = makeProviderTestRoot("recall")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        try expect(repo.upsert(reading: "hao", word: "AI候选", confidence: 0.8), "upsert must succeed")

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        // 引擎不返回任何候选：AI 语料是唯一召回源，便于确认它确实进入候选池。
        let session = makeSession(manager: manager, engine: FixedExactEngine([:]), banStore: banStore)
        typeText(session, "hao")

        let ai = session.allCandidates.first { $0.metadata.source == "ai.corpus" }
        try expect(ai != nil, "查询应召回 ai_corpus 候选，实际：\(session.allCandidates.map { $0.metadata.source })")
        try expectEqual(ai?.content.primary, "AI候选")
        try expect(ai?.metadata.tags.contains("ai-corpus") == true, "必须带 ai-corpus tag")
        try expectEqual(ai?.match.matchedTerms.first, "hao", "读音应随候选走")
    },

    // TR-4.2：同输入存在原生 exact 时，AI 候选不进第 1 位（落在 extended）。
    TestCase(name: "ai_corpus_never_takes_first_position_when_exact_exists") {
        let root = makeProviderTestRoot("ordering")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        // 与原生 exact 不同词，确保 AI 不会因同 primary 去重而消失，从而可验证其排序位。
        try expect(repo.upsert(reading: "hao", word: "AI好", confidence: 0.9), "upsert must succeed")

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        let session = makeSession(
            manager: manager,
            engine: FixedExactEngine(["hao": ["好"]]),
            banStore: banStore
        )
        typeText(session, "hao")

        let primaries = session.allCandidates.map { $0.content.primary }
        try expectEqual(session.candidates.first?.content.primary, "好",
                        "原生 exact 必须占第 1 位")
        try expect(session.candidates.first?.metadata.source != "ai.corpus",
                   "AI 候选不得进第 1 位")
        guard let exactIndex = primaries.firstIndex(of: "好"),
              let aiIndex = primaries.firstIndex(of: "AI好") else {
            try expect(false, "缺少原生 exact 或 AI 候选，实际：\(primaries)")
            return
        }
        try expect(exactIndex < aiIndex, "AI 候选必须排在原生 exact 之后")

        // 直接验证策略层裁决：AI 候选被强制归入 extended，绝不进 exact。
        if let aiCandidate = session.allCandidates.first(where: { $0.content.primary == "AI好" }) {
            try expectEqual(CandidatePolicy.tier(for: aiCandidate, input: "hao"), .extended,
                            "AI 候选必须落在 extended 层")
        }
    },

    // TR-4.3：ban 某 ai 候选后查询不返回（会话层 CandidateBanStore 统一过滤）。
    TestCase(name: "banned_ai_corpus_candidate_is_filtered_out") {
        let root = makeProviderTestRoot("ban")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        try expect(repo.upsert(reading: "hao", word: "被屏蔽词", confidence: 0.7), "upsert must succeed")

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        let session = makeSession(
            manager: manager,
            engine: FixedExactEngine(["hao": ["好"]]),
            banStore: banStore
        )

        // 屏蔽前：AI 候选应出现。
        typeText(session, "hao")
        let before = session.allCandidates.map { $0.content.primary }
        try expect(before.contains("被屏蔽词"), "屏蔽前 AI 候选应存在，实际：\(before)")

        // 写入禁用表（与控制器 Shift+Ctrl+- 删除走同一份 CandidateBanStore）。
        try expect(banStore.add(code: "hao", word: "被屏蔽词"), "ban add must succeed")

        // 重新查询：reset 清掉组合与 Provider 缓存，再输入同一串触发新召回。
        session.reset()
        typeText(session, "hao")
        let after = session.allCandidates.map { $0.content.primary }
        try expect(!after.contains("被屏蔽词"), "被 ban 的 AI 候选必须消失，实际：\(after)")
        // 屏蔽是按 (code, word) 精确生效：原生 exact 不受影响。
        try expect(after.contains("好"), "屏蔽不得误伤原生 exact 候选，实际：\(after)")
    },

    // AC-4：多次命中后，该 AI 候选在 AI 组内相对未命中者上浮，但仍不越过原生 exact 首位。
    TestCase(name: "hit_ai_candidate_rises_above_unhit_peer_but_not_exact") {
        let root = makeProviderTestRoot("upfloat")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        // 高置信但从未命中 vs 低置信但命中 5 次：命中者应在 AI 组内排前。
        try expect(repo.upsert(reading: "hao", word: "高置信未命中", confidence: 0.9), "upsert A")
        try expect(repo.upsert(reading: "hao", word: "低置信常选中", confidence: 0.4), "upsert B")
        for _ in 0..<5 {
            try expect(repo.recordHit(reading: "hao", word: "低置信常选中"), "recordHit")
        }

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        let session = makeSession(
            manager: manager, engine: FixedExactEngine(["hao": ["好"]]), banStore: banStore)
        typeText(session, "hao")

        let primaries = session.candidates.map { $0.content.primary }
        try expectEqual(session.candidates.first?.content.primary, "好", "原生 exact 仍占首位")
        guard let hitIndex = primaries.firstIndex(of: "低置信常选中"),
              let coldIndex = primaries.firstIndex(of: "高置信未命中") else {
            try expect(false, "两个 AI 候选都应召回，实际：\(primaries)")
            return
        }
        try expect(hitIndex < coldIndex, "多次命中的 AI 候选应在 AI 组内上浮")
        // 二者仍都排在原生 exact 之后。
        try expect(0 < hitIndex, "命中的 AI 候选不能抢首位")
    },

    // AC-4：键盘选词（空格）也会触发会话上屏回调，供上层记录 AI 命中（不再只覆盖面板点击）。
    TestCase(name: "keyboard_commit_triggers_on_candidate_committed_for_ai") {
        let root = makeProviderTestRoot("kbdcommit")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        try expect(repo.upsert(reading: "hao", word: "键盘可选AI", confidence: 0.8), "upsert")

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        // 引擎零候选：AI 语料是唯一来源，空格直接上屏它。
        let session = makeSession(manager: manager, engine: FixedExactEngine([:]), banStore: banStore)
        var committed: [String] = []
        session.onCandidateCommitted = { committed.append($0.content.primary) }

        typeText(session, "hao")
        _ = session.handle(KeyInput(key: "space"))

        try expect(committed.contains("键盘可选AI"),
                   "键盘空格上屏 AI 候选必须触发 onCandidateCommitted，实际：\(committed)")
    },

    // 设计决策①验证：enabledProviderIDs 不含 ai.corpus 时，Provider 被挡在召回门外。
    TestCase(name: "ai_corpus_provider_is_gated_by_enabledProviderIDs") {        let root = makeProviderTestRoot("gate")
        defer { removeProviderTestRoot(root) }
        let (repo, manager) = try makeAICorpusManager(root: root)
        try expect(repo.upsert(reading: "hao", word: "AI候选", confidence: 0.8), "upsert must succeed")

        let (banStore, banURL) = makeIsolatedBanStore()
        defer { try? FileManager.default.removeItem(at: banURL) }
        // 白名单不含 ai.corpus：Provider 应被 CandidateManager 的 allowedProviders 过滤。
        let session = makeSession(
            manager: manager,
            engine: FixedExactEngine(["hao": ["好"]]),
            banStore: banStore,
            enabledProviderIDs: ["durn.native"]
        )
        typeText(session, "hao")

        let sources = Set(session.allCandidates.map { $0.metadata.source })
        try expect(!sources.contains("ai.corpus"),
                   "enabledProviderIDs 不含 ai.corpus 时不得召回 AI 候选，实际：\(sources)")
        try expect(session.allCandidates.contains { $0.content.primary == "好" },
                   "原生候选不受 Provider 白名单影响")
    }
])
