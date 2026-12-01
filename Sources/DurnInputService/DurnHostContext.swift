import AppKit
import ApplicationServices
import Foundation
import DurnCore

// MARK: - 真实宿主上下文：前台应用 + 辅助功能焦点控件

/// K-038：识别浏览器地址栏。
///
/// 三层能力严格区分，绝不把「前台是浏览器」谎称为「已确认在地址栏」：
/// ① NSWorkspace.frontmostApplication 读 bundle id（无需授权，永远可用）；
/// ② AXIsProcessTrusted 为真时读系统级焦点元素的 role / subrole / description，
///    只有 AXURLField 或明确含 Address / 地址 / 搜索 / URL 的文本框才算地址栏；
/// ③ 未授权或非浏览器时完全靠输入形态（www. / http / 域名点号）自识别。
public enum DurnHostContextProvider {
    public static func current() -> DurnHostContextSnapshot {
        let app = NSWorkspace.shared.frontmostApplication
        let bundleID = app?.bundleIdentifier ?? ""
        let name = app?.localizedName ?? ""
        let browser = DurnTextAssistPolicy.isBrowser(bundleIdentifier: bundleID)
        let trusted = AXIsProcessTrusted()

        var role = "", description = "", addressBar = false
        if trusted {
            let system = AXUIElementCreateSystemWide()
            var focused: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(
                system, kAXFocusedUIElementAttribute as CFString, &focused)
            if status == .success, let focused {
                let element = focused as! AXUIElement
                role = axString(element, kAXRoleAttribute) ?? ""
                let subrole = axString(element, kAXSubroleAttribute) ?? ""
                description = [axString(element, kAXDescriptionAttribute),
                               axString(element, kAXTitleAttribute),
                               axString(element, kAXPlaceholderValueAttribute)]
                    .compactMap { $0 }.joined(separator: " ")
                let lowered = description.lowercased()
                let hints = ["address", "search", "url", "location", "地址", "搜索", "网址", "位置"]
                addressBar = subrole == "AXURLField"
                    || (role == "AXTextField" && hints.contains(where: { lowered.contains($0) }))
                    || (role == "AXTextField" && lowered.contains("and search"))
                if !subrole.isEmpty { role += "/\(subrole)" }
            }
        }

        let detection: String
        if addressBar { detection = "ax-address-bar" }
        else if bundleID.isEmpty { detection = "none" }
        else if browser { detection = "browser-bundle" }
        else { detection = "shape-only" }

        return DurnHostContextSnapshot(
            bundleIdentifier: bundleID, applicationName: name,
            isBrowser: browser, isAddressBar: addressBar,
            axTrusted: trusted, detection: detection,
            focusedRole: role, focusedDescription: description)
    }

    /// 把真实实现装进 Core 的注入点。诊断可在调用后覆盖成固定快照。
    public static func install() {
        DurnTextAssistEnvironment.hostContextProvider = { current() }
    }

    /// 读取当前焦点控件里的选中文本（辅助功能未授权时返回空串）。
    /// AI 助手用它把用户真正选中的内容带进窗口，而不是偷偷读取整段文档。
    public static func selectedText() -> String {
        guard AXIsProcessTrusted() else { return "" }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return "" }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return "" }
        return (value as? String) ?? ""
    }

    /// 当前焦点窗口标题：AI 提示词生成用它识别「窗口: chrome」。
    public static func focusedWindowTitle() -> String {
        guard AXIsProcessTrusted() else { return "" }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return "" }
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focused as! AXUIElement, kAXWindowAttribute as CFString, &window) == .success,
              let window else { return "" }
        return axString(window as! AXUIElement, kAXTitleAttribute) ?? ""
    }

    private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return nil }
        return value as? String
    }
}
