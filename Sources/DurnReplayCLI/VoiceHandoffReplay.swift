import AppKit
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol

// MARK: - 语音 / 键盘交接回放
//
// 与 tests/Integration/VoiceDictationIntegrationTests.swift 的区别：
//   · 那里只在通知层核对「preview / insert 各几次」，宿主模型是追加式字符串；
//   · 这里用真实 `DurnInputController.handle(_:client:)` 按键路由，宿主是带
//     UTF-16 文本、selection、markedRange 与 replacementRange 的真实输入框模型，
//     因此能核对「光标位置、错字段写入、吞键、旧会话污染」这些运行时行为。
//
// 隔离要求与 lifecycle replay 一致：必须设置 CFFIXED_USER_HOME，
// 否则会写入开发机真实学习数据。

// MARK: - 宿主输入框模型

/// 一个真实的文本输入框替身：文本、选区、marked range 都是真状态，
/// `insertText` / `setMarkedText` 按 IMK 契约改写文本与光标，而不是简单追加。
final class VoiceReplayDocument {
    var text: String
    /// UTF-16 选区（location/length）。
    var selection: NSRange
    /// 当前 marked range；nil 表示没有未确认文本。
    var markedRange: NSRange?
    private(set) var insertCount = 0
    private(set) var inserted: [String] = []
    private(set) var markedWrites: [String] = []
    private(set) var trace: [String] = []

    func record(_ entry: String) {
        if trace.count < 40 { trace.append(entry) }
    }

    init(text: String = "", selection: NSRange? = nil) {
        self.text = text
        self.selection = selection ?? NSRange(location: (text as NSString).length, length: 0)
    }

    var nsText: NSString { text as NSString }

    var markedText: String {
        guard let range = markedRange, range.location != NSNotFound,
              NSMaxRange(range) <= nsText.length else { return "" }
        return nsText.substring(with: range)
    }

    func replace(_ range: NSRange, with value: String) {
        // 不能用 NSIntersectionRange：零长度选区会被判成 {0,0}，
        // 所有插入都会掉到文本开头，测出来的光标行为就是假的。
        let length = nsText.length
        let location = min(max(range.location, 0), length)
        let clamped = min(max(range.length, 0), length - location)
        text = nsText.replacingCharacters(in: NSRange(location: location, length: clamped),
                                         with: value)
    }

    func applyInsert(_ value: String, replacementRange: NSRange) -> NSRange {
        let target: NSRange
        if replacementRange.location != NSNotFound {
            target = replacementRange
        } else if let marked = markedRange {
            // IMK 契约：有未确认文本时，insertText 替换 marked range。
            target = marked
        } else {
            target = selection
        }
        replace(target, with: value)
        markedRange = nil
        let caret = target.location + (value as NSString).length
        selection = NSRange(location: caret, length: 0)
        insertCount += 1
        inserted.append(value)
        return NSRange(location: target.location, length: (value as NSString).length)
    }

    /// 宿主自身的输入（按键没有被输入法消费时）：只改文本，不计入「输入法上屏」。
    func applyHostInsert(_ value: String, replacementRange: NSRange) {
        let target: NSRange
        if replacementRange.location != NSNotFound {
            target = replacementRange
        } else if let marked = markedRange {
            target = marked
        } else {
            target = selection
        }
        replace(target, with: value)
        markedRange = nil
        selection = NSRange(location: target.location + (value as NSString).length, length: 0)
    }

    /// 宿主自身的退格（退格键没有被输入法消费时）：删光标前一个 UTF-16 单元。
    /// 只用于回放「用户修正」的宿主侧行为，不计入输入法上屏。
    func applyHostBackspace() {
        let length = nsText.length
        let caret = selection.length == 0 ? selection.location : NSMaxRange(selection)
        guard length > 0, caret > 0 else { return }
        replace(NSRange(location: caret - 1, length: 1), with: "")
        selection = NSRange(location: caret - 1, length: 0)
        markedRange = nil
    }

    func applyMarked(_ value: String, selectionRange: NSRange, replacementRange: NSRange) {
        let target: NSRange
        if replacementRange.location != NSNotFound {
            target = replacementRange
        } else if let marked = markedRange {
            target = marked
        } else {
            target = selection
        }
        replace(target, with: value)
        markedWrites.append(value)
        if value.isEmpty {
            markedRange = nil
            selection = NSRange(location: min(target.location, nsText.length), length: 0)
            return
        }
        let length = (value as NSString).length
        markedRange = NSRange(location: target.location, length: length)
        let caret = target.location + min(max(selectionRange.location, 0), length)
        selection = NSRange(location: caret, length: 0)
    }
}

final class VoiceReplayClient: NSObject, IMKTextInput {
    let hostBundle: String
    var identifier: String
    let document: VoiceReplayDocument

