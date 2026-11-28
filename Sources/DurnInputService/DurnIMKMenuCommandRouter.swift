import AppKit
import Foundation
import InputMethodKit
import DurnProtocol

/// IMK 菜单命令的唯一路由真源。
///
/// InputMethodKit 的菜单点击有两条可能的投递路径，Durn 必须两条都通：
///  ① AppKit target/action：直接把动作发给 NSMenuItem.target（本类不参与）；
///  ② `IMKInputController.doCommandBySelector:commandDictionary:`：系统把点击
///     转成 selector + 命令字典，真正的 NSMenuItem 在 `kIMKCommandMenuItemName`。
/// 父类默认实现只检查 controller **自己**是否响应 selector，并把
/// **infoDictionary** 当参数传进去。Durn 的动作真源是 `DurnMenuActions.shared`，
/// 因此不 override 就会静默失效：实机点「偏好设置…」没有任何事件日志，
/// 而所有诊断都直接 `NSApp.sendAction`，恰好绕过这条真实路径，所以一直「全绿」。
///
/// 命令字典里的 `kIMKCommandMenuItemName` 必须作为 sender 传回去：
/// `setCandidateCount(_:)` / `setOutputScript(_:)` 等动作靠 representedObject
/// 取 payload，传 nil 或传字典都会让它们解析失败。
public enum DurnIMKMenuCommandRouter {
    /// 返回是否由本路由器消费。false 时必须交回 `super.doCommand(by:command:)`。
    @discardableResult
    public static func handle(_ selector: Selector?, info: [AnyHashable: Any]?) -> Bool {
        guard let selector else { return false }
        let target = DurnMenuActions.shared
        guard target.responds(to: selector) else { return false }
        let item = (info?[kIMKCommandMenuItemName] as? NSMenuItem)
            ?? Self.menuItem(for: selector)
        let sent = NSApplication.shared.sendAction(selector, to: target, from: item)
        // 成功由动作自己记事件（如 open settings）；这里只记失败，避免
        // 每次点菜单都额外写一行，放大日志并发量。
        if !sent { DurnEventLog.record("imk menu action failed \(selector)") }
        return sent
    }

    /// 系统未带 NSMenuItem 时的兜底：从真实菜单树按 action 精确反查，
    /// 保证 payload 可用。绝不按标题文本猜测语义。
    public static func menuItem(for selector: Selector,
                                in menu: NSMenu? = nil) -> NSMenuItem? {
        let root = menu ?? DurnMenuActions.makeMenu(settings: DurnSettings())
        for item in root.items {
            if item.action == selector { return item }
            if let sub = item.submenu, let hit = menuItem(for: selector, in: sub) { return hit }
        }
        return nil
    }
}
