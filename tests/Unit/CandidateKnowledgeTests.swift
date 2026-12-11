import Foundation
import DurnCore
import DurnInputService
import DurnProtocol
import DurnStorage

private func makeKnowledgeTestDB(_ label: String) -> (DurnDatabase, CandidateKnowledgeRepository, String) {
    let root = NSTemporaryDirectory() + "/durn-knowledge-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    let database = try! DurnDatabase(path: root + "/durn.sqlite")
    try! SchemaMigrator.migrate(database)
    return (database, CandidateKnowledgeRepository(database: database), root)
}

private func cleanupKnowledgeTestDB(_ database: DurnDatabase, _ root: String) {
    database.close()
    try? FileManager.default.removeItem(atPath: root)
}

private func knowledgeCandidate(
    _ text: String,
    reading: String,
    confidence: Double = 0.8,
    provenance: CandidateKnowledgeProvenance = .inferred,
    contexts: [String] = ["今天"]
) -> CandidateKnowledgeCandidate {
    CandidateKnowledgeCandidate(
        candidateText: text, candidateType: .word, reading: reading,
        sourceContext: contexts, language: "zh-CN",
        confidence: confidence, provenance: provenance)
}

private func knowledgeBatch() -> CandidateKnowledgeBatch {
    CandidateKnowledgeBatch(
        observations: [
            CandidateKnowledgeObservation(
                word: "今天", reading: "jintian", occurrences: 3, contexts: []),
            CandidateKnowledgeObservation(
                word: "天气", reading: "tianqi", occurrences: 2, contexts: ["今天"])
        ],
        analyzedCounts: ["今天": 3, "天气": 2],
        newOccurrences: 5)
}

private final class KnowledgeLookupStub: CandidateKnowledgeLookup {
    var values: [CandidateKnowledgeStoredEntry] = []
    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry] {
        values.filter { $0.candidate.reading.hasPrefix(prefix) }.prefix(limit).map { $0 }
    }
}

// MARK: - 隔离 HTTP

private final class KnowledgeMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    static var response: (Data, Int)?
    static var bodies: [Data] = []
    static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.captureBody(request)
        Self.lock.lock()
        Self.bodies.append(body)
        Self.requestCount += 1
        let canned = Self.response
        Self.lock.unlock()
        guard let client, let url = request.url else { return }
        let (data, code) = canned ?? (Data(), 200)
        if let response = HTTPURLResponse(
            url: url, statusCode: code, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]) {
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func captureBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4096)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    static func reset(_ value: (Data, Int)?) {
        lock.lock()
        response = value
        bodies = []
        requestCount = 0
        lock.unlock()
    }

    static func allBodies() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    static func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCount
    }
}

private func knowledgeMockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [KnowledgeMockURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func knowledgeAIConfig() -> DurnAIConfiguration {
    DurnAIConfiguration(
        vendor: "custom", apiBase: "http://127.0.0.1:8000/v1", model: "test-model")
}

private func knowledgeChatResponse(_ candidates: [[String: Any]]) -> Data {
    let answerData = try! JSONSerialization.data(withJSONObject: ["candidates": candidates])
    let answer = String(data: answerData, encoding: .utf8) ?? "{}"
    return try! JSONSerialization.data(withJSONObject: [
        "choices": [["message": ["content": answer]]]
    ])
}

private final class KnowledgeResultBox<T> {
    var value: T?
}

private func runKnowledgeProduction(
    _ producer: CandidateKnowledgeProducer,
    model: ContextPredictionModel,
    trigger: CandidateKnowledgeTrigger = .manual,
    now: Date = Date()
) -> Result<CandidateKnowledgeProduceOutcome, CandidateKnowledgeProducerError> {
    let box = KnowledgeResultBox<Result<CandidateKnowledgeProduceOutcome, CandidateKnowledgeProducerError>>()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            box.value = .success(try await producer.produce(
                model: model, trigger: trigger, now: now))
        } catch let error as CandidateKnowledgeProducerError {
            box.value = .failure(error)
        } catch {
            box.value = .failure(.failed(error.localizedDescription))
        }
        semaphore.signal()
    }
    semaphore.wait()
    return box.value ?? .failure(.failed("测试未收到结果"))
}

