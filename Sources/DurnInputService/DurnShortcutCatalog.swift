import AppKit
import DurnPlugins
import DurnProtocol
import Foundation

// 快捷键管理页与真实路由的统一目录。
//
// 存储唯一真源是 DurnSettings.shortcutBindings / clearedShortcuts：
//   · 目录只提供稳定 ID、默认值与真实动作；
//   · 用户录制后写 override，清除后写 cleared，恢复默认则两者都删；
//   · IMK 路由、菜单右侧键位、Carbon 全局注册、快捷键管理页全部从这里投影，
//     禁止在别处再造一套「界面显示 A、实际生效 B」的映射。

public enum DurnShortcutSection: String, CaseIterable, Equatable {
    case function
    case plugin

    public var title: String {
        switch self {
        case .function: return "系统功能"
        case .plugin: return "插件"
        }
    }
}

public enum DurnShortcutAction {
    case hotKey(DurnHotKeyID)
    case function(DurnFunctionShortcutID)
    case menu(Selector)
    case unavailable(String)
}

public struct DurnShortcutItem {
    public let id: String
    public let title: String
    public let section: DurnShortcutSection
    public let defaultBinding: DurnShortcutBinding?
    public let action: DurnShortcutAction
    public let note: String

    public init(id: String, title: String, section: DurnShortcutSection,
                defaultBinding: DurnShortcutBinding?, action: DurnShortcutAction,
                note: String) {
        self.id = id
        self.title = title
        self.section = section
        self.defaultBinding = defaultBinding
        self.action = action
        self.note = note
    }

    public var isRecordable: Bool {
        if case .unavailable(_) = action { return false }
        return true
    }
}

public enum DurnShortcutCatalog {
    public static let hotKeyPrefix = "hotkey."
    public static let functionPrefix = "function."
    public static let pluginPrefix = "plugin."

    public static var all: [DurnShortcutItem] {
        hotKeyItems + functionItems + pluginItems
    }

    public static func items(in section: DurnShortcutSection) -> [DurnShortcutItem] {
        all.filter { $0.section == section }
    }

    public static func item(id: String) -> DurnShortcutItem? {
        all.first { $0.id == id }
    }

    // MARK: - 目录内容

    private static var hotKeyItems: [DurnShortcutItem] {
        DurnHotKeyCatalog.all.compactMap { id in
            guard let binding = DurnHotKeyCatalog.bindings[id] else { return nil }
            return DurnShortcutItem(
                id: hotKeyPrefix + id.rawValue,
                title: id.title,
                section: .function,
                defaultBinding: DurnShortcutBinding(
                    keyCode: binding.keyCode, modifierBits: binding.modifierBits),
                action: .hotKey(id),
                note: id.conflictNote)
        }
    }

    private static var functionItems: [DurnShortcutItem] {
        DurnFunctionShortcutID.allCases.map { id in
            DurnShortcutItem(
                id: functionPrefix + id.rawValue,
                title: id.title,
                section: .function,
                defaultBinding: DurnShortcutBinding(
                    keyCode: id.keyCode,
                    modifierBits: DurnFunctionShortcutCatalog.modifiers.rawValue),
                action: .function(id),
                note: id.note)
        }
    }

    /// 插件项默认不占用任何按键；用户录制后才参与匹配。
    /// 五笔单键简码由「输入单个字母」触发，不伪造快捷键入口。
    private static var pluginItems: [DurnShortcutItem] {
        DurnBuiltInPlugins.all.map { descriptor in
            DurnShortcutItem(
                id: pluginPrefix + descriptor.id,
                title: descriptor.name,
                section: .plugin,
                defaultBinding: nil,
                action: pluginAction(descriptor.id),
                note: descriptor.entryHint.isEmpty ? descriptor.summary : descriptor.entryHint)
        }
    }

