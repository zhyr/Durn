import AppKit
import Foundation
import DurnInputService
import DurnProtocol

/// headless 落位仿真：用真实 `DurnPanelPlacementEngine` / `DurnCaretAnchorState` /
/// `DurnPanelPlacementLatch` 逐步计算面板原点，并用独立不变量判定「异常跳」。
/// 只覆盖几何与定位时序，不读取真实输入法宿主。

private struct PanelSimScreen: Equatable {
    let frame: NSRect
    let visible: NSRect
}

private struct PanelSimFrame {
    let label: String
    /// 宿主原始返回的光标矩形（可能瞬时无效 / 被翻转或缩放写坏）。
    let hostCaret: NSRect?
    /// 宿主身份，用于验证跨应用不沿用旧光标。
    let hostKey: String?
    let size: NSSize
    let screens: [PanelSimScreen]
    let mainIndex: Int
    let hasCustomPosition: Bool
    let screenCentered: Bool
    let hideBeforeShow: Bool
    let restartContext: Bool
    let customOrigin: NSPoint?

    init(
        label: String,
        caret: NSRect?,
        hostKey: String? = "com.app.a",
        size: NSSize,
        screens: [PanelSimScreen],
        mainIndex: Int = 0,
        hasCustomPosition: Bool = false,
        screenCentered: Bool = false,
        hideBeforeShow: Bool = false,
        restartContext: Bool = false,
        customOrigin: NSPoint? = nil,
        rawHostCaret: NSRect? = nil
    ) {
        self.label = label
        self.hostCaret = rawHostCaret ?? caret
        self.hostKey = hostKey
        self.size = size
        self.screens = screens
        self.mainIndex = mainIndex
        self.hasCustomPosition = hasCustomPosition
        self.screenCentered = screenCentered
        self.hideBeforeShow = hideBeforeShow
        self.restartContext = restartContext
        self.customOrigin = customOrigin
    }
}

private struct PanelSimSample {
    let frame: PanelSimFrame
    let trustedCaret: NSRect?
    let outcome: DurnPanelPlacementOutcome
}

private struct PanelSimReport {
    var trace: [String] = []
    var anomalies: [String] = []
    var samples: [PanelSimSample] = []
}

private enum PanelSimulator {
    static let inset: CGFloat = 123
    static let eps: CGFloat = 0.05

    static func run(_ name: String, frames: [PanelSimFrame]) -> PanelSimReport {
        var report = PanelSimReport()
        report.trace.append("scenario \(name)")
        var caretState = DurnCaretAnchorState()
        var latch = DurnPanelPlacementLatch()
        var previousOrigin: NSPoint?
        var previous: PanelSimSample?

        for frame in frames {
            if frame.restartContext {
                caretState.reset()
                latch.reset()
            }
            if frame.hideBeforeShow {
                latch.reset()
            }
            // 与控制器 caretRect(for:) 一致：宿主原始矩形先校验尺寸与屏幕归属，
            // 无效时按 nil 处理，让同一宿主继续使用上一次可信光标。
            let validHostCaret: NSRect? = {
                guard let raw = frame.hostCaret,
                      let validated = DurnPanelCaretAnchor.validated(raw),
                      DurnPanelCaretAnchor.screenIndex(
                        for: validated,
                        screenFrames: frame.screens.map(\.frame)) != nil else {
                    return nil
                }
                return validated
            }()
            _ = caretState.update(hostKey: frame.hostKey, rect: validHostCaret)
            let trusted = caretState.rect
            var outcome = DurnPanelPlacementEngine.resolve(
                caretRect: trusted,
                rawSize: frame.size,
                screenFrames: frame.screens.map(\.frame),
                visibleFrames: frame.screens.map(\.visible),
                mainScreenIndex: frame.mainIndex,
                hasCustomPosition: frame.hasCustomPosition,
                screenCentered: frame.screenCentered,
                panelBottomInset: inset,
                fallbackOrigin: { size, screen in
                    var origin = NSPoint(x: screen.midX - size.width / 2,
                                         y: screen.minY + inset)
                    if frame.screenCentered {
                        origin.y = screen.midY - size.height / 2
                    }
                    if frame.hasCustomPosition {
                        origin = frame.customOrigin ?? origin
                    }
                    return DurnPanelPlacementEngine.clamp(origin, size: size, screen: screen)
                },
                latch: &latch,
                previousOrigin: previousOrigin
            )

            // 复刻真实 show() 的顺序：borderless 窗口 setContentSize 不改变原点
            // （本机实测），随后 movePanel 只在任一轴差 ≥ 0.5 时真正移动。
            if let resizedOrigin = previousOrigin {
                let moved = abs(resizedOrigin.x - outcome.origin.x) >= 0.5
                    || abs(resizedOrigin.y - outcome.origin.y) >= 0.5
                if !moved { outcome.origin = resizedOrigin }
            }

            var line = "  \(frame.label): host=\(fmt(frame.hostCaret))"
            line += " trusted=\(fmt(trusted))"
            line += " size=\(fmt(frame.size))"
            line += " origin=\(fmt(outcome.origin))"
            line += " mode=\(outcome.mode.rawValue)"
            line += " placement=\(fmt(outcome.placement))"
            line += " screen=\(outcome.screenIndex.map(String.init) ?? "nil")"
            report.trace.append(line)

            if let previous {
                check(previous: previous,
                      current: frame,
                      currentTrusted: trusted,
                      outcome: outcome,
                      report: &report)
            }
            let sample = PanelSimSample(frame: frame, trustedCaret: trusted, outcome: outcome)
            report.samples.append(sample)
            previous = sample
            previousOrigin = outcome.origin
        }
        return report
    }

