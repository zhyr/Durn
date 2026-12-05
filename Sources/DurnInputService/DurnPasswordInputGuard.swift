import AppKit
import ApplicationServices
import Foundation

/// 密码输入保护：在系统「安全键盘输入」之外，补两类真实存在的密码场景。
/// 1. 终端（Terminal / iTerm2 / Warp / kitty …）的 TTY 密码提示：
///    macOS 不会为 `sudo` / `ssh` 的 TTY 提示自动开启 Secure Event Input，
///    输入法一旦组词，数字会被当成选词、标点会被转全角、回车会被吞掉，
///    最终表现为「密码一直报错」。
/// 2. 浏览器 / 原生应用里的密码框：通过辅助功能子角色 `AXSecureTextField`
///    识别，覆盖 Web 登录框这类不一定触发 Secure Event Input 的场景。
public enum DurnPasswordInputGuard {
    /// 已知会直接读 TTY 密码的终端。只认 bundle id，避免误伤普通文本框。
    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "org.tabby",
        "com.termius.mac"
    ]

    public static func isTerminal(bundleID: String?) -> Bool {
        guard let bundleID = bundleID else { return false }
        return terminalBundleIDs.contains(bundleID)
    }

    /// 宿主类别：决定英文态是否直接放行。判定必须保守，认不出就按普通输入框处理。
    public enum CLIHostKind: Equatable {
        /// Terminal / iTerm2 / Warp / kitty …：整窗都是 TTY，可高置信放行。
        case nativeTerminal
        /// VS Code / Cursor / Windsurf：同一个 app 里既有编辑器也有集成终端，
        /// 必须再用辅助功能确认焦点是终端文本区，否则会误伤编辑器。
        case editorTerminal
        /// 浏览器里的网页终端：只能靠焦点元素的辅助功能标签判断，置信度最低。
        case browserTerminal
        case unknown
    }

    private static let editorBundleIDs: Set<String> = [
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92",   // Cursor
        "com.exafunction.windsurf",        // Windsurf
        "cn.trae.app",                     // Trae（VS Code 同源，含集成终端）
        "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce",
        "com.jetbrains.pycharm",
        "com.jetbrains.pycharm.ce",
        "com.jetbrains.WebStorm",
        "com.jetbrains.goland",
        "com.jetbrains.CLion"
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "company.thebrowser.Browser",      // Arc
        "org.chromium.Chromium"
    ]

    public static func cliHostKind(bundleID: String?) -> CLIHostKind {
        guard let bundleID = bundleID else { return .unknown }
        if terminalBundleIDs.contains(bundleID) { return .nativeTerminal }
        if editorBundleIDs.contains(bundleID) { return .editorTerminal }
        if browserBundleIDs.contains(bundleID) { return .browserTerminal }
        return .unknown
    }

    /// 英文态 CLI 放行的唯一判定入口，纯函数便于单测。
    /// 原生终端直接放行；编辑器 / 浏览器必须由辅助功能确认「焦点是终端」。
    /// 组合串不为空时一律不放行：此时任何按键（尤其是回车）都必须先由会话完成
    /// 上屏，不能让回车绕过上屏交给 TTY 去执行还没写完的命令。
    public static func shouldPassThroughCLIEnglish(bundleID: String?,
                                                   axLooksLikeTerminal: Bool,
                                                   compositionIsEmpty: Bool = true) -> Bool {
        guard compositionIsEmpty else { return false }
        switch cliHostKind(bundleID: bundleID) {
        case .nativeTerminal: return true
        case .editorTerminal, .browserTerminal: return axLooksLikeTerminal
        case .unknown: return false
        }
    }

    /// 只看焦点元素及其最近 4 层父级的描述 / 标题 / 帮助文本，**不读取正文内容**。
    /// 识别不到辅助功能权限或没有终端标签时返回 false，退化为现有组词行为。
    public static func focusedElementLooksLikeTerminal() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focusedValue = focused,
            CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return false }
        var element = focusedValue as! AXUIElement
        for _ in 0..<5 {
            let role = stringAttribute(element, kAXRoleAttribute)
            let labels = [
                stringAttribute(element, kAXDescriptionAttribute),
                stringAttribute(element, kAXTitleAttribute),
                stringAttribute(element, kAXHelpAttribute),
                stringAttribute(element, "AXPlaceholderValue")
            ].joined(separator: " ").lowercased()
            // 只认终端特征词；不碰 kAXValueAttribute，避免读到用户正在敲的内容。
            let isTextSurface = role == "AXTextArea" || role == "AXTextField"
            if isTextSurface, terminalLabelHints.contains(where: { labels.contains($0) }) {
                return true
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                element, kAXParentAttribute as CFString, &parent) == .success,
                let parentValue = parent,
                CFGetTypeID(parentValue) == AXUIElementGetTypeID() else { return false }
            element = parentValue as! AXUIElement
        }
        return false
    }

    private static let terminalLabelHints = [
        "terminal", "shell", "zsh", "bash", "fish", "powershell", "console",
        "终端", "命令"
    ]

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let text = value as? String else { return "" }
        return text
    }

    /// 只匹配「行尾」的密码提示，避免把正文里的 password 当成提示。
    public static func looksLikePasswordPrompt(_ text: String) -> Bool {
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text
        let patterns = [
            #"(?i)\bpassword\s*(for\s+[^:：]+)?\s*[:：]\s*$"#,
            #"(?i)\bpassphrase\s*(for\s+[^:：]+)?\s*[:：]\s*$"#,
            #"(?i)\bpasscode\s*[:：]\s*$"#,
            #"(?i)\bverification code\s*[:：]\s*$"#,
            #"密码\s*[:：]\s*$"#,
            #"口令\s*[:：]\s*$"#
        ]
        return patterns.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    /// 焦点控件在辅助功能里被明确标成安全输入框（原生 / Web 密码框）。
    /// 未获得辅助功能授权时直接返回 false，不影响正常输入。
    public static func focusedFieldIsSecure() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return false }
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement,
                                            kAXSubroleAttribute as CFString, &subrole) == .success,
              let value = subrole as? String else { return false }
        return value == "AXSecureTextField"
    }
}
