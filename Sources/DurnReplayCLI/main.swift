import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnRuntime
import DurnSession
import DurnStorage

/// durn-replay：仿真输入日志重放 + 性能基准。
/// 用法：
///   durn-replay [--cases <dir>] [--filter <substr>] [--json <path>]
///   durn-replay --bench <iterations> [--json <path>]
///   durn-replay --context-eval [--continuous <path> | --timeline <path>] [--knowledge-db <path>] [--limit <n>] [--json <path>]
///   durn-replay --lifecycle-cases <dir> [--filter <substr>] [--json <path>]（需 CFFIXED_USER_HOME 隔离）

if CommandLine.arguments.contains("--lifecycle-cases") {
    exit(runLifecycleReplay(arguments: CommandLine.arguments))
}

// 语音 / 键盘交接回放：真实 DurnInputController 键路由 + 真实文本宿主模型。
// 与 lifecycle 一样必须 CFFIXED_USER_HOME 隔离，避免写入开发机学习数据。
if CommandLine.arguments.contains("--voice-handoff") {
    exit(runVoiceHandoffReplay(arguments: CommandLine.arguments))
}

// 中英混输后处理评测：同一份合成语料上对比 v0.1.41 口径与当前口径。
if CommandLine.arguments.contains("--asr-mixed-eval") {
    exit(runMixedLanguageEval(arguments: CommandLine.arguments))
}

// 固定语料评测（轨道 A）：真实控制器逐段输入 + 冷/暖合并报告。
if CommandLine.arguments.contains("--corpus-eval") {
    exit(runCorpusEval(arguments: CommandLine.arguments))
}
if CommandLine.arguments.contains("--corpus-report") {
    exit(runCorpusReport(arguments: CommandLine.arguments))
}
// 留出集报告：独立语料、独立运行目录，不参与任何调参。
if CommandLine.arguments.contains("--corpus-holdout-report") {
    exit(runCorpusHoldoutReport(arguments: CommandLine.arguments))
}

struct ContextTimelineExport: Decodable {
    struct Commit: Decodable {
        var word: String
        var reading: String
        var timestamp: Double
    }
    var schemaVersion: String
    var source: String
    var hasTemporalOrder: Bool
    var commits: [Commit]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case source
        case hasTemporalOrder = "has_temporal_order"
        case commits
    }
}

struct EventResult: Codable {
    var caseID: String
    var eventID: String
    var sequence: Int
    var key: String
    var handled: Bool
    var composition: String
    var candidates: [String]
    var committedText: String?
    var durationMs: Double
    var failures: [String]
}

struct CaseResult: Codable {
    var caseID: String
    var description: String
    var passed: Bool
    var events: [EventResult]
    var failures: [String]
}

struct ReplayReport: Codable {
    var cases: [CaseResult]
    var totalCases: Int
    var passedCases: Int
    var totalEvents: Int
    var failedEvents: Int
    var p50Ms: Double
    var p90Ms: Double
    var p95Ms: Double
    var p99Ms: Double
    var maxMs: Double
}

struct BenchScenario: Codable {
    var name: String
    var iterations: Int
    var p50Ms: Double
    var p90Ms: Double
    var p95Ms: Double
    var p99Ms: Double
    var maxMs: Double
    var averageMs: Double
}

struct BenchReport: Codable {
    var scenarios: [BenchScenario]
    var generatedAt: String
}

/// 资源占用报告：回答「96 万词库是否意味着高内存」。
/// 内存用 task_info 的 phys_footprint（与活动监视器「内存」同口径）与 resident_size，
/// 分阶段采样，并记录连续输入前后的增量，验证词库按需加载且无随输入增长的趋势。
struct ResourceStage: Codable {
    var name: String
    var footprintMB: Double
    var rssMB: Double
}

struct LatencyStats: Codable {
    var samples: Int
    var p50Ms: Double
    var p90Ms: Double
    var p95Ms: Double
    var p99Ms: Double
    var maxMs: Double
    var averageMs: Double
}

struct ResourceReport: Codable {
    var generatedAt: String
    var engine: String
    var dictionaryFileBytes: Int64
    var stages: [ResourceStage]
    var typingMemoryGrowthMB: Double
    var perKey: LatencyStats
    var commit: LatencyStats
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("[durn-replay] " + message + "\n").data(using: .utf8) ?? Data())
    exit(2)
}

func argumentValue(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else {
        return nil
    }
    return CommandLine.arguments[index + 1]
}

func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
    return sorted[min(max(index, 0), sorted.count - 1)]
}

func statistics(_ values: [Double]) -> (p50: Double, p90: Double, p95: Double, p99: Double, max: Double, avg: Double) {
    guard !values.isEmpty else { return (0, 0, 0, 0, 0, 0) }
    let sorted = values.sorted()
    let sum = sorted.reduce(0, +)
    return (
        percentile(sorted, 0.50),
        percentile(sorted, 0.90),
        percentile(sorted, 0.95),
        percentile(sorted, 0.99),
        sorted.last ?? 0,
        sum / Double(sorted.count)
    )
}

