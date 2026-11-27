import AppKit
import Foundation

/// 候选窗用户拖拽位置的**进程内**记忆（K-027）。
///
/// 产品口径：默认仍是「屏幕中间底部 / 居中」；用户把候选窗拖到任意位置后，
/// 后续每一次候选窗都跟随这个位置，直到「重新启用启椟输入法 / 重新初始化」才复位。
///
/// 因此这里刻意**不写盘**：进程一退出（停用/启用输入源、注销重登、输入法重启）
/// 记忆自然清空，回到默认锚点。偏好设置里改「候选窗锚点」或菜单点
/// 「重置候选窗位置」也会立即复位。
///
/// 存的是相对主屏可视区域原点的偏移，而不是绝对屏幕坐标：换外接显示器或
/// 屏幕分辨率变化后窗口仍落在同一相对位置，且每次显示都夹回可见区域。
public final class DurnPanelPosition {
    public static let shared = DurnPanelPosition()

    private let lock = NSLock()
    private var relative: NSPoint?

    private init() {}

    public var hasCustomPosition: Bool {
        lock.lock(); defer { lock.unlock() }
        return relative != nil
    }

    /// 测试 / 诊断用：当前保存的相对偏移。
    public var relativeOrigin: NSPoint? {
        lock.lock(); defer { lock.unlock() }
        return relative
    }

    public func reset() {
        lock.lock(); relative = nil; lock.unlock()
    }

    public func store(origin: NSPoint, screen: NSRect) {
        let value = NSPoint(x: origin.x - screen.minX, y: origin.y - screen.minY)
        lock.lock(); relative = value; lock.unlock()
    }

    /// 给定当前主屏可视区域与默认锚点，返回本轮真实的窗口原点。
    /// 无自定义位置时原样返回 `defaultOrigin`；有则映射相对偏移并夹回屏幕内。
    public func origin(
        for screen: NSRect,
        defaultOrigin: NSPoint,
        panelSize: NSSize
    ) -> NSPoint {
        lock.lock()
        let stored = relative
        lock.unlock()
        guard let stored else { return defaultOrigin }
        let minY = screen.minY + 4
        let maxY = max(minY, screen.maxY - panelSize.height - 4)
        let minX = screen.minX + 4
        let maxX = max(minX, screen.maxX - panelSize.width - 4)
        return NSPoint(
            x: min(max(screen.minX + stored.x, minX), maxX),
            y: min(max(screen.minY + stored.y, minY), maxY)
        )
    }
}
