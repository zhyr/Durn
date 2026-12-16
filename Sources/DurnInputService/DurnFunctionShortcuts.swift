import AppKit
import DurnProtocol
import Foundation
import InputMethodKit

// K-041：功能直达快捷键的唯一真源，同时定义菜单分类归属。
//
// 用户 2026-11-30 的要求：偏好设置 / 输入习惯留在第一层；智能优化、插件管理、
// 数据与个性化作为父菜单，把功能项收为二级子菜单；关于启椟 Durn 独立成父菜单。
// 实现口径：
//   · 每个功能项在整棵菜单树里只有一处，绝不顶层重复；
//   · 每一项都能从菜单点击，同时绑定 Ctrl+Option+字母（当前输入法是 Durn 时直达）；
//   · 菜单项右侧显示、IMK 路由、诊断与单测全部从本文件投影，禁止别处硬编码。
//
// 与 K-039 四个动作热键（Ctrl / Command 组合）严格隔离：这里一律要求
// 恰好 control+option，多按 Shift / Command 都不命中；Ctrl+A、Command+S、
// Ctrl+1、Ctrl+Command+S 不会被这里截走。
//
// 截图 / 截图翻译 / 录屏**不**在本目录定义快捷键：它们按需求文本分别固定为
// Ctrl+1 / Command+S / Ctrl+Command+S，唯一真源是 DurnHotKeyCatalog。
// 菜单里这三项直接执行对应动作，右侧按键也从 DurnHotKeyCatalog 投影，
// 绝不再造一套 Ctrl+Option+S/U/K 的第二真源。
//
// 诚实边界：这些组合只在 IMK 通道（当前输入法是 Durn）生效，不做 Carbon
// 全局注册；宿主应用若占用同一组合，菜单点击始终是等价入口。
// 「恢复默认设置…」是破坏性动作，只保留菜单点击，不绑定直达快捷键。

public enum DurnMenuSection: String, Codable, CaseIterable, Equatable {
    case ai
    case plugins
    case data

    /// 一级父菜单标题；「关于启椟 Durn」由菜单构建方单独维护。
    public var parentTitle: String {
        switch self {
        case .ai: return "智能优化…"
        case .plugins: return "插件管理…"
        case .data: return "数据与个性化…"
        }
    }
}

public enum DurnFunctionShortcutID: String, Codable, CaseIterable, Equatable {
    case sync
    case clipboard
    case airTransfer
    case voice
    case recorder
    case quickTranslate
    case aiConfig
    case textAssist
    case managePlugins
    case snippets
    case dictionary
    case phrases
    case frequency
    case reloadData
    case dataFolder
    case logs

    /// 功能项所属的二级菜单，菜单构建、诊断与单测都从这里投影，避免三处各写一份。
    public var section: DurnMenuSection {
        switch self {
        case .aiConfig, .textAssist, .quickTranslate:
            return .ai
        case .voice, .recorder:
            return .plugins
        case .sync, .clipboard, .airTransfer, .snippets, .phrases, .frequency,
             .reloadData, .dataFolder, .logs, .managePlugins, .dictionary:
            return .data
        }
    }

    /// 必须与菜单项标题逐字一致：诊断按标题在菜单树里反查同一 action。
    public var title: String {
        switch self {
        case .sync: return "设备与同步…"
        case .clipboard: return "剪贴板历史…"
        case .airTransfer: return "隔空传送…"
        case .voice: return "语音输入"
        case .recorder: return "录音笔笔记…"
        case .quickTranslate: return "快速翻译…"
        case .aiConfig: return "AI API 配置…"
        case .textAssist: return "编程优化…"
        case .managePlugins: return "管理全部插件…"
        case .snippets: return "提示词 / 常用语…"
        case .dictionary: return "管理用户自定义词典…"
        case .phrases: return "编辑自定义短语…"
        case .frequency: return "打开个性化调频词表…"
        case .reloadData: return "重新载入用户数据"
        case .dataFolder: return "打开数据目录…"
        case .logs: return "查看日志…"
        }
    }