func latencyStats(_ values: [Double]) -> LatencyStats {
    let stats = statistics(values)
    return LatencyStats(
        samples: values.count, p50Ms: stats.p50, p90Ms: stats.p90,
        p95Ms: stats.p95, p99Ms: stats.p99, maxMs: stats.max, averageMs: stats.avg
    )
}

/// 与活动监视器「内存」列同口径的物理 footprint；RSS 为 resident_size。
func memorySample() -> (footprint: UInt64, rss: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
        }
    }
    var basic = task_basic_info_64()
    var basicCount = mach_msg_type_number_t(MemoryLayout<task_basic_info_64>.size / MemoryLayout<natural_t>.size)
    let basicResult = withUnsafeMutablePointer(to: &basic) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { rebound in
            task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO_64), rebound, &basicCount)
        }
    }
    return (
        result == KERN_SUCCESS ? info.phys_footprint : 0,
        basicResult == KERN_SUCCESS ? basic.resident_size : 0
    )
}

func writeJSON<T: Encodable>(_ value: T, to path: String?) {
    guard let path = path else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    do {
        let data = try encoder.encode(value)
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try data.write(to: url)
        print("[durn-replay] report written to \(path)")
    } catch {
        fail("failed to write json report: \(error)")
    }
}

func makeTemporaryRuntime() -> (DurnRuntime, String) {
    let root = NSTemporaryDirectory() + "/durn-replay-" + UUID().uuidString
    do {
        let runtime = try DurnRuntime(paths: DurnPaths(root: root))
        return (runtime, root)
    } catch {
        fail("cannot create test runtime: \(error)")
    }
}

func cleanup(_ root: String) {
    try? FileManager.default.removeItem(atPath: root)
}

struct ContextReplayKnowledgeLookup: CandidateKnowledgeLookup {
    let repository: CandidateKnowledgeRepository
    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry] {
        repository.entries(forReadingPrefix: prefix, limit: limit)
    }
}

/// 回放与 IME 基准必须显式使用生产同款中文引擎；DurnRuntime.makeSession 的
/// PinyinEngine 默认值仍保留给只测数据层的诊断，不再悄悄替代原生内核。
func makeSession(
    runtime: DurnRuntime, mode: InputMode, sessionID: String, chineseEngine: InputEngine
) -> InputSession {
    InputSession(
        configuration: SessionConfiguration(sessionID: sessionID, mode: mode),
        chineseEngine: chineseEngine,
        englishEngine: EnglishEngine(
            lexicon: EnglishGlossary.sharedEnglishLexicon,
            frequency: EnglishGlossary.sharedEnglishFrequency,
            canonical: EnglishGlossary.sharedEnglishCanonical
        ),
        candidateManager: runtime.candidateManager
    )
}

// MARK: - Bench

