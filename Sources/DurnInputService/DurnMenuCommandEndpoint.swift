import AppKit
import Foundation
import DurnProtocol

/// 菜单点击的**单一命令端点**。
///
/// 过去生产菜单用 `target = IMKInputController`、测试与诊断用默认
/// `target = DurnMenuActions.shared`，门禁验证的并不是实机那棵菜单树；
/// 于是「全绿但实机点击静默失效」有两套互不相交的解释。
///
/// 现在 `DurnMenuActions.makeMenu` 的默认 target 就是这个端点，生产菜单
/// 也直接用默认值。它按 IMK 控制器的同样的两件事做转发：
///   ① `responds(to:)` 让 AppKit 认为菜单项可投递；
///   ② `forwardingTarget(for:)` 把 action 交给唯一动作真源。
/// 系统的 `doCommand(by:command:)` 仍然由 `DurnInputController` override，
/// 但同样进 `DurnIMKMenuCommandRouter`；两条路共用一套动作与幂等保护。
public final class DurnMenuCommandEndpoint: NSObject {
    public static let shared = DurnMenuCommandEndpoint()

    private override init() { super.init() }

    public override func responds(to aSelector: Selector!) -> Bool {
        if let aSelector, DurnMenuActions.shared.responds(to: aSelector) { return true }
        return super.responds(to: aSelector)
    }

    public override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let aSelector, DurnMenuActions.shared.responds(to: aSelector) {
            return DurnMenuActions.shared
        }
        return super.forwardingTarget(for: aSelector)
    }

    /// 供 IMK `doCommand(by:command:)` 与诊断共用的真实命令入口。
    @discardableResult
    public func handle(_ selector: Selector?, info: [AnyHashable: Any]?) -> Bool {
        DurnIMKMenuCommandRouter.handle(selector, info: info)
    }
}