    init(hostBundle: String, identifier: String, document: VoiceReplayDocument) {
        self.hostBundle = hostBundle
        self.identifier = identifier
        self.document = document
    }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        let value = Self.plain(string)
        _ = document.applyInsert(value, replacementRange: replacementRange)
        document.record("insert '\(value)' repl=\(replacementRange) → text='\(document.text)' sel=\(document.selection)")
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        let value = Self.plain(string)
        document.applyMarked(value, selectionRange: selectionRange,
                             replacementRange: replacementRange)
        document.record("marked '\(value)' sel=\(selectionRange) repl=\(replacementRange) → text='\(document.text)' sel=\(document.selection) marked=\(String(describing: document.markedRange))")
    }

    private static func plain(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return ""
    }

    func selectedRange() -> NSRange { document.selection }

    func markedRange() -> NSRange {
        document.markedRange ?? NSRange(location: NSNotFound, length: 0)
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard range.location != NSNotFound,
              NSMaxRange(range) <= document.nsText.length else { return NSAttributedString(string: "") }
        return NSAttributedString(string: document.nsText.substring(with: range))
    }

    func length() -> Int { document.nsText.length }

    func characterIndex(for point: NSPoint,
                        tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int {
        inMarkedRange?.pointee = ObjCBool(document.markedRange != nil)
        return document.selection.location
    }

    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle lineRect: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 360, y: 520, width: 1, height: 20)
        return [:]
    }

    func validAttributesForMarkedText() -> [Any]! { [] }

    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        guard range.location != NSNotFound,
              NSMaxRange(range) <= document.nsText.length else { return "" }
        actualRange?.pointee = range
        return document.nsText.substring(with: range)
    }

    func firstRect(forCharacterRange aRange: NSRange,
                   actualRange: UnsafeMutablePointer<NSRange>!) -> NSRect {
        actualRange?.pointee = aRange
        return NSRect(x: 360, y: 520, width: 1, height: 20)
    }

    func bundleIdentifier() -> String! { hostBundle }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { CGWindowLevel(101) }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { identifier }
}

// MARK: - 可控 ASR 后端

/// 识别结果何时返回由用例显式决定：`stop()` 可以挂起在 continuation 上，
/// 直到用例调用 `release`，因此不需要 sleep 也能构造「停止后立刻打字」的交接窗口。
final class VoiceReplayBackend: DurnASRBackend {
    let identifier = "voice-replay"
    var status = DurnASRBackendStatus(
        identifier: "voice-replay", displayName: "回放听写",
        available: true, detail: "可控回放通道", binaryPath: nil, modelPath: nil)

    /// 非 nil 时 `stop()` 立刻返回该文本；nil 时挂起等待 `release`。
    var immediateStopResult: String?
    var immediateStopStatus = "onDevice"
    private(set) var stopEntered = false
    private(set) var cancelCalled = false
    private(set) var hasPendingStop = false

    private var onPartial: ((String) -> Void)?
    private var onFinal: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var continuation: CheckedContinuation<(transcript: String, asrStatus: String), Never>?
    private let lock = NSLock()

    private let audioURL: URL

    init(audioURL: URL) { self.audioURL = audioURL }

    func start(
        noteID: String,
        onPartial: @escaping (String) -> Void,
        onFinal: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onLevel: @escaping (Float) -> Void
    ) throws -> URL {
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onError = onError
        return audioURL
    }

    @MainActor
    func stop() async -> (transcript: String, asrStatus: String) {
        stopEntered = true
        if let immediateStopResult { return (immediateStopResult, immediateStopStatus) }
        markPending()
        return await withCheckedContinuation { continuation in
            store(continuation)
        }
    }

    private func markPending() {
        lock.lock(); hasPendingStop = true; lock.unlock()
    }

    private func store(_ continuation: CheckedContinuation<(transcript: String, asrStatus: String), Never>) {
        lock.lock(); self.continuation = continuation; lock.unlock()
    }

    @MainActor
    func cancel() { cancelCalled = true }

    /// 用例在主线程调用：把挂起的 `stop()` 放行，模拟识别结果真正返回。
    func release(_ transcript: String, status: String = "onDevice") {
        lock.lock()
        hasPendingStop = false
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: (transcript, status))
    }

    func emitPartial(_ text: String) { onPartial?(text) }
    func emitFinal(_ text: String) { onFinal?(text) }
    func emitError(_ message: String) { onError?(message) }
}

// MARK: - 用例基础设施

private final class VoiceScenarioReport {
    let caseID: String
    let title: String
    private(set) var failures: [String] = []
    private(set) var evidence: [String] = []
    private(set) var metrics: [String: Double] = [:]

    init(caseID: String, title: String) {
        self.caseID = caseID
        self.title = title
    }

    var passed: Bool { failures.isEmpty }

    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    func equal<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
        if actual != expected {
            failures.append("\(label): 期望 \(expected)，实际 \(actual)")
        }
    }

    func note(_ text: String) { evidence.append(text) }
    func metric(_ name: String, _ value: Double) { metrics[name] = value }
}

private struct VoiceScenarioResult: Codable {
    var caseID: String
    var title: String
    var passed: Bool
    var failures: [String]
    var evidence: [String]
    var metrics: [String: Double]

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case title, passed, failures, evidence, metrics
    }
}

private struct VoiceHandoffReport: Codable {
    var schema: String
    var cases: [VoiceScenarioResult]
    var summary: Summary

