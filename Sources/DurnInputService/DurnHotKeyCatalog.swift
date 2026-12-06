import Foundation
import DurnProtocol

// K-039：四个全局动作 + 选中组词的快捷键唯一真源。
//
// 用户 2026-11-27 的需求文本（覆盖 K-035 的旧映射，旧映射作废）：
//   「复制翻译(Ctrl+A) \ 截图翻译(Command+S) \ 截图(Ctrl+1) \ 录屏(Ctrl+Command+S)」
//
// 这里的每一条绑定同时驱动：IMK 事件路由、Carbon 全局注册、菜单 / 窗口文案、
// 单测与诊断断言。禁止在别处再硬编码键码或键名，否则「界面写着 Ctrl+A、实际
// 还是 Ctrl+S」这类假实现又会回来。
//
// 诚实披露（不改用户指定组合，但必须在 UI 与报告里说清）：
//   · Ctrl+A 在 macOS 文本编辑里是「移到行首」；
//   · Command+S 是几乎所有应用的「保存」；
//   · Ctrl+1 常见于浏览器标签切换 / 编辑器分栏；
//   · Ctrl+Command+S 在部分 IDE 里是另存为 / 同步。
// 因此 Ctrl+A 保留 K-035 的「没有明确翻译意图就放行」策略；Command+S 与两个
// 系统级按键默认只在当前输入法是 Durn（IMK 通道）时接管，跨应用全局注册需要
// 用户在窗口里显式开启并自行承担后果（Carbon 回调无法把按键还给宿主）。

public enum DurnHotKeyID: String, Codable, CaseIterable, Equatable {
    case copyTranslate
    case screenshotTranslate
    case screenshot
    case screenRecording
    /// 把辅助功能读到的当前选中文字组成新词，写入用户自定义词表。
    case composeSelectionWord

    public var title: String {
        switch self {
        case .copyTranslate: return "复制翻译"
        case .screenshotTranslate: return "截图翻译"
        case .screenshot: return "截图"
        case .screenRecording: return "录屏"
        case .composeSelectionWord: return "选中组词"
        }
    }

    /// 是否默认注册为 Carbon 全局热键。截图 / 录屏与宿主冲突相对小；
    /// Ctrl+A / Command+S 默认只走 IMK 通道，避免无条件吞掉行首与保存。
    /// 选中组词同样只走 IMK：没读到选中文字时可放行，不抢占宿主组合键。
    public var globallyRegisteredByDefault: Bool {
        self == .screenshot || self == .screenRecording
    }

    /// Carbon EventHotKeyID.id：稳定编号，回调据此区分各动作。
    public var carbonID: UInt32 {
        switch self {
        case .copyTranslate: return 1
        case .screenshotTranslate: return 2
        case .screenshot: return 3
        case .screenRecording: return 4
        case .composeSelectionWord: return 5
        }
    }

    /// K-035 两个翻译动作的旧枚举值；截图 / 录屏走独立的 Capture 链路。
    public var quickTranslateAction: DurnQuickTranslateAction? {
        switch self {
        case .copyTranslate: return .selection
        case .screenshotTranslate: return .screenshot
        case .screenshot, .screenRecording, .composeSelectionWord: return nil
        }
    }

    public var conflictNote: String {
        switch self {
        case .copyTranslate:
            return "Ctrl+A 在 macOS 文本编辑中是「移到行首」；没读到选中/新复制文字时放行"
        case .screenshotTranslate:
            return "Command+S 是宿主「保存」；本动作会接管该组合键，可在窗口中单独关闭"
        case .screenshot:
            return "Ctrl+1 在部分浏览器 / 编辑器中是标签切换或分栏"
        case .screenRecording:
            return "Ctrl+Command+S 在部分 IDE 中是另存为 / 同步；第一次按开始、第二次按停止"
        case .composeSelectionWord:
            return "Shift+Ctrl+= 在部分编辑器是放大 / 增加缩进；仅当前输入法为 Durn 时生效，没读到选中文字会放行"
        }
    }
}

public struct DurnHotKeyBinding: Codable, Equatable {
    /// 与需求文本逐字一致的展示名。
    public var label: String
    /// Carbon 虚拟键码：A=0、S=1、1=18。
    public var keyCode: UInt16
    /// KeyEventModifiers 的 rawValue，Codable 友好。
    public var modifierBits: Int

    public var modifiers: KeyEventModifiers { KeyEventModifiers(rawValue: modifierBits) }

    public init(label: String, keyCode: UInt16, modifierBits: Int) {
        self.label = label
        self.keyCode = keyCode
        self.modifierBits = modifierBits
    }
}

public enum DurnHotKeyCatalog {
    /// 需求文本原文，UI / 诊断 / 报告统一引用，避免各写一套。
    public static let requirementText =
        "复制翻译(Ctrl+A) · 截图翻译(Command+S) · 截图(Ctrl+1) · 录屏(Ctrl+Command+S)"

