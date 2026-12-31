import AppKit
import Foundation
import InputMethodKit
import DurnInputService
import DurnProtocol

// MARK: - 控制器生命周期回放
//
// 会话级 replay（tests/replay/cases）只覆盖 InputSession 的按键语义；
// 本模式覆盖 InputMethodKit 的输入上下文生命周期：activate / deactivate /
// 宿主重建上下文 / 候选窗与组合串失同步。用例目录：tests/replay/lifecycle。
//
// 必须用 CFFIXED_USER_HOME 指向隔离目录运行：控制器会读写真实学习数据，
// 回放不能污染本机模型。

private struct LifecycleCase: Decodable {
    var caseID: String
    var description: String
    var steps: [LifecycleStep]

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case description, steps
    }
}

private struct LifecycleStep: Decodable {
    var op: String
    var controller: String?
    var field: String?
    var host: String?
    var text: String?
    /// `key` 步骤的按键名：`return` / `space` / `escape` / `tab` 或单个字符。
    var key: String?
    /// `key` 步骤的修饰键：shift / control / option / command。
    var modifiers: [String]?
    var newClient: Bool?
    var carryMarked: Bool?
    var expect: LifecycleExpectation?

    enum CodingKeys: String, CodingKey {
        case op, controller, field, host, text, key, modifiers, expect
        case newClient = "new_client"
        case carryMarked = "carry_marked"
    }
}

private struct LifecycleExpectation: Decodable {
    var handled: Bool?
    var composition: String?
    var committedNonEmpty: Bool?
    var hostMarked: String?
    var hostInserted: String?
    var panel: Bool?

    enum CodingKeys: String, CodingKey {
        case handled, composition, panel
        case committedNonEmpty = "committed_non_empty"
        case hostMarked = "host_marked"
        case hostInserted = "host_inserted"
    }
}

private struct LifecycleStepResult: Codable {
    var index: Int
    var op: String
    var controller: String?
    var field: String?
    var handled: Bool?
    var composition: String?
    var committedText: String?
    var hostMarked: String?
    var hostInserted: String?
    var panel: Bool?
    var failures: [String]
}

private struct LifecycleCaseResult: Codable {
    var caseID: String
    var description: String
    var passed: Bool
    var steps: [LifecycleStepResult]

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case description, passed, steps
    }
}

private struct LifecycleReport: Codable {
    var schema: String
    var cases: [LifecycleCaseResult]
    var summary: Summary

    struct Summary: Codable {
        var total: Int
        var passed: Int
        var failed: Int
    }
}

/// 一个输入框的替身：marked text 与插入文本都留在内存里，
/// 可以在「宿主重建上下文」时创建一个新 client 但沿用同一份 marked text。
private final class LifecycleClient: NSObject, IMKTextInput {
    let hostBundle: String
    let identifier: String
    private(set) var markedText = ""
    private(set) var imeInserted = ""
    private(set) var hostInserted = ""

    init(hostBundle: String, identifier: String, markedText: String = "") {
        self.hostBundle = hostBundle
        self.identifier = identifier
        self.markedText = markedText
    }

    func resetInserted() {
        imeInserted = ""
        hostInserted = ""
    }

    func hostDidInsert(_ text: String) {
        hostInserted += text
    }

    func hostDidDropMarkedText() {
        markedText = ""
    }

    /// 宿主重建输入上下文：新 client、同一份文本存储（marked text 还在）。
    func rebuilt(carryMarked: Bool) -> LifecycleClient {
        LifecycleClient(
            hostBundle: hostBundle,
            identifier: identifier + "#" + UUID().uuidString.prefix(4),
            markedText: carryMarked ? markedText : ""
        )
    }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        imeInserted += (string as? String) ?? ""
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? String) ?? ""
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

    func characterIndex(for point: NSPoint,
                        tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int {
        inMarkedRange?.pointee = true
        return (markedText as NSString).length
    }

    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle lineRect: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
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

    func bundleIdentifier() -> String! { hostBundle }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { CGWindowLevel(101) }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { identifier }
}

private final class LifecycleContext {
    let server: IMKServer
    var controllers: [String: DurnInputController] = [:]
    var clients: [String: LifecycleClient] = [:]
    var fields: [String: String] = [:]
    var lastHandled: Bool?