    /// NSMenuItem.keyEquivalent 用的小写字符。
    public var character: String {
        switch self {
        case .sync: return "y"
        case .clipboard: return "c"
        case .airTransfer: return "a"
        case .voice: return "v"
        case .recorder: return "r"
        case .quickTranslate: return "t"
        case .aiConfig: return "i"
        case .textAssist: return "p"
        case .managePlugins: return "m"
        case .snippets: return "n"
        case .dictionary: return "d"
        case .phrases: return "e"
        case .frequency: return "f"
        case .reloadData: return "l"
        case .dataFolder: return "o"
        case .logs: return "g"
        }
    }

    /// Carbon 虚拟键码（字母区）：A=0, S=1, D=2, F=3, G=5, C=8, V=9,
    /// W=13, E=14, R=15, Y=16, T=17, O=31, I=34, P=35, L=37, N=45, M=46。
    public var keyCode: UInt16 {
        switch self {
        case .sync: return 16            // Y
        case .clipboard: return 8        // C
        case .airTransfer: return 0      // A
        case .voice: return 9            // V
        case .recorder: return 15        // R
        case .quickTranslate: return 17  // T
        case .aiConfig: return 34        // I
        case .textAssist: return 35      // P
        case .managePlugins: return 46   // M
        case .snippets: return 45        // N
        case .dictionary: return 2       // D
        case .phrases: return 14         // E
        case .frequency: return 3        // F
        case .reloadData: return 37      // L
        case .dataFolder: return 31      // O
        case .logs: return 5             // G
        }
    }

    /// 菜单项与快捷键共用同一个 selector，绝不存在「菜单一套、热键另一套」。
    public var selector: Selector {
        switch self {
        case .sync: return #selector(DurnMenuActions.openSync(_:))
        case .clipboard: return #selector(DurnMenuActions.openClipboardHistory(_:))
        case .airTransfer: return #selector(DurnMenuActions.openAirTransfer(_:))
        case .voice: return #selector(DurnMenuActions.toggleVoiceInput(_:))
        case .recorder: return #selector(DurnMenuActions.openRecorder(_:))
        case .quickTranslate: return #selector(DurnMenuActions.openQuickTranslate(_:))
        case .aiConfig: return #selector(DurnMenuActions.openAIConfig(_:))
        case .textAssist: return #selector(DurnMenuActions.openTextAssist(_:))
        case .managePlugins: return #selector(DurnMenuActions.openPlugins(_:))
        case .snippets: return #selector(DurnMenuActions.openSnippetLibrary(_:))
        case .dictionary: return #selector(DurnMenuActions.openDictionary(_:))
        case .phrases: return #selector(DurnMenuActions.openPhrases(_:))
        case .frequency: return #selector(DurnMenuActions.openPersonalFrequency(_:))
        case .reloadData: return #selector(DurnMenuActions.reloadData(_:))
        case .dataFolder: return #selector(DurnMenuActions.openDataFolder(_:))
        case .logs: return #selector(DurnMenuActions.openLogs(_:))
        }
    }

    public var label: String { "Ctrl+Option+" + character.uppercased() }

    public var menuLabel: String { "⌃⌥" + character.uppercased() }

    public var note: String {
        switch self {
        case .sync: return "本机设备发现、配对与同步状态，经真实 Bonjour / socket"
        case .clipboard: return "最近 99 条去重剪贴板、按天每屏 10 条、LIKE 搜索、复制 / 上屏 / 发送"
        case .airTransfer: return "真实设备列表与 6 位 / 5 分钟连接码"
        case .voice: return "按一次开始听，说完再按一次把文字写进光标处；Esc 取消"
        case .recorder: return "检测麦克风权限 / 设备 / 本机转写模型后开始录音"
        case .quickTranslate: return "Ctrl+A 复制翻译、Command+S 截图翻译的配置与结果窗口"
        case .aiConfig: return "统一配置推理服务，真 HTTP 测试连接 / 拉模型 / 测试对话"
        case .textAssist: return "CLI / Git / 运维指令、网址与邮箱补全的数据与试跑"
        case .managePlugins: return "在偏好设置里查看全部插件与真实运行状态"
        case .snippets: return "提示词 / 常用语增删改与编码召回，写入本机 SQLite"
        case .dictionary: return "打开偏好设置的用户自定义词典管理页"
        case .phrases: return "打开提示词 / 常用语窗口编辑自定义短语"
        case .frequency: return "打开本机 personal-frequency.tsv"
        case .reloadData: return "广播重新载入通知，让改动过的本机数据生效"
        case .dataFolder: return "在 Finder 打开 Durn 数据目录"
        case .logs: return "打开本机 durn.log，只记动作，不含输入内容"
        }
    }
}