    struct Summary: Codable {
        var total: Int
        var passed: Int
        var failed: Int
        /// 回放层延迟（毫秒），不是设备端体验：用于发现数量级退化。
        var latencies: [String: Double]
    }

    enum CodingKeys: String, CodingKey {
        case schema, cases, summary
    }
}

/// 一次听写会话的可控装配：真实控制器 + 真实会话单例 + 可控后端 + 真实宿主模型。
private final class VoiceScenarioHarness {
    let report: VoiceScenarioReport
    let session = DurnVoiceInputSession.shared
    let root: URL
    let store: DurnRecorderStore
    let server: IMKServer
    var controllers: [DurnInputController] = []
    var observers: [NSObjectProtocol] = []

    init(caseID: String, title: String, server: IMKServer) throws {
        self.report = VoiceScenarioReport(caseID: caseID, title: title)
        self.server = server
        self.root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-voice-handoff-\(caseID)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.store = DurnRecorderStore(rootURL: root)
    }

    var backend: VoiceReplayBackend?

    func install(stopTimeout: TimeInterval = 2,
                 backendFactory: @escaping (DurnASRRouter.Resolution) -> DurnASRBackend) {
        session.exitVoiceMode()
        session.capabilityOverride = DurnRecorderCapability(
            microphoneStatus: "已授权", microphoneAuthorized: true,
            speechStatus: "已授权", speechAuthorized: true,
            inputDeviceNames: ["内置麦克风"], onDeviceASRAvailable: true,
            asrLocaleAvailable: true, storageWritable: true)
        let status = DurnASRBackendStatus(
            identifier: "system", displayName: "回放听写", available: true,
            detail: "回放通道", binaryPath: nil, modelPath: nil)
        session.resolutionOverride = DurnASRRouter.Resolution(
            backend: status, system: status, local: status, route: "system", reason: "回放直连")
        session.recorderStore = store
        session.stopTimeout = stopTimeout
        session.backendFactory = backendFactory
    }