    private static func check(previous: PanelSimSample,
                              current: PanelSimFrame,
                              currentTrusted: NSRect?,
                              outcome: DurnPanelPlacementOutcome,
                              report: inout PanelSimReport) {
        let prevFrame = previous.frame
        let prevOutcome = previous.outcome
        let prevCaret = previous.trustedCaret

        let sameInputs = prevCaret == currentTrusted
            && current.screens == prevFrame.screens
            && current.hasCustomPosition == prevFrame.hasCustomPosition
            && current.screenCentered == prevFrame.screenCentered
            && current.mainIndex == prevFrame.mainIndex
            && current.hostKey == prevFrame.hostKey
            && !current.hideBeforeShow
            && !current.restartContext

        // 1) 文本、光标、尺寸、屏幕都没变：不允许重新算出一个不同的位置。
        if sameInputs, prevFrame.size == current.size {
            if !originEqual(outcome.origin, prevOutcome.origin) {
                report.anomalies.append(
                    "\(current.label): 输入完全未变但位置从 \(fmt(prevOutcome.origin)) 变为 \(fmt(outcome.origin))")
            }
        }

        // 2) 亚像素抖动：光标移动 < 1pt 且尺寸 / 屏幕未变时，真实窗口原点位移不得 > 1pt。
        let dx = outcome.origin.x - prevOutcome.origin.x
        let dy = outcome.origin.y - prevOutcome.origin.y
        if let prevCaret, let currentTrusted,
           abs(currentTrusted.minX - prevCaret.minX) < 1,
           abs(currentTrusted.minY - prevCaret.minY) < 1,
           prevFrame.size == current.size,
           current.screens == prevFrame.screens,
           abs(dx) > 1 || abs(dy) > 1 {
            report.anomalies.append(
                "\(current.label): 光标几乎未动却位移 \(fmt(NSPoint(x: dx, y: dy)))（亚像素抖动）")
        }

        // 3) 隐藏 / 重建后：同样输入必须回到同样位置，不能从零开始重算。
        if (current.hideBeforeShow || current.restartContext),
           prevFrame.size == current.size,
           prevFrame.screens == current.screens,
           prevFrame.hasCustomPosition == current.hasCustomPosition,
           prevFrame.screenCentered == current.screenCentered {
            if !originEqual(outcome.origin, prevOutcome.origin) {
                report.anomalies.append(
                    "\(current.label): 隐藏/重建后同输入位置从 \(fmt(prevOutcome.origin)) 变为 \(fmt(outcome.origin))")
            }
        }

        // 4) 必须用本轮目标屏幕（光标所在屏幕 / 回退时主屏）的可用区域。
        let expectedIndex: Int? = {
            if outcome.mode == .caret, let caret = currentTrusted {
                return DurnPanelCaretAnchor.screenIndex(
                    for: caret, screenFrames: current.screens.map(\.frame))
            }
            return current.screens.indices.contains(current.mainIndex) ? current.mainIndex : nil
        }()
        if outcome.screenIndex != expectedIndex {
            report.anomalies.append(
                "\(current.label): 用了错误的屏幕可用区域 screen=\(outcome.screenIndex.map(String.init) ?? "nil") expected=\(expectedIndex.map(String.init) ?? "nil")")
        }
        if let index = expectedIndex, current.screens.indices.contains(index) {
            let screen = current.screens[index].visible
            if !contains(outcome.origin, size: outcome.size, screen: screen) {
                report.anomalies.append(
                    "\(current.label): 原点 \(fmt(outcome.origin)) 超出目标屏幕可用区域 \(fmt(screen))")
            }
        }

        // 5) 换边必须是必要的：如果沿用上一方向仍放得下，就不允许翻转。
        //    跨屏 / 换行 / 隐藏 / 重建会主动复位落位方向，不属于异常。
        let prevCaretScreen = prevCaret.flatMap {
            DurnPanelCaretAnchor.screenIndex(for: $0, screenFrames: prevFrame.screens.map(\.frame))
        }
        let currentCaretScreen = currentTrusted.flatMap {
            DurnPanelCaretAnchor.screenIndex(for: $0, screenFrames: current.screens.map(\.frame))
        }
        let sameLine: Bool = {
            guard let prevCaret, let currentTrusted else { return false }
            return abs(prevCaret.minY - currentTrusted.minY) <= 1
        }()
        let sameCaretScreen = prevFrame.screens == current.screens
            && prevCaretScreen == currentCaretScreen
            && sameLine
            && !current.hideBeforeShow
            && !current.restartContext
        if sameCaretScreen,
           let prevPlacement = prevOutcome.placement,
           let placement = outcome.placement,
           prevPlacement != placement,
           let trusted = currentTrusted {
            let expectedIndex = DurnPanelCaretAnchor.screenIndex(
                for: trusted, screenFrames: current.screens.map(\.frame))
            if let index = expectedIndex, current.screens.indices.contains(index) {
                let carry = DurnPanelCaretAnchor.placement(
                    caret: trusted,
                    panelSize: outcome.size,
                    screen: current.screens[index].visible,
                    preferred: prevPlacement)
                if carry == prevPlacement {
                    report.anomalies.append(
                        "\(current.label): 上一方向仍放得下却从 \(prevPlacement) 翻到 \(placement)")
                }
            }
        }

        // 6) 尺寸变化只能沿远离光标的方向生长：贴光标的一边不能动（夹取除外）。
        if prevCaret == currentTrusted,
           prevFrame.screens == current.screens,
           !current.hasCustomPosition,
           !current.screenCentered,
           outcome.mode == .caret,
           prevOutcome.mode == .caret,
           prevOutcome.placement == outcome.placement,
           prevFrame.size != current.size || outcome.size != prevOutcome.size,
           let trusted = currentTrusted {
            let index = DurnPanelCaretAnchor.screenIndex(
                for: trusted, screenFrames: current.screens.map(\.frame))
            if let index, current.screens.indices.contains(index) {
                let screen = current.screens[index].visible
                checkAnchorEdge(
                    previous: prevOutcome, current: outcome, screen: screen,
                    label: current.label, report: &report)
            }
        }

        // 7) 尺寸必须按本轮目标屏幕重新夹取：缩放 / 可用区不同的屏幕不能沿用上一块屏幕的缓存值。
        let sizingScreen: PanelSimScreen? = {
            if let index = expectedIndex, current.screens.indices.contains(index) {
                return current.screens[index]
            }
            return current.screens.first
        }()
        if let sizingScreen {
            let expectedWidth = min(max(0, current.size.width),
                                    max(0, sizingScreen.visible.width - 16))
            let expectedHeight = min(max(0, current.size.height),
                                     max(0, sizingScreen.visible.height - inset - 16))
            if abs(outcome.size.width - expectedWidth) > eps
                || abs(outcome.size.height - expectedHeight) > eps {
                report.anomalies.append(
                    "\(current.label): 尺寸 \(fmt(outcome.size)) 未按目标屏幕 \(fmt(sizingScreen.visible)) 夹取，expected=\(fmt(NSSize(width: expectedWidth, height: expectedHeight)))")
            }
        }
    }

