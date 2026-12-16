import AppKit
import ApplicationServices

// 截图翻译的「优先路径」：屏幕里已经有可选中文字时，直接用辅助功能读出来送去翻译，
// 不抓屏、不做 OCR。只有读不到文字（图片 / 视频 / 游戏 / 无辅助功能权限）才退回框选截图。
// 这里只读「当前前台应用的选中文字」，绝不读剪贴板，避免把无关内容当成选区。

public enum DurnAXSelectionSource: String, Codable, Equatable {
    case focusedElement
    case application

    public var displayName: String {
        switch self {
        case .focusedElement: return "焦点元素"
        case .application: return "当前应用"
        }
    }
}

public enum DurnAXSelectionOutcome: Equatable {
    case text(String, source: DurnAXSelectionSource)
    /// 有焦点输入框，但没有选中任何内容。
    case emptyWithTextElement
    /// 当前应用没有可读取文字的焦点元素（图片查看器 / 视频 / 游戏等）。
    case emptyWithoutTextElement
    /// 选区长度不为 0 却读不到文字：通常是选区跨了多个元素。
    case selectionAcrossElements
    /// 密码框：不读、不翻、也不退回 OCR。
    case secureField
    case notTrusted
    /// 前台是 Durn 自己（菜单 / 结果窗口），没有可翻译的宿主选区。
    case ownApp
    case unreadable(String)

    /// 面向使用者的一句话：说明为什么没走「选中文字」这条路。
    public var note: String {
        switch self {
        case .text: return "已读取当前选中的文字"
        case .emptyWithTextElement: return "没有选中文字，改为框选截图"
        case .emptyWithoutTextElement: return "这里没有可读取的文字，改为框选截图"
        case .selectionAcrossElements: return "选区跨了多个区域，改为框选截图"
        case .secureField: return "这是密码框，内容不能读取也不能翻译"
        case .notTrusted: return "没有辅助功能权限，改为框选截图"
        case .ownApp: return "当前是 Durn 自己的窗口，改为框选截图"
        case .unreadable(let reason): return "\(reason)，改为框选截图"
        }
    }

    /// 是否应当继续走「框选 + OCR」兜底。
    public var shouldFallBackToOCR: Bool {
        switch self {
        case .text, .secureField: return false
        case .emptyWithTextElement, .emptyWithoutTextElement, .selectionAcrossElements,
             .notTrusted, .ownApp, .unreadable: return true
        }
    }

    /// 兜底时放在结果状态最前面的短原因（不带「改为框选截图」，避免和 pathNote 重复）。
    public var shortReason: String {
        switch self {
        case .emptyWithTextElement: return "没有选中文字"
        case .emptyWithoutTextElement: return "这里没有可读取的文字"
        case .selectionAcrossElements: return "选区跨了多个区域"
        case .notTrusted: return "没有辅助功能权限"
        case .ownApp: return "当前是 Durn 窗口"
        case .unreadable(let reason): return reason
        case .text, .secureField: return ""
        }
    }
}

/// 辅助功能读到的事实，单独抽出来便于单测覆盖每一种边界。
public struct DurnAXSelectionSnapshot: Equatable {
    public var focusedRole: String?
    public var focusedSubrole: String?
    public var selectedText: String?
    public var selectedRangeLength: Int
    /// 焦点元素读取失败时的短说明（例如应用不提供辅助功能）。
    public var focusError: String?
    public var appSelectedText: String?

    public init(focusedRole: String? = nil, focusedSubrole: String? = nil,
                selectedText: String? = nil, selectedRangeLength: Int = 0,
                focusError: String? = nil, appSelectedText: String? = nil) {
        self.focusedRole = focusedRole
        self.focusedSubrole = focusedSubrole
        self.selectedText = selectedText
        self.selectedRangeLength = selectedRangeLength
        self.focusError = focusError
        self.appSelectedText = appSelectedText
    }
}

public enum DurnAXSelectionProbe {
    public static let secureSubrole = "AXSecureTextField"

    /// 可聚焦且能承载文字选区的角色。命中即说明「有输入框但没选中」。
    public static let textRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String,
        kAXComboBoxRole as String, "AXSearchField", "AXWebArea"
    ]

    /// 纯函数：判定顺序固定，避免密码框被当成普通输入框或跨元素选区被误报为空。
    public static func classify(trusted: Bool, isOwnApp: Bool,
                                snapshot: DurnAXSelectionSnapshot) -> DurnAXSelectionOutcome {
        guard trusted else { return .notTrusted }
        guard !isOwnApp else { return .ownApp }
        if snapshot.focusedSubrole == secureSubrole { return .secureField }
        if let text = snapshot.selectedText,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text, source: .focusedElement)
        }
        if let text = snapshot.appSelectedText,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text, source: .application)
        }
        if snapshot.selectedRangeLength > 0 { return .selectionAcrossElements }
        if let error = snapshot.focusError { return .unreadable(error) }
        if let role = snapshot.focusedRole, textRoles.contains(role) {
            return .emptyWithTextElement
        }
        return .emptyWithoutTextElement
    }

    /// 读取前台应用真实的 AX 选中文字。任何一步失败都返回可解释的边界结果。
    public static func read(
        frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        trusted: Bool = AXIsProcessTrusted()
    ) -> DurnAXSelectionOutcome {
        guard trusted else { return .notTrusted }
        guard let pid = frontmostPID else { return .emptyWithoutTextElement }
        guard pid != ProcessInfo.processInfo.processIdentifier else { return .ownApp }

        let app = AXUIElementCreateApplication(pid)
        var snapshot = DurnAXSelectionSnapshot()
        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            app, kAXFocusedUIElementAttribute as CFString, &focusedRef)

        if focusStatus == .success, let value = focusedRef,
           CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = unsafeDowncast(value as AnyObject, to: AXUIElement.self)
            snapshot.focusedRole = stringAttribute(element, kAXRoleAttribute)
            snapshot.focusedSubrole = stringAttribute(element, kAXSubroleAttribute)
            // 密码框连读都不读：从这里直接返回，绝不把内容带进翻译链路。
            if snapshot.focusedSubrole == secureSubrole {
                return .secureField
            }
            snapshot.selectedText = stringAttribute(element, kAXSelectedTextAttribute)
            snapshot.selectedRangeLength = selectedRangeLength(element)
        } else if focusStatus != .success, focusStatus != .noValue {
            snapshot.focusError = focusErrorText(focusStatus)
        }

        if snapshot.selectedText == nil {
            snapshot.appSelectedText = stringAttribute(app, kAXSelectedTextAttribute)
        }
        return classify(trusted: true, isOwnApp: false, snapshot: snapshot)
    }

    // MARK: - AX 细节

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let string = value as? String else { return nil }
        return string
    }

    private static func selectedRangeLength(_ element: AXUIElement) -> Int {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let raw = value, CFGetTypeID(raw) == AXValueGetTypeID() else { return 0 }
        var range = CFRange()
        let axValue = unsafeDowncast(raw as AnyObject, to: AXValue.self)
        guard AXValueGetValue(axValue, .cfRange, &range) else { return 0 }
        return range.length
    }

    private static func focusErrorText(_ error: AXError) -> String {
        switch error {
        case .apiDisabled, .notImplemented:
            return "这个应用不支持辅助功能读取"
        case .attributeUnsupported:
            return "这个应用读不到选中文字"
        case .cannotComplete:
            return "暂时读不到这个应用"
        default:
            return "读取选中文字失败"
        }
    }
}
