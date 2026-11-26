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
        // 候选分页：Rime / Squirrel 通用习惯 -/= 与 PageUp/PageDown。
        27: "prevpage",
        24: "nextpage",
        116: "pageup",
        121: "pagedown"
    ]

    /// - preserveCase: nil 表示沿用「传入 characters 就用 characters」的旧行为（单元测试依赖）；
    ///   true 用于英文模式保留 Shift / CapsLock 大小写；false 用于中文模式把字母归一为小写。
    ///   标点始终取事件的真实字符（Shift+1 → "!"、Shift+. → ">"），否则网址与文件名会丢符号。
    public static func keyInput(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        characters: String? = nil,
        modifiers: KeyEventModifiers = [],
        preserveCase: Bool? = nil
    ) -> KeyInput? {
        var mapped: Set<KeyModifier> = []
        if modifiers.contains(.shift) { mapped.insert(.shift) }
        if modifiers.contains(.control) { mapped.insert(.control) }
        if modifiers.contains(.option) { mapped.insert(.option) }
        if modifiers.contains(.command) { mapped.insert(.command) }
        if modifiers.contains(.capsLock) { mapped.insert(.capsLock) }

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
        guard let candidate = raw,
              candidate.count == 1,
              candidate.rangeOfCharacter(from: CharacterSet.letters.union(.decimalDigits)) != nil else {
            return nil
        }
        return KeyInput(key: candidate, modifiers: mapped)
    }
}