    private static func checkAnchorEdge(previous: DurnPanelPlacementOutcome,
                                        current: DurnPanelPlacementOutcome,
                                        screen: NSRect,
                                        label: String,
                                        report: inout PanelSimReport) {
        guard let placement = current.placement else { return }
        switch placement.horizontal {
        case .right:
            if !isClampedX(previous, screen: screen), !isClampedX(current, screen: screen),
               abs(current.origin.x - previous.origin.x) > eps {
                report.anomalies.append(
                    "\(label): 右下方尺寸变化把左边缘从 \(fmt(previous.origin.x)) 挪到 \(fmt(current.origin.x))")
            }
        case .left:
            let prevRight = previous.origin.x + previous.size.width
            let currRight = current.origin.x + current.size.width
            if !isClampedX(previous, screen: screen), !isClampedX(current, screen: screen),
               abs(currRight - prevRight) > eps {
                report.anomalies.append(
                    "\(label): 左下方尺寸变化把右边缘从 \(fmt(prevRight)) 挪到 \(fmt(currRight))")
            }
        }

        switch placement.vertical {
        case .below:
            let prevTop = previous.origin.y + previous.size.height
            let currTop = current.origin.y + current.size.height
            if !isClampedY(previous, screen: screen), !isClampedY(current, screen: screen),
               abs(currTop - prevTop) > eps {
                report.anomalies.append(
                    "\(label): 下方尺寸变化把顶边从 \(fmt(prevTop)) 挪到 \(fmt(currTop))")
            }
        case .above:
            if !isClampedY(previous, screen: screen), !isClampedY(current, screen: screen),
               abs(current.origin.y - previous.origin.y) > eps {
                report.anomalies.append(
                    "\(label): 上方尺寸变化把下边缘从 \(fmt(previous.origin.y)) 挪到 \(fmt(current.origin.y))")
            }
        }
    }