if let benchRaw = argumentValue("--bench") {
    guard let iterations = Int(benchRaw), iterations > 0 else {
        fail("--bench requires a positive iteration count")
    }
    let (runtime, root) = makeTemporaryRuntime()
    defer { cleanup(root) }
    do {
        // 预置 200 条个人词库记录，测真实 SQLite + 索引路径。
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for index in 0..<200 {
            let suffix = String(letters[index % 26]) + String(letters[(index / 26) % 26])
            let entry = DictionaryEntry(
                id: "bench_\(index)",
                word: "测试词\(index)",
                reading: "ceshi" + suffix,
                abbreviation: "c" + suffix,
                frequency: index
            )
            try runtime.dictionaryRepository.upsert(entry)
            try runtime.searchIndex.upsert(kind: .dictionary, docID: entry.id, title: entry.word, body: entry.word + " " + entry.reading)
        }
    } catch {
        fail("bench seeding failed: \(error)")
    }

    var scenarios: [BenchScenario] = []

    func measure(_ name: String, _ count: Int, _ body: () -> Void) {
        // 预热，避免首次磁盘/索引开销污染统计。
        for _ in 0..<min(50, count) { body() }
        var durations: [Double] = []
        durations.reserveCapacity(count)
        for _ in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            durations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        let stats = statistics(durations)
        scenarios.append(BenchScenario(
            name: name,
            iterations: count,
            p50Ms: stats.p50,
            p90Ms: stats.p90,
            p95Ms: stats.p95,
            p99Ms: stats.p99,
            maxMs: stats.max,
            averageMs: stats.avg
        ))
    }

    let engine = PinyinEngine()
    let request = MatchRequest(sessionID: "bench", input: "ceshi")
    measure("pinyin_engine_query_cold_path", iterations) {
        _ = engine.candidates(for: request, limit: 9)
    }
    // Durn 自有 C++17 引擎与兜底 PinyinEngine 同机对照，纳入长期基准报告。
    let nativeEngine = DurnNativeEngine()
    if nativeEngine.isAvailable {
        let nativeRequest = MatchRequest(sessionID: "bench", input: "nihao", mode: .chinese)
        measure("durn_native_engine_query_nihao", iterations) {
            _ = nativeEngine.candidates(for: nativeRequest, limit: 9)
        }
    } else {
        print("durn_native_engine_bench skipped: \(nativeEngine.statusMessage)")
    }
    let managerRequest = MatchRequest(sessionID: "bench", input: "ceshi")
    measure("candidate_manager_sqlite_lookup", iterations) {
        _ = runtime.query(managerRequest, limit: 9)
    }
    // 生产英文引擎：衡量真实词表 / 词频下的单键查询成本（短前缀是最坏情况）。
    let prodEnglish = EnglishEngine(
        lexicon: EnglishGlossary.sharedEnglishLexicon,
        frequency: EnglishGlossary.sharedEnglishFrequency,
        canonical: EnglishGlossary.sharedEnglishCanonical
    )
    for query in ["h", "he", "hel", "hello"] {
        let englishRequest = MatchRequest(sessionID: "bench", input: query, mode: .english)
        measure("english_engine_query_\(query)", iterations) {
            _ = prodEnglish.candidates(for: englishRequest, limit: 9)
        }
    }
    // 英文态误输入拼音：无英文前缀命中时必须仍保持单键预算（旧实现全词表
    // 编辑距离 + 发音骨架重算，单键可达数秒）。
    for query in ["zhon", "zhong", "zhongguo"] {
        let englishRequest = MatchRequest(sessionID: "bench", input: query, mode: .english)
        measure("english_engine_query_\(query)", iterations) {
            _ = prodEnglish.candidates(for: englishRequest, limit: 9)
        }
    }
    measure("fts5_search", iterations) {
        _ = try? runtime.searchIndex.search("测试词1", limit: 10)
    }

    let sessionEngine: InputEngine = nativeEngine.isAvailable ? nativeEngine : PinyinEngine()
    print("IME_BENCH_ENGINE \(sessionEngine.identifier)")
    let session = makeSession(
        runtime: runtime, mode: .chinese, sessionID: "bench_session", chineseEngine: sessionEngine
    )
    let typing = "rengongzhineng"
    // 11 键整句包含 11 次按键 + 上屏；样本太少时 P95 实际接近最大值，容易被
    // 一次系统停顿放大。至少 60 个样本，保证门禁统计有意义。
    measure("session_full_pinyin_11_chars_commit", max(iterations / 5, 60)) {
        session.reset()
        for character in typing {
            _ = session.handle(KeyInput(key: String(character)))
        }
        _ = session.handle(KeyInput(key: "space"))
    }

    // 输入法实时口径：选词（每键刷新候选）与数据上屏（选中并提交）分开计时，
    // 对齐 PRD「普通候选查询 P95 ≤ 50ms / 本地模糊召回 P95 ≤ 100ms」。
    // Durn 不再实例化 librime，所有场景都走自有 C++17 内核。
    let imeSession = makeSession(
        runtime: runtime, mode: .chinese, sessionID: "bench_ime", chineseEngine: sessionEngine
    )
    let phrase = "zhongguo"
    // 整段刷新：一次采样包含 8 个按键，衡量「输完整个词后候选是否就绪」。
    // 这不能代表单键延迟，单键口径见下面的 ime_per_key_latency。
    measure("ime_phrase_refresh_8_keys", iterations) {
        imeSession.reset()
        for character in phrase {
            _ = imeSession.handle(KeyInput(key: String(character)))
        }
    }
    // 长串整句刷新：同一会话逐键走完 11 / 15 / 20 键，衡量连续输入时的
    // 前缀增长、回退链与候选刷新总耗时（不含上屏）。
    let longPhrase = "zhongguorenminyinhang"
    for length in [11, 15, 20] {
        let text = String(longPhrase.prefix(length))
        measure("ime_phrase_refresh_\(length)_keys", iterations) {
            imeSession.reset()
            for character in text {
                _ = imeSession.handle(KeyInput(key: String(character)))
            }
        }
    }
    // 真逐键：每个字符单独计时，作为 PRD「普通候选查询 P95 ≤ 50ms」的主口径。
    do {
        for _ in 0..<min(50, iterations) {
            imeSession.reset()
            for character in phrase {
                _ = imeSession.handle(KeyInput(key: String(character)))
            }
        }
        var perKeyDurations: [Double] = []
        perKeyDurations.reserveCapacity(iterations * phrase.count)
        for _ in 0..<iterations {
            imeSession.reset()
            for character in phrase {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = imeSession.handle(KeyInput(key: String(character)))
                perKeyDurations.append(
                    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
        }
        let stats = statistics(perKeyDurations)
        scenarios.append(BenchScenario(
            name: "ime_per_key_latency", iterations: perKeyDurations.count,
            p50Ms: stats.p50, p90Ms: stats.p90, p95Ms: stats.p95, p99Ms: stats.p99,
            maxMs: stats.max, averageMs: stats.avg
        ))
    }
    // 11 键逐键口径：长串输入的单键延迟与 8 键分开报告。
    do {
        let typing11 = String(longPhrase.prefix(11))
        for _ in 0..<min(50, iterations) {
            imeSession.reset()
            for character in typing11 {
                _ = imeSession.handle(KeyInput(key: String(character)))
            }
        }
        var perKeyDurations: [Double] = []
        perKeyDurations.reserveCapacity(iterations * typing11.count)
        for _ in 0..<iterations {
            imeSession.reset()
            for character in typing11 {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = imeSession.handle(KeyInput(key: String(character)))
                perKeyDurations.append(
                    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
        }
        let stats = statistics(perKeyDurations)
        scenarios.append(BenchScenario(
            name: "ime_per_key_latency_11_keys", iterations: perKeyDurations.count,
            p50Ms: stats.p50, p90Ms: stats.p90, p95Ms: stats.p95, p99Ms: stats.p99,
            maxMs: stats.max, averageMs: stats.avg
        ))
    }
    // 英文模式逐键：英文态必须与中文同样满足「按键→候选」预算。
    // 两个样本分别覆盖「英文单词前缀」与「拼音串误在英文态输入」，
    // 后者是用户实际反馈的卡顿场景（无英文前缀命中时不得回落到全词表纠错）。
    let englishSession = makeSession(
        runtime: runtime, mode: .english, sessionID: "bench_english", chineseEngine: sessionEngine
    )
    for (name, text) in [("ime_per_key_latency_english", "hello"),
                         ("ime_per_key_latency_english_pinyin", "zhongguo")] {
        for _ in 0..<min(50, iterations) {
            englishSession.reset()
            for character in text {
                _ = englishSession.handle(KeyInput(key: String(character)))
            }
        }
        var perKeyDurations: [Double] = []
        perKeyDurations.reserveCapacity(iterations * text.count)
        for _ in 0..<iterations {
            englishSession.reset()
            for character in text {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = englishSession.handle(KeyInput(key: String(character)))
                perKeyDurations.append(
                    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
        }
        let stats = statistics(perKeyDurations)
        scenarios.append(BenchScenario(
            name: name, iterations: perKeyDurations.count,
            p50Ms: stats.p50, p90Ms: stats.p90, p95Ms: stats.p95, p99Ms: stats.p99,
            maxMs: stats.max, averageMs: stats.avg
        ))
    }
    // 上屏只计 space 这一步：组合串准备放在计时窗口之外。
    do {
        let count = max(iterations / 5, 20)
        var durations: [Double] = []
        durations.reserveCapacity(count)
        let commitKey = KeyInput(key: "space")
        for _ in 0..<count {
            imeSession.reset()
            for character in phrase {
                _ = imeSession.handle(KeyInput(key: String(character)))
            }
            let start = DispatchTime.now().uptimeNanoseconds
            let result = imeSession.handle(commitKey)
            durations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            if (result.committedText ?? "").isEmpty {
                fail("ime commit benchmark produced empty text")
            }
        }
        let stats = statistics(durations)
        scenarios.append(BenchScenario(
            name: "ime_text_commit", iterations: count,
            p50Ms: stats.p50, p90Ms: stats.p90, p95Ms: stats.p95, p99Ms: stats.p99,
            maxMs: stats.max, averageMs: stats.avg
        ))
    }
    if nativeEngine.isAvailable {
        let typoRequest = MatchRequest(sessionID: "bench", input: "dna", mode: .chinese)
        measure("durn_native_engine_query_typo_dna", iterations) {
            _ = nativeEngine.candidates(for: typoRequest, limit: 9)
        }
    }

    let report = BenchReport(scenarios: scenarios, generatedAt: DurnClock.now())
    print("== durn-replay bench ==")
    for scenario in scenarios {
        print("\(scenario.name) n=\(scenario.iterations) p50=\(String(format: "%.3f", scenario.p50Ms))ms p90=\(String(format: "%.3f", scenario.p90Ms))ms p95=\(String(format: "%.3f", scenario.p95Ms))ms p99=\(String(format: "%.3f", scenario.p99Ms))ms max=\(String(format: "%.3f", scenario.maxMs))ms")
    }
    writeJSON(report, to: argumentValue("--json"))
    runtime.close()
    exit(0)
}

// MARK: - Resources

/// 资源占用与连续输入延迟：durn-replay --resources [rounds] [--json <path>]
/// 每轮完整输入一组中英文短语，逐键计时并采样内存，模拟长时间真实打字。
if let resourcesRaw = argumentValue("--resources") {
    let rounds = max(Int(resourcesRaw) ?? 40, 1)
    var stages: [ResourceStage] = []
    func sample(_ name: String) {
        let memory = memorySample()
        stages.append(ResourceStage(
            name: name,
            footprintMB: Double(memory.footprint) / 1_048_576,
            rssMB: Double(memory.rss) / 1_048_576
        ))
    }

    sample("process_baseline")
    let (runtime, root) = makeTemporaryRuntime()
    defer { cleanup(root) }

    let native = DurnNativeEngine()
    let engine: InputEngine = native.isAvailable ? native : PinyinEngine()
    _ = engine.candidates(for: MatchRequest(sessionID: "resources", input: "nihao", mode: .chinese), limit: 9)
    sample("chinese_engine_first_query")

    let session = makeSession(
        runtime: runtime, mode: .chinese, sessionID: "resources_session", chineseEngine: engine
    )
    let phrases = [
        "nihao", "zhongguo", "rengongzhineng", "jintiantianqibucuo",
        "woyaoxuexiswift", "shurufazhenhaoyong", "chanpinjingli",
        "quanpinjianpin", "bendiyouxi", "duomotai"
    ]
    // 预热两轮，剔除首次索引 / 页缓存加载，对齐全量基准口径。
    for _ in 0..<2 {
        for phrase in phrases {
            session.reset()
            for character in phrase { _ = session.handle(KeyInput(key: String(character))) }
            _ = session.handle(KeyInput(key: "space"))
        }
    }
    sample("after_warmup")

    let footprintBefore = memorySample().footprint
    var perKeyDurations: [Double] = []
    var commitDurations: [Double] = []
    perKeyDurations.reserveCapacity(rounds * 120)
    commitDurations.reserveCapacity(rounds * phrases.count)
    for _ in 0..<rounds {
        for phrase in phrases {
            session.reset()
            for character in phrase {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = session.handle(KeyInput(key: String(character)))
                perKeyDurations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            let start = DispatchTime.now().uptimeNanoseconds
            _ = session.handle(KeyInput(key: "space"))
            commitDurations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
    }
    let footprintAfter = memorySample().footprint
    sample("after_continuous_typing")

    // 英文词表是另一块常驻数据，单独采样便于区分中英文各自的内存成本。
    EnglishEngine.warmUpVocabulary(
        lexicon: EnglishGlossary.sharedEnglishLexicon,
        frequency: EnglishGlossary.sharedEnglishFrequency
    )
    let english = EnglishEngine(
        lexicon: EnglishGlossary.sharedEnglishLexicon,
        frequency: EnglishGlossary.sharedEnglishFrequency,
        canonical: EnglishGlossary.sharedEnglishCanonical
    )
    _ = english.candidates(for: MatchRequest(sessionID: "resources", input: "hello", mode: .english), limit: 9)
    sample("english_vocabulary_loaded")

    var dictionaryBytes: Int64 = 0
    if let projectRoot = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"] {
        let path = projectRoot + "/dist/durn-base.ddb"
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        dictionaryBytes = Int64((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
    }

    let perKey = latencyStats(perKeyDurations)
    let commit = latencyStats(commitDurations)
    let report = ResourceReport(
        generatedAt: DurnClock.now(),
        engine: engine.identifier,
        dictionaryFileBytes: dictionaryBytes,
        stages: stages,
        typingMemoryGrowthMB: Double(footprintAfter) / 1_048_576 - Double(footprintBefore) / 1_048_576,
        perKey: perKey,
        commit: commit
    )
    print("== durn-replay resources ==")
    for stage in stages {
        print(String(format: "memory %-28@ footprint=%.2fMB rss=%.2fMB", stage.name as NSString, stage.footprintMB, stage.rssMB))
    }
    print(String(format: "typing memory growth: %+.2fMB over %d keys", report.typingMemoryGrowthMB, perKey.samples))
    print(String(format: "dictionary file: %.2fMB", Double(dictionaryBytes) / 1_048_576))
    print(String(format: "per-key n=%d p50=%.3fms p90=%.3fms p95=%.3fms p99=%.3fms max=%.3fms",
                 perKey.samples, perKey.p50Ms, perKey.p90Ms, perKey.p95Ms, perKey.p99Ms, perKey.maxMs))
    print(String(format: "commit  n=%d p50=%.3fms p90=%.3fms p95=%.3fms p99=%.3fms max=%.3fms",
                 commit.samples, commit.p50Ms, commit.p90Ms, commit.p95Ms, commit.p99Ms, commit.maxMs))
    writeJSON(report, to: argumentValue("--json"))
    runtime.close()
    exit(0)
}

/// 仿真隔离模式专用：不提供任何词库候选，只剩个人习惯与知识链路。
private final class ReplayDisabledEngine: InputEngine {
    let identifier = "replay.disabled"
    var isAvailable: Bool { true }
    var statusMessage: String { "simulation only" }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] { [] }
}

// MARK: - Phase 5 上下文打分离线验证

if CommandLine.arguments.contains("--context-eval") {
    let continuousPath = argumentValue("--continuous")
        ?? ("~/Library/Application Support/Durn/continuous-input.json" as NSString).expandingTildeInPath
    let knowledgePath = argumentValue("--knowledge-db") ?? DurnPaths.applicationSupport().activeDatabasePath
    let limit: Int?
    if let raw = argumentValue("--limit") {
        guard let value = Int(raw), value > 0 else { fail("--limit requires a positive integer") }
        limit = value
    } else {
        limit = nil
    }

    // 受控仿真：固定种子 + 合成搭配 + 治理通过的合成知识。
    // 只用于验证机制方向与性能，报告 simulated=true，门禁强制 HOLD。
    var simulation: ContextScoringSimulation?
    if CommandLine.arguments.contains("--simulate") {
        let rawSamples = argumentValue("--simulate-samples") ?? "1000"
        guard let samples = Int(rawSamples), samples > 0 else {
            fail("--simulate-samples requires a positive integer")
        }
        let rawSeed = argumentValue("--simulate-seed") ?? "20261211"
        guard let seed = UInt64(rawSeed) else { fail("--simulate-seed requires a non-negative integer") }
        simulation = ContextScoringEvaluation.simulatedDomainDataset(
            sampleCount: samples, seed: seed)
    }

    let dataset: ContextScoringDataset
    if let simulated = simulation {
        dataset = simulated.dataset
    } else if let timelinePath = argumentValue("--timeline") {
        guard limit == nil else { fail("--limit 仅用于聚合评测；时序请用采集脚本 export --limit") }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: timelinePath))
            let exported = try JSONDecoder().decode(ContextTimelineExport.self, from: data)
            guard exported.schemaVersion == "durn.context-timeline-export-v1",
                  exported.source == "real_commits", exported.hasTemporalOrder,
                  exported.commits.count >= 3 else {
                fail("timeline 必须是至少含 3 条真实提交的 durn.context-timeline-export-v1")
            }
            let timestamps = exported.commits.map(\.timestamp)
            guard zip(timestamps, timestamps.dropFirst()).allSatisfy({ $0 <= $1 }),
                  exported.commits.allSatisfy({
                      !$0.word.isEmpty
                          && ContextPredictionModel.normalizedReading($0.reading) != nil
                  }) else {
                fail("timeline 必须按 timestamp 排序，且每条都含有效 word/reading")
            }
            var temporal = ContextScoringEvaluation.temporalDataset(
                commits: exported.commits.map {
                    ContextScoringCommit(word: $0.word, reading: $0.reading)
                })
            temporal.source = "real_timeline_commits"
            dataset = temporal
        } catch {
            fail("cannot decode timeline \(timelinePath): \(error)")
        }
    } else {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: continuousPath))
            let continuous = try JSONDecoder().decode(ContinuousInputModel.self, from: data)
            dataset = ContextScoringEvaluation.aggregateDataset(from: continuous, limit: limit)
        } catch {
            fail("cannot decode continuous input \(continuousPath): \(error)")
        }
    }

    var knowledgeEntries: [CandidateKnowledgeStoredEntry] = []
    var knowledgeDatabase: DurnDatabase?
    var knowledgeLookup: CandidateKnowledgeLookup?
    defer { knowledgeDatabase?.close() }
    if let simulated = simulation {
        knowledgeEntries = simulated.knowledgeEntries
    } else if FileManager.default.fileExists(atPath: knowledgePath) {
        do {
            let database = try DurnDatabase(path: knowledgePath, mode: .readOnly)
            let repository = CandidateKnowledgeRepository(database: database)
            knowledgeEntries = repository.currentEntries()
            knowledgeDatabase = database
            knowledgeLookup = ContextReplayKnowledgeLookup(repository: repository)
        } catch {
            fail("cannot read knowledge database \(knowledgePath): \(error)")
        }
    } else {
        print("[durn-replay] knowledge database not found: \(knowledgePath)")
    }
    // 知识覆盖不再依赖 LLM 授权：知识库为空且数据具有时序时，
    // 从同一时序的训练段派生候选知识（同一套治理，仅本机）。
    if knowledgeEntries.isEmpty, dataset.hasTemporalOrder, !dataset.isSimulated {
        knowledgeEntries = ContextScoringEvaluation.deriveKnowledge(from: dataset)
        print("[durn-replay] derived \(knowledgeEntries.count) local knowledge entries from timeline training split")
    }

    let isolatedFrequency = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-context-eval-user-freq-\(UUID().uuidString).tsv")
    defer { try? FileManager.default.removeItem(at: isolatedFrequency) }
    let nativeProbe = DurnNativeEngine(userFrequencyURL: isolatedFrequency)
    let nativeAvailable = nativeProbe.isAvailable
    if !nativeAvailable { print("[durn-replay] native engine unavailable: \(nativeProbe.statusMessage)") }
    // 隔离模式：关闭词库召回，只保留个人习惯 + 知识链路，
    // 用来测知识上下文打分的机制上限；不能替代真实引擎下的增量结论。
    let useEmptyEngine = CommandLine.arguments.contains("--simulate-empty-engine")
    if useEmptyEngine {
        print("[durn-replay] simulation uses disabled engine (mechanism ceiling only)")
    }
    let engineFactory: () -> InputEngine = {
        if useEmptyEngine { return ReplayDisabledEngine() }
        if nativeAvailable { return DurnNativeEngine(userFrequencyURL: isolatedFrequency) }
        return PinyinEngine()
    }
    let report = ContextScoringEvaluation.evaluate(
        dataset: dataset,
        knowledgeEntries: knowledgeEntries,
        knowledgeLookup: knowledgeLookup,
        engineFactory: engineFactory)

    print("== durn-replay context scoring ==")
    print("source=\(report.dataSource) simulated=\(report.simulated) temporal=\(report.hasTemporalOrder) samples=\(report.evaluatedSamples)/\(report.totalEligibleSamples) knowledge=\(report.knowledgeEntryCount) recall=\(report.knowledgeRecallMode)")
    for variant in report.variants {
        let top1 = variant.top1Accuracy.map { String(format: "%.4f", $0) } ?? "null"
        let top3 = variant.top3Recall.map { String(format: "%.4f", $0) } ?? "null"
        let savings = variant.averageKeystrokeSavings.map { String(format: "%.3f", $0) } ?? "null"
        let visibleSavings = variant.averageVisibleKeystrokeSavings.map {
            String(format: "%.3f", $0)
        } ?? "null"
        let continuous = variant.continuousFullReadingAccuracy.map { String(format: "%.4f", $0) } ?? "null"
        print(String(format: "%@ top1=%@ top3=%@ continuous=%@ top1Keys=%@ visibleKeys=%@ p95=%.3fms commitP95=%.3fms queries=%d",
                     variant.variant.rawValue as NSString, top1 as NSString, top3 as NSString,
                     continuous as NSString, savings as NSString, visibleSavings as NSString,
                     variant.perKeyLatency.p95Ms, variant.commitLatency.p95Ms, variant.queryCount))
    }
    print("GATE \(report.gate.decision.rawValue) algorithmChecks=\(report.gate.algorithmChecksPassed)")
    for reason in report.gate.reasons { print("  - \(reason)") }
    writeJSON(report, to: argumentValue("--json")
        ?? (FileManager.default.currentDirectoryPath + "/dist/context-scoring-evaluation.json"))
    exit(0)
}

// MARK: - Replay

// 计时前同步预热英文词表索引，避免把一次性构建成本算进第一条英文事件。
EnglishEngine.warmUpVocabulary(
    lexicon: EnglishGlossary.sharedEnglishLexicon,
    frequency: EnglishGlossary.sharedEnglishFrequency
)

let casesDirectory = argumentValue("--cases") ?? (FileManager.default.currentDirectoryPath + "/tests/replay/cases")
let filter = argumentValue("--filter")
let jsonOutput = argumentValue("--json")

let fileManager = FileManager.default
let caseFiles: [String]
do {
    caseFiles = try fileManager.contentsOfDirectory(atPath: casesDirectory)
        .filter { $0.hasSuffix(".json") }
        .sorted()
} catch {
    fail("cannot read cases directory \(casesDirectory): \(error)")
}

var caseResults: [CaseResult] = []
var allDurations: [Double] = []
var totalEvents = 0
var failedEvents = 0
// 回放必须与开发机真实个性化数据隔离：原生词频若读取用户本机文件，
// 日常使用产生的学习记录会让同一用例的候选顺序漂移。
let replayUserFrequencyURL = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("durn-replay-user-freq-\(UUID().uuidString).tsv")
defer { try? FileManager.default.removeItem(at: replayUserFrequencyURL) }
let replayNativeEngine = DurnNativeEngine(userFrequencyURL: replayUserFrequencyURL)
let replayChineseEngine: InputEngine = replayNativeEngine.isAvailable ? replayNativeEngine : PinyinEngine()
print("REPLAY_ENGINE \(replayChineseEngine.identifier)")
// 每个用例结束后恢复默认宿主，避免上一个用例的 host_bundle 泄漏到下一个。
let defaultHostProvider = DurnTextAssistEnvironment.hostContextProvider

for file in caseFiles {
    guard let data = fileManager.contents(atPath: casesDirectory + "/" + file) else {
        fail("cannot read case file \(file)")
    }
    let replayCase: ReplayCase
    do {
        replayCase = try JSONDecoder().decode(ReplayCase.self, from: data)
    } catch {
        fail("cannot decode case \(file): \(error)")
    }
    if let filter = filter, !replayCase.caseID.contains(filter) {
        continue
    }

    let (runtime, root) = makeTemporaryRuntime()
    defer { cleanup(root) }
    // 回放必须与开发机真实个性化数据隔离：DurnEmailCompletionProvider 会读
    // ~/Library/Application Support/Durn 的用户特征，否则开发者日常用过的域名
    // 会把 email 补全用例的预期结果改掉（门禁随本机数据漂移）。
    DurnTextAssistEnvironment.isolatedRoot = root
    DurnTextAssistEnvironment.hostContextProvider = defaultHostProvider
    if let hostBundle = replayCase.hostBundle {
        let hostIsCLI = replayCase.hostIsCLI ?? false
        let hostIsAddressBar = replayCase.hostIsAddressBar ?? false
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(
                bundleIdentifier: hostBundle, applicationName: hostBundle,
                isBrowser: DurnTextAssistPolicy.isBrowser(bundleIdentifier: hostBundle),
                isAddressBar: hostIsAddressBar,
                axTrusted: true, detection: "replay", isCLIHost: hostIsCLI)
        }
    }

    do {
        if let dictionary = replayCase.dictionary {
            for (index, entry) in dictionary.enumerated() {
                let record = DictionaryEntry(
                    id: "replay_\(replayCase.caseID)_\(index)",
                    word: entry.word,
                    reading: entry.reading,
                    abbreviation: entry.abbreviation,
                    frequency: 100,
                    weight: entry.weight ?? 1.0
                )
                try runtime.dictionaryRepository.upsert(record)
                try runtime.searchIndex.upsert(kind: .dictionary, docID: record.id, title: record.word, body: record.word + " " + record.reading)
            }
        }
        if let phrases = replayCase.phrases {
            for (index, entry) in phrases.enumerated() {
                try runtime.phraseRepository.upsert(PhraseEntry(
                    id: "replay_\(replayCase.caseID)_phrase_\(index)",
                    title: entry.title,
                    content: entry.content,
                    triggerCode: entry.triggerCode,
                    tags: ["builtin"]
                ))
            }
        }
    } catch {
        fail("cannot seed dictionary for \(replayCase.caseID): \(error)")
    }

    let session = makeSession(
        runtime: runtime, mode: replayCase.mode,
        sessionID: "replay_" + replayCase.caseID, chineseEngine: replayChineseEngine
    )
    // 生产环境由插件开关/设置下发 Provider 白名单；回放按用例声明隔离被测路径，
    // 避免所有 Provider 默认参与召回、把被测分支的真实行为盖住。
    var configuration = session.configuration
    if let providers = replayCase.enabledProviders {
        configuration.enabledProviderIDs = Set(providers)
    }
    if let textAssist = replayCase.textAssist {
        configuration.textAssistEnabled = textAssist
    }
    if let pageSize = replayCase.pageSize {
        configuration.pageSize = pageSize
    }
    if let width = replayCase.punctuationWidth {
        configuration.punctuationWidth = width
    }
    if let wubiMode = replayCase.wubiModeEnabled {
        configuration.wubiModeEnabled = wubiMode
    }
    if let literalWords = replayCase.digitLiteralWords {
        configuration.digitLiteralWords = Set(literalWords.map { $0.lowercased() })
    }
    session.apply(configuration)
    var eventResults: [EventResult] = []
    var caseFailures: [String] = []

    for event in replayCase.events.sorted(by: { $0.sequence < $1.sequence }) {
        if session.configuration.mode != event.inputMode {
            session.setMode(event.inputMode)
        }
        // 组合串起点前文由用例声明：控制器在真实环境用光标前一个字符探测，
        // 回放用同一语义的显式开关隔离「标识符前文不展开简称」这条路径。
        if session.composition.isEmpty {
            session.setPrecededByIdentifier(replayCase.precededByIdentifier ?? false)
        }
        // 字面锁：控制器语义的解除（失焦 / 切换输入法 / 点菜单）与空闲时钟推进，
        // 回放用显式事件字段驱动，保证同一套会话逻辑被完整覆盖。
        if let advance = event.clockAdvanceMs, advance > 0 {
            session.advanceLiteralLockClock(by: Double(advance) / 1000)
        }
        if event.literalLock == "exit" {
            _ = session.exitLiteralLock()
        }

        let start = DispatchTime.now().uptimeNanoseconds
        let output = session.handle(event.keyInput)
        let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        allDurations.append(duration)
        totalEvents += 1

        var failures: [String] = []
        if let expectedComposition = event.compositionAfter, expectedComposition != output.composition {
            failures.append("composition expected \"\(expectedComposition)\" got \"\(output.composition)\"")
        }
        if let expectedCandidates = event.expectedCandidates {
            let actual = output.candidates.prefix(expectedCandidates.count).map { $0.content.primary }
            if Array(actual) != expectedCandidates {
                failures.append("candidates expected \(expectedCandidates) got \(actual)")
            }
        }
        if let forbidden = event.forbiddenCandidates {
            let actual = output.candidates.map { $0.content.primary }
            for item in forbidden where actual.contains(item) {
                failures.append("forbidden candidate present: \"\(item)\" in \(actual)")
            }
        }
        if let expectedCommit = event.expectedCommit {
            let actual = output.committedText ?? ""
            if actual != expectedCommit {
                failures.append("commit expected \"\(expectedCommit)\" got \"\(actual)\"")
            }
        }
        if let expectedHandled = event.expectedHandled, expectedHandled != output.handled {
            failures.append("handled expected \(expectedHandled) got \(output.handled)")
        }

        if !failures.isEmpty {
            failedEvents += 1
            caseFailures.append("event \(event.eventID): " + failures.joined(separator: "; "))
        }

        eventResults.append(EventResult(
            caseID: replayCase.caseID,
            eventID: event.eventID,
            sequence: event.sequence,
            key: event.key,
            handled: output.handled,
            composition: output.composition,
            candidates: output.candidates.map { $0.content.primary },
            committedText: output.committedText,
            durationMs: duration,
            failures: failures
        ))
    }

    caseResults.append(CaseResult(
        caseID: replayCase.caseID,
        description: replayCase.description,
        passed: caseFailures.isEmpty,
        events: eventResults,
        failures: caseFailures
    ))
}

let stats = statistics(allDurations)
let report = ReplayReport(
    cases: caseResults,
    totalCases: caseResults.count,
    passedCases: caseResults.filter { $0.passed }.count,
    totalEvents: totalEvents,
    failedEvents: failedEvents,
    p50Ms: stats.p50,
    p90Ms: stats.p90,
    p95Ms: stats.p95,
    p99Ms: stats.p99,
    maxMs: stats.max
)

print("== durn-replay ==")
for result in caseResults {
    print("\(result.passed ? "PASS" : "FAIL")  \(result.caseID) - \(result.description)")
    for failure in result.failures {
        print("      \(failure)")
    }
}
print(String(format: "cases: %d/%d passed, events: %d, failed: %d", report.passedCases, report.totalCases, totalEvents, failedEvents))
print(String(format: "latency: p50=%.3fms p90=%.3fms p95=%.3fms p99=%.3fms max=%.3fms", report.p50Ms, report.p90Ms, report.p95Ms, report.p99Ms, report.maxMs))

writeJSON(report, to: jsonOutput)

exit(failedEvents == 0 && report.totalCases > 0 ? 0 : 1)