    func makeBackend() -> VoiceReplayBackend {
        let audio = root.appendingPathComponent("audio-\(UUID().uuidString).wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data())
        let backend = VoiceReplayBackend(audioURL: audio)
        self.backend = backend
        return backend
    }

    func makeController(client: VoiceReplayClient) -> DurnInputController {
        // 不通过 init 传 client：IMKServer 只接受自己的代理对象。
        let controller = DurnInputController(server: server, delegate: nil, client: nil)!
        controller.replayClientOverride = client
        // 回放进程的前台应用是终端；把「前台应用」固定成宿主，才能验证上屏路径。
        controller.frontmostBundleProvider = { client.hostBundle }
        controllers.append(controller)
        return controller
    }

    func tearDown() {
        session.exitVoiceMode()
        session.capabilityOverride = nil
        session.resolutionOverride = nil
        session.backendFactory = nil
        session.recorderStore = DurnRecorderStore()
        session.stopTimeout = 8
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: 事件与等待

    @discardableResult
    func pump(_ limit: TimeInterval = 3, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return condition()
    }

    func toggleVoice() {
        NotificationCenter.default.post(name: DurnVoiceInputActions.toggleNotification, object: nil)
        _ = pump { session.isActive }
    }

    /// Esc / 悬浮条「取消」：丢弃本次还没上屏的内容。
    func cancelVoice() {
        NotificationCenter.default.post(name: DurnVoiceInputActions.exitNotification, object: nil)
        _ = pump { !session.isActive }
    }

    /// 真实按键路由：命中控制器返回 true；未命中则由宿主按普通文本插入。
    @discardableResult
    func type(_ characters: String, to client: VoiceReplayClient,
              controller: DurnInputController, shift: Bool = false) -> Bool {
        var handled = false
        for character in characters {
            let code = VoiceHandoffKeyMap.code(for: character)
            let upper = character.isUppercase
            let event = VoiceHandoffKeyMap.event(
                keyCode: code, characters: String(character),
                shift: shift || upper)
            handled = controller.handle(event, client: client)
            if !handled {
                client.document.applyHostInsert(String(character),
                                                replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        return handled
    }

    @discardableResult
    func pressKey(_ name: String, to client: VoiceReplayClient,
                  controller: DurnInputController) -> Bool {        guard let (code, characters) = VoiceHandoffKeyMap.special(name) else { return false }
        let event = VoiceHandoffKeyMap.event(keyCode: code, characters: characters, shift: false)
        let handled = controller.handle(event, client: client)
        if !handled {
            let inserted: String? = (name == "return" || name == "enter") ? "\n"
                : name == "space" ? " " : nil
            if let inserted {
                client.document.applyHostInsert(inserted,
                                                replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        return handled
    }

    /// Caps Lock 中英互切：真实事件是 flagsChanged，不是 keyDown。
    @discardableResult
    func pressCapsLock(to client: VoiceReplayClient, controller: DurnInputController) -> Bool {
        let event = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: [.capsLock],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 57)!
        return controller.handle(event, client: client)
    }
}

private enum VoiceHandoffKeyMap {
    static let codes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
        "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46
    ]

    static func code(for character: Character) -> UInt16 {
        codes[Character(character.lowercased())] ?? 0
    }

    static func special(_ name: String) -> (UInt16, String)? {
        switch name {
        case "return": return (36, "\r")
        case "enter": return (76, "\r")
        case "space": return (49, " ")
        case "escape": return (53, "\u{1b}")
        case "tab": return (48, "\t")
        default: return nil
        }
    }

    static func event(keyCode: UInt16, characters: String, shift: Bool) -> NSEvent {
        var flags: NSEvent.ModifierFlags = []
        if shift { flags.insert(.shift) }
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)!
    }
}

// MARK: - 用例

func runVoiceHandoffReplay(arguments: [String]) -> Int32 {
    guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else {
        FileHandle.standardError.write(
            "durn-replay: voice handoff replay 必须设置 CFFIXED_USER_HOME 指向隔离目录\n"
                .data(using: .utf8) ?? Data())
        return 2
    }
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    let filter = value("--filter")
    // 与 lifecycle replay 同口径：隔离目录里先落一份出厂默认设置，
    // 防止 DurnSettingsStore 把开发机真实偏好迁移进来导致用例漂移。
    seedDefaultSettingsIfNeeded()

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    // 与 lifecycle replay 同样：连接名必须与宿主机常驻的正式输入法隔离。
    guard let server = IMKServer(name: "DurnVoiceHandoffReplay-\(ProcessInfo.processInfo.processIdentifier)",
                                 bundleIdentifier: "com.durn.inputmethod.durn.replay.voice") else {
        FileHandle.standardError.write("durn-replay: 无法创建 IMKServer\n".data(using: .utf8) ?? Data())
        return 2
    }

    let cases: [(String, String, (IMKServer) throws -> VoiceScenarioResult)] = [
        ("voice_normal_handoff", "语音 → 键盘 → 语音的正常交接", scenarioNormalHandoff),
        ("voice_quick_handoff", "停止后立刻打字：不吞键、不覆盖、有序提交", scenarioQuickHandoff),
        ("voice_caret_middle_insert", "光标中间插入：前后哨兵与光标都不跳", scenarioCaretMiddle),
        ("voice_cross_field", "跨字段：旧结果绝不写进新字段", scenarioCrossField),
        ("voice_session_race", "会话竞争：旧回调不得污染新会话", scenarioSessionRace),
        ("voice_edge_keys", "边界按键：Esc / 重复回调 / 失败路径 / 快速启停", scenarioEdgeKeys),
        ("voice_stop_timeout", "识别超时：失败路径不破坏已确认文本，下一轮可继续", scenarioStopTimeout),
        ("voice_focus_and_mode", "失焦 / 重新激活 / 模式切换 / 中文候选不受影响", scenarioFocusAndMode),
        ("voice_insert_target", "上屏目标：宿主换标识仍写入，切到别的应用绝不写入", scenarioInsertTarget)
    ]

    var results: [VoiceScenarioResult] = []
    for (caseID, title, body) in cases {
        if let filter, !caseID.contains(filter) { continue }
        do {
            let result = try body(server)
            results.append(result)
            print("\(result.passed ? "PASS" : "FAIL")  \(result.caseID) - \(result.title)")
            for failure in result.failures {
                print("      \(failure)")
            }
            if !result.passed {
                for note in result.evidence { print("      · \(note)") }
            }
        } catch {
            results.append(VoiceScenarioResult(
                caseID: caseID, title: title, passed: false,
                failures: ["用例执行异常：\(error)"], evidence: [], metrics: [:]))
            print("FAIL  \(caseID) - \(title)")
            print("      用例执行异常：\(error)")
        }
    }

    let passed = results.filter(\.passed).count
    let failed = results.count - passed
    // 回放层延迟分位：P50 / P95。仅用于同机前后对比，不代表设备端真实手感。
    func percentile(_ name: String, _ p: Double) -> Double? {
        let values = results.compactMap { $0.metrics[name] }.sorted()
        guard !values.isEmpty else { return nil }
        let index = min(values.count - 1, max(0, Int((Double(values.count - 1) * p).rounded())))
        return values[index]
    }
    var latencies: [String: Double] = [:]
    for key in ["first_preview_ms", "stop_to_insert_ms", "timeout_settle_ms"] {
        if let p50 = percentile(key, 0.5) { latencies["\(key).p50"] = p50 }
        if let p95 = percentile(key, 0.95) { latencies["\(key).p95"] = p95 }
    }
    for (key, value) in latencies.sorted(by: { $0.key < $1.key }) {
        print(String(format: "latency(harmes) %@ = %.2fms", key, value))
    }
    print("summary: \(passed) passed, \(failed) failed")
    let report = VoiceHandoffReport(
        schema: "durn.voice-handoff-replay.v2",
        cases: results,
        summary: .init(total: results.count, passed: passed, failed: failed, latencies: latencies))
    if let path = value("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(report).write(to: URL(fileURLWithPath: path))
    }
    return failed == 0 ? 0 : 1
}

// MARK: 用例 1：正常交接

private func scenarioNormalHandoff(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "normal", title: "正常交接", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let document = VoiceReplayDocument(text: "前缀｜", selection: NSRange(location: 3, length: 0))
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#1", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)
    harness.report.note("激活后 text='\(document.text)' sel=\(document.selection) marked='\(document.markedText)'")
    // ① 第一段语音
    harness.toggleVoice()
    harness.report.note("进入听写后 text='\(document.text)' sel=\(document.selection) marked='\(document.markedText)'")
    harness.report.check(harness.session.isActive, "按下语音热键后必须进入听写")
    harness.report.check(harness.session.isRecording, "按下语音热键后必须立刻开始录音")
    backend.emitPartial("请把 main.ts 里的")
    let previewStarted = Date()
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("main.ts") }
    harness.report.metric("first_preview_ms", Date().timeIntervalSince(previewStarted) * 1000)
    harness.report.equal(controller.voicePreviewForDiagnostics, "请把 main.ts 里的", "预览必须出现在悬浮条")
    harness.report.equal(document.text, "前缀｜", "听写过程中不能改动输入框（marked text 会被宿主提交成重复文本）")

    backend.immediateStopResult = "请把 main.ts 里的"
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.inserted.count, 1, "一次听写只能上屏一次")
    harness.report.equal(document.text, "前缀｜请把 main.ts 里的", "上屏文本必须落在光标处")

    // ② 键盘补标识符（真实按键路由）
    harness.type("fooBar", to: client, controller: controller)
    harness.report.note("键盘补完组合串='\(controller.compositionForDiagnostics)'")
    // ③ 第二段语音：进入听写时必须把未上屏的组合串按原样落定
    backend.immediateStopResult = "改名为 getUserID，然后更新 README 文件"
    harness.toggleVoice()
    backend.emitPartial("改名为 getUserID，然后更新 README 文件")
    let secondStop = Date()
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.metric("stop_to_insert_ms", Date().timeIntervalSince(secondStop) * 1000)

    let expected = "前缀｜请把 main.ts 里的fooBar改名为 getUserID，然后更新 README 文件"
    harness.report.equal(document.text, expected,
                         "内容顺序 / 大小写 / 标点必须与说话顺序一致")
    harness.report.check(document.text.contains("fooBar"), "手打标识符必须原样保留")
    harness.report.check(document.text.contains("getUserID"), "语音标识符必须保留大小写")
    harness.report.check(document.text.contains("README"), "专名必须保留原样")
    harness.report.equal(document.selection.location, (expected as NSString).length,
                         "光标必须停在整段文本末尾")
    harness.report.equal(document.markedRange == nil, true, "上屏后不能残留 marked text")

    if !harness.report.passed {
        for line in document.trace { harness.report.note(line) }
    }
    return result(from: harness.report)
}

// MARK: 用例 2：停止后立刻打字

private func scenarioQuickHandoff(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "quick", title: "快速交接", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let document = VoiceReplayDocument(text: "")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#quick", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    harness.toggleVoice()
    backend.emitPartial("把状态")
    _ = harness.pump { controller.voicePreviewForDiagnostics == "把状态" }

    // 停止语音，但识别结果还没回来
    let stopStarted = Date()
    harness.pressKey("return", to: client, controller: controller)
    harness.report.check(harness.pump { backend.stopEntered }, "回车必须触发停止录音")
    harness.report.check(harness.session.isStopping, "识别未返回时必须处于「正在收尾」状态")
    harness.report.check(backend.hasPendingStop, "后端必须真的挂起在识别中")

    // 识别窗口内立刻键入标识符：不得吞键
    harness.type("fooBar", to: client, controller: controller)
    harness.report.note("识别窗口内宿主 marked='\(document.markedText)' 文本='\(document.text)' 预览='\(controller.voicePreviewForDiagnostics)'")

    backend.release("把状态改成 ready")
    let settleStart = Date()
    let settled = harness.pump { !harness.session.isActive }
    harness.report.metric("stop_to_settle_ms", Date().timeIntervalSince(stopStarted) * 1000)
    harness.report.metric("release_to_settle_ms", Date().timeIntervalSince(settleStart) * 1000)
    harness.report.metric("stop_to_insert_ms", Date().timeIntervalSince(stopStarted) * 1000)
    harness.report.check(settled, "识别返回后必须收尾")
    harness.report.equal(document.inserted.count, 1, "一次语音只能上屏一次")

    // 缓冲的按键必须在语音文本之后按顺序补上，不能丢、不能乱序
    harness.type("", to: client, controller: controller)
    harness.pressKey("return", to: client, controller: controller)
    let expected = "把状态改成 readyfooBar"
    harness.report.equal(document.text, expected,
                         "快速交接必须保持「语音先说、键盘后打」的顺序且不吞键")
    harness.report.check(!document.text.contains("fooBar把状态"),
                         "键盘输入不能插到语音内容前面")
    harness.report.check(!document.text.contains("把状态改成 ready把状态"),
                         "不能重复上屏")

    return result(from: harness.report)
}

// MARK: 用例 3：光标中间插入

private func scenarioCaretMiddle(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "caret", title: "光标中间插入", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    // 光标位于 A 段与 B 段之间
    let document = VoiceReplayDocument(text: "AAA<<>>BBB", selection: NSRange(location: 5, length: 0))
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#caret", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    harness.toggleVoice()
    backend.emitPartial("中间这段")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("中间这段") }
    backend.immediateStopResult = "中间这段"
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "AAA<<中间这段>>BBB", "语音必须插在光标处，前后哨兵完整")
    harness.report.equal(document.selection.location, 5 + ("中间这段" as NSString).length,
                         "光标必须停在插入内容之后，不能跳回上一段")

    // 接着在中间继续打字 + 第二段语音
    harness.type("getUserID", to: client, controller: controller)
    backend.immediateStopResult = "继续补充"
    harness.toggleVoice()
    backend.emitPartial("继续补充")
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    let expected = "AAA<<中间这段getUserID继续补充>>BBB"
    harness.report.equal(document.text, expected,
                         "连续两段中间插入必须保持顺序、哨兵与大小写")
    harness.report.equal(document.selection.location, ("AAA<<中间这段getUserID继续补充" as NSString).length,
                         "第二段上屏后光标必须仍在中间位置之后")

    return result(from: harness.report)
}

// MARK: 用例 4：跨字段

private func scenarioCrossField(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "cross", title: "跨字段", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let docA = VoiceReplayDocument(text: "字段A｜")
    let clientA = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#A", document: docA)
    let controllerA = harness.makeController(client: clientA)
    controllerA.activateServer(clientA)

    harness.toggleVoice()
    backend.emitPartial("A 的识别中")
    _ = harness.pump { controllerA.voicePreviewForDiagnostics.contains("A 的识别中") }
    harness.report.note("字段 A 预览='\(controllerA.voicePreviewForDiagnostics)'")

    // 识别还没返回时用户在字段 A 里按了「完成」：识别挂起
    harness.pressKey("return", to: clientA, controller: controllerA)
    harness.report.check(harness.pump { backend.hasPendingStop }, "字段 A 的识别必须挂起")

    // 切到字段 B：即使宿主漏发 deactivate（Electron 常见），也只能有一个控制器写入
    let docB = VoiceReplayDocument(text: "字段B｜")
    let clientB = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#B", document: docB)
    let controllerB = harness.makeController(client: clientB)
    controllerB.activateServer(clientB)
    _ = harness.pump(0.2) { false }

    backend.release("A 的最终结果")
    _ = harness.pump { !harness.session.isActive }

    harness.report.check(!docB.inserted.contains(where: { $0.contains("A 的最终结果") }),
                         "字段 A 的识别结果绝不能写进字段 B")
    harness.report.equal(docB.text, "字段B｜", "字段 B 的内容必须完全不受影响")
    harness.report.equal(docB.inserted.count, 0, "字段 B 不能收到任何上屏")
    harness.report.check(!docA.inserted.contains(where: { $0.contains("A 的最终结果") })
                         || docA.inserted.count == 1,
                         "字段 A 最多收到一次自己的识别结果")
    harness.report.equal(docA.markedText, "", "切走字段后 A 里不得残留预览")

    // B 继续输入与听写都必须正常
    harness.type("barBaz", to: clientB, controller: controllerB)
    harness.report.note("字段 B 组合串='\(controllerB.compositionForDiagnostics)'")
    harness.report.check(docB.text == "字段B｜" || docB.text.hasPrefix("字段B｜"),
                         "字段 B 的文本不能被打乱")

    return result(from: harness.report)
}

// MARK: 用例 5：会话竞争

private func scenarioSessionRace(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "race", title: "会话竞争", server: server)
    defer { harness.tearDown() }
    let firstBackend = harness.makeBackend()
    harness.install { _ in firstBackend }