    private static func isClampedX(_ outcome: DurnPanelPlacementOutcome, screen: NSRect) -> Bool {
        let minX = screen.minX + 4
        let maxX = max(minX, screen.maxX - outcome.size.width - 4)
        return abs(outcome.origin.x - minX) < eps || abs(outcome.origin.x - maxX) < eps
    }

    private static func isClampedY(_ outcome: DurnPanelPlacementOutcome, screen: NSRect) -> Bool {
        let minY = screen.minY + 4
        let maxY = max(minY, screen.maxY - outcome.size.height - 4)
        return abs(outcome.origin.y - minY) < eps || abs(outcome.origin.y - maxY) < eps
    }

    private static func contains(_ origin: NSPoint, size: NSSize, screen: NSRect) -> Bool {
        origin.x >= screen.minX + 4 - eps
            && origin.x + size.width <= screen.maxX - 4 + eps
            && origin.y >= screen.minY + 4 - eps
            && origin.y + size.height <= screen.maxY - 4 + eps
    }

    private static func originEqual(_ a: NSPoint, _ b: NSPoint) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps
    }

    private static func fmt(_ rect: NSRect?) -> String {
        guard let rect else { return "nil" }
        return String(format: "(%.1f,%.1f %.1fx%.1f)", rect.origin.x, rect.origin.y,
                      rect.width, rect.height)
    }

    private static func fmt(_ value: CGFloat) -> String {
        String(format: "%.1f", value)
    }

    private static func fmt(_ point: NSPoint) -> String {
        String(format: "(%.1f,%.1f)", point.x, point.y)
    }

    private static func fmt(_ size: NSSize) -> String {
        String(format: "%.1fx%.1f", size.width, size.height)
    }

    private static func fmt(_ placement: DurnPanelCaretAnchor.Placement?) -> String {
        guard let placement else { return "nil" }
        return "\(placement.horizontal.rawValue)-\(placement.vertical.rawValue)"
    }
}

