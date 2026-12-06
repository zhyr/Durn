import Foundation

/// 主线程卡顿观测快照。只在显式开启时采样，默认零开销。
public struct DurnMainThreadStallReport: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var thresholdMs: Double
    public var samples: Int
    public var p50Ms: Double
    public var p99Ms: Double
    public var maxMs: Double
    public var slowCount: Int
}

/// 环境变量控制的主线程卡顿观测：
/// - `DURN_MAIN_THREAD_STALL_LOG=1` 开启；
/// - `DURN_MAIN_THREAD_STALL_MS` 慢事件阈值，默认 50ms；
/// - `DURN_MAIN_THREAD_STALL_REPORT` 退出时写 JSON 报告。
/// 只记录毫秒数，不接触输入内容、候选文本或用户数据。
public enum DurnMainThreadWatchdog {
    private static let lock = NSLock()
    private static var started = false
    private static var running = false
    private static var inFlight = false
    private static var samples: [Double] = []
    private static var slowCount = 0
    private static var thresholdMs: Double = 50
    private static var didInstallExitHook = false

    public static func startIfEnabled() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DURN_MAIN_THREAD_STALL_LOG"] == "1" else { return }
        start(thresholdMs: Double(environment["DURN_MAIN_THREAD_STALL_MS"] ?? "") ?? 50)
    }

    /// 诊断命令显式开启；生产路径只走 `startIfEnabled()`。
    public static func startForDiagnostics(thresholdMs: Double = 50) {
        start(thresholdMs: thresholdMs)
    }

    private static func start(thresholdMs: Double) {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        running = true
        self.thresholdMs = max(1, thresholdMs)
        lock.unlock()
        installExitHookIfNeeded()
        Thread.detachNewThread { probeLoop() }
    }

    private static func probeLoop() {
        while true {
            lock.lock()
            guard running else { lock.unlock(); return }
            // 主线程被卡住时不再堆积探针，只让一个在途探针测完整段停顿。
            let shouldProbe = !inFlight
            if shouldProbe { inFlight = true }
            lock.unlock()
            if shouldProbe {
                let start = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async {
                    let latency = Double(
                        DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    record(latency)
                    lock.lock()
                    inFlight = false
                    lock.unlock()
                }
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private static func record(_ latency: Double) {
        lock.lock()
        samples.append(latency)
        if samples.count > 20_000 {
            samples.removeFirst(samples.count - 20_000)
        }
        let threshold = thresholdMs
        let isSlow = latency > threshold
        if isSlow { slowCount += 1 }
        lock.unlock()
        if isSlow {
            DurnEventLog.record(String(
                format: "main thread stall %.1fms threshold=%.0fms", latency, threshold))
        }
    }

    public static func snapshot() -> DurnMainThreadStallReport {
        lock.lock()
        let values = samples.sorted()
        let enabled = started
        let threshold = thresholdMs
        let slow = slowCount
        lock.unlock()
        let p50 = percentile(values, 0.50)
        let p99 = percentile(values, 0.99)
        return DurnMainThreadStallReport(
            enabled: enabled, thresholdMs: threshold, samples: values.count,
            p50Ms: p50, p99Ms: p99, maxMs: values.last ?? 0, slowCount: slow)
    }

    public static func writeReportIfNeeded() {
        guard let path = ProcessInfo.processInfo.environment["DURN_MAIN_THREAD_STALL_REPORT"],
              !path.isEmpty else { return }
        let report = snapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { return }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
        return sorted[min(max(index, 0), sorted.count - 1)]
    }

    private static func installExitHookIfNeeded() {
        lock.lock()
        let needed = !didInstallExitHook
        didInstallExitHook = true
        lock.unlock()
        guard needed else { return }
        atexit { DurnMainThreadWatchdog.writeReportIfNeeded() }
    }
}