public enum DurnFunctionShortcutCatalog {
    public static let requirementText =
        "偏好设置 / 输入习惯保持在第一层；智能优化、插件管理、数据与个性化各自作为父菜单收纳二级功能项；关于启椟 Durn 独立成父菜单；每一项也可用 Ctrl+Option+字母 直达"

    /// 恰好 control + option；Caps Lock 豁免，其余多按的修饰键一律拒绝。
    public static let modifiers: KeyEventModifiers = [.control, .option]

    public static var all: [DurnFunctionShortcutID] { DurnFunctionShortcutID.allCases }

    /// 用户录制后的生效绑定；被清除时返回 nil（菜单不再显示键位，IMK 不再命中）。
    public static func binding(for id: DurnFunctionShortcutID,
                               settings: DurnSettings?) -> DurnShortcutBinding? {
        DurnShortcutCatalog.effectiveBinding(forFunction: id, settings: settings)
    }

    public static func matches(_ id: DurnFunctionShortcutID,
                               _ snapshot: DurnKeyEventSnapshot,
                               settings: DurnSettings? = nil) -> Bool {
        guard let binding = binding(for: id, settings: settings) else { return false }
        return DurnShortcutFormatter.matches(binding, snapshot)
    }

    public static func resolve(_ snapshot: DurnKeyEventSnapshot,
                               settings: DurnSettings? = nil) -> DurnFunctionShortcutID? {
        all.first { matches($0, snapshot, settings: settings) }
    }

    public static func snapshot(for id: DurnFunctionShortcutID,
                                settings: DurnSettings? = nil) -> DurnKeyEventSnapshot {
        let binding = binding(for: id, settings: settings)
            ?? DurnShortcutBinding(keyCode: id.keyCode, modifierBits: modifiers.rawValue)
        return DurnKeyEventSnapshot(keyCode: binding.keyCode,
                                    characters: nil,
                                    charactersIgnoringModifiers: id.character,
                                    modifiers: DurnShortcutFormatter.modifiers(binding))
    }

    public static func summaryLines() -> [String] {
        all.map { "\($0.title) \($0.label) · \($0.note)" }
    }
}

public enum DurnFunctionShortcutDispatcher {
    /// 返回 sendAction 是否真的送达；IMK 命中后一律消费按键，避免组合键漏给宿主。
    @discardableResult
    public static func perform(_ id: DurnFunctionShortcutID) -> Bool {
        let target = DurnMenuActions.shared
        guard target.responds(to: id.selector) else {
            DurnEventLog.record("shortcut \(id.label) missing action \(id.rawValue)")
            return false
        }
        let sent = NSApplication.shared.sendAction(id.selector, to: target, from: nil)
        DurnEventLog.record("shortcut \(id.label) \(id.rawValue) ok=\(sent)")
        return sent
    }
}

/// 诊断用：真执行菜单树里的 NSMenuItem，而不是只检查 responds(to:)。
/// P0-2：统一走 IMK 命令路由器，禁止用 sendAction 绕过生产投递路径；
/// 否则「target/action 全绿、系统点击静默失效」会再次发生。
public enum DurnMenuActionRunner {
    @discardableResult
    public static func run(_ item: NSMenuItem) -> Bool {
        guard item.isEnabled, let action = item.action else { return false }
        let info: [AnyHashable: Any] = [kIMKCommandMenuItemName: item]
        if let controller = item.target as? DurnInputController {
            guard controller.responds(to: action) else { return false }
            controller.doCommand(by: action, command: info)
            return true
        }
        return DurnIMKMenuCommandRouter.handle(action, info: info)
    }
}
