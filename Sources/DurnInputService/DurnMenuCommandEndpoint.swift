import AppKit
import Foundation
import DurnProtocol

/// 进程内菜单命令端点。
///
/// 仅用于诊断/测试直接构造的菜单树（`makeMenu` 不传 target 时的默认值），以及
/// `doCommand` 路由的进程内转发。**生产菜单不能用它当 target**：系统输入法菜单由
/// TextInputMenuAgent 跨进程托管，二级子菜单命令只会回投给当前 IMKInputController，
/// 指向独立端点会让真实子菜单点击被静默丢弃（K-042 的错误结论导致过这一回归）。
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
