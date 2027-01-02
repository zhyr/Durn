import Foundation
import DurnEngineC
import DurnProtocol

/// 启椟 Durn 自有中文输入引擎（Swift 侧薄封装）。
///
/// 真正的召回、排序、切分、学习都在 `DurnEngineC` 的 C++17 内核里完成，
/// 词库由 Rust 工具 `durn-dictc` 预编译成 DDB 二进制并 mmap 加载。
/// 这里只负责：C ABI 生命周期、Candidate Object 映射、个人词库注入与持久化。
///
/// Rime 的 speller algebra 策略与词库数据已迁入 C++ 内核
/// （`Sources/DurnEngineC/rime_algebra.cpp` 与 `durn-base.ddb`），
/// 运行期不再创建 Rime 实例、不再读取用户 Rime 目录。
public final class DurnNativeEngine: InputEngine {
    /// 进程内共享实例。InputMethodKit 会为每个客户端创建控制器；若每个控制器
    /// 都新建引擎，957k 词库会被反复 mmap/解析，实测每次约 320ms，
    /// 表现为「切换输入法卡顿」并成倍占用内存。C++ 引擎本身无组合态，
    /// 组合串由 InputSession 管理，共享句柄是安全的。
    public static let shared = DurnNativeEngine()

    public let identifier = "durn.native"
    public private(set) var isAvailable = false
    public var statusMessage: String {
        guard let engine = handle else { return "原生引擎未加载：\(failureReason)" }
        return String(cString: durn_engine_status(engine))
    }

    private var handle: OpaquePointer?
    private var failureReason = ""
    private var dictionaryURL: URL
    private let userFrequencyURL: URL
    private var sequence: UInt64 = 0
    private let lock = NSLock()
    private struct UserEntrySnapshot: Equatable {
        let word: String
        let reading: String
        let abbrev: String?
        let frequency: UInt32
        let type: Int32
    }
    /// 当前已注入共享引擎的个人词条快照；nil 表示被外部增删后需要重新对齐。
    private var userEntrySnapshot: [UserEntrySnapshot]?
    /// 上屏学习后的落盘节流：每 25 次写一次，崩溃时最多丢最近 25 条习惯。
    private var learnsSincePersist = 0
    private static let persistInterval = 25

    // MARK: - 词典定位