private func productionModel() -> ContextPredictionModel {
    var model = ContextPredictionModel()
    for _ in 0..<3 {
        model.recordCommit(word: "今天", reading: "jintian", previousWords: [])
        model.recordCommit(word: "天气", reading: "tianqi", previousWords: ["今天"])
    }
    return model
}

let candidateKnowledgeSuite = TestSuite(name: "CandidateKnowledge", cases: [
    TestCase(name: "structured_response_parses_and_invalid_json_fails") {
        let json = """
        {"candidates":[{"candidate_text":"明天","candidate_type":"word","reading":"mingtian","source_context":["今天"],"context_keywords":["天气"],"related_terms":[],"transition_terms":["下午"],"language":"zh-CN","domain":"日常","confidence":0.7,"provenance":"inferred"}]}
        """
        let parsed = try CandidateKnowledgeResponseParser.parse(json)
        try expectEqual(parsed.count, 1)
        try expectEqual(parsed.first?.candidateText, "明天")
        try expectEqual(parsed.first?.sourceContext, ["今天"])
        try expectEqual(parsed.first?.transitionTerms, ["下午"])

        do {
            _ = try CandidateKnowledgeResponseParser.parse("不是 JSON")
            try expect(false, "非 JSON 必须失败")
        } catch {
            try expect(true, "非 JSON 已拒绝")
        }
    },

    TestCase(name: "governance_enforces_evidence_provenance_caps_and_deduplication") {
        let batch = knowledgeBatch()
        let candidates = [
            knowledgeCandidate("今天", reading: "jintian", confidence: 0.95, provenance: .inferred),
            knowledgeCandidate("明天", reading: "mingtian", confidence: 0.9, provenance: .observed),
            knowledgeCandidate("无来源", reading: "wulaiyuan", contexts: []),
            knowledgeCandidate("明天", reading: "mingtian", provenance: .observed),
            knowledgeCandidate("银行卡密码", reading: "yinxingkiamima")
        ]
        let result = CandidateKnowledgeGovernance.review(candidates, batch: batch, existingKeys: [])
        try expectEqual(result.accepted.count, 2)
        try expectEqual(result.rejected, 3)
        try expectEqual(result.accepted[0].provenance, .observed, "精确观测词才能是 observed")
        try expectEqual(result.accepted[0].confidence, 0.85)
        try expectEqual(result.accepted[1].provenance, .inferred, "模型自报 observed 不可信")
        try expectEqual(result.accepted[1].confidence, 0.45, "推断候选初始置信度必须封顶")
    },

    TestCase(name: "incremental_sampling_uses_count_watermarks_and_filters_sensitive_terms") {
        var model = ContextPredictionModel()
        for _ in 0..<3 {
            model.recordCommit(word: "今天", reading: "jintian", previousWords: [])
        }
        for _ in 0..<2 {
            model.recordCommit(word: "天气", reading: "tianqi", previousWords: ["今天"])
        }
        model.recordCommit(word: "银行卡密码", reading: "yinxingkiamima", previousWords: [])
        let state = CandidateKnowledgeState(analyzedCounts: ["今天": 2])
        let batch = CandidateKnowledgeBatchBuilder.makeBatch(
            model: model, state: state, trigger: .manual)
        try expectEqual(batch.observations.count, 2, "今天只取新增一次，天气取两次；敏感词被过滤")
        try expectEqual(batch.observations.first(where: { $0.word == "今天" })?.occurrences, 1)
        try expectEqual(batch.observations.first(where: { $0.word == "天气" })?.occurrences, 2)
        try expect(batch.analyzedCounts["银行卡密码"] == nil, "敏感词不得推进上传水位")
        let payload = CandidateKnowledgeResponseParser.requestPayload(batch)
        try expect(!payload.contains("银行卡"), "请求不能包含敏感片段")
        try expect(!payload.contains("lastUsed"), "请求不能包含原始时间戳")

        let idle = CandidateKnowledgeBatchBuilder.makeBatch(
            model: model, state: state, trigger: .idle)
        try expect(idle.observations.isEmpty, "新增次数不足空闲阈值时不发起请求")
        try expectEqual(idle.newOccurrences, 3)
    },

    TestCase(name: "repository_publishes_full_snapshots_and_rolls_back") {
        let (database, repository, root) = makeKnowledgeTestDB("versions")
        defer { cleanupKnowledgeTestDB(database, root) }
        let first = try repository.publish(
            newCandidates: [knowledgeCandidate("天气", reading: "tianqi")],
            state: CandidateKnowledgeState(), trigger: .manual)
        let encoded = try JSONEncoder().encode(knowledgeCandidate("天气", reading: "tianqi"))
        _ = try JSONDecoder().decode(CandidateKnowledgeCandidate.self, from: encoded)
        try expect(repository.recordHit(reading: "tianqi", text: "天气"), "命中计数应写入当前版本")
        let second = try repository.publish(
            newCandidates: [knowledgeCandidate("天空", reading: "tiankong")],
            state: CandidateKnowledgeState(), trigger: .idle)
        try expectEqual(repository.currentVersionID(), second.id)
        let rawCount = try database.statement("SELECT COUNT(*) FROM candidate_knowledge_items WHERE version_id = '\(second.id)';")
        try expect(rawCount.step(), "应能读取版本条目数")
        try expectEqual(rawCount.int(0), 2, "发布时应写入两个原始条目")
        try expectEqual(repository.currentEntries().count, 2)
        try expectEqual(repository.currentEntries().first(where: {
            $0.candidate.candidateText == "天气"
        })?.hitCount, 1, "增量发布必须保留已有采纳计数")
        try expectEqual(repository.entries(forReadingPrefix: "tian").count, 2)

        let rolledBack = try repository.rollback()
        try expectEqual(rolledBack.id, first.id)
        try expectEqual(repository.currentEntries().map { $0.candidate.candidateText }, ["天气"])
        do {
            _ = try repository.rollback()
            try expect(false, "没有更早版本时必须失败")
        } catch CandidateKnowledgeRepositoryError.noPreviousVersion {
            try expect(true, "已如实报告无上一版")
        }
    },

    TestCase(name: "knowledge_provider_prefix_recall_stays_extended") {
        let lookup = KnowledgeLookupStub()
        lookup.values = [CandidateKnowledgeStoredEntry(
            candidate: knowledgeCandidate("明天", reading: "mingtian", confidence: 0.45),
            createdAt: Date().timeIntervalSinceReferenceDate, versionID: "v1")]
        let provider = CandidateKnowledgeProvider(lookup: lookup)
        let candidates = provider.match(MatchRequest(sessionID: "test", input: "ming"))
        try expectEqual(candidates.count, 1)
        try expectEqual(candidates.first?.metadata.source, "durn.knowledge")
        try expect(candidates.first?.metadata.tags.contains("knowledge-inferred") == true, "推断候选必须带来源标签")
        if let candidate = candidates.first {
            try expectEqual(CandidatePolicy.tier(for: candidate, input: "mingtian"), .extended)
        }
    },

    TestCase(name: "knowledge_context_scoring_preference_updates_live_provider") {
        let lookup = KnowledgeLookupStub()
        lookup.values = [CandidateKnowledgeStoredEntry(
            candidate: knowledgeCandidate("明天", reading: "mingtian", confidence: 0.45),
            createdAt: Date().timeIntervalSinceReferenceDate, versionID: "v1")]
        let provider = CandidateKnowledgeProvider(lookup: lookup)
        let request = MatchRequest(
            sessionID: "test", input: "ming", contextWords: ["今天"])
        let unscored = provider.match(request).first
        try expectEqual(unscored?.match.score, 0.45)
        try expect(unscored?.metadata.tags.contains("knowledge-context") == false,
                   "默认关闭时不得附加上下文标签")

        provider.setContextScoringEnabled(true, entries: lookup.values)
        let scored = provider.match(request).first
        try expect((scored?.match.score ?? 0) > 0.45, "开启偏好后同一知识必须实际上下文加分")
        try expect(scored?.metadata.tags.contains("knowledge-context") == true,
                   "实际加分后应附加上下文标签")

        provider.setContextScoringEnabled(false, entries: lookup.values)
        let disabled = provider.match(request).first
        try expectEqual(disabled?.match.score, 0.45, "关闭偏好后必须恢复原分数")
        try expect(disabled?.metadata.tags.contains("knowledge-context") == false,
                   "关闭后应移除上下文标签")
    },

    TestCase(name: "production_pipeline_publishes_governed_candidates_and_advances_watermarks") {
        let (database, repository, root) = makeKnowledgeTestDB("pipeline")
        defer { cleanupKnowledgeTestDB(database, root) }
        KnowledgeMockURLProtocol.reset((knowledgeChatResponse([[
            "candidate_text": "明天", "candidate_type": "word", "reading": "mingtian",
            "source_context": ["今天"], "context_keywords": ["天气"],
            "related_terms": [], "transition_terms": [], "language": "zh-CN",
            "domain": "日常", "confidence": 0.95, "provenance": "observed"
        ]]), 200))
        let producer = CandidateKnowledgeProducer(
            repository: repository, session: knowledgeMockSession(),
            configuration: { knowledgeAIConfig() }, enabled: { true })
        let model = productionModel()
        let result = runKnowledgeProduction(producer, model: model)
        guard case .success(let outcome) = result else {
            throw AssertionFailure(message: "生产应成功，实际 \(result)", file: #file, line: #line)
        }
        try expectEqual(outcome.generated, 1)
        try expectEqual(KnowledgeMockURLProtocol.count(), 1)
        let entry = repository.currentEntries().first
        try expectEqual(entry?.candidate.candidateText, "明天")
        try expectEqual(entry?.candidate.provenance, .inferred)
        try expectEqual(entry?.candidate.confidence, 0.45)
        try expectEqual(repository.loadState().analyzedCounts["今天"], 3)
        let request = KnowledgeMockURLProtocol.allBodies().compactMap {
            String(data: $0, encoding: .utf8)
        }.joined()
        try expect(request.contains("今天"), "请求必须包含脱敏后的统计词")
        try expect(!request.contains("lastUsed"), "请求不能包含本地时间戳")

        let second = runKnowledgeProduction(producer, model: model)
        guard case .success(let noData) = second else {
            throw AssertionFailure(message: "第二次应返回无新增，实际 \(second)", file: #file, line: #line)
        }
        try expect(noData.noNewData, "相同水位重复执行应返回无新增")
        try expectEqual(KnowledgeMockURLProtocol.count(), 1, "无增量不得重复请求 LLM")
    },

    TestCase(name: "failed_request_preserves_watermarks_and_manual_retry_recovers") {
        let (database, repository, root) = makeKnowledgeTestDB("retry")
        defer { cleanupKnowledgeTestDB(database, root) }
        KnowledgeMockURLProtocol.reset((Data("server error".utf8), 500))
        let producer = CandidateKnowledgeProducer(
            repository: repository, session: knowledgeMockSession(),
            configuration: { knowledgeAIConfig() }, enabled: { true })
        let model = productionModel()
        let now = Date()
        let failed = runKnowledgeProduction(producer, model: model, trigger: .idle, now: now)
        guard case .failure = failed else {
            throw AssertionFailure(message: "HTTP 500 必须失败", file: #file, line: #line)
        }
        try expect(repository.versions().isEmpty, "失败不得发布版本")
        try expectEqual(repository.loadState().analyzedCounts.count, 0, "失败不得推进水位")
        try expectEqual(repository.loadState().failureCount, 1)
        try expect((repository.loadState().nextRetryAt ?? 0) > now.timeIntervalSinceReferenceDate, "失败应设置退避时间")

        let deferred = runKnowledgeProduction(producer, model: model, trigger: .idle, now: now)
        guard case .success(let idle) = deferred else {
            throw AssertionFailure(message: "退避期空闲触发应直接返回", file: #file, line: #line)
        }
        try expect(idle.noNewData, "退避期空闲触发不应发起请求")
        try expectEqual(KnowledgeMockURLProtocol.count(), 1, "退避期不得重复请求")

        KnowledgeMockURLProtocol.reset((knowledgeChatResponse([[
            "candidate_text": "明天", "candidate_type": "word", "reading": "mingtian",
            "source_context": ["今天"], "language": "zh-CN",
            "confidence": 0.7, "provenance": "inferred"
        ]]), 200))
        // reset 会清空计数；此处只验证手动重试能够真正成功并清零失败状态。
        let recovered = runKnowledgeProduction(producer, model: model, trigger: .manual, now: now)
        guard case .success(let outcome) = recovered else {
            throw AssertionFailure(message: "手动重试应成功，实际 \(recovered)", file: #file, line: #line)
        }
        try expectEqual(outcome.generated, 1)
        try expectEqual(repository.loadState().failureCount, 0)
        try expectEqual(repository.loadState().analyzedCounts["天气"], 3)
    },

    TestCase(name: "published_prefix_lookup_p95_under_30ms_with_2000_entries") {
        let (database, repository, root) = makeKnowledgeTestDB("performance")
        defer { cleanupKnowledgeTestDB(database, root) }
        func letters(_ value: Int) -> String {
            var remaining = value
            var text = ""
            for _ in 0..<4 {
                text.append(Character(UnicodeScalar(97 + remaining % 26)!))
                remaining /= 26
            }
            return text
        }
        var candidates: [CandidateKnowledgeCandidate] = []
        for index in 0..<2_000 {
            guard let scalar = UnicodeScalar(0x4E00 + index) else { continue }
            candidates.append(knowledgeCandidate(
                "词" + String(Character(scalar)), reading: "ce" + letters(index)))
        }
        _ = try repository.publish(
            newCandidates: candidates, state: CandidateKnowledgeState(), trigger: .manual)
        var samples: [Double] = []
        for _ in 0..<30 {
            let started = CFAbsoluteTimeGetCurrent()
            let entries = repository.entries(forReadingPrefix: "ce", limit: 8)
            samples.append((CFAbsoluteTimeGetCurrent() - started) * 1_000)
            try expectEqual(entries.count, 8, "索引召回应返回限制条数")
        }
        samples.sort()
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        try expect(p95 < 30, "2000 条知识快照前缀查询 P95 应 ≤ 30ms，实际 \(String(format: "%.2f", p95))ms")
    },

    TestCase(name: "disabled_pipeline_never_requests_network") {
        let (database, repository, root) = makeKnowledgeTestDB("disabled")
        defer { cleanupKnowledgeTestDB(database, root) }
        KnowledgeMockURLProtocol.reset(nil)
        let producer = CandidateKnowledgeProducer(
            repository: repository, session: knowledgeMockSession(),
            configuration: { knowledgeAIConfig() }, enabled: { false })
        let result = runKnowledgeProduction(producer, model: productionModel())
        guard case .failure(.disabled) = result else {
            throw AssertionFailure(message: "未授权必须返回 disabled", file: #file, line: #line)
        }
        try expectEqual(KnowledgeMockURLProtocol.count(), 0)
        try expect(repository.currentEntries().isEmpty, "未授权不得产生候选")
    }
])
