import AppKit
import Foundation
import DurnProtocol

/// 菜单点击的**单一命令端点**。
///
/// K-042 实测：菜单项 target 必须指向这个进程内单例，实机（含子菜单）点击才会被
/// 系统投递并产生事件日志；target 留空或指向 IMKInputController 都会静默失效。
/// 生产 `DurnInputController.menu()` 与诊断都不传 target，统一走默认端点，
/// 门禁验证的就是实机那棵菜单树，不再两套 target 假绿。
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
