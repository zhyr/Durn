import AppKit
import Foundation

/// 候选窗用户拖拽位置的**进程内**记忆（K-027）。
///
/// 定位优先级：用户拖拽位置 > 宿主真实插入点（DurnPanelCaretAnchor）> 默认锚点。
/// 用户把候选窗拖到任意位置后，后续每一次候选窗都跟随这个位置，
/// 直到「重新启用启椟输入法 / 重新初始化」才复位。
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

/// 候选窗跟随输入光标的定位规则（纯函数，便于单测覆盖翻转 / 夹取 / 多屏 / 回退）。
///
/// 输入来自 IMKTextInput 的 `attributes(forCharacterIndex:lineHeightRectangle:)`，
/// 即宿主真实的插入点矩形（屏幕坐标，原点在左下、y 向上）。原生输入框、浏览器、
/// Electron 与终端都走同一条 NSTextInputClient 路径，不读取鼠标位置，也不拿窗口中心估算。
public enum DurnPanelCaretAnchor {
    /// 插入点与候选窗之间的视觉间距。
    public static let gap: CGFloat = 8
    /// 候选窗与屏幕可视区域的最小留白。
    public static let margin: CGFloat = 4
    /// 行高上限：超过说明宿主给的不是插入点矩形（例如整个文档区域），按无效处理并回退。
    private static let maximumCaretHeight: CGFloat = 240
    /// 宽度上限：协议只保证 1 像素宽；整行 / 整块矩形不能当成插入点。
    private static let maximumCaretWidth: CGFloat = 64

    /// 校验宿主返回的插入点矩形。协议保证它是「1 像素宽 + 行高」的光标矩形；
    /// 零宽也合法（有的宿主直接给光标线），但宽 / 高异常说明拿到的不是插入点。
    public static func validated(_ rect: NSRect?) -> NSRect? {
        guard let rect,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width >= 0, rect.width <= maximumCaretWidth,
              rect.height > 0, rect.height <= maximumCaretHeight else {
            return nil
        }
        return rect
    }

    /// 返回插入点落在哪一块屏幕（`screenFrames` 应与 NSScreen.screens 一一对应）。
    /// 退化矩形用中心点判定；跨屏时取与插入点相交面积最大的屏幕。
    public static func screenIndex(for caret: NSRect,
                                   screenFrames: [NSRect]) -> Int? {
        guard !screenFrames.isEmpty else { return nil }
        let probe = NSRect(x: caret.midX, y: caret.midY, width: 1, height: 1)
        var best: (index: Int, area: CGFloat)?
        for (index, frame) in screenFrames.enumerated() {
            let intersection = frame.intersection(probe)
            guard !intersection.isNull else { continue }
            let area = intersection.width * intersection.height
            if area > 0, area > (best?.area ?? 0) {
                best = (index, area)
            }
        }
        if let best { return best.index }
        // 半像素 / 贴边误差：允许 1pt 外扩再判一次。
        return screenFrames.firstIndex { frame in
            frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: caret.midX, y: caret.midY))
        }
    }

    /// 计算候选窗原点：默认放在插入点右下方；右侧不够翻到左侧，下方不够翻到上方，
    /// 两侧都不够时夹回屏幕可视区域。
    public static func origin(caret: NSRect,
                              panelSize: NSSize,
                              screen: NSRect,
                              gap: CGFloat = gap,
                              margin: CGFloat = margin) -> NSPoint {
        let minX = screen.minX + margin
        let maxX = max(minX, screen.maxX - panelSize.width - margin)
        let minY = screen.minY + margin
        let maxY = max(minY, screen.maxY - panelSize.height - margin)

        // 水平：左边缘贴住插入点右侧（右下方）。右侧放不下时翻到插入点左侧。
        var x = caret.maxX + gap
        if x > maxX {
            let flipped = caret.minX - gap - panelSize.width
            x = flipped >= minX ? flipped : maxX
        }
        x = min(max(x, minX), maxX)

        // 垂直：候选窗顶边在插入点下方。下方放不下时翻到插入点上方。
        var y = caret.minY - gap - panelSize.height
        if y < minY {
            let flipped = caret.maxY + gap
            y = flipped <= maxY ? flipped : minY
        }
        y = min(max(y, minY), maxY)

        return NSPoint(x: x, y: y)
    }

    /// 供宿主 App 查询：返回插入点所在屏幕的可视区域。
    public static func visibleFrame(for caret: NSRect) -> NSRect? {
        let screens = NSScreen.screens
        guard let index = screenIndex(for: caret, screenFrames: screens.map(\.frame)) else {
            return nil
        }
        return screens[index].visibleFrame
    }
}
