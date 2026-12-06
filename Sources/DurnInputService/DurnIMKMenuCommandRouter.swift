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
/// 因此不 override 就会静默失效。
///
/// 命令字典里的 `kIMKCommandMenuItemName` 必须作为 sender 传回去：
/// `setCandidateCount(_:)` / `toggleFuzzyRule(_:)` 等动作靠 representedObject
/// 取 payload，传 nil 或传字典都会让它们解析失败。
///
/// P1-2：系统偶尔不带 NSMenuItem。旧兜底按 selector 取**第一个**匹配项；
/// 10 个模糊音共用 `toggleFuzzyRule:`，于是点「声母 n/l」会错改「平翘舌」。
/// 现在只在 selector 在整棵菜单树里唯一时才允许反查，歧义时记日志并拒绝执行。
public enum DurnIMKMenuCommandRouter {
    /// 不读 representedObject、系统不带 NSMenuItem 时也可直接执行的动作。
    /// 系统一级菜单的偏好设置 tab 导航入口（偏好设置/智能优化/插件/数据与个性化/关于），
    /// 只负责打开偏好设置窗口并切到对应 tab，不需要 payload，故允许 nil sender 直接 sendAction。
    /// 依赖 representedObject 的动作（setCandidateCount/toggleFuzzyRule/插件开关等）
    /// 不在此列，仍强制要求真实 item，杜绝歧义误改配置。
    private static let payloadFreeSelectors: Set<Selector> = [
        #selector(DurnMenuActions.openSettings(_:)),
        #selector(DurnMenuActions.openAIOptimizationSettings(_:)),
        #selector(DurnMenuActions.openPlugins(_:)),
        #selector(DurnMenuActions.openDataPersonalizationSettings(_:)),
        #selector(DurnMenuActions.showAbout(_:)),
    ]

    /// 返回是否由本路由器消费。false 时必须交回 `super.doCommand(by:command:)`。
    @discardableResult
    public static func handle(_ selector: Selector?, info: [AnyHashable: Any]?) -> Bool {
        let payloadItem = info?[kIMKCommandMenuItemName] as? NSMenuItem
        guard let selector else {
            DurnEventLog.record("menu route rejected reason=nil-selector "
                + DurnMenuEventContext.describe(item: payloadItem, selector: nil, route: "router"))
            return false
        }
        let target = DurnMenuActions.shared
        let actionFound = target.responds(to: selector)
        let item = payloadItem ?? Self.menuItem(for: selector)
        let context = DurnMenuEventContext.describe(
            item: item ?? payloadItem, selector: selector, route: "router")
            + " actionFound=\(actionFound) payloadItem=\(payloadItem != nil) "
            + "actionTarget=DurnMenuActions"
        DurnEventLog.record("menu route start \(context)")
        guard actionFound else {
            DurnEventLog.record("menu route rejected reason=action-not-found \(context)")
            return false
        }
        guard let item else {
            // 分组/功能菜单打开动作不读 representedObject，系统不带 NSMenuItem 时
            // 也能直接弹出（它们只在 .systemInput 树，反查完整功能树本就查不到）。
            if Self.payloadFreeSelectors.contains(selector) {
                let sent = NSApplication.shared.sendAction(selector, to: target, from: nil)
                DurnEventLog.record(sent
                    ? "menu action (payload-free, no-item): \(NSStringFromSelector(selector)) \(context)"
                    : "menu action failed (payload-free, no-item): \(NSStringFromSelector(selector)) \(context)")
                return sent
            }
            DurnEventLog.record("imk menu action without payload \(selector)")
            DurnEventLog.record("menu route rejected reason=no-menu-item \(context)")
            return false
        }
        let sent = NSApplication.shared.sendAction(selector, to: target, from: item)
        // 每次真实点击都留一行证据：用户报「点了没反应」时，先看这条是否出现，
        // 就能区分「系统没投递」和「动作跑了但窗口没出来」。
        DurnEventLog.record(sent
            ? "menu action: \(NSStringFromSelector(selector)) \(context)"
            : "menu action failed: \(NSStringFromSelector(selector)) \(context)")
        return sent
    }

    /// 系统未带 NSMenuItem 时的兜底：从真实菜单树按 action 精确反查。
    /// 只有 selector 唯一才安全；多个模糊音 / 插件开关共用 selector 时
    /// 绝不猜第一项，避免静默改错配置。
    public static func menuItem(for selector: Selector,
                                in menu: NSMenu? = nil) -> NSMenuItem? {
        let root = menu ?? DurnMenuActions.makeLookupMenu()
        var matches: [NSMenuItem] = []
        collectItems(with: selector, in: root, into: &matches)
        return matches.count == 1 ? matches[0] : nil
    }

    private static func collectItems(with selector: Selector, in menu: NSMenu,
                                     into result: inout [NSMenuItem]) {
        for item in menu.items {
            if item.action == selector { result.append(item) }
            if let sub = item.submenu { collectItems(with: selector, in: sub, into: &result) }
        }
    }
}
