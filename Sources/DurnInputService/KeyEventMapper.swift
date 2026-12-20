import Foundation
import DurnProtocol

/// 与 AppKit 解耦的按键修饰符集合，便于在不构造 NSEvent 的情况下测试事件映射。
public struct KeyEventModifiers: OptionSet, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = KeyEventModifiers(rawValue: 1 << 0)
    public static let control = KeyEventModifiers(rawValue: 1 << 1)
    public static let option = KeyEventModifiers(rawValue: 1 << 2)
    public static let command = KeyEventModifiers(rawValue: 1 << 3)
    public static let capsLock = KeyEventModifiers(rawValue: 1 << 4)
}

/// 与 AppKit 解耦的按键事件快照：控制器把 NSEvent 拆成这个值，
/// 事件层路由（`DurnInputController.keyInput(for:)`）就能在单测里被完整驱动。
public struct DurnKeyEventSnapshot {
    public var keyCode: UInt16
    public var characters: String?
    public var charactersIgnoringModifiers: String?
    public var modifiers: KeyEventModifiers
    public var composition: String
    public var candidateCount: Int
    /// 当前候选总页数；`-` / `=` 只有在这一值 > 1 时才允许当翻页键。
    public var candidatePageCount: Int
    public var panelVisible: Bool
    public var mode: InputMode
    /// 组合串起点前一个字符是否属于 ASCII 标识符延续（字母 / 数字 / `_` / `-` / `.` 等）。
    /// 只作为上下文信号：为真时 `-` / `=` 直接按字面处理，不进入翻页。
    /// 未注入前后文（诊断 / 单测）为 false，交给「翻页后回滚」兜底。
    public var precededByIdentifier: Bool

    public init(keyCode: UInt16, characters: String?, charactersIgnoringModifiers: String?,
                modifiers: KeyEventModifiers = [], composition: String = "",
                candidateCount: Int = 0, candidatePageCount: Int = 1,
                panelVisible: Bool = false,
                mode: InputMode = .chinese,
                precededByIdentifier: Bool = false) {
        self.keyCode = keyCode
        self.characters = characters
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.modifiers = modifiers
        self.composition = composition
        self.candidateCount = candidateCount
        self.candidatePageCount = candidatePageCount
        self.panelVisible = panelVisible
        self.mode = mode
        self.precededByIdentifier = precededByIdentifier
    }
}

/// 输入法自身的复合快捷键。必须与普通标点 / 选词语义分开：
/// 这些键带 Control+Shift，按物理键（charactersIgnoringModifiers）识别，
/// 不受输入法全/半角或键盘布局把 `,` `-` 变成 `<` `_` 的影响。
public enum DurnInputChord: String, Equatable {
    /// Shift+Ctrl+.：切换全角 / 半角标点（唯一入口，不再有「单击 Shift」）。
    case togglePunctuationWidth
    /// Shift+Ctrl+-：从本机词库中删除当前选中的候选，同一编码后续不再召回。
    case deleteSelectedCandidate
}

/// NSEvent → KeyInput 的唯一映射点。
/// 控制器只负责把 NSEvent 的 keyCode / characters / modifierFlags 传进来，
/// 映射规则本身可以在单元测试里直接覆盖。
public enum KeyEventMapper {
    public static let specialKeyNames: [UInt16: String] = [
        49: "space",
        36: "return",
        76: "enter",
        53: "escape",
        51: "backspace",
        117: "delete",
        126: "up",
        125: "down",
        123: "left",
        124: "right",
        48: "tab",
        115: "home",
        119: "end",
        // 分页键：PageUp/PageDown 是真正的翻页；27/24（- / =）是同一分页语义的别名。
        27: "prevpage",
        24: "nextpage",
        116: "pageup",
        121: "pagedown"
    ]

    /// 物理键码：句号 / 连字符。
    /// 注意：不能用 charactersIgnoringModifiers 识别——NSEvent 的该字段
    /// **不忽略 Shift**（Shift+- 得到 "_"、Shift+. 得到 ">"），用它匹配会导致
    /// 复合键永远命中不了（正是「Shift+Ctrl+- 删除候选没生效」的根因）。
    public static let periodKeyCode: UInt16 = 47
    public static let hyphenKeyCode: UInt16 = 27