    private static func pluginAction(_ id: String) -> DurnShortcutAction {
        switch id {
        case "wubiSingleKey":
            return .unavailable("输入单个字母即触发，无需快捷键")
        case "phraseLibrary", "promptLibrary":
            return .menu(#selector(DurnMenuActions.openSnippetLibrary(_:)))
        case "vocabularyLearning", "translation":
            return .menu(#selector(DurnMenuActions.openAIOptimizationSettings(_:)))
        case "programmingAssist":
            return .menu(#selector(DurnMenuActions.openTextAssist(_:)))
        case "dataImport":
            return .menu(#selector(DurnMenuActions.openDataPersonalizationSettings(_:)))
        case "sync":
            return .menu(#selector(DurnMenuActions.openSync(_:)))
        case "clipboard":
            return .menu(#selector(DurnMenuActions.openClipboardHistory(_:)))
        case "airTransfer":
            return .menu(#selector(DurnMenuActions.openAirTransfer(_:)))
        case "voiceInput":
            return .menu(#selector(DurnMenuActions.toggleVoiceInput(_:)))
        case "aiRecorder":
            return .menu(#selector(DurnMenuActions.openRecorder(_:)))
        case "aiAssistant":
            return .menu(#selector(DurnMenuActions.openAIAssistant(_:)))
        case "promptExecution":
            return .menu(#selector(DurnMenuActions.openPromptExecution(_:)))
        case "semanticRecall":
            return .menu(#selector(DurnMenuActions.openSemanticRecall(_:)))
        case "pluginEcosystem":
            return .menu(#selector(DurnMenuActions.openPluginEcosystem(_:)))
        case "screenshot":
            return .menu(#selector(DurnMenuActions.performScreenshotHotKey(_:)))
        case "screenRecording":
            return .menu(#selector(DurnMenuActions.performScreenRecordingHotKey(_:)))
        default:
            return .unavailable("该插件没有可直接执行的动作")
        }
    }

    // MARK: - 生效绑定

    public static func effectiveBinding(for item: DurnShortcutItem,
                                        settings: DurnSettings?) -> DurnShortcutBinding? {
        guard let settings else { return item.defaultBinding }
        if settings.clearedShortcuts.contains(item.id) { return nil }
        if let override = settings.shortcutBindings[item.id] { return override }
        return item.defaultBinding
    }

    public static func effectiveBinding(forHotKey id: DurnHotKeyID,
                                        settings: DurnSettings?) -> DurnShortcutBinding? {
        let itemID = hotKeyPrefix + id.rawValue
        if let settings {
            if settings.clearedShortcuts.contains(itemID) { return nil }
            if let override = settings.shortcutBindings[itemID] { return override }
        }
        guard let binding = DurnHotKeyCatalog.bindings[id] else { return nil }
        return DurnShortcutBinding(keyCode: binding.keyCode,
                                   modifierBits: binding.modifierBits)
    }

    public static func effectiveBinding(forFunction id: DurnFunctionShortcutID,
                                        settings: DurnSettings?) -> DurnShortcutBinding? {
        let itemID = functionPrefix + id.rawValue
        if let settings {
            if settings.clearedShortcuts.contains(itemID) { return nil }
            if let override = settings.shortcutBindings[itemID] { return override }
        }
        return DurnShortcutBinding(keyCode: id.keyCode,
                                   modifierBits: DurnFunctionShortcutCatalog.modifiers.rawValue)
    }

    public static func isCustomized(_ item: DurnShortcutItem, settings: DurnSettings) -> Bool {
        settings.clearedShortcuts.contains(item.id)
            || settings.shortcutBindings[item.id] != nil
    }

    /// 同一组合被谁占用。忽略 Caps Lock，比较物理键码与四个功能修饰键。
    public static func conflictingItem(for binding: DurnShortcutBinding,
                                       excluding itemID: String,
                                       settings: DurnSettings) -> DurnShortcutItem? {
        let normalized = DurnShortcutFormatter.normalized(binding)
        return all.first { item in
            guard item.id != itemID,
                  let other = effectiveBinding(for: item, settings: settings) else { return false }
            return DurnShortcutFormatter.normalized(other) == normalized
        }
    }

    /// 只有热键动作参与 Carbon 全局注册；函数 / 插件快捷键走 IMK 通道。
    public static func hotKeySignature(settings: DurnSettings) -> String {
        DurnHotKeyCatalog.all.map { id in
            guard let binding = effectiveBinding(forHotKey: id, settings: settings) else {
                return "\(id.rawValue)=cleared"
            }
            return "\(id.rawValue)=\(binding.keyCode):\(binding.modifierBits)"
        }.joined(separator: "|")
    }

    // MARK: - 匹配

    public static func resolvePluginShortcut(_ snapshot: DurnKeyEventSnapshot,
                                             settings: DurnSettings) -> DurnShortcutItem? {
        pluginItems.first { item in
            guard item.isRecordable,
                  let binding = effectiveBinding(for: item, settings: settings) else { return false }
            return DurnShortcutFormatter.matches(binding, snapshot)
        }
    }

    // MARK: - 执行

    @discardableResult
    public static func perform(_ item: DurnShortcutItem) -> Bool {
        switch item.action {
        case .hotKey(let id):
            return DurnHotKeyDispatcher.perform(id, source: .imk)
        case .function(let id):
            return DurnFunctionShortcutDispatcher.perform(id)
        case .menu(let selector):
            let target = DurnMenuActions.shared
            guard target.responds(to: selector) else {
                DurnEventLog.record("shortcut \(item.id) missing action \(selector)")
                return false
            }
            let sent = NSApplication.shared.sendAction(selector, to: target, from: nil)
            DurnEventLog.record("shortcut \(item.id) ok=\(sent)")
            return sent
        case .unavailable:
            return false
        }
    }
}

/// 键码 / 修饰键 ↔ 展示文案与菜单 keyEquivalent 的唯一格式化入口。
public enum DurnShortcutFormatter {
    /// Caps Lock 是输入法切换电平，永远不参与快捷键匹配与注册。
    public static func normalized(_ binding: DurnShortcutBinding) -> DurnShortcutBinding {
        var value = binding
        value.modifierBits &= ~KeyEventModifiers.capsLock.rawValue
        return value
    }

    public static func modifiers(_ binding: DurnShortcutBinding) -> KeyEventModifiers {
        KeyEventModifiers(rawValue: normalized(binding).modifierBits)
    }

    public static func matches(_ binding: DurnShortcutBinding,
                               _ snapshot: DurnKeyEventSnapshot) -> Bool {
        let value = normalized(binding)
        guard value.keyCode == snapshot.keyCode else { return false }
        let effective = KeyEventModifiers(
            rawValue: snapshot.modifiers.rawValue & ~KeyEventModifiers.capsLock.rawValue)
        return effective.rawValue == value.modifierBits
    }

    public static func label(for binding: DurnShortcutBinding) -> String {
        let value = normalized(binding)
        var parts: [String] = []
        let bits = value.modifierBits
        if bits & KeyEventModifiers.control.rawValue != 0 { parts.append("Ctrl") }
        if bits & KeyEventModifiers.option.rawValue != 0 { parts.append("Option") }
        if bits & KeyEventModifiers.shift.rawValue != 0 { parts.append("Shift") }
        if bits & KeyEventModifiers.command.rawValue != 0 { parts.append("Command") }
        parts.append(keyName(for: value.keyCode))
        return parts.joined(separator: "+")
    }

    public static func menuModifierMask(for binding: DurnShortcutBinding) -> NSEvent.ModifierFlags {
        let bits = normalized(binding).modifierBits
        var mask: NSEvent.ModifierFlags = []
        if bits & KeyEventModifiers.control.rawValue != 0 { mask.insert(.control) }
        if bits & KeyEventModifiers.option.rawValue != 0 { mask.insert(.option) }
        if bits & KeyEventModifiers.shift.rawValue != 0 { mask.insert(.shift) }
        if bits & KeyEventModifiers.command.rawValue != 0 { mask.insert(.command) }
        return mask
    }

    /// NSMenuItem.keyEquivalent。无法可靠表达的特殊键返回 nil：
    /// 这类键仍会走 IMK / Carbon 路由，只是菜单右侧不画键名。
    public static func menuKeyEquivalent(for binding: DurnShortcutBinding) -> String? {
        let keyCode = binding.keyCode
        if let letter = letterKeyEquivalents[keyCode] { return letter }
        switch keyCode {
        case 36, 76: return "\r"
        case 48: return "\t"
        case 49: return " "
        case 51: return "\u{8}"
        case 53: return "\u{1b}"
        case 123: return "\u{F702}"
        case 124: return "\u{F701}"
        case 125: return "\u{F700}"
        case 126: return "\u{F703}"
        case 122: return "\u{F704}"
        case 120: return "\u{F705}"
        case 99: return "\u{F706}"
        case 118: return "\u{F707}"
        case 96: return "\u{F708}"
        case 97: return "\u{F709}"
        case 98: return "\u{F70A}"
        case 100: return "\u{F70B}"
        case 101: return "\u{F70C}"
        case 109: return "\u{F70D}"
        case 103: return "\u{F70E}"
        case 111: return "\u{F70F}"
        default: return nil
        }
    }

    public static func keyName(for keyCode: UInt16) -> String {
        if let name = keyNames[keyCode] { return name }
        return "键码 \(keyCode)"
    }

    /// 录制约束：除功能键外，必须至少按住 Ctrl / Option / Command 之一，
    /// 避免把普通字母、Shift+字母录成全局快捷键后吃掉正常输入。
    public static func isAcceptableRecording(keyCode: UInt16,
                                             modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let bits = modifierBits(from: modifierFlags)
        if bits & (KeyEventModifiers.control.rawValue
                   | KeyEventModifiers.option.rawValue
                   | KeyEventModifiers.command.rawValue) != 0 {
            return true
        }
        return isFunctionKey(keyCode)
    }

    public static func modifierBits(from flags: NSEvent.ModifierFlags) -> Int {
        var bits = 0
        if flags.contains(.shift) { bits |= KeyEventModifiers.shift.rawValue }
        if flags.contains(.control) { bits |= KeyEventModifiers.control.rawValue }
        if flags.contains(.option) { bits |= KeyEventModifiers.option.rawValue }
        if flags.contains(.command) { bits |= KeyEventModifiers.command.rawValue }
        return bits
    }

    public static func binding(from event: NSEvent) -> DurnShortcutBinding {
        DurnShortcutBinding(
            keyCode: event.keyCode,
            modifierBits: modifierBits(from: event.modifierFlags))
    }

    public static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
         105, 107, 113, 106, 64, 79, 80, 90].contains(keyCode)
    }

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`",
        51: "Delete", 53: "Esc", 36: "Return", 76: "Enter",
        117: "Forward Delete", 114: "Help", 115: "Home", 116: "PageUp",
        119: "End", 121: "PageDown", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20"
    ]

    private static let letterKeyEquivalents: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
        8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
        16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l",
        38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "n", 46: "m", 47: ".", 50: "`"
    ]
}
