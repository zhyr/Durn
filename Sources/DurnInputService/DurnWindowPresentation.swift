import AppKit

// K-041：输入法进程窗口可见性的单一真源。
//
// 实机结论（CandidatePanel.swift 已记录，2026-11-25 对照实验）：
// Durn 是 LSUIElement / accessory 进程，永远不会成为 active app。
// NSWindow 默认 hidesOnDeactivate = true；生产 show() 里调用
// NSApp.activate(ignoringOtherApps: true) 对 accessory 无效，却会立刻触发一次
// deactivate，WindowServer 随即把窗口隐藏：isVisible 仍返回 true、
// CGWindowList 仍登记窗口号，但 CGWindowListCreateImage 取不到图，屏幕上完全
// 看不到。诊断入口 showForDiagnostics() 不调 activate，所以门禁截图一直通过，
// 掩盖了用户实机「菜单点了没反应」这个真故障。
//
// 因此所有功能窗口统一走 prepare / present：
//   · prepare 关掉 hidesOnDeactivate，允许跨 Space 显示；
//   · present 用 orderFrontRegardless() 把窗口真正带到前台，
//     绝不再调用对 accessory 进程无效、且会反向隐藏窗口的 activate。
// 这不是放宽断言，而是让生产路径和诊断路径走同一套真实呈现规则。

public enum DurnWindowPresentation {
    /// 在窗口创建后、任何 orderFront 之前调用一次即可。
    public static func prepare(_ window: NSWindow) {
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
    }

    public static func centeredOrigin(for size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        NSPoint(x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.midY - size.height / 2)
    }

    /// 相对主屏可视区域居中，避开菜单栏与 Dock；供设置 / AI 配置与状态提示共用。
    public static func centerOnMainScreen(_ window: NSWindow) {
        if let visibleFrame = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(centeredOrigin(for: window.frame.size, in: visibleFrame))
        } else {
            window.center()
        }
    }

    /// 偏好设置与 AI 配置的生产入口：每次打开都回到屏幕中央，而不是沿用上次的左下角。
    public static func presentCentered(_ window: NSWindow) {
        centerOnMainScreen(window)
        present(window)
    }

    /// 生产 show() 的唯一入口：显示并置前。
    /// prepare 已把 hidesOnDeactivate 关掉，此时再 activate 不会被 deactivate 反向隐藏；
    /// 显式激活让窗口成为 key window，否则 accessory 进程的窗口虽然可见，
    /// 用户第一次点击会被系统当成「激活窗口」吞掉，表现为按钮点不动。
    public static func present(_ window: NSWindow) {
        prepare(window)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// 给诊断 / 门禁用的真实呈现判定。只看 isVisible 会被
    /// 「isVisible=true 但屏幕无图」骗过，因此同时要求窗口号有效、
    /// 窗口可见、且 hidesOnDeactivate 确实关闭。
    public static func isPresentable(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.windowNumber > 0 && window.isVisible && !window.hidesOnDeactivate
    }
}

/// 屏幕中央的非激活状态提示：复用 composer 的浮窗层级，但不抢宿主输入焦点。
public final class DurnInputHintPanel: NSPanel {
    public static let visibleDuration: TimeInterval = 3
    private let label = NSTextField(labelWithString: "")
    private var hideWorkItem: DispatchWorkItem?
    private var showGeneration = 0

    public init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        animationBehavior = .none

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 64))
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        label.frame = NSRect(x: 12, y: 0, width: 216, height: 64)
        effect.addSubview(label)
        contentView = effect
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public func show(_ text: String) {
        hideWorkItem?.cancel()
        showGeneration += 1
        let generation = showGeneration
        label.stringValue = text
        setAccessibilityLabel(text)
        DurnWindowPresentation.centerOnMainScreen(self)
        orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            self.hide()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleDuration, execute: work)
    }

    public func hide() {
        showGeneration += 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        orderOut(nil)
    }
}