/// 同一块屏幕 + 光标，候选宽度 / 高度反复变化的完整时间线。
private func panelSimulationFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let caret = NSRect(x: 1000, y: 500, width: 1, height: 20)
    var frames: [PanelSimFrame] = []
    let sizes: [(String, NSSize)] = [
        ("初始 7 个候选", NSSize(width: 300, height: 200)),
        ("翻页候选更多", NSSize(width: 360, height: 240)),
        ("展开解释列", NSSize(width: 480, height: 260)),
        ("AI 回填首次到达", NSSize(width: 520, height: 300)),
        ("AI 回填再次更新", NSSize(width: 560, height: 320)),
        ("收起扩展列", NSSize(width: 300, height: 200)),
        ("文本未变重复 show", NSSize(width: 300, height: 200))
    ]
    for (label, size) in sizes {
        frames.append(PanelSimFrame(label: label, caret: caret, size: size, screens: [screen]))
    }
    return frames
}

private func panelSimulationBottomFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let caret = NSRect(x: 400, y: 20, width: 1, height: 20)
    return [
        PanelSimFrame(label: "底部 7 个候选", caret: caret,
                      size: NSSize(width: 300, height: 80), screens: [screen]),
        PanelSimFrame(label: "底部翻页变高", caret: caret,
                      size: NSSize(width: 300, height: 220), screens: [screen]),
        PanelSimFrame(label: "底部候选减少", caret: caret,
                      size: NSSize(width: 300, height: 80), screens: [screen]),
        PanelSimFrame(label: "底部 AI 回填变高", caret: caret,
                      size: NSSize(width: 360, height: 260), screens: [screen])
    ]
}

private func panelSimulationJitterFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let base = NSRect(x: 500, y: 500, width: 1, height: 20)
    var frames: [PanelSimFrame] = []
    for (index, dx) in [0.0, 0.2, 0.0, 0.35, 0.0].enumerated() {
        frames.append(PanelSimFrame(
            label: "亚像素光标 \(index)",
            caret: NSRect(x: base.minX + dx, y: base.minY,
                          width: base.width, height: base.height),
            size: NSSize(width: 300, height: 200),
            screens: [screen]))
    }
    return frames
}

private func panelSimulationHideShowFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let caret = NSRect(x: 600, y: 400, width: 1, height: 20)
    let size = NSSize(width: 320, height: 220)
    return [
        PanelSimFrame(label: "首次显示", caret: caret, size: size, screens: [screen]),
        PanelSimFrame(label: "隐藏后同输入重现", caret: caret, size: size,
                      screens: [screen], hideBeforeShow: true),
        PanelSimFrame(label: "重建后同输入重现", caret: caret, size: size,
                      screens: [screen], restartContext: true)
    ]
}

private func panelSimulationMultiScreenFrames() -> [PanelSimFrame] {
    let primary = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    // 右侧副屏：菜单栏 / Dock 让可用区域不同。
    let secondary = PanelSimScreen(
        frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
        visible: NSRect(x: 1440, y: 80, width: 1920, height: 930))
    let nearRight = NSRect(x: 1380, y: 500, width: 1, height: 20)
    let onSecondary = NSRect(x: 1900, y: 500, width: 1, height: 20)
    let size = NSSize(width: 360, height: 240)
    return [
        PanelSimFrame(label: "主屏右缘", caret: nearRight, size: size,
                      screens: [primary, secondary]),
        PanelSimFrame(label: "跨到副屏", caret: onSecondary, size: size,
                      screens: [primary, secondary]),
        PanelSimFrame(label: "副屏缩放后可用区变化", caret: onSecondary, size: size,
                      screens: [primary, PanelSimScreen(
                        frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
                        visible: NSRect(x: 1440, y: 120, width: 1920, height: 890))]),
        PanelSimFrame(label: "切回主屏", caret: nearRight, size: size,
                      screens: [primary, secondary])
    ]
}

private func panelSimulationCorruptHostFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let caret = NSRect(x: 500, y: 400, width: 1, height: 20)
    let size = NSSize(width: 300, height: 200)
    // 翻转 / 缩放写坏的坐标：不在任何屏幕 / 宽度异常，必须被拒绝并沿用上一次可信光标。
    let flipped = NSRect(x: 500, y: 5000, width: 1, height: 20)
    let scaled = NSRect(x: 1000, y: 800, width: 4000, height: 40)
    return [
        PanelSimFrame(label: "正常光标", caret: caret, size: size, screens: [screen]),
        PanelSimFrame(label: "宿主翻转坐标", caret: caret, size: size, screens: [screen],
                      rawHostCaret: flipped),
        PanelSimFrame(label: "宿主未换算缩放", caret: caret, size: size, screens: [screen],
                      rawHostCaret: scaled),
        PanelSimFrame(label: "恢复正常光标", caret: caret, size: size, screens: [screen])
    ]
}

