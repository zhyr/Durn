import AppKit
import Foundation
import DurnProtocol

/// 菜单点击的**单一命令端点**。
///
/// 过去生产菜单用 `target = IMKInputController`、测试与诊断用默认
/// `target = DurnMenuActions.shared`，门禁验证的并不是实机那棵菜单树；
/// 于是「全绿但实机点击静默失效」有两套互不相交的解释。
///
/// `DurnMenuActions.makeMenu` 的默认 target 用于进程内诊断；生产菜单必须
/// 显式传当前 IMKInputController，因为系统跨进程只向控制器投递二级菜单命令。
/// 这个端点只验证 AppKit 的 responds / forwarding 机制，不能替代真实 IMK 投递验证。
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
