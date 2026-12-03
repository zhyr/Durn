import Foundation
import DurnCore
import DurnInputService
import DurnStorage

// Task 5：AICorpusOptimizer 单测。
// 约定：mock URLProtocol 截获真实 HTTP（不真联网）+ 隔离临时 SQLite 库；
// 不修改 tests/Unit/main.swift，套件由中央集成统一注册。

// MARK: - 隔离临时库

private func makeOptimizerTestDB(label: String) -> (DurnDatabase, AICorpusRepository, String) {
    let root = NSTemporaryDirectory() + "durn-opt-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    // 测试设置里失败即终止，用 try! 让环境问题显性化。
    let database = try! DurnDatabase(path: root + "/durn.sqlite")
    try! SchemaMigrator.migrate(database)
    return (database, AICorpusRepository(database: database), root)
}

private func cleanupOptimizerTestDB(_ database: DurnDatabase, _ root: String) {
    database.close()
    try? FileManager.default.removeItem(atPath: root)
}

// MARK: - mock HTTP（参考 AIConfigTests 的 AIOptimizationMockProtocol）

private final class OptimizerMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    static var capturedRequests: [URLRequest] = []
    static var capturedBodies: [Data] = []
    static var cannedResponse: (Data, Int)?
    /// 累计请求数：不随 reset 清零，用于跨多次调用断言「重试是否真的又发了请求」。
    static var totalRequests = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession 执行后会把 request.httpBody 置空（改用内部流），
        // 因此这里同时捕获 httpBody / httpBodyStream，保证断言能读到真实请求体。
        let capturedBody = Self.captureBody(request)
        OptimizerMockURLProtocol.lock.lock()
        OptimizerMockURLProtocol.capturedRequests.append(request)
        OptimizerMockURLProtocol.capturedBodies.append(capturedBody)
        OptimizerMockURLProtocol.totalRequests += 1
        let canned = OptimizerMockURLProtocol.cannedResponse
        OptimizerMockURLProtocol.lock.unlock()
        guard let client = self.client, let url = request.url else { return }
        let (body, code) = canned ?? (Data(), 200)
        if let http = HTTPURLResponse(url: url, statusCode: code,
                                      httpVersion: "HTTP/1.1",
                                      headerFields: ["Content-Type": "application/json"]) {
            client.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        }
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// 从请求里取出 body：优先 httpBody，回退 httpBodyStream
    /// （URLSession 启动任务后常会把 httpBody 置空）。
    private static func captureBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let n = stream.read(buffer, maxLength: 4096)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    static func reset(_ response: (Data, Int)?) {
        lock.lock()
        capturedRequests.removeAll()
        capturedBodies.removeAll()
        cannedResponse = response
        lock.unlock()
    }

    static func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests
    }

    static func snapshotBodies() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return capturedBodies
    }

    static func resetTotalRequests() {
        lock.lock()
        totalRequests = 0
        lock.unlock()
    }

    static func totalRequestCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return totalRequests
    }
}

private func mockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OptimizerMockURLProtocol.self]
    return URLSession(configuration: config)
}

/// 用 openAI 风格自定义端点：chatURL 有效、resolveChatModel 不发额外请求，
/// 便于断言「每个 reading 恰好一次 chat 请求」。
private func testConfig(apiKey: String = "") -> DurnAIConfiguration {
    DurnAIConfiguration(vendor: "custom",
                        apiBase: "http://127.0.0.1:8000/v1",
                        model: "test-model",
                        apiKey: apiKey)
}

private final class OptimizerResultBox<T> {
    var value: T?
}

/// 同步桥接 async 结果（测试运行器是同步的），不真联网。
private func runOptimize(
    _ optimizer: AICorpusOptimizer,
    composition: String,
    model: ContinuousInputModel
) -> Result<AICorpusOptimizeOutcome, AICorpusOptimizerError> {
    let box = OptimizerResultBox<Result<AICorpusOptimizeOutcome, AICorpusOptimizerError>>()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            let outcome = try await optimizer.optimize(
                currentComposition: composition, recentFailuresFrom: model)
            box.value = .success(outcome)
        } catch let error as AICorpusOptimizerError {
            box.value = .failure(error)
        } catch {
            box.value = .failure(.allFailed([
                AICorpusFailedReading(reading: "", reason: error.localizedDescription)
            ]))
        }
        semaphore.signal()
    }
    semaphore.wait()
    return box.value ?? .failure(.allFailed([]))
}

