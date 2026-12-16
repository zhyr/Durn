import AppKit
import ApplicationServices
import Foundation
import DurnProtocol

// K-035 建立的翻译链路，K-039 按需求文本改了快捷键绑定。
// 键码 / 键名 / 修饰键一律从 DurnHotKeyCatalog 读，本文件不再硬编码任何组合键。
//
// 两条硬约束（改键后仍然成立）：
//   ① Ctrl+A 在几乎所有宿主里都是「移到行首」。只有真的读到选中文字、或剪贴板在本次
//      按键前刚发生变化（用户确实复制过）时才消费按键，其余情况一律放行。
//      Command+S 是「保存」，用户明确指定给截图翻译，因此只在窗口里提供开关，
//      不做静默放行（静默放行会让这个快捷键形同虚设）。
//   ② 「系统默认自带翻译」不能用 LLM 译文冒充。本机 pbs 服务表与 /System/Library/Services
//      里都不存在翻译服务，唯一可编程系统翻译入口是 Apple Translation framework。
//      Ctrl+A 默认只走系统翻译；Command+S 才按「系统翻译 → LLM 兜底」分级。

public enum DurnQuickTranslateAction: String, Codable, Equatable, CaseIterable {
    case selection
    case screenshot

    public var title: String {
        switch self {
        case .selection: return "选中 / 复制翻译"
        case .screenshot: return "截屏翻译"
        }
    }

    public var hotKeyIDModel: DurnHotKeyID {
        self == .selection ? .copyTranslate : .screenshotTranslate
    }

    public var hotKeyLabel: String { DurnHotKeyCatalog.binding(hotKeyIDModel).label }

    /// Carbon 虚拟键码，来自唯一真源。
    public var keyCode: UInt16 { DurnHotKeyCatalog.binding(hotKeyIDModel).keyCode }

    /// 该动作要求的修饰键，来自唯一真源。
    public var modifiers: KeyEventModifiers { DurnHotKeyCatalog.binding(hotKeyIDModel).modifiers }

    /// 注册到 Carbon EventHotKeyID.id 的稳定编号。
    public var hotKeyID: UInt32 { hotKeyIDModel.carbonID }
}

public enum DurnQuickTranslateSource: String, Codable, Equatable {
    case imk
    case globalHotKey
    case menu
    case diagnostics
}

// MARK: - 事件路由

public enum DurnQuickTranslateRouter {
    /// 只解析两个翻译动作；截图 / 录屏由 DurnHotKeyCatalog.resolve 统一分发。
    /// 严格匹配与 Caps Lock 豁免都在 DurnHotKeyCatalog.matches 里，避免两套规则打架。
    /// 返回 nil 时事件继续走原来的输入链路。
    public static func action(for snapshot: DurnKeyEventSnapshot) -> DurnQuickTranslateAction? {
        DurnQuickTranslateAction.allCases.first {
            DurnHotKeyCatalog.matches($0.hotKeyIDModel, snapshot)
        }
    }
}

// MARK: - 设置（本机 JSON 唯一真源）

public struct DurnQuickTranslateSettings: Codable, Equatable {
    /// Ctrl+A 复制翻译是否启用（关闭后宿主「移到行首」完全不受影响）。
    public var selectionHotKeyEnabled: Bool
    /// Command+S 截图翻译是否启用（关闭后宿主「保存」完全不受影响）。
    public var screenshotHotKeyEnabled: Bool
    /// Ctrl+1 截图是否启用。
    public var captureHotKeyEnabled: Bool
    /// Ctrl+Command+S 录屏是否启用。第一次按开始、第二次按停止。
    public var recordingHotKeyEnabled: Bool
    /// 是否额外注册 Carbon 全局热键（跨应用，当前输入法不是 Durn 时也生效）。
    /// 默认只全局注册 Ctrl+1 / Ctrl+Command+S 两个冲突较小的动作。
    public var globalHotKeysEnabled: Bool
    /// 是否把 Ctrl+A / Command+S 也注册成全局热键。默认 false：Carbon 是系统级消费，
    /// 开启后宿主「行首」与「保存」会被无条件接管，必须由用户显式知情开启。
    public var globalSelectionHotKeyEnabled: Bool
    /// Ctrl+A 在系统翻译不可用时是否允许 LLM 兜底。默认关闭：系统翻译与 LLM 必须分得清。
    public var allowLLMForSelection: Bool
    /// 只有拿到真实文本才消费 Ctrl+A；关掉后 Ctrl+A 一律被 Durn 接管。
    public var onlyConsumeWhenTextFound: Bool