    /// 查找顺序：显式环境变量 → app bundle Resources → 环境变量指定的项目 dist（开发/测试态）。
    public static func resolveDictionaryURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["DURN_DICT"], !override.isEmpty,
           FileManager.default.fileExists(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let bundled = Bundle.main.url(forResource: "durn-base", withExtension: "ddb") {
            return bundled
        }
        if let projectRoot = environment["DURN_PROJECT_ROOT"], !projectRoot.isEmpty {
            let candidate = URL(fileURLWithPath: projectRoot)
                .appendingPathComponent("dist/durn-base.ddb")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("dist/durn-base.ddb")
        if FileManager.default.fileExists(atPath: cwd.path) { return cwd }
        // 单元测试可执行文件位于 <root>/.build/manual/bin，需要回退四级才到项目根。
        let fromBinary = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("dist/durn-base.ddb")
        if FileManager.default.fileExists(atPath: fromBinary.path) { return fromBinary }
        return nil
    }

    private static func userFrequencyURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let directory = base.appendingPathComponent("Durn", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("native-user-freq.tsv")
    }

    public init(dictionaryURL: URL? = nil, userFrequencyURL: URL? = nil) {
        self.dictionaryURL = dictionaryURL ?? DurnNativeEngine.resolveDictionaryURL()
            ?? URL(fileURLWithPath: "/nonexistent/durn-base.ddb")
        self.userFrequencyURL = userFrequencyURL ?? DurnNativeEngine.userFrequencyURL()
        createHandle()
    }

    deinit {
        if let engine = handle {
            persistUserFrequency()
            durn_engine_destroy(engine)
        }
    }

    private func createHandle() {
        guard FileManager.default.fileExists(atPath: dictionaryURL.path) else {
            failureReason = "缺少预编译词库 \(dictionaryURL.path)，请运行 scripts/build-dict.sh"
            return
        }
        guard let created = dictionaryURL.path.withCString({ path in durn_engine_create(path) }) else {
            failureReason = String(cString: durn_engine_last_error())
            return
        }
        handle = created
        isAvailable = true
        _ = userFrequencyURL.path.withCString { path in
            durn_engine_load_user_freq(created, path)
        }
    }

    // MARK: - InputEngine

    public func activate() throws {
        guard isAvailable else { throw EngineError.unavailable(failureReason) }
    }

    public func deactivate() {
        persistUserFrequency()
    }

    /// C++ 引擎本身无组合状态（组合文本由 InputSession 管理），reset 只清缓存索引状态。
    public func reset() {}

    public func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        guard let engine = handle, limit > 0, !request.input.isEmpty else { return [] }
        durn_engine_set_output_script(
            engine,
            request.outputScript == .traditional
                ? Int32(DURN_SCRIPT_TRADITIONAL) : Int32(DURN_SCRIPT_SIMPLIFIED))
        let normalized = DurnNativeEngine.queryText(for: request)
        var buffer = [durn_candidate_t](repeating: durn_candidate_t(), count: max(1, limit))
        let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            normalized.withCString { input in
                durn_engine_query(engine, input, pointer.baseAddress, Int32(limit))
            }
        }
        guard count > 0 else { return [] }
        return (0..<Int(count)).map { index in
            makeCandidate(buffer[index], sessionID: request.sessionID, input: request.input)
        }
    }

    /// 把显式音节边界还原成 C++ 内核认识的隔音符：`xian` + `[2]` → `xi'an`。
    /// 其他引擎 / Provider 仍只看到扁平输入串，显式边界只影响原生引擎召回。
    private static func queryText(for request: MatchRequest) -> String {
        let input = request.input.lowercased()
        let chars = Array(input)
        let boundaries = Set(request.syllableBoundaries.filter { $0 > 0 && $0 < chars.count })
        guard !boundaries.isEmpty else { return input }
        var text = ""
        text.reserveCapacity(chars.count + boundaries.count)
        for (index, character) in chars.enumerated() {
            if boundaries.contains(index) { text.append("'") }
            text.append(character)
        }
        return text
    }

    // MARK: - 个性化

    /// 多客户端控制器共享同一引擎：个人词条快照没变化时，清除并重加是恒等操作。
    /// 跳过它不仅省去几次字符串分配，更避免 C++ 在下一次查询时全量重建静态索引。
    public func replaceUserEntries(
        _ entries: [(word: String, reading: String, abbrev: String?, frequency: UInt32, type: Int32)]
    ) {
        let snapshot = entries.map {
            UserEntrySnapshot(word: $0.word, reading: $0.reading, abbrev: $0.abbrev,
                              frequency: $0.frequency, type: $0.type)
        }
        guard snapshot != userEntrySnapshot else { return }
        clearUserEntries()
        addUserEntries(entries)
        userEntrySnapshot = snapshot
    }

    /// 让内核在会话组装阶段就把「个人词条注入」引起的索引重建做完。
    ///
    /// 注入只把静态索引标脏，真正的全量重建发生在**下一个真实查询**里
    /// （本机实测 957k 条 × 5 类索引约 210ms，其中 abbrev 索引 ~200ms）。
    /// 这笔开销如果留给用户，就是「切到 Durn 后第一个字明显卡一下」。
    /// 调用方在 `replaceUserEntries` 之后、用户按键之前调用一次即可；
    /// 注入被短路（快照未变）时索引本来就是干净的，这次查询只花一次热查询的钱。
    public func prewarmQueryIndex() {
        guard let engine = handle else { return }
        var buffer = [durn_candidate_t](repeating: durn_candidate_t(), count: 1)
        _ = buffer.withUnsafeMutableBufferPointer { pointer in
            "a".withCString { input in
                durn_engine_query(engine, input, pointer.baseAddress, 1)
            }
        }
    }

    /// 注入个人词库 / 短语 / 自定义快捷码。批量注入，索引只在下次查询时重建一次。
    public func addUserEntries(_ entries: [(word: String, reading: String, abbrev: String?, frequency: UInt32, type: Int32)]) {
        guard let engine = handle else { return }
        if !entries.isEmpty { userEntrySnapshot = nil }
        for entry in entries {
            let abbrev = entry.abbrev
            _ = entry.word.withCString { word in
                entry.reading.withCString { reading in
                    if let abbrev = abbrev {
                        return abbrev.withCString {
                            durn_engine_add_entry(engine, word, reading, $0, entry.frequency, entry.type)
                        }
                    }
                    return durn_engine_add_entry(engine, word, reading, nil, entry.frequency, entry.type)
                }
            }
        }
    }

    public func clearUserEntries() {
        userEntrySnapshot = nil
        guard let engine = handle else { return }
        durn_engine_clear_user_entries(engine)
    }

    /// 个人词频落盘：位于用户级 Application Support，所有宿主应用共享同一份。
    /// 输入法进程本身跨应用常驻，共享可避免「在 A 应用里学会的词到 B 应用又掉回去」；
    /// 条目上限、时间衰减与原子写在 C++ 内核里完成。
    private func persistUserFrequency() {
        guard let engine = handle else { return }
        _ = userFrequencyURL.path.withCString { path in
            durn_engine_save_user_freq(engine, path)
        }
    }

    public func learn(word: String) {
        guard let engine = handle, !word.isEmpty else { return }
        word.withCString { durn_engine_learn(engine, $0) }
        scheduleUserFrequencyPersist()
    }

    /// 隐式负反馈：弱化刚上屏就被删除 / 改选的词。未学习过的词在内核里直接忽略。
    public func penalize(word: String) {
        guard let engine = handle, !word.isEmpty else { return }
        word.withCString { durn_engine_penalize(engine, $0) }
        scheduleUserFrequencyPersist()
    }

    private func scheduleUserFrequencyPersist() {
        learnsSincePersist += 1
        guard learnsSincePersist >= DurnNativeEngine.persistInterval else { return }
        learnsSincePersist = 0
        persistUserFrequency()
    }

    /// 条件化选词策略下，全局词频只保留弱先验；系数由策略参数下发。
    public func setLearnScale(_ scale: Double) {
        guard let engine = handle else { return }
        durn_engine_set_learn_scale(engine, min(max(scale, 0), 1))
    }

    public func reload(dictionaryURL: URL) {
        userEntrySnapshot = nil
        guard let engine = handle else { return }
        // 词库重新部署：读新的 DDB 需要重建句柄，当前实现通过销毁并重建完成。
        persistUserFrequency()
        durn_engine_destroy(engine)
        handle = nil
        isAvailable = false
        let override = dictionaryURL
        self.dictionaryURL = override
        createHandle()
    }

    // MARK: - 自检 / 基准

    public var entryCount: Int {
        guard let engine = handle else { return 0 }
        return Int(durn_engine_entry_count(engine))
    }

    public struct EntryStats: Equatable {
        public var total: Int
        public var chinese: Int
        public var english: Int
        public var phrase: Int
        public var sentence: Int
        public var user: Int
    }

    /// 词库真实分类计数；一次 O(N) 扫描，设置页打开时调用一次。
    public var entryStats: EntryStats {
        guard let engine = handle else {
            return EntryStats(total: 0, chinese: 0, english: 0, phrase: 0,
                              sentence: 0, user: 0)
        }
        var total: Int64 = 0, chinese: Int64 = 0, english: Int64 = 0
        var phrase: Int64 = 0, sentence: Int64 = 0, user: Int64 = 0
        durn_engine_entry_counts(engine, &total, &chinese, &english,
                                 &phrase, &sentence, &user)
        return EntryStats(total: Int(total), chinese: Int(chinese),
                          english: Int(english), phrase: Int(phrase),
                          sentence: Int(sentence), user: Int(user))
    }

    /// 核心算法版本：C++ 内核自报主版本 + 发布版本尾号。
    /// 每次发版尾号自动 +1（与 VERSION 同步），算法更新时随之单调前进。
    public static var algorithmDisplayVersion: String {
        let raw = String(cString: durn_engine_version())
        let core = raw.split(separator: "/").dropFirst().first?
            .split(separator: " ").first.map(String.init) ?? "1.0"
        let tail = DurnBuildInfo.current.version.split(separator: ".").last.map(String.init) ?? "0"
        return "v\(core).\(tail)"
    }

    public func split(_ input: String) -> [String] {
        var buffer = [CChar](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            input.withCString { durn_engine_split($0, pointer.baseAddress, 1024) }
        }
        guard count > 0 else { return [] }
        let joined = buffer.withUnsafeBufferPointer { pointer -> String in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
        return joined.split(separator: "|").map(String.init)
    }

    public struct Benchmark: Equatable {
        public var averageMicros: Double
        public var p50Micros: Double
        public var p95Micros: Double
    }

    public func benchmark(input: String, iterations: Int = 1000) -> Benchmark? {
        guard let engine = handle else { return nil }
        var average = 0.0
        var p50 = 0.0
        var p95 = 0.0
        let result = input.withCString { text in
            durn_engine_bench(engine, text, Int32(iterations), &average, &p50, &p95)
        }
        guard result > 0 else { return nil }
        return Benchmark(averageMicros: average, p50Micros: p50, p95Micros: p95)
    }

    // MARK: - Candidate 映射

    private func decodeField<T>(_ field: T) -> String {
        var copy = field
        return withUnsafeBytes(of: &copy) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            var length = 0
            while length < bytes.count, bytes[length] != 0 { length += 1 }
            return String(bytes: Array(bytes.prefix(length)), encoding: .utf8) ?? ""
        }
    }

    private func makeCandidate(_ raw: durn_candidate_t, sessionID: String, input: String) -> Candidate {
        lock.lock()
        sequence += 1
        let id = sequence
        lock.unlock()

        let word = decodeField(raw.word)
        let reading = decodeField(raw.reading)
        let type: CandidateType
        switch Int(raw.type) {
        case DURN_TYPE_WORD: type = .word
        case DURN_TYPE_PHRASE: type = .phrase
        case DURN_TYPE_SENTENCE: type = .sentence
        case DURN_TYPE_PROMPT: type = .prompt
        default: type = .text
        }
        let strategy: MatchStrategy
        switch Int(raw.strategy) {
        case DURN_STRATEGY_EXACT: strategy = .exact
        case DURN_STRATEGY_PREFIX: strategy = .prefix
        case DURN_STRATEGY_ABBREVIATION: strategy = .abbreviation
        case DURN_STRATEGY_FUZZY: strategy = .fuzzy
        default: strategy = .engine
        }
        // DP 组合句必须带独立标签：它在 C++ 侧把 reading 写成整串输入，
        // 若只靠 strategy 会与真正的完全匹配混淆，回退链也会把它当词典词。
        let lowConfidence = raw.flags & UInt32(DURN_CANDIDATE_FLAG_LOW_CONFIDENCE) != 0
        var tags: [String] = []
        if Int(raw.strategy) == DURN_STRATEGY_COMPOSITION { tags.append("dp-composition") }
        // 组合句里用到了运行期注入的个人词条：会话层据此把整串组合排到
        // 「只覆盖前缀的单字 / 前导词」之前（个人术语参与的整句切分）。
        if raw.flags & UInt32(DURN_CANDIDATE_FLAG_PERSONAL_COMPOSITION) != 0 {
            tags.append("personal-composition")
        }
        // 区分「精确缩写」与「输入只是缩写前缀」：前者与完全匹配同层，
        // 后者必须落到扩展层，不能借 abbreviation 策略拿到 exact 待遇。
        if Int(raw.strategy) == DURN_STRATEGY_ABBREVIATION {
            let abbreviation = decodeField(raw.abbrev).lowercased()
            tags.append(abbreviation == input.lowercased()
                ? "abbreviation-exact" : "abbreviation-prefix")
        }
        // Rime 词典里没有真实词频的冷僻/异体词：保留召回，但不参与完全匹配层，
        // 由 CandidatePolicy 降到扩展层，排在真实常用词之后。
        if lowConfidence { tags.append("low-confidence") }
        // 运行期注入的用户词条 / 显式快捷码：近键通道不得越过。
        if raw.flags & UInt32(DURN_CANDIDATE_FLAG_USER_SUPPLIED) != 0 {
            tags.append("user-supplied")
        }
        if raw.flags & UInt32(DURN_CANDIDATE_FLAG_SCRIPT_TRADITIONAL) != 0 {
            tags.append("script-traditional")
        } else if raw.flags & UInt32(DURN_CANDIDATE_FLAG_SCRIPT_MIXED) != 0 {
            tags.append("script-mixed")
        } else if raw.flags & UInt32(DURN_CANDIDATE_FLAG_SCRIPT_SIMPLIFIED) != 0 {
            tags.append("script-simplified")
        }
        let priority: Int
        switch Int(raw.strategy) {
        case DURN_STRATEGY_EXACT: priority = 88
        case DURN_STRATEGY_ABBREVIATION: priority = 82
        case DURN_STRATEGY_PREFIX: priority = 72
        case DURN_STRATEGY_COMPOSITION: priority = 60
        default: priority = 55
        }
        return Candidate(
            candidateID: "cand_native_\(id)",
            sessionID: sessionID,
            type: type,
            content: CandidateContent(primary: word, secondary: reading.isEmpty ? nil : reading, raw: input),
            metadata: CandidateMetadata(
                title: word,
                description: reading.isEmpty ? nil : reading,
                source: "durn.native",
                tags: tags,
                languages: ["zh-CN"]
            ),
            match: CandidateMatch(
                strategy: strategy,
                trigger: input,
                score: raw.score,
                confidence: raw.score >= 0.85 ? "high" : (raw.score >= 0.65 ? "medium" : "low")
            ),
            ranking: CandidateRanking(
                priority: priority,
                personalWeight: 0.2,
                usageWeight: min(1.0, Double(raw.frequency) / 10000.0),
                staticFrequency: raw.frequency
            )
        )
    }
}