    let document = VoiceReplayDocument(text: "")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#race", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    // ① 旧会话：停止挂起
    harness.toggleVoice()
    firstBackend.emitPartial("旧会话")
    harness.pressKey("return", to: client, controller: controller)
    harness.report.check(harness.pump { firstBackend.hasPendingStop }, "旧会话必须挂起在识别中")

    // ② 取消旧会话，立刻开始新会话（新后端）
    let secondBackend = harness.makeBackend()
    harness.session.backendFactory = { _ in secondBackend }
    harness.cancelVoice()
    harness.report.check(!harness.session.isActive, "取消后必须退出旧会话")
    harness.toggleVoice()                                   // 新会话
    harness.report.check(harness.session.isActive, "取消后必须能立刻开始新会话")
    harness.report.check(harness.session.isRecording, "新会话必须真的在录音")

    // ③ 释放旧回调：旧 partial / 旧 finished 都不能碰新会话
    firstBackend.emitPartial("旧会话迟到结果")
    firstBackend.release("旧会话迟到结果")
    _ = harness.pump(0.4) { false }
    harness.report.check(harness.session.isActive,
                         "旧会话的迟到结果不能结束 / 取消新会话")
    harness.report.check(document.markedText != "旧会话迟到结果",
                         "旧会话的迟到预览不能写进新会话的宿主")
    harness.report.check(!document.inserted.contains(where: { $0.contains("旧会话迟到结果") }),
                         "旧会话的迟到结果不能上屏")

