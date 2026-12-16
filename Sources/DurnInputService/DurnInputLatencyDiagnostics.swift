import AppKit
import Carbon
import Foundation
import InputMethodKit
import DurnCore

/// 逐键端到端延迟诊断：驱动**真实**的 `DurnInputController.handle` + `CandidatePanel`，
/// 只把「宿主侧 marked text 落地」替换成同协议的本地桩客户端。
///
/// 为什么用本地桩而不是脚本敲真宿主：
/// 1. 真实宿主链路需要把本进程装成系统输入法（/Library/Input Methods + 注销重登），
///    装完就没法保证测的是当前工作区这份二进制；
/// 2. `IMKTextInput.setMarkedText` 在真实链路里是「投递 Carbon 事件给宿主」的异步调用，
///    输入法侧只承担投递成本；桩客户端测到的正是输入法侧这段成本，不会假装测了宿主绘制。
/// 面板、窗口、WindowServer、字体度量、布局与绘制全部是真实 AppKit 路径。
public struct DurnInputLatencyReport: Codable {
    public struct StageStat: Codable {
        public var name: String
        public var p50Ms: Double
        public var p95Ms: Double
        public var p99Ms: Double
        public var maxMs: Double
        public var meanMs: Double
        public var count: Int
    }

    public var conclusion: String
    public var keys: Int
    public var rounds: Int
    public var intervalMs: Double
    public var firstKeyMs: Double
    public var firstKeyStages: [StageStat]
    public var stages: [StageStat]
    public var panelResizedKeys: Int
    public var tracePath: String?
    public var panelVisible: Bool
    public var candidatesNonEmpty: Bool
    /// 选词策略规模与「逐候选提权查询」的直接微基准：
    /// 用真实用户数据对 40 个词各查一次 boost()，再关闭同音跨串泛化复测同一批词。
    public var policyRecords: Int
    public var boost40Ms: Double
    public var boost40NoHomophoneMs: Double
}

/// 宿主输入客户端桩：记录 marked text 与插入次数，不做任何跨进程等待。
final class DurnLatencyStubClient: NSObject, IMKTextInput {
    private(set) var markedText: String = ""
    private(set) var insertedText: String = ""
    private(set) var markedUpdates = 0

    func insertText(_ string: Any!, replacementRange: NSRange) {
        insertedText += (string as? String) ?? ""
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? String) ?? ""
        markedUpdates += 1
    }

    func selectedRange() -> NSRange {
        NSRange(location: (markedText as NSString).length, length: 0)
    }

    func markedRange() -> NSRange {
        markedText.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: 0, length: (markedText as NSString).length)
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        NSAttributedString(string: markedText)
    }

    func length() -> Int { (markedText as NSString).length }

    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int {
        inMarkedRange?.pointee = true
        return (markedText as NSString).length
    }

    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle lineRect: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
        // 与真实宿主同样给出「1pt 宽 + 行高」的插入点矩形。
        lineRect?.pointee = NSRect(x: 360, y: 520, width: 1, height: 20)
        return [:]
    }

    func validAttributesForMarkedText() -> [Any]! { [] }

    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        actualRange?.pointee = range
        return markedText
    }

    func firstRect(forCharacterRange aRange: NSRange,
                   actualRange: UnsafeMutablePointer<NSRange>!) -> NSRect {
        actualRange?.pointee = aRange
        return NSRect(x: 360, y: 520, width: 1, height: 20)
    }

    func bundleIdentifier() -> String! { "com.durn.latency.harness" }

    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { CGWindowLevel(101) }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "durn-latency-harness" }
}

