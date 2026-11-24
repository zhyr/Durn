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
        48: "tab"
    ]

    public static func keyInput(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: KeyEventModifiers = []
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

        guard let characters = charactersIgnoringModifiers?.lowercased(),
              characters.count == 1,
              characters.rangeOfCharacter(from: CharacterSet.letters.union(.decimalDigits)) != nil else {
            return nil
        }
        return KeyInput(key: characters, modifiers: mapped)
    }
}
