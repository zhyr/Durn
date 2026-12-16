import Foundation

/// 端到端逐键延迟追踪：从 IMK `handle(event)` 入口到 marked text 写入、
/// 候选窗测量 / 布局 / 排序前端 / 强制绘制完成的完整时间线。
///
/// 设计约束：
/// 1. 默认零开销：`isEnabled` 是进程级常量，未设置 `DURN_INPUT_LATENCY_LOG=1` 时
///    所有调用点只做一次 Bool 判断，不碰时间源、不分配内存。
/// 2. 不记录用户输入内容：只记录阶段名、微秒时间戳与长度 / 数量类元信息。
/// 3. 写盘不占主线程：记录先进内存环形缓冲，由专用串行队列批量追加 NDJSON。
///
/// 关闭时与生产路径完全等价；打开时只在主线程多几十次 mach 时间读取。
public enum DurnInputLatencyTrace {
    /// 环境变量开关。必须显式打开，避免默认路径产生任何额外开销。
    public static let isEnabled: Bool = {
        ProcessInfo.processInfo.environment["DURN_INPUT_LATENCY_LOG"] == "1"
    }()

    /// 是否为逐键延迟诊断（`--diagnose-input-latency`）进程。
    /// 只有这个进程会跳过「安全输入 / 密码框整轮放行」这类依赖系统全局状态的守卫，
    /// 否则锁屏或密码框获得焦点时测不到任何一次真实按键。生产进程永远为 false。
    public static let isHarness: Bool = CommandLine.arguments.contains("--diagnose-input-latency")

    /// NDJSON 输出路径（只在 isEnabled 时使用）。
    private static let outputPath: String? = {
        ProcessInfo.processInfo.environment["DURN_INPUT_LATENCY_PATH"]
    }()

    private static let processStart = DispatchTime.now().uptimeNanoseconds

    /// 进程内单调微秒时钟：只用 mach 绝对时间，不受系统时间调整影响。
    @inline(__always)
    public static func nowMicros() -> Double {
        // 先读 processStart 触发惰性初始化，再取当前时间：反过来会让首次调用
        // 产生一次 UInt64 下溢，时间和随之错乱。
        let start = processStart
        return Double(DispatchTime.now().uptimeNanoseconds &- start) / 1000.0
    }

    // MARK: - 记录模型

    public struct Stage: Codable, Equatable {
        public var name: String
        /// 相对本条记录起点（IMK handle 入口）的微秒数。
        public var us: Double
    }

    public struct KeyRecord: Codable {
        public var seq: Int
        public var kind: String
        /// 起点到本条记录收尾的总微秒数。
        public var totalUs: Double
        public var stages: [Stage]
        public var meta: [String: String]
    }

    private static let lock = NSLock()
    private static var stages: [Stage] = []
    private static var meta: [String: String] = [:]
    private static var startAt: Double = 0
    private static var active = false
    private static var seq = 0
    private static var records: [KeyRecord] = []
    private static var pendingLines: [Data] = []
    private static let maxInMemoryRecords = 20_000
    private static let flushQueue = DispatchQueue(
        label: "com.durn.input-latency.flush", qos: .utility)
    private static var didPrepareFile = false

    // MARK: - 采集 API

    /// 开始一条逐键记录。嵌套调用直接忽略（IMK 按键在主线程串行）。
    public static func startKey(_ label: String = "key") {
        guard isEnabled else { return }
        lock.lock()
        if active {
            lock.unlock()
            return
        }
        active = true
        stages.removeAll(keepingCapacity: true)
        meta.removeAll(keepingCapacity: true)
        startAt = nowMicros()
        stages.append(Stage(name: label, us: 0))
        lock.unlock()
    }

    /// 打一个阶段时间点（相对起点微秒）。未激活时是空操作。
    @inline(__always)
    public static func mark(_ name: String) {
        guard isEnabled else { return }
        lock.lock()
        if active { stages.append(Stage(name: name, us: nowMicros() - startAt)) }
        lock.unlock()
    }

    /// 元信息（长度 / 数量 / 布尔状态），绝不写入输入文本本身。
    public static func annotate(_ key: String, _ value: String) {
        guard isEnabled else { return }
        lock.lock()
        if active { meta[key] = value }
        lock.unlock()
    }

    /// 收尾：生成一条完整记录并异步落盘。
    public static func finishKey() {
        guard isEnabled else { return }
        lock.lock()
        guard active else { lock.unlock(); return }
        active = false
        seq += 1
        let record = KeyRecord(
            seq: seq,
            kind: stages.first?.name ?? "key",
            totalUs: nowMicros() - startAt,
            stages: stages,
            meta: meta)
        records.append(record)
        if records.count > maxInMemoryRecords {
            records.removeFirst(records.count - maxInMemoryRecords)
        }
        if outputPath != nil { enqueueLine(record) }
        lock.unlock()
    }

    /// 诊断 / 测试用：取出内存中的记录并清空。
    public static func takeRecords() -> [KeyRecord] {
        lock.lock()
        defer { lock.unlock() }
        let copy = records
        records.removeAll(keepingCapacity: true)
        return copy
    }

    // MARK: - 落盘

    /// 必须在 lock 内调用。
    private static func enqueueLine(_ record: KeyRecord) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)
        pendingLines.append(data)
        guard !isFlushing else { return }
        isFlushing = true
        flushQueue.async { drainPending() }
    }

    private static var isFlushing = false

    private static func drainPending() {
        lock.lock()
        let batch = pendingLines
        pendingLines.removeAll(keepingCapacity: true)
        isFlushing = false
        let path = outputPath
        lock.unlock()
        guard let path, !batch.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if !didPrepareFile {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            didPrepareFile = true
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        for line in batch { try? handle.write(contentsOf: line) }
    }
}

/// 百分位统计：报告与门禁共用同一口径，避免各处用不同的插值算法。
/// 数值单位是**微秒**（与探针时钟一致）；展示层再换算成毫秒。
public struct DurnLatencySummary: Codable, Equatable {
    public var count: Int
    public var p50Us: Double
    public var p95Us: Double
    public var p99Us: Double
    public var maxUs: Double
    public var meanUs: Double

    public static func summarize(_ values: [Double]) -> DurnLatencySummary {
        guard !values.isEmpty else {
            return DurnLatencySummary(count: 0, p50Us: 0, p95Us: 0, p99Us: 0,
                                      maxUs: 0, meanUs: 0)
        }
        let sorted = values.sorted()
        func percentile(_ fraction: Double) -> Double {
            let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
            return sorted[min(max(index, 0), sorted.count - 1)]
        }
        return DurnLatencySummary(
            count: sorted.count,
            p50Us: percentile(0.50),
            p95Us: percentile(0.95),
            p99Us: percentile(0.99),
            maxUs: sorted.last ?? 0,
            meanUs: sorted.reduce(0, +) / Double(sorted.count))
    }
}
