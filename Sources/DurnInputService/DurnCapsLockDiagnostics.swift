import Foundation
import AppKit
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// K-037 自检：Caps Lock 中英互切必须真实发生在事件层、会话层与宿主 marked text 三层。
// 不构造窗口、不发网络请求；固定候选集只作为「输入数据」用来验证 ScriptNormalizer
// 的英文硬约束，报告里用 engineStubUsed 如实标注，绝不冒充真实词库。

public struct DurnCapsLockDiagnosticsReport: Codable, Equatable {
    public var healthy: Bool
    public var lastError: String
    /// 逐帧重放 flagsChanged：每项是 "场景|判定"。
    public var flagSequence: [String]
    public var capsOnEdgeFires: Bool
    public var capsOffEdgeFires: Bool
    public var duplicateFlagsIgnored: Bool
    public var shiftEdgeSwitchesWhenEnabled: Bool
    public var shiftWithCapsOnStillWorks: Bool
    public var shiftReleaseDoesNotSwitch: Bool
    public var shiftDisabledByDefault: Bool
    public var controlBlocksShiftShortcut: Bool
    /// IMK 事件订阅是否真的包含 flagsChanged。父类默认只声明 keyDown，
    /// 没有这一项，Caps Lock 根本到不了 handleFlagsChanged（本次实机故障的根因）。
    public var flagsChangedEventsRecognized: Bool

    public var compositionBefore: String
    public var candidatesBefore: Int
    public var compositionAfter: String
    public var rawCompositionAfter: String
    public var candidatesAfter: Int
    public var stateAfter: String
    public var modeAfter: String
    public var outputScriptAfter: String
    public var markedTextAfterSwitch: String
    public var markedTextWasCleared: Bool

    public var englishCandidateTexts: [String]
    public var englishCandidatesAllASCII: Bool
    public var chineseCandidateFiltered: Bool
    public var englishCommittedText: String

    public var capsLockLetter: String
    public var shiftLetter: String
    public var capsLockLetterIsLowercase: Bool
    public var shiftLetterIsUppercase: Bool
    public var capsLockModifierRemoved: Bool

    public var secondSwitchMode: String
    public var secondSwitchOutputScript: String
    public var toggleRoundTrip: Bool

    public var systemCapabilityChecks: [String]
    public var systemCapabilityDisabled: Bool
    public var legacyShortcutOptionRemoved: Bool
    public var legacyJSONFallback: String
    public var quickTranslateHotKeyWithCapsOn: Bool
    public var engineStubUsed: Bool
}

/// 固定候选集：故意同时给汉字与 ASCII，用来真验证 `.english` 归一化过滤汉字。
private final class DurnCapsLockProbeEngine: InputEngine {
    let identifier = "diagnostic.capslock"
    let isAvailable = true
    var statusMessage: String { "诊断固定候选集（非真实词库）" }

    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] {
        let words = ["你好", "汉字", "hello", "help"]
        return words.enumerated().prefix(limit).map { index, word in
            Candidate(
                candidateID: "cand_caps_\(index)_\(word)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, secondary: "probe"),
                metadata: CandidateMetadata(source: "diagnostic.capslock", languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .prefix, trigger: request.input,
                                      score: 0.9 - Double(index) * 0.05),
                ranking: CandidateRanking(priority: 50)
            )
        }
    }

    func reset() {}
}

public enum DurnCapsLockDiagnostics {
    private static func state(_ caps: Bool, _ shift: Bool = false,
                              _ other: Bool = false) -> DurnCapsLockFlagState {
        DurnCapsLockFlagState(capsLock: caps, shift: shift, otherFunctionalModifiers: other)
    }

    private static func flagsReplay() -> (report: [String], values: [String: Bool]) {
        let idle = state(false)
        let capsOn = state(true)
        let capsOnShift = state(true, true)
        let shiftOnly = state(false, true)
        let shiftControl = state(false, true, true)
        var sequence: [String] = []

        func step(_ label: String, _ previous: DurnCapsLockFlagState,
                  _ current: DurnCapsLockFlagState, enabled: Bool = true) -> DurnCapsLockSwitchReason {
            let reason = DurnCapsLockPolicy.decide(previous: previous, current: current,
                                                   shiftShortcutEnabled: enabled)
            sequence.append("\(label)|\(reason.rawValue)")
            return reason
        }

        let onEdge = step("caps off→on", idle, capsOn)
        let duplicate = step("same caps level re-delivered", capsOn, capsOn)
        let shiftWithCaps = step("shift down while caps lit", capsOn, capsOnShift)
        let offEdge = step("caps on→off", capsOnShift, idle)
        let shiftPlain = step("shift down (caps off)", idle, shiftOnly)
        let shiftRelease = step("shift up", shiftOnly, idle)
        let shiftDisabled = step("shift but shortcut disabled", idle, shiftOnly, enabled: false)
        let controlHeld = step("control+shift held", idle, shiftControl)

        let values: [String: Bool] = [
            "capsOnEdgeFires": onEdge == .capsLock,
            "capsOffEdgeFires": offEdge == .capsLock,
            "duplicateFlagsIgnored": duplicate == .none,
            "shiftEdgeSwitchesWhenEnabled": shiftPlain == .shiftShortcut,
            "shiftWithCapsOnStillWorks": shiftWithCaps == .shiftShortcut,
            "shiftReleaseDoesNotSwitch": shiftRelease == .none,
            "shiftDisabledByDefault": shiftDisabled == .none,
            "controlBlocksShiftShortcut": controlHeld == .none
        ]
        return (sequence, values)
    }