private func requestBodies() -> [String] {
    OptimizerMockURLProtocol.snapshotBodies().compactMap {
        String(data: $0, encoding: .utf8)
    }
}

let aiCorpusOptimizerSuite = TestSuite(name: "AICorpusOptimizer", cases: [

    // TR-5.1：给定当前组合串，优化后 ai_corpus 出现对应记录。
    TestCase(name: "current_composition_generates_and_persists_candidates") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr51")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data(
            #"{"choices":[{"message":{"content":"能管系统\n能关系统"}}]}"#.utf8), 200))

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() })
        let outcome = try unwrap(runOptimize(optimizer, composition: "nengguanxitong",
                                             model: ContinuousInputModel()))

        try expectEqual(outcome.generated, 2, "应落盘两个候选")
        try expectEqual(outcome.requestedReadings, 1, "只应请求一次")
        try expectEqual(outcome.failedReadings.count, 0)
        try expectEqual(repo.count(), 2)

        let words = repo.entries(forReading: "nengguanxitong").map(\.word).sorted()
        try expectEqual(words, ["能关系统", "能管系统"])

        // AC-6：last_prompt 只存 reading；endpoint_host 只存 host。
        let entry = try requireFirst(repo.entries(forReading: "nengguanxitong"))
        try expectEqual(entry.lastPrompt, "nengguanxitong")
        try expectEqual(entry.endpointHost, "127.0.0.1")
        try expectEqual(entry.source, "ai.corpus")

        // 请求体必须含 reading、不含 AI 返词（返词在响应里，不是发送内容）。
        let bodies = requestBodies()
        try expectEqual(bodies.count, 1)
        try expect(bodies.first?.contains("nengguanxitong") == true, "请求体必须含 reading")
        try expect(bodies.first?.contains("能管系统") != true, "请求体不能发送返词")
    },

    // TR-5.2：无当前组合串时，仅批处理失败记录不报错且落盘；
    // 同时验证时间窗外 / reinputCount=0 的记录被过滤。
    TestCase(name: "no_current_composition_processes_only_failure_records") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr52")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data(
            #"{"choices":[{"message":{"content":"优化词"}}]}"#.utf8), 200))

        let now = Date()
        let refNow = now.timeIntervalSinceReferenceDate
        var model = ContinuousInputModel()
        // 入选：editedBeforeCommit 的片段。
        model.segments.append(CommittedSegment(
            word: "测试", reading: "ceshi", timestamp: refNow,
            characterCount: 2, editedBeforeCommit: true, gapMs: nil))
        // 入选：reinputCount > 0 的粘接词。
        model.bonds["nengguanxitong|能管系统"] = BondRecord(
            word: "能管系统", reading: "nengguanxitong", lastUpdated: refNow,
            reinputCount: 2)
        // 不入选：时间窗外（100 天前）。
        model.bonds["jiu|旧"] = BondRecord(
            word: "旧", reading: "jiu", lastUpdated: refNow - 100 * 86_400,
            reinputCount: 5)
        // 不入选：reinputCount == 0。
        model.bonds["ling|零"] = BondRecord(
            word: "零", reading: "ling", lastUpdated: refNow, reinputCount: 0)
        // 不入选：未编辑的片段。
        model.segments.append(CommittedSegment(
            word: "正常", reading: "zhengchang", timestamp: refNow,
            characterCount: 2, editedBeforeCommit: false, gapMs: nil))

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() })
        let outcome = try unwrap(runOptimize(optimizer, composition: "", model: model))

        // ceshi、nengguanxitong 两条入选；mock 每条返回 1 词 → generated == 2。
        try expectEqual(outcome.requestedReadings, 2, "应只处理两条失败记录")
        try expectEqual(outcome.generated, 2)
        try expectEqual(outcome.failedReadings.count, 0)
        try expectEqual(repo.count(), 2)
        try expectEqual(repo.entries(forReading: "ceshi").count, 1)
        try expectEqual(repo.entries(forReading: "nengguanxitong").count, 1)

        // 被过滤的 reading 绝不能出现在任何请求体里。
        let joined = requestBodies().joined()
        try expect(!joined.contains("jiu"), "时间窗外记录不应请求")
        try expect(!joined.contains("ling"), "reinputCount=0 记录不应请求")
        try expect(!joined.contains("zhengchang"), "未编辑片段不应请求")
    },

    // TR-5.3：AI 返回 HTTP 错误 → completion 收到 failed、不写脏数据。
    TestCase(name: "ai_http_error_throws_and_writes_nothing") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr53-http")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data(
            #"{"error":{"message":"server exploded"}}"#.utf8), 500))

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() })
        let result = runOptimize(optimizer, composition: "nengguanxitong",
                                 model: ContinuousInputModel())
        guard case .failure = result else {
            throw AssertionFailure(message: "HTTP 500 必须返回失败，实际 \(result)",
                                   file: #file, line: #line)
        }
        try expectEqual(repo.count(), 0, "失败时不能写脏数据")
    },

    // TR-5.3 补充：200 但空答案（思考型模型只回 reasoning 等）→ failed、不写脏数据。
    TestCase(name: "ai_empty_answer_throws_and_writes_nothing") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr53-empty")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data("{}".utf8), 200))

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() })
        let result = runOptimize(optimizer, composition: "nengguanxitong",
                                 model: ContinuousInputModel())
        guard case .failure = result else {
            throw AssertionFailure(message: "空答案必须返回失败，实际 \(result)",
                                   file: #file, line: #line)
        }
        try expectEqual(repo.count(), 0, "空答案不能写脏数据")
    },

    // 未配置端点 → .unavailable，不发起请求。
    TestCase(name: "missing_endpoint_returns_unavailable_without_request") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr53-noep")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset(nil)
        let config = DurnAIConfiguration(vendor: "", apiBase: "")

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { config })
        let result = runOptimize(optimizer, composition: "nengguanxitong",
                                 model: ContinuousInputModel())
        guard case .failure(.unavailable) = result else {
            throw AssertionFailure(message: "未配置端点必须 .unavailable，实际 \(result)",
                                   file: #file, line: #line)
        }
        try expectEqual(OptimizerMockURLProtocol.snapshot().count, 0, "不能发起请求")
        try expectEqual(repo.count(), 0)
    },

    // TR-5.4：同一 reading 短时间重复 → 只请求一次（幂等键）。
    TestCase(name: "same_reading_within_window_requests_only_once") {
        let (db, repo, root) = makeOptimizerTestDB(label: "tr54")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data(
            #"{"choices":[{"message":{"content":"能管系统"}}]}"#.utf8), 200))

        // 复用同一个 optimizer 实例：幂等状态是实例级的。
        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() },
            idempotencyWindow: 60)

        let first = try unwrap(runOptimize(optimizer, composition: "nengguanxitong",
                                           model: ContinuousInputModel()))
        try expectEqual(first.generated, 1)
        try expectEqual(first.requestedReadings, 1)

        let second = try unwrap(runOptimize(optimizer, composition: "nengguanxitong",
                                            model: ContinuousInputModel()))
        try expectEqual(second.requestedReadings, 0, "窗口内重复不应再请求")
        try expectEqual(second.generated, 0, "重复触发不应重复落盘")

        try expectEqual(OptimizerMockURLProtocol.snapshot().count, 1,
                        "同一 reading 只应发起一次 HTTP 请求")
    },

    // 解析：切分 / 去重 / 限量 / 置信度 / 限长。
    TestCase(name: "parse_candidates_splits_dedups_caps_and_reads_confidence") {
        let r = AICorpusOptimizer.parseCandidates(
            "词A|0.8\n词B,词C、词A\n  \n词D|bad", maxCount: 3, maxWordLength: 4)
        try expectEqual(r.count, 3, "去重后限 3 条")
        try expectEqual(r[0].word, "词A"); try expectEqual(r[0].confidence, 0.8)
        try expectEqual(r[1].word, "词B"); try expectEqual(r[1].confidence, 0)
        try expectEqual(r[2].word, "词C")
        // 超长词被丢弃。
        let long = AICorpusOptimizer.parseCandidates(
            String(repeating: "字", count: 40), maxCount: 10, maxWordLength: 4)
        try expectEqual(long.count, 0, "超过 maxWordLength 的词应丢弃")
    },

    // 隐私（AC-6 / NFR-2）：API Key 不入请求体、不入落盘 last_prompt。
    TestCase(name: "api_key_never_leaks_into_request_or_storage") {
        let (db, repo, root) = makeOptimizerTestDB(label: "privacy")
        defer { cleanupOptimizerTestDB(db, root) }
        OptimizerMockURLProtocol.reset((Data(
            #"{"choices":[{"message":{"content":"能管系统"}}]}"#.utf8), 200))
        let secret = "SUPER_SECRET_AI_KEY_123"

        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(),
            configuration: { testConfig(apiKey: secret) })
        _ = try unwrap(runOptimize(optimizer, composition: "nengguanxitong",
                                   model: ContinuousInputModel()))

        let joined = requestBodies().joined()
        try expect(!joined.contains(secret), "请求体绝不能明文携带 apiKey")
        let entry = try requireFirst(repo.entries(forReading: "nengguanxitong"))
        try expect(entry.lastPrompt != secret, "last_prompt 不能存 apiKey")
        try expectEqual(entry.lastPrompt, "nengguanxitong", "last_prompt 只存 reading")
        try expect(!(entry.endpointHost ?? "").contains(secret), "endpoint_host 不能含 key")
    },

    // AC-1：状态机终态映射（idle→loading→ready/failed），纯函数可单测。
    TestCase(name: "ui_state_maps_optimizer_result_to_ready_or_failed") {
        let ok = AICorpusOptimizeUIState.after(.success(
            AICorpusOptimizeOutcome(generated: 3, requestedReadings: 1, failedReadings: [])))
        try expectEqual(ok, .ready("已生成 3 条候选"))

        let unavailable = AICorpusOptimizeUIState.after(.failure(.unavailable("先配置 AI 服务")))
        try expectEqual(unavailable, .failed("先配置 AI 服务"))

        let allFailed = AICorpusOptimizeUIState.after(.failure(.allFailed([
            AICorpusFailedReading(reading: "nengguanxitong", reason: "模型无返回")
        ])))
        try expectEqual(allFailed, .failed("模型无返回"))

        // generated=0（幂等窗口内全部跳过）不应误导为「已生成 0 条」。
        let skipped = AICorpusOptimizeUIState.after(.success(
            AICorpusOptimizeOutcome(generated: 0, requestedReadings: 0, failedReadings: [])))
        try expectEqual(skipped, .ready("没有新增候选（60 秒内已优化过，稍后再试）"))
    },

    // 幂等修复：失败后应解除标记，窗口内重试要真正再发请求，而不是静默跳过返回 0 条。
    TestCase(name: "failed_reading_is_retryable_within_idempotency_window") {
        let (db, repo, root) = makeOptimizerTestDB(label: "retry")
        defer { cleanupOptimizerTestDB(db, root) }
        let optimizer = AICorpusOptimizer(
            repository: repo, session: mockSession(), configuration: { testConfig() })
        let model = ContinuousInputModel()
        OptimizerMockURLProtocol.resetTotalRequests()

        // 第一次：HTTP 500 → 全部失败。
        OptimizerMockURLProtocol.reset((Data("boom".utf8), 500))
        let first = runOptimize(optimizer, composition: "nengguanxitong", model: model)
        if case .success = first { try expect(false, "首次 HTTP 500 必须失败") }
        try expectEqual(OptimizerMockURLProtocol.totalRequestCount(), 1,
                        "首次应真实发出一次请求")

        // 第二次（仍在 60s 窗口内）：失败已解除标记，应再次发请求并成功落盘。
        OptimizerMockURLProtocol.reset((Data(
            #"{"choices":[{"message":{"content":"能管系统"}}]}"#.utf8), 200))
        let second = runOptimize(optimizer, composition: "nengguanxitong", model: model)
        switch second {
        case .success(let outcome):
            try expectEqual(outcome.generated, 1, "重试应成功落盘")
        case .failure:
            try expect(false, "失败后窗口内重试不能被幂等静默跳过")
        }
        try expectEqual(OptimizerMockURLProtocol.totalRequestCount(), 2,
                        "重试必须真实再发一次请求（累计 2 次）")
    }
])

// MARK: - 小工具

private func requireFirst<T>(_ array: [T], file: String = #file, line: Int = #line) throws -> T {
    guard let first = array.first else {
        throw AssertionFailure(message: "期望数组非空", file: file, line: line)
    }
    return first
}

private func unwrap<T>(
    _ result: Result<T, AICorpusOptimizerError>,
    file: String = #file, line: Int = #line
) throws -> T {
    switch result {
    case .success(let value): return value
    case .failure(let error):
        throw AssertionFailure(message: "期望优化成功，实际失败：\(error)",
                               file: file, line: line)
    }
}
