import AppKit
import DurnCore
import DurnProtocol

/// 自有 NSMenu 弹出器。
///
/// 系统输入法菜单由 TextInputMenuAgent 跨进程托管，只可靠回投一级菜单项。
/// 因此分组 / 多级功能不在系统菜单里展开，而是在 Durn 进程内用普通 NSMenu 弹出。
/// 普通 NSMenu 由 AppKit 自己跟踪，天然支持方向键选择、回车执行、Esc 与点击外部关闭。
public final class DurnFunctionMenuPresenter: NSObject {
    public static let shared = DurnFunctionMenuPresenter()

    /// `popUp` 是同步调用；用强引用保证菜单在跟踪期间不被释放。
    private var activeMenu: NSMenu?

    private override init() {
        super.init()
    }

    /// 在鼠标位置弹出功能菜单。`target` 仍是当前 `DurnInputController`，
    /// 这样菜单项动作继续走既有的 router → `DurnMenuActions` 链路。
    /// `section = nil` 弹出完整分组树；指定 `section` 时只弹该分组的一级子项，
    /// 用于系统菜单里「智能优化 / 插件 / 数据与个性化 / 关于」一级项的分组展开。
    public func present(settings: DurnSettings, target: AnyObject?,
                        section: DurnMenuActions.FunctionMenuSection? = nil) {
        // popUp 是同步嵌套事件循环；target/action 与 doCommand 可能双投，或菜单
        // 跟踪期间再次触发分组动作。已在跟踪时直接拒绝重入，避免内层覆盖并清空
        // 外层的 activeMenu 强引用（外层菜单会在跟踪期被释放 / 状态错乱）。
        guard activeMenu == nil else {
            DurnEventLog.record("function menu present ignored reason=already-presented")
            return
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let menu = DurnMenuActions.makeMenu(
            settings: settings,
            version: version,
            target: target,
            scope: .functionPanel,
            section: section
        )
        let point = Self.menuPoint(near: NSEvent.mouseLocation)

        // accessory 进程先激活，菜单才能拿到方向键 / 回车 / Esc。
        // Durn 的功能窗口统一 hidesOnDeactivate=false，不会被这次激活反向隐藏。
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        activeMenu = menu
        defer { activeMenu = nil }
        DurnEventLog.record(
            "function menu show at x=\(Int(point.x)) y=\(Int(point.y)) "
                + "target=\(target.map { String(describing: type(of: $0)) } ?? "nil")"
        )
        _ = menu.popUp(positioning: nil, at: point, in: nil)
        DurnEventLog.record("function menu dismissed")
    }

    /// 菜单左上角贴着鼠标出现，并夹到鼠标所在屏幕的可见区域内，
    /// 避免在屏幕边缘弹出时被系统挤到看不见的位置。
    static func menuPoint(near mouse: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return mouse }
        let margin: CGFloat = 6
        let x = min(max(mouse.x, visible.minX + margin), visible.maxX - margin)
        // 菜单向下展开；y 预留一行，避免贴顶时整块菜单被翻到屏幕外。
        let y = min(max(mouse.y, visible.minY + margin + 24), visible.maxY - margin)
        return NSPoint(x: x, y: y)
    }
}