    private static func capabilityChecks() -> (checks: [String], disabled: Bool) {
        var checks: [String] = []
        func record(_ label: String, _ dict: [AnyHashable: Any]?) {
            guard let dict, let raw = dict["TICapsLockLanguageSwitchCapable"] else { return }
            let isOn = (raw as? NSNumber)?.boolValue ?? (raw as? String == "true")
            checks.append("\(label)=\(isOn ? "true" : "false")")
        }
        record("Bundle.main", Bundle.main.infoDictionary as [AnyHashable: Any]?)
        if let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"] {
            record("packaging/Info.plist", NSDictionary(contentsOfFile: root + "/packaging/Info.plist") as? [AnyHashable: Any])
            record("dist/Durn.app/Contents/Info.plist",
                   NSDictionary(contentsOfFile: root + "/dist/Durn.app/Contents/Info.plist") as? [AnyHashable: Any])
        }
        let disabled = !checks.isEmpty && checks.allSatisfy { $0.hasSuffix("false") }
        return (checks, disabled)
    }

    public static func probe() -> DurnCapsLockDiagnosticsReport {
        let replay = flagsReplay()
        let v = replay.values

        // ① 真实会话：先造一个「正在输入中文」的脏状态，再按 Caps Lock。
        let probeEngine = DurnCapsLockProbeEngine()
        let session = InputSession(chineseEngine: probeEngine, englishEngine: probeEngine)
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        let compositionBefore = session.composition
        let candidatesBefore = session.candidates.count

        let output = session.switchToFreshMode(.english, chineseOutputScript: .simplified)
        // 必须在第二次切换之前采样：会话是唯一状态真源，事后读会拿到中文态的脚本。
        let outputScriptAfter = session.configuration.outputScript.rawValue
        var markedText = "<not-called>"
        var insertedText = ""
        let written = DurnCapsLockHostSync.apply(
            output,
            setMarkedText: { markedText = $0 },
            insertText: { insertedText = $0 })

        // ② 英文态继续打字：候选必须全 ASCII，汉字候选被 ScriptNormalizer 过滤。
        for character in "hel" { _ = session.handle(KeyInput(key: String(character))) }
        let englishCandidateTexts = session.candidates.map(\.content.primary)
        let allASCII = englishCandidateTexts.allSatisfy { ScriptNormalizer.isASCII($0) }
        let chineseFiltered = !englishCandidateTexts.contains("你好")
            && !englishCandidateTexts.contains("汉字")
        let englishCommitted = session.handle(KeyInput(key: "return")).committedText ?? ""

        // ③ 事件层：Caps Lock 灯亮时字母按正常大小写；Shift 仍出大写。
        let capsSnapshot = DurnKeyEventSnapshot(
            keyCode: 0, characters: "A", charactersIgnoringModifiers: "a",
            modifiers: [.capsLock], mode: .english)
        let capsKey = DurnInputController.keyInput(for: capsSnapshot)
        let shiftSnapshot = DurnKeyEventSnapshot(
            keyCode: 0, characters: "A", charactersIgnoringModifiers: "a",
            modifiers: [.shift], mode: .english)
        let shiftKey = DurnInputController.keyInput(for: shiftSnapshot)

        // ④ 再按一次：回中文，输出脚本恢复用户原本的简 / 繁偏好。
        let second = session.switchToFreshMode(.chinese, chineseOutputScript: .traditional)
        let roundTrip = second.mode == .chinese
            && session.configuration.outputScript == .traditional
            && session.composition.isEmpty

        // ⑤ 配置真源：旧 .capsLock 选项已移除，历史 JSON 安全回退不丢整套偏好。
        let removed = !DurnModeSwitchShortcut.allCases.contains(where: { $0.rawValue == "capsLock" })
        var fallback = "decode-failed"
        if let data = try? JSONEncoder().encode(DurnSettings.default),
           var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            object["modeSwitchShortcut"] = "capsLock"
            if let legacy = try? JSONSerialization.data(withJSONObject: object),
               let decoded = try? JSONDecoder().decode(DurnSettings.self, from: legacy) {
                fallback = decoded.modeSwitchShortcut.rawValue
            }
        }

        // ⑥ Caps Lock 灯亮不能让 K-039 的四个快捷键失效。
        let hotKeyWorks = DurnHotKeyCatalog.all.allSatisfy { id in
            let binding = DurnHotKeyCatalog.binding(id)
            let bits = binding.modifierBits | KeyEventModifiers.capsLock.rawValue
            let snapshot = DurnKeyEventSnapshot(
                keyCode: binding.keyCode, characters: nil,
                charactersIgnoringModifiers: nil,
                modifiers: KeyEventModifiers(rawValue: bits), mode: .english)
            return DurnHotKeyCatalog.resolve(snapshot) == id
        }

        let capability = capabilityChecks()
        // 订阅掩码直接读生产控制器使用的常量，保证诊断与真实事件路由同源。
        let recognized = DurnInputController.recognizedEventMask.contains(.flagsChanged)
            && DurnInputController.recognizedEventMask.contains(.keyDown)

        var report = DurnCapsLockDiagnosticsReport(
            healthy: false, lastError: "", flagSequence: replay.report,
            capsOnEdgeFires: v["capsOnEdgeFires"] ?? false,
            capsOffEdgeFires: v["capsOffEdgeFires"] ?? false,
            duplicateFlagsIgnored: v["duplicateFlagsIgnored"] ?? false,
            shiftEdgeSwitchesWhenEnabled: v["shiftEdgeSwitchesWhenEnabled"] ?? false,
            shiftWithCapsOnStillWorks: v["shiftWithCapsOnStillWorks"] ?? false,
            shiftReleaseDoesNotSwitch: v["shiftReleaseDoesNotSwitch"] ?? false,
            shiftDisabledByDefault: v["shiftDisabledByDefault"] ?? false,
            controlBlocksShiftShortcut: v["controlBlocksShiftShortcut"] ?? false,
            flagsChangedEventsRecognized: recognized,
            compositionBefore: compositionBefore,
            candidatesBefore: candidatesBefore,
            compositionAfter: output.composition,
            rawCompositionAfter: session.rawComposition,
            candidatesAfter: output.candidates.count,
            stateAfter: output.state.rawValue,
            modeAfter: output.mode.rawValue,
            outputScriptAfter: outputScriptAfter,
            markedTextAfterSwitch: markedText,
            markedTextWasCleared: markedText.isEmpty && written.isEmpty && insertedText.isEmpty,
            englishCandidateTexts: englishCandidateTexts,
            englishCandidatesAllASCII: allASCII,
            chineseCandidateFiltered: chineseFiltered,
            englishCommittedText: englishCommitted,
            capsLockLetter: capsKey?.key ?? "",
            shiftLetter: shiftKey?.key ?? "",
            capsLockLetterIsLowercase: capsKey?.key == "a",
            shiftLetterIsUppercase: shiftKey?.key == "A",
            capsLockModifierRemoved: !(capsKey?.modifiers.contains(.capsLock) ?? true),
            secondSwitchMode: second.mode.rawValue,
            secondSwitchOutputScript: session.configuration.outputScript.rawValue,
            toggleRoundTrip: roundTrip,
            systemCapabilityChecks: capability.checks,
            systemCapabilityDisabled: capability.disabled,
            legacyShortcutOptionRemoved: removed,
            legacyJSONFallback: fallback,
            quickTranslateHotKeyWithCapsOn: hotKeyWorks,
            engineStubUsed: true)

        // 干净会话的硬断言集中在这里，避免上面那串布尔表达式写错导致假通过。
        let cleanSession = output.composition.isEmpty
            && output.candidates.isEmpty
            && output.state == .idle
            && session.rawComposition.isEmpty
            && output.focus == .list
            && output.relatedCandidates.isEmpty
        report.healthy = v.values.allSatisfy { $0 }
            && recognized
            && !compositionBefore.isEmpty
            && cleanSession
            && output.mode == .english
            && report.outputScriptAfter == "english"
            && report.markedTextWasCleared
            && allASCII && !englishCandidateTexts.isEmpty && chineseFiltered
            && report.capsLockLetterIsLowercase && report.shiftLetterIsUppercase
            && report.capsLockModifierRemoved
            && roundTrip
            && capability.disabled
            && removed && fallback == "optionSpace"
            && hotKeyWorks
        if !report.healthy {
            report.lastError = "见各字段；任一不达标都不放宽断言"
        }
        return report
    }
}