    secondBackend.emitPartial("新会话内容")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("新会话内容") }
    secondBackend.immediateStopResult = "新会话内容"
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "新会话内容", "新会话必须完整上屏且只上屏一次")

    return result(from: harness.report)
}

// MARK: 用例 6：边界按键

private func scenarioEdgeKeys(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "edge", title: "边界按键", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let document = VoiceReplayDocument(text: "已有文本")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#edge", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    // ① Esc 取消：不上屏，已确认文本不受影响
    harness.toggleVoice()
    backend.emitPartial("不该上屏")
    harness.pressKey("escape", to: client, controller: controller)
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "已有文本", "Esc 取消不能改写已确认文本")
    harness.report.equal(document.inserted.count, 0, "Esc 取消不能上屏")

    // ② 失败路径：识别失败不能破坏已有文本
    backend.immediateStopStatus = "error"
    backend.immediateStopResult = ""
    harness.toggleVoice()
    backend.emitError("识别失败")
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "已有文本", "识别失败不能破坏已确认文本")

    // ③ 重复回调：同一 final 重复两次只上屏一次
    backend.immediateStopStatus = "onDevice"
    backend.immediateStopResult = "重复回调"
    harness.toggleVoice()
    backend.emitFinal("重复回调")
    backend.emitFinal("重复回调")
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.inserted.count, 1, "重复回调只能上屏一次")
    harness.report.equal(document.text, "已有文本重复回调", "重复回调不能重复写入")

    // ④ 快速多次启停：结束态必须干净，不残留 marked text / 不重复上屏
    for _ in 0..<2 {
        backend.immediateStopResult = "快速"
        harness.toggleVoice()
        harness.toggleVoice()
        _ = harness.pump { !harness.session.isActive }
    }
    harness.report.equal(document.text, "已有文本重复回调快速快速", "连续快速启停必须各上屏一次且顺序正确")
    harness.report.equal(document.markedRange == nil, true, "快速启停后不能残留 marked text")

    // ⑤ 普通键盘输入与中文候选不受影响
    let before = document.text
    harness.type("ab", to: client, controller: controller)
    harness.report.note("普通键盘组合串='\(controller.compositionForDiagnostics)'")
    harness.pressKey("escape", to: client, controller: controller)
    harness.report.equal(document.text, before, "取消组合串不得破坏已上屏文本")

    return result(from: harness.report)
}