    init(server: IMKServer) { self.server = server }

    func controller(_ name: String) -> DurnInputController {
        if let existing = controllers[name] { return existing }
        let created = DurnInputController(server: server, delegate: nil, client: nil)!
        controllers[name] = created
        return created
    }

    func client(for field: String, step: LifecycleStep) {
        if clients[field] != nil {
            guard let host = step.host, fields[field] != host else { return }
            // 同一个 field 换了宿主 = 另一个应用里的同名输入框，重建 client。
            clients[field] = LifecycleClient(hostBundle: host, identifier: "\(host)#\(field)")
            fields[field] = host
            return
        }
        let host = step.host ?? ""
        clients[field] = LifecycleClient(hostBundle: host, identifier: "\(host)#\(field)")
        fields[field] = host
    }

    func client(_ field: String) -> LifecycleClient? { clients[field] }
}

private let keyCodes: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
    "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46
]

private func keyEvent(_ keyCode: UInt16, _ characters: String) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode
    )!
}

/// 特殊键的真实 keyCode 与 characters：回车/小键盘回车、空格、Esc、Tab，
/// 以及候选列焦点用的方向键与退格（审计探针要驱动第二列焦点）。
private let specialKeySemantics: [String: (UInt16, String)] = [
    "return": (36, "\r"),
    "enter": (76, "\r"),
    "space": (49, " "),
    "escape": (53, "\u{1b}"),
    "tab": (48, "\t"),
    "backspace": (51, "\u{8}"),
    "up": (126, "\u{F700}"),
    "down": (125, "\u{F701}"),
    "left": (123, "\u{F702}"),
    "right": (124, "\u{F703}")
]

private func modifierFlags(_ names: [String]) -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    for name in names {
        switch name {
        case "shift": flags.insert(.shift)
        case "control": flags.insert(.control)
        case "option": flags.insert(.option)
        case "command": flags.insert(.command)
        case "function": flags.insert(.function)
        case "capsLock", "caps_lock": flags.insert(.capsLock)
        default: break
        }
    }
    return flags
}

/// 带修饰键的真实 NSEvent：用于验证「控制层是否把组合键交还宿主」。
/// characters 取该组合实际会送达宿主的字符（Shift+Return 仍是 \r，Command+C 是 c）。
private func keyEvent(for name: String, modifiers: [String]) -> NSEvent? {
    let flags = modifierFlags(modifiers)
    let semantics: (UInt16, String)?
    if let special = specialKeySemantics[name] {
        semantics = special
    } else if name.count == 1, let character = name.first,
              let code = keyCodes[character] ?? keyCodes[Character(character.lowercased())] {
        semantics = (code, name)
    } else {
        semantics = nil
    }
    guard let (code, characters) = semantics else { return nil }
    return NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code
    )
}

/// 宿主在收到未消费按键后的真实行为模型：回车插入换行、可打印字符插入自身，
/// Command/Control 组合由宿主菜单处理、不插入文本。
private func hostInsertedText(for name: String, modifiers: [String]) -> String? {
    if modifiers.contains("command") || modifiers.contains("control") { return nil }
    if name == "return" || name == "enter" { return "\n" }
    if name == "space" { return " " }
    if name.count == 1 { return name }
    return nil
}

private func evaluate(_ expect: LifecycleExpectation,
                      context: LifecycleContext,
                      controller: DurnInputController?,
                      field: String?) -> [String] {
    var failures: [String] = []
    if let expected = expect.handled {
        let actual = context.lastHandled
        if actual != expected {
            failures.append("handled expected \(expected) got \(String(describing: actual))")
        }
    }
    if let expected = expect.composition {
        let actual = controller?.compositionForDiagnostics
        if actual != expected {
            failures.append("composition expected '\(expected)' got '\(actual ?? "nil")'")
        }
    }
    if let expected = expect.committedNonEmpty {
        let inserted = field.flatMap { context.client($0)?.imeInserted } ?? ""
        let actual = !inserted.isEmpty
        if actual != expected {
            failures.append("committed_non_empty expected \(expected) got \(actual) (text='\(inserted)')")
        }
    }
    if let expected = expect.hostMarked {
        let actual = field.flatMap { context.client($0)?.markedText }
        if actual != expected {
            failures.append("host_marked expected '\(expected)' got '\(actual ?? "nil")'")
        }
    }
    if let expected = expect.hostInserted {
        let actual = field.flatMap { context.client($0)?.hostInserted }
        if actual != expected {
            failures.append("host_inserted expected '\(expected)' got '\(actual ?? "nil")'")
        }
    }
    if let expected = expect.panel {
        let actual = controller?.isPanelVisibleForDiagnostics
        if actual != expected {
            failures.append("panel expected \(expected) got \(String(describing: actual))")
        }
    }
    return failures
}

