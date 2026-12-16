import AppKit
import Foundation

// K-034：区域选择 overlay —— socorin Overlay.tsx + capture.rs 的 Swift/AppKit 原生移植。
// 透明无边框窗口覆盖所有屏幕，鼠标拖拽产生 AppKit 全局坐标矩形；
// Esc 取消。不引入 WebView / Tauri / Rust 运行时。

private final class DurnRegionSelectionView: NSView {
    var startPoint: NSPoint?
    var currentPoint: NSPoint?
    var onFinish: ((CGRect?) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        DS.ExportInk.scrim.setFill()
        bounds.fill()
        guard let startPoint, let currentPoint else {
            let hint = "拖拽选择区域 · Esc 取消" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 16),
                .foregroundColor: DS.ExportInk.hintText
            ]
            let size = hint.size(withAttributes: attributes)
            hint.draw(at: NSPoint(x: bounds.midX - size.width / 2,
                                  y: bounds.midY - size.height / 2),
                      withAttributes: attributes)
            return
        }
        let rect = DurnRegionSelector.normalizedRect(from: startPoint, to: currentPoint)
        NSColor.clear.setFill()
        rect.fill(using: .clear) // 透出所选区域原貌：用 clear 混合擦掉遮罩
        DS.ExportInk.outline.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 2
        path.stroke()
        DS.ExportInk.stroke.setStroke()
        let inner = rect.insetBy(dx: 1, dy: 1)
        let thin = NSBezierPath(rect: inner)
        thin.lineWidth = 1
        thin.stroke()
    }

    private func screenPoint(_ local: NSPoint) -> NSPoint {
        window?.convertToScreen(NSRect(origin: local, size: .zero)).origin ?? local
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        startPoint = local
        currentPoint = local
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        guard let startPoint, let current = currentPoint else {
            onFinish?(nil)
            return
        }
        let localRect = DurnRegionSelector.normalizedRect(from: startPoint, to: current)
        guard localRect.width > 4, localRect.height > 4 else {
            onFinish?(nil)
            return
        }
        // 视图坐标 → AppKit 全局屏幕坐标（左下原点），后续由 Center 换算成图像像素。
        let global = window?.convertToScreen(localRect) ?? localRect
        onFinish?(global)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onFinish?(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

public final class DurnRegionSelector: NSObject {
    private var window: NSWindow?
    private var completion: ((CGRect?) -> Void)?
    /// 从快捷键在其它 App 里触发框选时，overlay 会临时抢到前台；
    /// 结束后必须把焦点还给原来的 App，否则用户框完没法继续打字。
    private var previousApplication: NSRunningApplication?

    public static let shared = DurnRegionSelector()

    /// 与视图坐标系无关的纯函数，供单测与诊断直接验证选区归一化。
    public static func normalizedRect(from a: NSPoint, to b: NSPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// 覆盖所有显示器；返回 nil 表示用户取消或选区过小。
    public func select(completion: @escaping (CGRect?) -> Void) {
        // 连点两次「区域截图」不能静默无响应：先取消上一轮 overlay 再开新的。
        if window != nil { finish(nil) }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }
        var union = screens[0].frame
        for screen in screens.dropFirst() { union = union.union(screen.frame) }

        let panel = NSWindow(contentRect: union, styleMask: .borderless,
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true

        let view = DurnRegionSelectionView(frame: NSRect(origin: .zero, size: union.size))
        view.wantsLayer = true
        panel.contentView = view
        self.window = panel
        self.completion = completion
        // 记录触发前的宿主 App：只有不是 Durn 自己时才需要恢复焦点。
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApplication = frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier
            ? nil : frontmost

        view.onFinish = { [weak self] rect in
            self?.finish(rect)
        }
        NSApp?.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        NSCursor.crosshair.push()
    }

    private func finish(_ rect: CGRect?) {
        NSCursor.pop()
        let panel = window
        panel?.orderOut(nil)
        window = nil
        let callback = completion
        completion = nil
        if let previous = previousApplication {
            if #available(macOS 14.0, *) {
                previous.activate()
            } else {
                previous.activate(options: [.activateIgnoringOtherApps])
            }
        }
        previousApplication = nil
        callback?(rect)
    }

    /// 诊断用：不弹真实 overlay，验证「取消 / 有效选区」两条回调路径确实接到 Center。
    public func cancelForDiagnostics() { finish(nil) }
}
