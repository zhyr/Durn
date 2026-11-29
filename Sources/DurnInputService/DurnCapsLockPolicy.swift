import Foundation
import DurnProtocol
import DurnSession

// K-037：Caps Lock 中英互切。
//
// 用户确认的产品语义（2026-11-27）：
//   · 「任意输入状态」按下 Caps Lock → 中英互切，且必须建立一个**全新**会话；
//   · 英文态只输出 ASCII 英文；
//   · Caps Lock 灯亮期间忽略大写锁定，字母按正常大小写输入（Shift 仍出大写）。
//
// 之前失效的根因（逐条对应修复）：
//   ① handleFlagsChanged 只在 modeSwitchShortcut == .capsLock 时才工作，默认不生效；
//   ② 只认「从无到有」上升沿，Caps Lock 是电平开关，按第二下（关）不触发；
//   ③ 切换只改 session，不 apply，宿主输入框里的 marked text（拼音）残留；
//   ④ 只 setMode，不同步 outputScript，英文硬约束没接上；
//   ⑤ TICapsLockLanguageSwitchCapable=true 时系统可能直接切走输入源；
//   ⑥ 控制器没有把 flagsChanged 写进 recognizedEvents，IMK 按 keyDown-only 分发，
//      Caps Lock 事件从未到达 handleFlagsChanged（2026-11-29 实机日志 0 条切换记录）。

/// 与 AppKit 解耦的修饰键电平快照。`decide` 只看这份数据，
/// 因此 flagsChanged 的完整路由可以在单测和诊断里逐帧重放。
public struct DurnCapsLockFlagState: Equatable, Codable {
    public var capsLock: Bool
    public var shift: Bool
    /// Control / Option / Command 等功能修饰键是否按下（function / numericPad 不算）。
    public var otherFunctionalModifiers: Bool

    public init(capsLock: Bool, shift: Bool, otherFunctionalModifiers: Bool) {
        self.capsLock = capsLock
        self.shift = shift
        self.otherFunctionalModifiers = otherFunctionalModifiers
    }

    public static let idle = DurnCapsLockFlagState(capsLock: false, shift: false,
                                                   otherFunctionalModifiers: false)
}

public enum DurnCapsLockSwitchReason: String, Codable, Equatable {
    case none
    case capsLock
    case shiftShortcut
    case shiftPunctuation
}

/// 与 AppKit / IMK 解耦的 Caps Lock 纯策略，单测与诊断都直接驱动这一份。
public enum DurnCapsLockPolicy {
    /// Caps Lock 是电平开关而不是瞬时键：开→关、关→开两个边沿都必须触发一次切换。
    /// 同一状态被系统重复投递 flagsChanged 时返回 false，避免误切。
    public static func isEdge(previous: Bool, current: Bool) -> Bool {
        previous != current
    }

    /// flagsChanged 逐帧判定：Caps Lock 边沿与旧的「单击 Shift」互斥，
    /// 一次物理按键只会切一次模式。Shift 是上升沿且不能夹带功能修饰键；
    /// Caps Lock 灯亮时 Shift 快捷键仍然可用（旧实现会误判为失效）。
    public static func decide(previous: DurnCapsLockFlagState,
                              current: DurnCapsLockFlagState,
                              shiftShortcutEnabled: Bool,
                              shiftPunctuationEnabled: Bool = false) -> DurnCapsLockSwitchReason {
        if isEdge(previous: previous.capsLock, current: current.capsLock) { return .capsLock }
        if shiftShortcutEnabled {
            guard !previous.shift, current.shift,
                  !current.otherFunctionalModifiers else { return .none }
            return .shiftShortcut
        }
        // 全/半角在 Shift 松开时切换；控制器还会排除 Shift+字母等组合键。
        if shiftPunctuationEnabled, previous.shift, !current.shift,
           !previous.otherFunctionalModifiers {
            return .shiftPunctuation
        }
        return .none
    }

    /// 中英互切：中文 → 英文，英文 → 中文。
    public static func targetMode(current: InputMode) -> InputMode {
        current == .chinese ? .english : .chinese
    }

    /// 英文态强制只输出 ASCII；中文态恢复用户原本的输出脚本偏好。
    public static func outputScript(for mode: InputMode,
                                    chineseScript: DurnOutputScript) -> DurnOutputScript {
        mode == .english ? .english : chineseScript
    }

    /// Caps Lock 已被 Durn 接管为中英切换键，不能再产生「全大写」副作用。
    /// AppKit 在灯亮时给 `characters = "A"`、`charactersIgnoringModifiers = "a"`；
    /// 这里改用后者，并抹掉 KeyInput 里的 .capsLock 位。Shift 是用户主动按的，
    /// 必须保留大写（Shift+CapsLock 组合也按 Shift 语义处理）。
    public static func normalizedCharacters(
        characters: String?,
        ignoringModifiers: String?,
        modifiers: KeyEventModifiers
    ) -> (characters: String?, modifiers: KeyEventModifiers) {
        guard modifiers.contains(.capsLock) else { return (characters, modifiers) }
        var next = modifiers
        next.remove(.capsLock)
        guard !modifiers.contains(.shift) else { return (characters, next) }
        return (ignoringModifiers?.lowercased() ?? characters, next)
    }
}

/// 模式切换后宿主输入框的 marked text 同步是**唯一真函数**：
/// 控制器 apply 与诊断探针都走它，避免「代码里写了清空、实际没执行」的假实现。
public enum DurnCapsLockHostSync {
    /// 返回实际写入宿主的 marked text；切换后的干净会话必须是空串。
    @discardableResult
    public static func apply(_ output: SessionOutput,
                             setMarkedText: (String) -> Void,
                             insertText: (String) -> Void) -> String {
        if let committed = output.committedText, !committed.isEmpty {
            setMarkedText("")
            insertText(committed)
            return ""
        }
        let composition = output.composition
        setMarkedText(composition)
        return composition
    }
}