/// 右缘临界宽度反复：先翻到左侧，尺寸回落也不许翻回右侧。
private func panelSimulationEdgeCycleFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let caret = NSRect(x: 1100, y: 400, width: 1, height: 20)
    let widths: [CGFloat] = [300, 360, 300, 360, 320, 300]
    return widths.map {
        PanelSimFrame(label: "临界宽度 \(Int($0))",
                      caret: caret,
                      size: NSSize(width: $0, height: 240),
                      screens: [screen])
    }
}

/// 右侧副屏可用高度明显更小：大面板的尺寸上限必须按光标所在副屏算。
private func panelSimulationSmallScreenFrames() -> [PanelSimFrame] {
    let primary = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let small = PanelSimScreen(
        frame: NSRect(x: 1440, y: 0, width: 1280, height: 720),
        visible: NSRect(x: 1440, y: 25, width: 1280, height: 670))
    let screens = [primary, small]
    return [
        PanelSimFrame(label: "主屏大面板", caret: NSRect(x: 400, y: 300, width: 1, height: 20),
                      size: NSSize(width: 400, height: 900), screens: screens),
        PanelSimFrame(label: "副屏小可用区", caret: NSRect(x: 1600, y: 300, width: 1, height: 20),
                      size: NSSize(width: 400, height: 900), screens: screens),
        PanelSimFrame(label: "副屏小面板", caret: NSRect(x: 1600, y: 300, width: 1, height: 20),
                      size: NSSize(width: 360, height: 200), screens: screens),
        PanelSimFrame(label: "回主屏", caret: NSRect(x: 400, y: 300, width: 1, height: 20),
                      size: NSSize(width: 400, height: 900), screens: screens)
    ]
}

/// 瞬时取不到光标 / 换宿主：同一宿主沿用上一次可信位置，换宿主立即丢弃。
private func panelSimulationTransientFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let size = NSSize(width: 300, height: 200)
    return [
        PanelSimFrame(label: "宿主 A 正常", caret: NSRect(x: 500, y: 400, width: 1, height: 20),
                      hostKey: "com.app.a", size: size, screens: [screen]),
        PanelSimFrame(label: "宿主 A 瞬时丢失", caret: nil,
                      hostKey: "com.app.a", size: size, screens: [screen]),
        PanelSimFrame(label: "宿主 B 无光标", caret: nil,
                      hostKey: "com.app.b", size: size, screens: [screen]),
        PanelSimFrame(label: "宿主 B 正常", caret: NSRect(x: 800, y: 300, width: 1, height: 20),
                      hostKey: "com.app.b", size: size, screens: [screen]),
        PanelSimFrame(label: "宿主 B 瞬时丢失", caret: nil,
                      hostKey: "com.app.b", size: size, screens: [screen])
    ]
}