    public init(selectionHotKeyEnabled: Bool = true,
                screenshotHotKeyEnabled: Bool = true,
                captureHotKeyEnabled: Bool = true,
                recordingHotKeyEnabled: Bool = true,
                globalHotKeysEnabled: Bool = true,
                globalSelectionHotKeyEnabled: Bool = false,
                allowLLMForSelection: Bool = false,
                onlyConsumeWhenTextFound: Bool = true) {
        self.selectionHotKeyEnabled = selectionHotKeyEnabled
        self.screenshotHotKeyEnabled = screenshotHotKeyEnabled
        self.captureHotKeyEnabled = captureHotKeyEnabled
        self.recordingHotKeyEnabled = recordingHotKeyEnabled
        self.globalHotKeysEnabled = globalHotKeysEnabled
        self.globalSelectionHotKeyEnabled = globalSelectionHotKeyEnabled
        self.allowLLMForSelection = allowLLMForSelection
        self.onlyConsumeWhenTextFound = onlyConsumeWhenTextFound
    }

    public static let `default` = DurnQuickTranslateSettings()

    /// 旧版本 quick-translate.json 只有 6 个键。合成解码器遇到缺键会抛错，
    /// load() 会静默回退默认值、把用户已有偏好清空。这里逐键 decodeIfPresent，
    /// 保证历史快照升级到 8 键时既补上两个新开关，又不丢原有设置。
    private enum CodingKeys: String, CodingKey {
        case selectionHotKeyEnabled, screenshotHotKeyEnabled
        case captureHotKeyEnabled, recordingHotKeyEnabled
        case globalHotKeysEnabled, globalSelectionHotKeyEnabled
        case allowLLMForSelection, onlyConsumeWhenTextFound
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let base = DurnQuickTranslateSettings.default
        func field(_ key: CodingKeys) throws -> Bool {
            (try box.decodeIfPresent(Bool.self, forKey: key)) ?? base[key]
        }
        self.init(
            selectionHotKeyEnabled: try field(.selectionHotKeyEnabled),
            screenshotHotKeyEnabled: try field(.screenshotHotKeyEnabled),
            captureHotKeyEnabled: try field(.captureHotKeyEnabled),
            recordingHotKeyEnabled: try field(.recordingHotKeyEnabled),
            globalHotKeysEnabled: try field(.globalHotKeysEnabled),
            globalSelectionHotKeyEnabled: try field(.globalSelectionHotKeyEnabled),
            allowLLMForSelection: try field(.allowLLMForSelection),
            onlyConsumeWhenTextFound: try field(.onlyConsumeWhenTextFound))
    }

    /// 默认值查表：供上面的向前兼容解码使用。
    private subscript(key: CodingKeys) -> Bool {
        switch key {
        case .selectionHotKeyEnabled: return true
        case .screenshotHotKeyEnabled: return true
        case .captureHotKeyEnabled: return true
        case .recordingHotKeyEnabled: return true
        case .globalHotKeysEnabled: return true
        case .globalSelectionHotKeyEnabled: return false
        case .allowLLMForSelection: return false
        case .onlyConsumeWhenTextFound: return true
        }
    }

    public func isEnabled(_ action: DurnQuickTranslateAction) -> Bool {
        DurnHotKeyCatalog.isEnabled(action.hotKeyIDModel, settings: self)
    }
}

public enum DurnQuickTranslateSettingsStore {
    public static func path(root: String? = nil) -> String {
        let base = root ?? ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return base + "/quick-translate.json"
    }

