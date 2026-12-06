import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnRuntime
import DurnSession

/// 冷启动 / 切换到 Durn 时的同步初始化耗时自检（无预热，原始基线）。
public struct DurnStartupDiagnosticsReport: Codable, Equatable {
    public var engineColdInitMs: Double
    public var runtimeInitMs: Double
    public var sessionBuildMs: Double
    public var firstQueryMs: Double
    public var totalMs: Double
    public var engineAvailable: Bool
    public var firstCandidate: String
    public var dictionaryPath: String
    public var note: String

    public init(
        engineColdInitMs: Double,
        runtimeInitMs: Double,
        sessionBuildMs: Double,
        firstQueryMs: Double,
        totalMs: Double,
        engineAvailable: Bool,
        firstCandidate: String,
        dictionaryPath: String,
        note: String
    ) {
        self.engineColdInitMs = engineColdInitMs
        self.runtimeInitMs = runtimeInitMs
        self.sessionBuildMs = sessionBuildMs
        self.firstQueryMs = firstQueryMs
        self.totalMs = totalMs
        self.engineAvailable = engineAvailable
        self.firstCandidate = firstCandidate
        self.dictionaryPath = dictionaryPath
        self.note = note
    }
}

/// 预热 A/B 测量：模拟「进程启动 → 用户按下首键」之间间隔 delayMs，
/// 后台预热与该间隔并行；delayMs 之后首次访问引擎还需阻塞多久 = 用户感知卡顿。
public struct DurnStartupWarmedReport: Codable, Equatable {
    public var delayMs: Int
    public var engineReadyAtMs: Double      // 后台预热完成时刻（相对进程启动），-1 表示首键访问前未完成
    public var remainingEngineBlockMs: Double
    public var runtimeInitMs: Double
    public var sessionBuildMs: Double
    public var firstQueryMs: Double
    public var perceivedTotalMs: Double     // 首键按下后用户实际等待 = remaining + runtime + session + firstQuery
    public var engineAvailable: Bool
    public var firstCandidate: String
    public var note: String

    public init(
        delayMs: Int,
        engineReadyAtMs: Double,
        remainingEngineBlockMs: Double,
        runtimeInitMs: Double,
        sessionBuildMs: Double,
        firstQueryMs: Double,
        perceivedTotalMs: Double,
        engineAvailable: Bool,
        firstCandidate: String,
        note: String
    ) {
        self.delayMs = delayMs
        self.engineReadyAtMs = engineReadyAtMs
        self.remainingEngineBlockMs = remainingEngineBlockMs
        self.runtimeInitMs = runtimeInitMs
        self.sessionBuildMs = sessionBuildMs
        self.firstQueryMs = firstQueryMs
        self.perceivedTotalMs = perceivedTotalMs
        self.engineAvailable = engineAvailable
        self.firstCandidate = firstCandidate
        self.note = note
    }
}

public enum DurnStartupDiagnostics {
    // MARK: - 生产预热入口

