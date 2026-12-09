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
    /// 退化矩形用中心点判定；跨屏时取与插入点相交面积最大的屏幕；
    /// 贴边 / 屏幕切换瞬间允许 `tolerance` 点的误差，避免瞬时判成「不在任何屏幕」。
    public static func screenIndex(for caret: NSRect,
                                   screenFrames: [NSRect],
                                   tolerance: CGFloat = 16) -> Int? {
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
        // 贴边 / 半像素误差：允许外扩后再判一次。
        let probePoint = NSPoint(x: caret.midX, y: caret.midY)
        if let index = screenFrames.firstIndex(where: {
            $0.insetBy(dx: -tolerance, dy: -tolerance).contains(probePoint)
        }) {
            return index
        }
        // 屏幕切换瞬间可能短暂落在两块屏幕的缝隙里：取最近的屏幕（仍限误差范围）。
        var nearest: (index: Int, distance: CGFloat)?
        for (index, frame) in screenFrames.enumerated() {
            let dx = max(frame.minX - caret.maxX, caret.minX - frame.maxX, 0)
            let dy = max(frame.minY - caret.maxY, caret.minY - frame.maxY, 0)
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= tolerance, distance < (nearest?.distance ?? .greatestFiniteMagnitude) {
                nearest = (index, distance)
            }
        }
        return nearest?.index
    }

    /// 候选窗相对插入点的落位方向。一旦选定就在同一行 / 同一屏幕内保持，
    /// 面板宽高变化不会来回翻转。
    public struct Placement: Equatable {
        public enum Horizontal: String, Equatable {
            case right
            case left
        }
        public enum Vertical: String, Equatable {
            case below
            case above
        }
        public var horizontal: Horizontal
        public var vertical: Vertical

        public init(horizontal: Horizontal, vertical: Vertical) {
            self.horizontal = horizontal
            self.vertical = vertical
        }
    }

    /// 选择落位方向：优先沿用上一次方向（只要还放得下），否则按可用空间翻转。
    /// 宽高变化带来的放不下只翻转一次；下一次即使又放得下也保持当前方向，避免来回跳。
    public static func placement(caret: NSRect,
                                 panelSize: NSSize,
                                 screen: NSRect,
                                 preferred: Placement? = nil,
                                 gap: CGFloat = gap,
                                 margin: CGFloat = margin) -> Placement {
        let fitsRight = caret.maxX + gap + panelSize.width <= screen.maxX - margin
        let fitsLeft = caret.minX - gap - panelSize.width >= screen.minX + margin
        let fitsBelow = caret.minY - gap - panelSize.height >= screen.minY + margin
        let fitsAbove = caret.maxY + gap + panelSize.height <= screen.maxY - margin

        let horizontal: Placement.Horizontal
        if preferred?.horizontal == .right, fitsRight {
            horizontal = .right
        } else if preferred?.horizontal == .left, fitsLeft {
            horizontal = .left
        } else if fitsRight {
            horizontal = .right
        } else if fitsLeft {
            horizontal = .left
        } else {
            // 两侧都放不下（面板比可用空间还宽）：保持原方向夹取，避免无意义翻转。
            horizontal = preferred?.horizontal ?? .right
        }

        let vertical: Placement.Vertical
        if preferred?.vertical == .below, fitsBelow {
            vertical = .below
        } else if preferred?.vertical == .above, fitsAbove {
            vertical = .above
        } else if fitsBelow {
            vertical = .below
        } else if fitsAbove {
            vertical = .above
        } else {
            vertical = preferred?.vertical ?? .below
        }

        return Placement(horizontal: horizontal, vertical: vertical)
    }

    /// 按指定方向计算候选窗原点；最后统一夹回屏幕可视区域。
    public static func origin(caret: NSRect,
                              panelSize: NSSize,
                              screen: NSRect,
                              placement: Placement,
                              gap: CGFloat = gap,
                              margin: CGFloat = margin) -> NSPoint {
        let minX = screen.minX + margin
        let maxX = max(minX, screen.maxX - panelSize.width - margin)
        let minY = screen.minY + margin
        let maxY = max(minY, screen.maxY - panelSize.height - margin)

        var x = placement.horizontal == .right
            ? caret.maxX + gap
            : caret.minX - gap - panelSize.width
        x = min(max(x, minX), maxX)

        var y = placement.vertical == .below
            ? caret.minY - gap - panelSize.height
            : caret.maxY + gap
        y = min(max(y, minY), maxY)

        return NSPoint(x: x, y: y)
    }

    /// 计算候选窗原点：默认放在插入点右下方；右侧不够翻到左侧，下方不够翻到上方，
    /// 两侧都不够时夹回屏幕可视区域。
    public static func origin(caret: NSRect,
                              panelSize: NSSize,
                              screen: NSRect,
                              gap: CGFloat = gap,
                              margin: CGFloat = margin) -> NSPoint {
        let resolved = placement(
            caret: caret, panelSize: panelSize, screen: screen, gap: gap, margin: margin)
        return origin(
            caret: caret, panelSize: panelSize, screen: screen,
            placement: resolved, gap: gap, margin: margin)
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

/// 插入点的「可信状态」：同一宿主内瞬时取不到矩形时沿用上一次可信位置，
/// 避免候选窗在打字过程中突然跳回固定锚点；切换宿主 / 失活时立即清空，
/// 绝不让新应用沿用上一个应用的光标。
public struct DurnCaretAnchorState {
    public enum Update: String, Equatable {
        /// 本次拿到了新的可信矩形。
        case resolved
        /// 本次查询失败，但同一宿主还有上一次可信矩形，继续使用。
        case keptLast = "kept-last"
        /// 当前上下文没有任何可信矩形，只能回退到固定锚点。
        case unavailable
    }

    public private(set) var rect: NSRect?
    public private(set) var hostKey: String?

    public init(rect: NSRect? = nil, hostKey: String? = nil) {
        self.rect = rect
        self.hostKey = hostKey
    }

    /// 激活 / 重新聚焦宿主。同一宿主保留上一次光标；宿主变化立即丢弃。
    public mutating func beginContext(hostKey newHostKey: String?) {
        if hostKey != newHostKey { rect = nil }
        hostKey = newHostKey
    }

    /// 输入源切走 / 宿主进程退出 / 显式重置：没有活动上下文，不能再用旧光标。
    public mutating func reset() {
        rect = nil
        hostKey = nil
    }

    /// 采样一次宿主给出的插入点。`nil` 表示本次查询失败或宿主不提供该能力。
    public mutating func update(hostKey newHostKey: String?, rect newRect: NSRect?) -> Update {
        guard let newHostKey else {
            reset()
            return .unavailable
        }
        if hostKey != newHostKey {
            // 换了应用：上一次光标属于别的宿主，绝不能沿用。
            hostKey = newHostKey
            rect = nil
        }
        if let newRect {
            rect = newRect
            return .resolved
        }
        return rect == nil ? .unavailable : .keptLast
    }
}

/// 候选窗落位方向的记忆：同一行、同一屏幕内优先沿用上一次方向，
/// 只有面板尺寸增长到当前方向放不下时才翻转一次；之后即使又放得下也不来回跳。
/// 换行 / 换屏 / 面板隐藏时复位。
public struct DurnPanelPlacementLatch {
    public private(set) var placement: DurnPanelCaretAnchor.Placement?
    private var caretLineY: CGFloat?
    private var screenFrame: NSRect?

    public init() {}

    public mutating func reset() {
        placement = nil
        caretLineY = nil
        screenFrame = nil
    }

    public mutating func resolve(
        caret: NSRect,
        panelSize: NSSize,
        screen: NSRect,
        gap: CGFloat = DurnPanelCaretAnchor.gap,
        margin: CGFloat = DurnPanelCaretAnchor.margin
    ) -> (origin: NSPoint, placement: DurnPanelCaretAnchor.Placement) {
        // 换行或换屏说明定位上下文变了，重新评估；同一行内宽高变化不重置。
        if let caretLineY, abs(caretLineY - caret.minY) > 1 { reset() }
        if let screenFrame, screenFrame != screen { reset() }

        let resolved = DurnPanelCaretAnchor.placement(
            caret: caret, panelSize: panelSize, screen: screen,
            preferred: placement, gap: gap, margin: margin)
        let origin = DurnPanelCaretAnchor.origin(
            caret: caret, panelSize: panelSize, screen: screen,
            placement: resolved, gap: gap, margin: margin)

        placement = resolved
        caretLineY = caret.minY
        screenFrame = screen
        return (origin, resolved)
    }
}

/// 候选窗最终落位来源。
public enum DurnPanelPlacementMode: String {
    case caret
    case fallbackNoCaret = "fallback-no-caret"
    case fallbackCaretOffscreen = "fallback-caret-offscreen"
    case fallbackCustomDrag = "fallback-custom-drag"
    case fallbackScreenCenter = "fallback-screen-center"
}

public struct DurnPanelPlacementOutcome {
    public var origin: NSPoint
    public var size: NSSize
    public var mode: DurnPanelPlacementMode
    public var placement: DurnPanelCaretAnchor.Placement?
    public var screenIndex: Int?
    public var usedScreen: NSRect
}

/// 纯函数落位引擎：CandidatePanel 与 headless 仿真共用同一套决策，
/// 避免「仿真里对、真实面板里又有一套逻辑」。
public enum DurnPanelPlacementEngine {
    /// - Parameters:
    ///   - fallbackOrigin: 回退模式下的原点（拖拽位置 / 屏幕中央 / 底部居中）。
    ///                     参数为夹取后的尺寸与回退屏幕（主屏）可视区域。
    public static func resolve(
        caretRect: NSRect?,
        rawSize: NSSize,
        screenFrames: [NSRect],
        visibleFrames: [NSRect],
        mainScreenIndex: Int,
        hasCustomPosition: Bool,
        screenCentered: Bool,
        panelBottomInset: CGFloat,
        fallbackOrigin: (NSSize, NSRect) -> NSPoint,
        latch: inout DurnPanelPlacementLatch,
        previousOrigin: NSPoint?,
        moveThreshold: CGFloat = 0.5
    ) -> DurnPanelPlacementOutcome {
        let defaultScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fallbackScreen: NSRect = {
            if visibleFrames.indices.contains(mainScreenIndex) {
                return visibleFrames[mainScreenIndex]
            }
            return visibleFrames.first ?? defaultScreen
        }()

        let caret = DurnPanelCaretAnchor.validated(caretRect)
        let caretScreenIndex = caret.flatMap {
            DurnPanelCaretAnchor.screenIndex(for: $0, screenFrames: screenFrames)
        }
        let usesCaret = !hasCustomPosition && !screenCentered && caretScreenIndex != nil
        let sizingScreen = usesCaret
            ? visibleFrames[caretScreenIndex ?? 0]
            : fallbackScreen

        // 尺寸上限始终按「本轮将使用的屏幕」计算，避免多屏 / 缩放不同导致
        // 两次 show 之间高度被不同上限截断。
        let width = max(0, min(rawSize.width, sizingScreen.width - 16))
        let height = max(0, min(rawSize.height, sizingScreen.height - max(0, panelBottomInset) - 16))
        let size = NSSize(width: width, height: height)

        let mode: DurnPanelPlacementMode
        let placement: DurnPanelCaretAnchor.Placement?
        let screenIndex: Int?
        var origin: NSPoint

        if hasCustomPosition {
            latch.reset()
            mode = .fallbackCustomDrag
            screenIndex = mainScreenIndex
            placement = nil
            origin = fallbackOrigin(size, fallbackScreen)
        } else if screenCentered {
            latch.reset()
            mode = .fallbackScreenCenter
            screenIndex = mainScreenIndex
            placement = nil
            origin = fallbackOrigin(size, fallbackScreen)
        } else if usesCaret, let caret, let caretScreenIndex {
            mode = .caret
            screenIndex = caretScreenIndex
            let resolved = latch.resolve(
                caret: caret,
                panelSize: size,
                screen: visibleFrames[caretScreenIndex])
            placement = resolved.placement
            origin = resolved.origin
        } else {
            latch.reset()
            mode = caret == nil ? .fallbackNoCaret : .fallbackCaretOffscreen
            screenIndex = mainScreenIndex
            placement = nil
            origin = fallbackOrigin(size, fallbackScreen)
        }

        let usedScreen: NSRect = {
            if let screenIndex, visibleFrames.indices.contains(screenIndex) {
                return visibleFrames[screenIndex]
            }
            return fallbackScreen
        }()
        origin = clamp(origin, size: size, screen: usedScreen)

        // 亚像素变化不移动窗口：连续按键 / 异步回填重绘时不能抖动。
        if let previousOrigin,
           abs(origin.x - previousOrigin.x) < moveThreshold,
           abs(origin.y - previousOrigin.y) < moveThreshold {
            origin = previousOrigin
        }

        return DurnPanelPlacementOutcome(
            origin: origin,
            size: size,
            mode: mode,
            placement: placement,
            screenIndex: screenIndex,
            usedScreen: usedScreen
        )
    }

    public static func clamp(_ origin: NSPoint, size: NSSize, screen: NSRect) -> NSPoint {
        let minX = screen.minX + 4
        let maxX = max(minX, screen.maxX - size.width - 4)
        let minY = screen.minY + 4
        let maxY = max(minY, screen.maxY - size.height - 4)
        return NSPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }
}