    public static let bindings: [DurnHotKeyID: DurnHotKeyBinding] = [
        .copyTranslate: DurnHotKeyBinding(
            label: "Ctrl+A", keyCode: 0,
            modifierBits: KeyEventModifiers.control.rawValue),
        .screenshotTranslate: DurnHotKeyBinding(
            label: "Command+S", keyCode: 1,
            modifierBits: KeyEventModifiers.command.rawValue),
        .screenshot: DurnHotKeyBinding(
            label: "Ctrl+1", keyCode: 18,
            modifierBits: KeyEventModifiers.control.rawValue),
        .screenRecording: DurnHotKeyBinding(
            label: "Ctrl+Command+S", keyCode: 1,
            modifierBits: KeyEventModifiers.control.union(.command).rawValue),
        .composeSelectionWord: DurnHotKeyBinding(
            label: "Shift+Ctrl+=", keyCode: 24,
            modifierBits: KeyEventModifiers.control.union(.shift).rawValue)
    ]

    public static var all: [DurnHotKeyID] { DurnHotKeyID.allCases }

    public static func binding(_ id: DurnHotKeyID,
                               settings: DurnSettings? = nil) -> DurnHotKeyBinding {
        // 四个 case 全部登记；漏登记应当立刻崩在测试里，而不是静默返回占位值。
        guard let value = bindings[id] else {
            fatalError("DurnHotKeyCatalog 缺少 \(id.rawValue) 的绑定")
        }
        guard let effective = DurnShortcutCatalog.effectiveBinding(forHotKey: id,
                                                                   settings: settings) else {
            // 被用户清除时仍返回默认快照供展示；是否生效必须由 optionalBinding 判定。
            return value
        }
        return DurnHotKeyBinding(
            label: DurnShortcutFormatter.label(for: effective),
            keyCode: effective.keyCode,
            modifierBits: effective.modifierBits)
    }

    /// 被用户清除后返回 nil；Carbon 注册与事件匹配都必须走这里，不能把
    /// 「界面显示默认键」当成「快捷键仍然生效」。
    public static func optionalBinding(_ id: DurnHotKeyID,
                                       settings: DurnSettings?) -> DurnHotKeyBinding? {
        guard let effective = DurnShortcutCatalog.effectiveBinding(forHotKey: id,
                                                                   settings: settings) else {
            return nil
        }
        return DurnHotKeyBinding(
            label: DurnShortcutFormatter.label(for: effective),
            keyCode: effective.keyCode,
            modifierBits: effective.modifierBits)
    }

    /// 严格相等匹配（Caps Lock 除外）。
    /// K-037 起 Caps Lock 是中英切换电平开关且会持续亮灯，绝不能当禁用位；
    /// 但多按 Shift / Option / Command / Control 都不算命中，尤其不能让
    /// Ctrl+Command+S 误命中 Command+S，也不能让 Command+S 误命中 Ctrl+S 的旧路径。
    public static func matches(_ id: DurnHotKeyID, _ snapshot: DurnKeyEventSnapshot,
                               bindings: DurnSettings? = nil) -> Bool {
        guard let value = optionalBinding(id, settings: bindings) else { return false }
        guard value.keyCode == snapshot.keyCode else { return false }
        let effective = KeyEventModifiers(
            rawValue: snapshot.modifiers.rawValue & ~KeyEventModifiers.capsLock.rawValue)
        return effective.rawValue == value.modifiers.rawValue
    }

    /// 事件 → 动作。settings 为空时只做纯绑定匹配；传入时同时应用每个动作的开关。
    /// `bindings` 是用户在快捷键页录制后的持久化覆盖；缺省时全部使用目录默认值。
    public static func resolve(_ snapshot: DurnKeyEventSnapshot,
                               settings: DurnQuickTranslateSettings? = nil,
                               bindings: DurnSettings? = nil) -> DurnHotKeyID? {
        guard let id = all.first(where: { matches($0, snapshot, bindings: bindings) }) else {
            return nil
        }
        if let settings, !isEnabled(id, settings: settings) { return nil }
        return id
    }

    public static func isEnabled(_ id: DurnHotKeyID,
                                 settings: DurnQuickTranslateSettings) -> Bool {
        switch id {
        case .copyTranslate: return settings.selectionHotKeyEnabled
        case .screenshotTranslate: return settings.screenshotHotKeyEnabled
        case .screenshot: return settings.captureHotKeyEnabled
        case .screenRecording: return settings.recordingHotKeyEnabled
        case .composeSelectionWord: return true
        }
    }

    /// Carbon 注册白名单：总开关 + 单动作开关 + 冲突动作的显式知情开关。
    public static func isGloballyRegistered(_ id: DurnHotKeyID,
                                            settings: DurnQuickTranslateSettings) -> Bool {
        guard settings.globalHotKeysEnabled, isEnabled(id, settings: settings) else { return false }
        return id.globallyRegisteredByDefault || settings.globalSelectionHotKeyEnabled
    }

    /// 生成给 UI / 诊断看的四行清单。
    public static func summaryLines(settings: DurnQuickTranslateSettings) -> [String] {
        all.map { id in
            "\(id.title) \(binding(id).label) · \(isEnabled(id, settings: settings) ? "启用" : "关闭") · \(id.conflictNote)"
        }
    }
}