    public static func load(root: String? = nil) -> DurnQuickTranslateSettings {
        let url = URL(fileURLWithPath: path(root: root))
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DurnQuickTranslateSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    @discardableResult
    public static func save(_ settings: DurnQuickTranslateSettings, root: String? = nil) -> Bool {
        let url = URL(fileURLWithPath: path(root: root))
        do {
            try FileManager.default.createDirectory(atPath: url.deletingLastPathComponent().path,
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(settings)
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }
}

// MARK: - 选中 / 复制文本读取

public struct DurnSelectedTextReading: Codable, Equatable {
    public var text: String
    /// axSelection / clipboard / none
    public var channel: String
    public var detail: String
    public var accessibilityTrusted: Bool
    public var clipboardGeneration: Int
    /// 剪贴板 changeCount 相对进程基线是否变化，用来判断「这次是不是刚复制过」。
    public var clipboardChangedSinceBaseline: Bool

    public init(text: String, channel: String, detail: String,
                accessibilityTrusted: Bool, clipboardGeneration: Int,
                clipboardChangedSinceBaseline: Bool) {
        self.text = text
        self.channel = channel
        self.detail = detail
        self.accessibilityTrusted = accessibilityTrusted
        self.clipboardGeneration = clipboardGeneration
        self.clipboardChangedSinceBaseline = clipboardChangedSinceBaseline
    }

    public var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 只有「选中文本」或「刚刚复制过」才算用户有明确翻译意图。
    public var hasExplicitIntent: Bool {
        channel == "axSelection" || (channel == "clipboard" && clipboardChangedSinceBaseline)
    }

    public static let empty = DurnSelectedTextReading(
        text: "", channel: "none", detail: "没有读到可翻译的文字",
        accessibilityTrusted: false, clipboardGeneration: 0,
        clipboardChangedSinceBaseline: false)
}

public enum DurnSelectedTextReader {
    /// 辅助功能读取当前焦点元素的选中文字；未授权 / 无选中都返回 nil，绝不伪造。
    public static func systemAXSelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            system, kAXFocusedUIElementAttribute as CFString, &focused)
        guard focusStatus == .success, let value = focused,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(value as AnyObject, to: AXUIElement.self)
        var selected: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element, kAXSelectedTextAttribute as CFString, &selected)
        guard status == .success, let text = selected as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    public static func systemClipboard() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    public static func systemClipboardGeneration() -> Int {
        NSPasteboard.general.changeCount
    }

    /// 弹出系统辅助功能授权；返回调用后是否已授权（用户可能稍后才在系统设置里勾选）。
    public static func requestAccessibility() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// 可注入的双通道读取：AX 选中优先，剪贴板兜底。所有系统副作用都由参数注入，便于单测。
    public static func read(trusted: Bool = AXIsProcessTrusted(),
                            selection: () -> String? = systemAXSelection,
                            clipboard: () -> String? = systemClipboard,
                            generation: () -> Int = systemClipboardGeneration,
                            baseline: Int? = nil) -> DurnSelectedTextReading {
        let gen = generation()
        let changed = baseline.map { gen != $0 } ?? false
        if trusted, let ax = selection(), !ax.isEmpty {
            return DurnSelectedTextReading(
                text: ax, channel: "axSelection",
                detail: "辅助功能读取当前选中文字",
                accessibilityTrusted: true, clipboardGeneration: gen,
                clipboardChangedSinceBaseline: changed)
        }
        let copied = clipboard() ?? ""
        if !copied.isEmpty {
            let reason = trusted
                ? "当前没有选中文字，退回剪贴板最近一次复制的内容"
                : "辅助功能未授权，无法读取选中文字；使用剪贴板最近一次复制的内容"
            return DurnSelectedTextReading(
                text: copied, channel: "clipboard", detail: reason,
                accessibilityTrusted: trusted, clipboardGeneration: gen,
                clipboardChangedSinceBaseline: changed)
        }
        return DurnSelectedTextReading(
            text: "", channel: "none",
            detail: trusted ? "没有选中文字，剪贴板也没有文本" : "辅助功能未授权且剪贴板没有文本",
            accessibilityTrusted: trusted, clipboardGeneration: gen,
            clipboardChangedSinceBaseline: changed)
    }
}

// MARK: - OCR 结果可用性

/// Vision OCR 的原始行 → 可翻译文本。宁可如实说「没识别到文字」，也不把一整片
/// 乱码 / 符号当成原文发去翻译。
public struct DurnOCRUsability: Equatable {
    public var text: String
    public var lineCount: Int
    public var rejected: Bool
    public var truncated: Bool
    public var reason: String

    public init(text: String, lineCount: Int, rejected: Bool,
                truncated: Bool, reason: String) {
        self.text = text
        self.lineCount = lineCount
        self.rejected = rejected
        self.truncated = truncated
        self.reason = reason
    }
}

public enum DurnOCRSanity {
    /// 单次翻译的原文上限：超大区域（整屏网页 / 终端）识别出几千字时，
    /// 只取前若干行，避免把一整屏内容塞进翻译请求。
    public static let maxCharacters = 1500
    /// 汉字 / 字母占「有效字符」的最低比例，低于此值判为乱码或纯符号。
    public static let minimumLetterRatio = 0.5