    /// 进程启动早期调用：在后台队列触发 `DurnNativeEngine.shared` 冷加载
    /// （mmap 54MB durn-base.ddb + 建索引，冷态约 1.2s），与 IMKServer 创建、
    /// 首帧渲染并行，使首个控制器 `makeSession` 命中已预热的共享实例。
    /// 失败不抛错：`makeSession` 仍会兜底同步访问 `.shared`，且引擎不可用时回落 PinyinEngine。
    public static func prewarmEngine() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = DurnNativeEngine.shared.isAvailable
        }
    }

    // MARK: - 测量

    /// 测量一次冷启动同步链路（无预热）。调用方应保证本进程首次访问这些共享资源。
    @discardableResult
    public static func probe() -> DurnStartupDiagnosticsReport {
        let totalStart = CFAbsoluteTimeGetCurrent()

        let engineStart = CFAbsoluteTimeGetCurrent()
        let engine = DurnNativeEngine.shared
        _ = engine.isAvailable
        let engineColdInitMs = (CFAbsoluteTimeGetCurrent() - engineStart) * 1000

        let pipeline = measurePipeline(engine: engine)

        let totalMs = (CFAbsoluteTimeGetCurrent() - totalStart) * 1000
        let dictPath = DurnNativeEngine.resolveDictionaryURL()?.path ?? "(missing)"
        let report = DurnStartupDiagnosticsReport(
            engineColdInitMs: round(engineColdInitMs * 1000) / 1000,
            runtimeInitMs: round(pipeline.runtimeMs * 1000) / 1000,
            sessionBuildMs: round(pipeline.sessionMs * 1000) / 1000,
            firstQueryMs: round(pipeline.firstQueryMs * 1000) / 1000,
            totalMs: round(totalMs * 1000) / 1000,
            engineAvailable: engine.isAvailable,
            firstCandidate: pipeline.firstCandidate,
            dictionaryPath: dictPath,
            note: engine.isAvailable ? "ok" : "engine unavailable"
        )
        FileHandle.standardError.write(
            "[durn-startup] engine=\(report.engineColdInitMs)ms runtime=\(report.runtimeInitMs)ms session=\(report.sessionBuildMs)ms firstQuery=\(report.firstQueryMs)ms total=\(report.totalMs)ms available=\(engine.isAvailable)\n".data(using: .utf8) ?? Data()
        )
        return report
    }

    /// 预热效果测量：后台立即开始预热，主线程睡眠 delayMs 模拟「启动→首键」间隔，
    /// 然后测量首键路径还需阻塞多久。每个 delayMs 必须用**新进程**运行（保证引擎冷态）。
    public static func probeWarmed(delayMs: Int) -> DurnStartupWarmedReport {
        let t0 = CFAbsoluteTimeGetCurrent()
        let readyLock = NSLock()
        var readyAt: Double = -1

        DispatchQueue.global(qos: .userInitiated).async {
            _ = DurnNativeEngine.shared.isAvailable
            let t = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            readyLock.lock(); readyAt = t; readyLock.unlock()
        }

        // 模拟进程启动到用户按下首键之间的间隔：预热在此期间与 IMK/首帧并行。
        Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0)

        // 首键触发控制器 init → makeSession → 首次访问 .shared。
        // 若预热已完成则几乎不阻塞；未完成则阻塞剩余部分（static let 初始化线程安全）。
        let accessStart = CFAbsoluteTimeGetCurrent()
        let engine = DurnNativeEngine.shared
        let remaining = (CFAbsoluteTimeGetCurrent() - accessStart) * 1000

        let pipeline = measurePipeline(engine: engine)
        let perceived = remaining + pipeline.runtimeMs + pipeline.sessionMs + pipeline.firstQueryMs

        readyLock.lock(); let ready = readyAt; readyLock.unlock()
        let report = DurnStartupWarmedReport(
            delayMs: delayMs,
            engineReadyAtMs: round(ready * 1000) / 1000,
            remainingEngineBlockMs: round(remaining * 1000) / 1000,
            runtimeInitMs: round(pipeline.runtimeMs * 1000) / 1000,
            sessionBuildMs: round(pipeline.sessionMs * 1000) / 1000,
            firstQueryMs: round(pipeline.firstQueryMs * 1000) / 1000,
            perceivedTotalMs: round(perceived * 1000) / 1000,
            engineAvailable: engine.isAvailable,
            firstCandidate: pipeline.firstCandidate,
            note: engine.isAvailable ? "ok" : "engine unavailable"
        )
        FileHandle.standardError.write(
            "[durn-startup-warmed] delay=\(delayMs)ms ready@=\(report.engineReadyAtMs)ms remainingBlock=\(report.remainingEngineBlockMs)ms perceived=\(report.perceivedTotalMs)ms available=\(engine.isAvailable)\n".data(using: .utf8) ?? Data()
        )
        return report
    }

    // MARK: - 私有

    private struct Pipeline {
        let runtimeMs: Double
        let sessionMs: Double
        let firstQueryMs: Double
        let firstCandidate: String
    }

    private static func measurePipeline(engine: DurnNativeEngine) -> Pipeline {
        let runtimeStart = CFAbsoluteTimeGetCurrent()
        let runtime = DurnRuntime.shared
        let runtimeMs = (CFAbsoluteTimeGetCurrent() - runtimeStart) * 1000

        let sessionStart = CFAbsoluteTimeGetCurrent()
        let settings = DurnSettingsStore().load()
        var configuration = SessionConfiguration.applying(settings)
        configuration.outputScript = .simplified
        configuration.mode = .chinese
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            englishEngine: PinyinEngine(),
            candidateManager: runtime?.candidateManager ?? CandidateManager(),
            selectionPolicy: SelectionRankingStore.load(),
            continuousInput: ContinuousInputStore.load()
        )
        let sessionMs = (CFAbsoluteTimeGetCurrent() - sessionStart) * 1000

        let queryStart = CFAbsoluteTimeGetCurrent()
        let output = session.handle(KeyInput(key: "n"))
        let firstQueryMs = (CFAbsoluteTimeGetCurrent() - queryStart) * 1000
        let firstCandidate = output.candidates.first?.content.primary ?? ""

        return Pipeline(runtimeMs: runtimeMs, sessionMs: sessionMs, firstQueryMs: firstQueryMs, firstCandidate: firstCandidate)
    }
}