private func run(_ step: LifecycleStep,
                 index: Int,
                 context: LifecycleContext) -> LifecycleStepResult {
    var failures: [String] = []
    var controller: DurnInputController?
    var client: LifecycleClient?
    let field = step.field

    switch step.op {
    case "activate":
        if let fieldName = step.field {
            context.client(for: fieldName, step: step)
            if step.newClient == true, let existing = context.client(fieldName) {
                let rebuilt = existing.rebuilt(carryMarked: step.carryMarked ?? true)
                context.clients[fieldName] = rebuilt
            }
            client = context.client(fieldName)
        }
        if let name = step.controller {
            controller = context.controller(name)
            if let client { controller?.activateServer(client) }
        }
    case "deactivate":
        if let fieldName = step.field { client = context.client(fieldName) }
        if let name = step.controller {
            controller = context.controller(name)
            if let client { controller?.deactivateServer(client) }
        }
    case "type":
        if let name = step.controller, let fieldName = step.field {
            controller = context.controller(name)
            client = context.client(fieldName)
            client?.resetInserted()
            context.lastHandled = nil
            for character in step.text ?? "" {
                guard let code = keyCodes[character], let client else { continue }
                let handled = controller?.handle(keyEvent(code, String(character)), client: client) ?? false
                context.lastHandled = handled
                if !handled { client.hostDidInsert(String(character)) }
            }
        }
    case "space":
        if let name = step.controller, let fieldName = step.field {
            controller = context.controller(name)
            client = context.client(fieldName)
            client?.resetInserted()
            let handled = controller?.handle(keyEvent(49, " "), client: client!) ?? false
            context.lastHandled = handled
            if !handled { client?.hostDidInsert(" ") }
        }
    case "key":
        // 带修饰键的单个按键：验证 Shift+Enter / Command+C / Command+V 这类
        // 「该不该让位给宿主」的控制层判定，而不是只测会话层。
        if let name = step.controller, let fieldName = step.field, let keyName = step.key {
            controller = context.controller(name)
            client = context.client(fieldName)
            client?.resetInserted()
            context.lastHandled = nil
            if let client, let event = keyEvent(for: keyName, modifiers: step.modifiers ?? []) {
                let handled = controller?.handle(event, client: client) ?? false
                context.lastHandled = handled
                if !handled,
                   let inserted = hostInsertedText(for: keyName, modifiers: step.modifiers ?? []) {
                    client.hostDidInsert(inserted)
                }
            } else {
                failures.append("key op cannot map key '\(keyName)'")
            }
        } else {
            failures.append("key op requires controller, field and key")
        }
    case "clear_host_marked_text":
        if let fieldName = step.field { context.client(fieldName)?.hostDidDropMarkedText() }
    case "assert":
        if let name = step.controller { controller = context.controller(name) }
        if let fieldName = step.field { client = context.client(fieldName) }
    default:
        failures.append("unknown op '\(step.op)'")
    }

    if step.op != "assert" {
        if let name = step.controller { controller = context.controller(name) }
        if let fieldName = step.field { client = context.client(fieldName) }
    }

    if let expect = step.expect {
        failures += evaluate(expect, context: context, controller: controller, field: field)
    }

    return LifecycleStepResult(
        index: index,
        op: step.op,
        controller: step.controller,
        field: field,
        handled: context.lastHandled,
        composition: controller?.compositionForDiagnostics,
        committedText: client?.imeInserted,
        hostMarked: client?.markedText,
        hostInserted: client?.hostInserted,
        panel: controller?.isPanelVisibleForDiagnostics,
        failures: failures
    )
}