public enum DurnInputLatencyDiagnostics {
    private static let letterKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        " ": 49
    ]

    private static func keyEvent(_ character: Character) -> NSEvent? {
        let code = character == " " ? 49 : (letterKeyCodes[character] ?? 0)
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil,
            characters: String(character), charactersIgnoringModifiers: String(character),
            isARepeat: false, keyCode: code)
    }

    /// 主入口。所有参数来自环境变量，默认值即文档里的基线口径。
    public static func probe() -> DurnInputLatencyReport {
        let rounds = Int(ProcessInfo.processInfo.environment["DURN_LAT_ROUNDS"] ?? "") ?? 12
        let intervalMs = Double(ProcessInfo.processInfo.environment["DURN_LAT_INTERVAL_MS"] ?? "") ?? 80
        let words = (ProcessInfo.processInfo.environment["DURN_LAT_WORDS"] ?? "")
            .split(separator: ",").map(String.init).filter { !$0.isEmpty }
        let inputs = words.isEmpty
            ? ["nihao", "shurufa", "woaini", "jintiantianqi", "women"]
            : words

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()

        let client = DurnLatencyStubClient()
        // 独立连接名：不与已安装的输入法抢同一个 Mach 服务。
        let server = IMKServer(name: "DurnLatencyHarness_Connection",
                               bundleIdentifier: "com.durn.inputmethod.durn")
        // IMKInputController 的 init 会校验 client 是否为 IMKServer 的真实连接代理，
        // 因此构造时传 nil，桩客户端只在 handle(event, client:) 里显式传入。
        guard let controller = DurnInputController(server: server, delegate: nil, client: nil) else {
            return DurnInputLatencyReport(
                conclusion: "FAIL: DurnInputController 初始化失败（IMKServer 不可用）",
                keys: 0, rounds: 0, intervalMs: intervalMs, firstKeyMs: 0,
                firstKeyStages: [], stages: [], panelResizedKeys: 0,
                tracePath: nil, panelVisible: false, candidatesNonEmpty: false,
                policyRecords: 0, boost40Ms: 0, boost40NoHomophoneMs: 0)
        }
        // 让控制器完成激活语义（等同用户切到该输入框）。
        controller.activateServer(client)

        // 首键冷路径：默认模拟生产（启动期已预热引擎），DURN_LAT_COLD=1 时跳过预热，
        // 复现「未预热就打字」的最坏情况。
        let skipPrewarm = ProcessInfo.processInfo.environment["DURN_LAT_COLD"] == "1"
        if !skipPrewarm {
            DurnStartupDiagnostics.prewarmEngine()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        }
        var firstKeyStages: [DurnInputLatencyTrace.Stage] = []
        var firstKeyUs: Double = 0
        let firstCharacter: Character = inputs[0].first ?? "n"
        if let event = keyEvent(firstCharacter) {
            DurnInputLatencyTrace.startKey("cold.key")
            _ = controller.handle(event, client: client)
            DurnInputLatencyTrace.finishKey()
        }
        if let coldRecord = DurnInputLatencyTrace.takeRecords().first(where: { $0.kind == "cold.key" }) {
            firstKeyStages = coldRecord.stages
            firstKeyUs = coldRecord.totalUs
        }
        // 冷键留下的组合串清掉，避免影响后续轮次口径。
        controller.commitComposition(client)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        var keyCount = 0
        for round in 0..<max(1, rounds) {
            let word = inputs[round % inputs.count]
            for character in word {
                guard let event = keyEvent(character) else { continue }
                keyCount += 1
                _ = controller.handle(event, client: client)
                // 与真实打字节奏一致：键间隔里主线程能跑完整 RunLoop 提交与重绘。
                RunLoop.main.run(until: Date().addingTimeInterval(intervalMs / 1000))
            }
            // 空格上屏：这条路径同样在用户可感知的关键链路上。
            if let space = keyEvent(" ") {
                _ = controller.handle(space, client: client)
                RunLoop.main.run(until: Date().addingTimeInterval(intervalMs / 1000))
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let records = DurnInputLatencyTrace.takeRecords()
        let keyRecords = records.filter { $0.kind == "key" }

        func stats(_ name: String, values: [Double]) -> DurnInputLatencyReport.StageStat {
            let summary = DurnLatencySummary.summarize(values)
            return DurnInputLatencyReport.StageStat(
                name: name,
                p50Ms: summary.p50Us / 1000, p95Ms: summary.p95Us / 1000,
                p99Ms: summary.p99Us / 1000, maxMs: summary.maxUs / 1000,
                meanMs: summary.meanUs / 1000, count: summary.count)
        }

        var order: [String] = []
        var values: [String: [Double]] = [:]
        for record in keyRecords {
            // 用相邻阶段差分，得到每一段自己的耗时。
            var previousUs: Double = 0
            for stage in record.stages {
                let delta = stage.us - previousUs
                previousUs = stage.us
                if values[stage.name] == nil {
                    values[stage.name] = []
                    order.append(stage.name)
                }
                values[stage.name]?.append(delta)
            }
        }
        let stageStats = order.compactMap { name -> DurnInputLatencyReport.StageStat? in
            guard let list = values[name], !list.isEmpty else { return nil }
            return stats(name, values: list)
        }
        let totals = keyRecords.map(\.totalUs)

        var firstKeyStats: [DurnInputLatencyReport.StageStat] = []
        var previousUs: Double = 0
        for stage in firstKeyStages {
            let delta = stage.us - previousUs
            previousUs = stage.us
            firstKeyStats.append(stats(stage.name, values: [delta]))
        }
        firstKeyStats.append(stats("cold.total", values: [firstKeyUs]))

        let resized = keyRecords.filter { $0.meta["panelResized"] == "1" }.count
        // 最后一个键往往是空格上屏（meta 里没有候选数），不能拿它代表整轮是否渲染过候选。
        let maxCandidates = keyRecords.compactMap { $0.meta["candidates"].flatMap(Int.init) }.max() ?? 0
        let candidatesNonEmpty = maxCandidates > 0
        // 选词策略微基准：真实用户记录 + 真实 boost() 调用，直接量化「逐候选提权」成本。
        let policy = SelectionRankingStore.load()
        let policyWords = Array(policy.records.keys.compactMap { key -> String? in
            guard let separator = key.firstIndex(of: "|") else { return nil }
            return String(key[key.index(after: separator)...])
        }.prefix(40))
        func measureBoosts(_ policy: SelectionRankingPolicy) -> Double {
            guard !policyWords.isEmpty else { return 0 }
            var best = Double.greatestFiniteMagnitude
            for _ in 0..<3 {
                let start = DurnInputLatencyTrace.nowMicros()
                for word in policyWords { _ = policy.boost(input: "nihao", word: word) }
                best = min(best, (DurnInputLatencyTrace.nowMicros() - start) / 1000)
            }
            return best
        }
        var plainPolicy = policy
        plainPolicy.parameters.homophoneGeneralization = 0
        let boostAll = measureBoosts(policy)
        let boostNoHomophone = measureBoosts(plainPolicy)
        let conclusion: String
        if keyRecords.isEmpty {
            conclusion = "FAIL: 未采到逐键记录（DURN_INPUT_LATENCY_LOG 未开启？）"
        } else if !candidatesNonEmpty {
            conclusion = "FAIL: 候选为空，未走到真实候选窗渲染"
        } else {
            conclusion = "PASS: 逐键链路与候选窗渲染均真实执行"
        }
        let report = DurnInputLatencyReport(
            conclusion: conclusion,
            keys: keyCount,
            rounds: max(1, rounds),
            intervalMs: intervalMs,
            firstKeyMs: firstKeyUs / 1000,
            firstKeyStages: firstKeyStats,
            stages: stageStats + [stats("key.total", values: totals)],
            panelResizedKeys: resized,
            tracePath: ProcessInfo.processInfo.environment["DURN_INPUT_LATENCY_PATH"],
            panelVisible: controller.isPanelVisibleForDiagnostics,
            candidatesNonEmpty: candidatesNonEmpty,
            policyRecords: policy.records.count,
            boost40Ms: boostAll,
            boost40NoHomophoneMs: boostNoHomophone
        )
        return report
    }
}