/// 换行：落位方向按新行重新评估，属于设计行为，不应被判成异常跳。
private func panelSimulationNewLineFrames() -> [PanelSimFrame] {
    let screen = PanelSimScreen(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visible: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let size = NSSize(width: 360, height: 240)
    return [
        PanelSimFrame(label: "上一行右缘", caret: NSRect(x: 1300, y: 600, width: 1, height: 20),
                      size: size, screens: [screen]),
        PanelSimFrame(label: "换行后", caret: NSRect(x: 600, y: 560, width: 1, height: 20),
                      size: size, screens: [screen])
    ]
}

let panelPlacementSimulationSuite = TestSuite(name: "PanelPlacementSimulation", cases: [
    TestCase(name: "simulation_reports_no_unexplained_jumps") {
        let scenarios: [(String, [PanelSimFrame])] = [
            ("宽高变化 / 翻页 / 扩展列 / AI 回填", panelSimulationFrames()),
            ("底部向上翻页", panelSimulationBottomFrames()),
            ("亚像素光标抖动", panelSimulationJitterFrames()),
            ("隐藏 / 重建后重现", panelSimulationHideShowFrames()),
            ("跨屏 / 缩放 / 可用区变化", panelSimulationMultiScreenFrames()),
            ("宿主翻转 / 缩放坐标", panelSimulationCorruptHostFrames()),
            ("右缘临界宽度反复", panelSimulationEdgeCycleFrames()),
            ("副屏小可用区", panelSimulationSmallScreenFrames()),
            ("瞬时无光标 / 换宿主", panelSimulationTransientFrames()),
            ("换行重新评估落位", panelSimulationNewLineFrames())
        ]
        var trace: [String] = []
        var anomalies: [String] = []
        for (name, frames) in scenarios {
            let report = PanelSimulator.run(name, frames: frames)
            trace.append(contentsOf: report.trace)
            anomalies.append(contentsOf: report.anomalies.map { "[\(name)] \($0)" })
        }
        if anomalies.isEmpty {
            print(trace.joined(separator: "\n"))
        }
        try expect(anomalies.isEmpty,
                   "面板落位仿真发现异常跳:\n" + anomalies.joined(separator: "\n")
                   + "\n完整轨迹:\n" + trace.joined(separator: "\n"))
    },

    TestCase(name: "simulation_keeps_side_sticky_after_size_growth") {
        let report = PanelSimulator.run("右缘临界宽度反复", frames: panelSimulationEdgeCycleFrames())
        try expect(report.anomalies.isEmpty,
                   "临界宽度反复出现异常:\n" + report.anomalies.joined(separator: "\n"))
        try expectEqual(report.samples.count, 6)
        // 360 宽在右侧放不下，必须翻到左侧。
        try expectEqual(report.samples[1].outcome.placement?.horizontal, .left)
        // 之后即使 300 宽又放得下，也必须保持左侧，不能来回摆动。
        for sample in report.samples[2...] {
            try expectEqual(sample.outcome.placement?.horizontal, .left,
                            "\(sample.frame.label): 尺寸回落后不得翻回右侧")
            let rightEdge = sample.outcome.origin.x + sample.outcome.size.width
            try expect(abs(rightEdge - (1100 - DurnPanelCaretAnchor.gap)) < 0.6,
                       "\(sample.frame.label): 左侧落位时右边缘必须始终贴住插入点")
        }
    },

    TestCase(name: "simulation_clamps_size_per_caret_screen") {
        let report = PanelSimulator.run("副屏小可用区", frames: panelSimulationSmallScreenFrames())
        try expect(report.anomalies.isEmpty,
                   "副屏尺寸夹取出现异常:\n" + report.anomalies.joined(separator: "\n"))
        let samples = report.samples
        try expectEqual(samples.count, 4)
        // 副屏可用高 670：高面板必须按副屏而不是主屏上限夹取。
        try expectEqual(samples[1].outcome.screenIndex, 1)
        try expectEqual(samples[1].outcome.size.height, 531)
        try expectEqual(samples[2].outcome.size.height, 200)
        // 回主屏后重新按主屏上限计算，不能沿用副屏的夹取结果。
        try expectEqual(samples[3].outcome.screenIndex, 0)
        try expectEqual(samples[3].outcome.size.height, 761)
    },

    TestCase(name: "simulation_keeps_last_caret_within_same_host") {
        let report = PanelSimulator.run("瞬时无光标 / 换宿主", frames: panelSimulationTransientFrames())
        try expect(report.anomalies.isEmpty,
                   "瞬时无光标出现异常:\n" + report.anomalies.joined(separator: "\n"))
        let samples = report.samples
        try expectEqual(samples.count, 5)
        try expectEqual(samples[1].trustedCaret, samples[0].trustedCaret,
                        "同一宿主瞬时取不到光标必须沿用上一次可信位置")
        try expectEqual(samples[1].outcome.origin, samples[0].outcome.origin,
                        "瞬时失败不得移动面板")
        try expectEqual(samples[2].trustedCaret, nil, "换宿主必须丢弃上一个应用的光标")
        try expectEqual(samples[2].outcome.mode.rawValue, "fallback-no-caret",
                        "宿主 B 没有可信光标时只能回退固定锚点")
        try expectEqual(samples[4].trustedCaret,
                        NSRect(x: 800, y: 300, width: 1, height: 20),
                        "宿主 B 的瞬时失败只能沿用宿主 B 自己的光标")
    }
])