private func loadCases(in directory: String) throws -> [LifecycleCase] {
    let urls = try FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: directory),
        includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    let decoder = JSONDecoder()
    return try urls.map { try decoder.decode(LifecycleCase.self, from: Data(contentsOf: $0)) }
}

/// 隔离目录里没有 settings.json 时写入出厂默认值。
/// 只写 CFFIXED_USER_HOME 指向的文件，不碰 UserDefaults，避免反过来污染开发机偏好。
func seedDefaultSettingsIfNeeded() {
    let url = DurnSettingsStore.settingsFileURL
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    do {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(DurnSettings.default).write(to: url, options: .atomic)
    } catch {
        FileHandle.standardError.write(
            ("durn-replay: 写入隔离默认设置失败: \(error)\n").data(using: .utf8) ?? Data())
    }
}

/// 入口：`durn-replay --lifecycle-cases <dir> [--filter <substr>] [--json <path>]`
func runLifecycleReplay(arguments: [String]) -> Int32 {
    guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else {
        FileHandle.standardError.write(
            "durn-replay: lifecycle replay 必须设置 CFFIXED_USER_HOME 指向隔离目录，避免写入真实学习数据\n"
                .data(using: .utf8) ?? Data())
        return 2
    }
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    // 偏好也要隔离：DurnSettingsStore 会从旧 UserDefaults 域迁移开发机真实设置
    // （例如精确快捷码自动展开 / 直通），同一用例会随本机设置漂移。
    // 隔离目录里先写一份出厂默认 settings.json，迁移逻辑就不会再把真实偏好搬进来。
    seedDefaultSettingsIfNeeded()
    let directory = value("--lifecycle-cases") ?? "tests/replay/lifecycle"
    let filter = value("--filter")

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    // 隔离连接名：IMKServer 用 bundleIdentifier 注册 NSConnection（<id>_Connection）。
    // 开发机通常已经装着正式输入法并常驻，同名注册会失败，随后所有按键都「不被处理」，
    // 看起来像回归、实际是跟宿主机生产实例抢连接。回放必须用独立 id。
    guard let server = IMKServer(name: "DurnLifecycleReplay-\(ProcessInfo.processInfo.processIdentifier)",
                                 bundleIdentifier: "com.durn.inputmethod.durn.replay.lifecycle") else {
        FileHandle.standardError.write("durn-replay: 无法创建 IMKServer\n".data(using: .utf8) ?? Data())
        return 2
    }

    do {
        var cases = try loadCases(in: directory)
        if let filter { cases = cases.filter { $0.caseID.contains(filter) } }
        var results: [LifecycleCaseResult] = []
        for item in cases {
            let context = LifecycleContext(server: server)
            var stepResults: [LifecycleStepResult] = []
            for (index, step) in item.steps.enumerated() {
                context.lastHandled = nil
                let result = run(step, index: index, context: context)
                stepResults.append(result)
            }
            let passed = stepResults.allSatisfy { $0.failures.isEmpty }
            results.append(LifecycleCaseResult(
                caseID: item.caseID,
                description: item.description,
                passed: passed,
                steps: stepResults
            ))
            let mark = passed ? "PASS" : "FAIL"
            print("\(mark)  \(item.caseID) - \(item.description)")
            if !passed {
                for step in stepResults where !step.failures.isEmpty {
                    for failure in step.failures {
                        print("      step \(step.index) \(step.op): \(failure)")
                    }
                }
            }
        }
        let passed = results.filter(\.passed).count
        let failed = results.count - passed
        print("summary: \(passed) passed, \(failed) failed")
        let report = LifecycleReport(
            schema: "durn.lifecycle-replay.v1",
            cases: results,
            summary: .init(total: results.count, passed: passed, failed: failed)
        )
        if let path = value("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: URL(fileURLWithPath: path))
        }
        return failed == 0 ? 0 : 1
    } catch {
        FileHandle.standardError.write(
            "durn-replay: lifecycle replay failed: \(error)\n".data(using: .utf8) ?? Data())
        return 2
    }
}