// MARK: 用例 7：识别超时

private func scenarioStopTimeout(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "timeout", title: "识别超时", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install(stopTimeout: 0.4) { _ in backend }

    let document = VoiceReplayDocument(text: "已确认文本｜")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#timeout", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    harness.toggleVoice()
    backend.emitPartial("超时前的预览")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("超时前") }
    harness.pressKey("return", to: client, controller: controller)
    harness.report.check(harness.pump { backend.stopEntered }, "回车必须触发停止")

    let started = Date()
    let settled = harness.pump(3) { !harness.session.isActive }
    harness.report.metric("timeout_settle_ms", Date().timeIntervalSince(started) * 1000)
    harness.report.check(settled, "识别超时必须自己收尾，不能永远停在收尾中")
    harness.report.equal(document.inserted.count, 1, "超时但已有预览时只上屏一次（保住说过的字）")
    harness.report.equal(document.text, "已确认文本｜超时前的预览",
                         "超时上屏的必须是预览全文，不能重复也不能改写前面的已确认文本")
    harness.report.equal(document.markedText, "", "超时后不能残留 marked text")
    harness.report.check(!harness.session.isStopping, "超时后不能卡在「正在收尾」状态")

    // 没有任何预览时超时：不上屏、不动已确认文本
    harness.toggleVoice()
    harness.pressKey("return", to: client, controller: controller)
    harness.report.check(harness.pump { backend.hasPendingStop }, "第二轮停止必须挂起")
    harness.report.check(harness.pump(3) { !harness.session.isActive }, "空结果超时也必须收尾")
    harness.report.equal(document.text, "已确认文本｜超时前的预览",
                         "空结果超时不能改写已上屏文本")
    harness.report.equal(document.inserted.count, 1, "空结果超时不能额外上屏")

    // 下一轮听写必须立刻可用
    backend.immediateStopResult = "超时后的下一轮"
    harness.toggleVoice()
    backend.emitPartial("超时后的下一轮")
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "已确认文本｜超时前的预览超时后的下一轮",
                         "超时之后下一轮语音必须能正常上屏")
    return result(from: harness.report)
}

// MARK: 用例 8：失焦 / 重新激活 / 模式切换