    /// 识别输入法复合键。修饰键必须**恰好**是 Shift+Control（Caps Lock 电平忽略），
    /// 以免与 Ctrl+Cmd+-、Option+Shift+. 等系统 / 宿主快捷键争抢。
    /// 只按物理键码判定，保证任何键盘布局与 Shift 映射下都稳定。
    public static func chord(keyCode: UInt16,
                             modifiers: KeyEventModifiers) -> DurnInputChord? {
        let functional = modifiers.intersection([.shift, .control, .option, .command])
        guard functional == [.shift, .control] else { return nil }
        switch keyCode {
        case periodKeyCode: return .togglePunctuationWidth
        case hyphenKeyCode: return .deleteSelectedCandidate
        default: return nil
        }
    }

    /// composer 正在选词时 `-` / `=` 的整屏翻页映射：
    /// `-` 向上翻一屏、`=` 向下翻一屏，步长由会话按当前「每页候选数」决定。
    /// 只认「无修饰键 + 真实字符就是 - 或 =」：Shift+- 是 `_`、Option+- 是 `–`，都不能抢先。
    /// 之所以放在事件层而不是改写 `InputSession.handle(KeyInput(key: "-"))`：
    /// 会话层必须继续把 `-` 当标点，否则 `my-file.md` / 网址会被破坏。
    public static let directionalPagingKeyCodes: Set<UInt16> = [27, 24]

    public static func directionalKey(for keyCode: UInt16, characters: String?,
                                      modifiers: KeyEventModifiers = []) -> String? {
        guard modifiers.isDisjoint(with: [.control, .option, .command]) else { return nil }
        switch (keyCode, characters) {
        case (27, .some("-")): return "prevpage"
        case (24, .some("=")): return "nextpage"
        default: return nil
        }
    }

    /// - preserveCase: nil 表示沿用「传入 characters 就用 characters」的旧行为（单元测试依赖）；
    ///   true 用于英文模式保留 Shift / CapsLock 大小写；false 用于中文模式把字母归一为小写。
    ///   标点始终取事件的真实字符（Shift+1 → "!"、Shift+. → ">"），否则网址与文件名会丢符号。
    /// - candidateSelectionActive: 候选窗可见且有候选时由控制器传入 true。
    ///   此时 keyCode 27 / 24 优先映射为整屏翻页（prevpage / nextpage），
    ///   覆盖 specialKeyNames 里的同名分页语义也避免破坏方向键；
    ///   关闭时这两个键继续按普通标点 / 分页键处理。
    public static func keyInput(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        characters: String? = nil,
        modifiers: KeyEventModifiers = [],
        preserveCase: Bool? = nil,
        candidateSelectionActive: Bool = false
    ) -> KeyInput? {
        var mapped: Set<KeyModifier> = []
        if modifiers.contains(.shift) { mapped.insert(.shift) }
        if modifiers.contains(.control) { mapped.insert(.control) }
        if modifiers.contains(.option) { mapped.insert(.option) }
        if modifiers.contains(.command) { mapped.insert(.command) }
        if modifiers.contains(.capsLock) { mapped.insert(.capsLock) }

        if candidateSelectionActive,
           let direction = directionalKey(for: keyCode, characters: characters, modifiers: modifiers) {
            // 记录物理字符，供会话在「翻页后继续敲标识符」时回滚为字面。
            return KeyInput(key: direction, modifiers: mapped, pagingAlias: characters)
        }

        if let special = specialKeyNames[keyCode] {
            return KeyInput(key: special, modifiers: mapped)
        }

        // 标点优先于字母 / 数字判定：event.characters 保留 Shift 后的真实符号。
        // 没有 characters 时退回 charactersIgnoringModifiers（中文键盘布局的全角标点）。
        for symbol in [characters, charactersIgnoringModifiers] {
            guard let value = symbol, value.count == 1 else { continue }
            if KeyInput(key: value).isPunctuation {
                return KeyInput(key: value, modifiers: mapped)
            }
        }

        let literal = (characters?.isEmpty == false ? characters : nil)
        let ignoring = charactersIgnoringModifiers?.lowercased()
        let raw: String?
        if preserveCase == false {
            raw = ignoring ?? literal
        } else {
            raw = literal ?? ignoring
        }
        guard let candidate = raw, candidate.count == 1 else {
            return nil
        }
        // KeyInput 内部按半角形态判定，全角字母 / 数字同样能进入字母 / 数字分支；
        // 保留原始字符交给会话统一归一，宿主才不会拿到全角原字符。
        let probe = KeyInput(key: candidate)
        guard probe.isCharacter || probe.isDigit else { return nil }
        return KeyInput(key: candidate, modifiers: mapped)
    }
}
