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