private func scenarioFocusAndMode(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "focus", title: "失焦与模式", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let document = VoiceReplayDocument(text: "焦点文本")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc", identifier: "doc#focus", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    // ① 听写中失焦：取消、清预览、已确认文本不动
    harness.toggleVoice()
    backend.emitPartial("失焦前的预览")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("失焦前") }
    controller.deactivateServer(client)
    _ = harness.pump(0.3) { false }
    harness.report.check(!harness.session.isActive, "失焦必须取消本轮听写")
    harness.report.equal(document.markedText, "", "失焦后不能残留预览（宿主会把它当真实文本提交）")
    harness.report.equal(document.text, "焦点文本", "失焦不能改写已确认文本")
    harness.report.equal(document.inserted.count, 0, "失焦不能触发上屏")

    // ② 重新激活后键盘输入照常
    controller.activateServer(client)
    harness.type("ab", to: client, controller: controller)
    harness.report.note("重新激活后组合串='\(controller.compositionForDiagnostics)'")
    harness.pressKey("escape", to: client, controller: controller)
    harness.report.equal(document.text, "焦点文本", "重新激活后取消组合串不得破坏文本")

    // ③ 中文候选不受听写影响：与从未用过听写的对照控制器比较
    let controlDocument = VoiceReplayDocument(text: "")
    let controlClient = VoiceReplayClient(
        hostBundle: "com.durn.replay.doc", identifier: "doc#control", document: controlDocument)
    let control = harness.makeController(client: controlClient)
    control.activateServer(controlClient)
    harness.type("nihao", to: controlClient, controller: control)
    harness.pressKey("space", to: controlClient, controller: control)
    let controlText = controlDocument.text
    harness.report.note("对照控制器 nihao+空格='\(controlText)'")

    harness.type("nihao", to: client, controller: controller)
    harness.pressKey("space", to: client, controller: controller)
    let voiceSideText = String(document.text.dropFirst("焦点文本".count))
    harness.report.note("听写侧 nihao+空格='\(voiceSideText)'")
    harness.report.equal(voiceSideText, controlText, "听写不能改变中文候选与空格选词的行为")
    harness.report.check(voiceSideText != "nihao ", "中文态空格必须选词，不能落成字面空格")
    control.deactivateServer(controlClient)

    // ④ 听写中 Caps Lock 切模式：取消听写、模式翻转、无残留
    let modeBefore = controller.modeForDiagnostics
    harness.toggleVoice()
    backend.emitPartial("模式切换时的预览")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("模式切换") }
    harness.pressCapsLock(to: client, controller: controller)
    _ = harness.pump(0.5) { !harness.session.isActive }
    harness.report.check(!harness.session.isActive, "听写中切模式必须取消听写")
    harness.report.equal(document.markedText, "", "切模式不能留下听写预览")
    harness.report.check(controller.modeForDiagnostics != modeBefore, "Caps Lock 必须真正切换输入模式")
    return result(from: harness.report)
}

// MARK: 用例 9：上屏目标

private func scenarioInsertTarget(_ server: IMKServer) throws -> VoiceScenarioResult {
    let harness = try VoiceScenarioHarness(caseID: "target", title: "上屏目标", server: server)
    defer { harness.tearDown() }
    let backend = harness.makeBackend()
    harness.install { _ in backend }

    let document = VoiceReplayDocument(text: "")
    let client = VoiceReplayClient(hostBundle: "com.durn.replay.doc",
                                   identifier: "doc#original", document: document)
    let controller = harness.makeController(client: client)
    controller.activateServer(client)

    // ① Chromium / Electron 会在听写过程中换 client 标识：必须照样写进同一个输入框。
    harness.toggleVoice()
    backend.emitPartial("目标文本")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("目标文本") }
    client.identifier = "doc#changed-by-host"
    backend.immediateStopResult = "目标文本"
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.inserted.count, 1,
                         "宿主换 client 标识不能导致语音结果丢失")
    harness.report.equal(document.text, "目标文本", "文本必须写进开始听写时的输入框")
    harness.report.equal(document.markedText, "", "上屏后不能残留 marked text")

    // ② 真的切到别的应用：绝不把结果写进当前应用（也不能写回旧字段造成串台）。
    controller.frontmostBundleProvider = { "com.other.app" }
    harness.toggleVoice()
    backend.emitPartial("不该写入别的应用")
    _ = harness.pump { controller.voicePreviewForDiagnostics.contains("不该写入") }
    backend.immediateStopResult = "不该写入别的应用"
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.inserted.count, 1, "切到别的应用后不能上屏")
    harness.report.equal(document.text, "目标文本", "别的应用里的语音文本不能被写回旧输入框")

    // ③ 回到原应用：下一轮恢复正常
    controller.frontmostBundleProvider = { "com.durn.replay.doc" }
    backend.immediateStopResult = "恢复写入"
    harness.toggleVoice()
    backend.emitPartial("恢复写入")
    harness.toggleVoice()
    _ = harness.pump { !harness.session.isActive }
    harness.report.equal(document.text, "目标文本恢复写入", "回到原应用后必须能继续正常上屏")
    harness.report.equal(document.inserted.count, 2, "只有同一应用的两次听写可以上屏")
    return result(from: harness.report)
}

private func result(from report: VoiceScenarioReport) -> VoiceScenarioResult {
    VoiceScenarioResult(
        caseID: report.caseID, title: report.title, passed: report.passed,
        failures: report.failures, evidence: report.evidence, metrics: report.metrics)
}