    public static func evaluate(_ lines: [String]) -> DurnOCRUsability {
        let cleaned = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let joined = cleaned.joined(separator: "\n")
        guard !joined.isEmpty else {
            return DurnOCRUsability(text: "", lineCount: 0, rejected: true,
                                    truncated: false, reason: "这张图里没有识别到文字")
        }
        let meaningful = joined.unicodeScalars.filter { scalar in
            let value = scalar.value
            return (0x3400...0x9FFF).contains(value)
                || (0x20000...0x2FA1F).contains(value)
                || (0x41...0x5A).contains(value)
                || (0x61...0x7A).contains(value)
                || (0x3040...0x30FF).contains(value)
                || (0xC0...0x24F).contains(value)
        }.count
        let visible = joined.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        let ratio = visible == 0 ? 0 : Double(meaningful) / Double(visible)
        guard joined.count >= 2, ratio >= minimumLetterRatio else {
            return DurnOCRUsability(text: "", lineCount: cleaned.count, rejected: true,
                                    truncated: false,
                                    reason: "识别结果不像文字，已跳过翻译")
        }
        var text = joined
        var truncated = false
        if text.count > maxCharacters {
            var kept: [String] = []
            var length = 0
            for line in cleaned {
                let extra = line.count + (kept.isEmpty ? 0 : 1)
                if length + extra > maxCharacters { break }
                kept.append(line)
                length += extra
            }
            // 至少保留一行，即使单行本身超长（按字符截断）。
            text = kept.isEmpty
                ? String(joined.prefix(maxCharacters))
                : kept.joined(separator: "\n")
            truncated = true
        }
        return DurnOCRUsability(text: text, lineCount: cleaned.count, rejected: false,
                                truncated: truncated,
                                reason: truncated
                                    ? "文字较多，只翻译前 \(text.count) 字"
                                    : "")
    }
}

// MARK: - 消费决策与去重

public enum DurnQuickTranslateDecision: String, Codable, Equatable {
    case consumeAndTranslate
    case passThrough
    case disabled
}

public enum DurnQuickTranslatePolicy {
    public static func decision(action: DurnQuickTranslateAction,
                                settings: DurnQuickTranslateSettings,
                                reading: DurnSelectedTextReading? = nil) -> DurnQuickTranslateDecision {
        guard settings.isEnabled(action) else { return .disabled }
        guard action == .selection, settings.onlyConsumeWhenTextFound else {
            return .consumeAndTranslate
        }
        guard let reading, reading.hasText, reading.hasExplicitIntent else {
            // 关键：没拿到明确意图就放行，宿主 Ctrl+A 仍能正常移到行首。
            return .passThrough
        }
        return .consumeAndTranslate
    }
}

/// IMK 通道与 Carbon 全局通道可能同时命中同一次物理按键；350ms 内同一动作只处理一次。
public final class DurnQuickTranslateThrottle {
    private var last: [String: TimeInterval] = [:]
    private let lock = NSLock()

    public init() {}

    public func shouldPerform(_ action: DurnQuickTranslateAction,
                              now: TimeInterval = Date().timeIntervalSinceReferenceDate,
                              window: TimeInterval = 0.35) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = action.rawValue
        if let previous = last[key], now - previous < window { return false }
        last[key] = now
        return true
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        last.removeAll()
    }
}

// MARK: - 翻译链路（状态链，不伪造任何一级的结果）

public struct DurnQuickTranslateStep: Codable, Equatable {
    public var stage: String
    public var status: String
    public var detail: String

    public init(stage: String, status: String, detail: String) {
        self.stage = stage
        self.status = status
        self.detail = detail
    }
}

public enum DurnQuickTranslateChain {
    /// 只有「选中 / 复制翻译」且用户显式允许时才用 LLM 兜底。
    /// 截图翻译严格只走系统 OCR + 系统翻译，不依赖任何用户配置的 AI 服务。
    public static func allowsLLMFallback(action: DurnQuickTranslateAction,
                                         settings: DurnQuickTranslateSettings) -> Bool {
        action == .selection && settings.allowLLMForSelection
    }

    /// 兜底判定：只有系统翻译真实失败才允许 LLM 接手。
    public static func needsLLMFallback(_ outcome: DurnTranslationOutcome, allow: Bool) -> Bool {
        allow && !outcome.isSuccess
    }

    /// 把三级链路整理成可展示 / 可断言的状态序列。
    public static func steps(action: DurnQuickTranslateAction,
                             ocrText: String?,
                             apple: DurnTranslationOutcome?,
                             llm: DurnTranslationOutcome?) -> [DurnQuickTranslateStep] {
        var result: [DurnQuickTranslateStep] = []
        if action == .screenshot {
            let hasOCR = !(ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            result.append(DurnQuickTranslateStep(
                stage: "ocr", status: hasOCR ? "ok" : "noText",
                detail: hasOCR ? "文字识别到文字" : "文字识别没有读到文字"))
        }
        if let apple {
            result.append(DurnQuickTranslateStep(stage: "apple", status: apple.status,
                                                 detail: apple.detail))
        }
        if let llm {
            result.append(DurnQuickTranslateStep(stage: "llm", status: llm.status,
                                                 detail: llm.detail))
        }
        return result
    }

    /// 最终采用的译文：优先系统翻译，其次 LLM；都失败就是空串，绝不回填原文。
    public static func finalTranslation(apple: DurnTranslationOutcome?,
                                        llm: DurnTranslationOutcome?) -> (text: String, channel: String) {
        if let apple, apple.isSuccess { return (apple.translated, "系统翻译") }
        if let llm, llm.isSuccess { return (llm.translated, "LLM API") }
        return ("", "none")
    }
}
