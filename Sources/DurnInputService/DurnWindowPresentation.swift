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
//   · present 额外用 orderFrontRegardless() 把窗口真正带到前台，
//     不再把可见性寄托在无效的 activate 上。
// 这不是放宽断言，而是让生产路径和诊断路径走同一套真实呈现规则。

public enum DurnWindowPresentation {
    /// 在窗口创建后、任何 orderFront 之前调用一次即可。
    public static func prepare(_ window: NSWindow) {
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
    }

    /// 生产 show() 的唯一入口：显示 → 置前 → 尽力激活（激活失败也不影响可见性）。
    public static func present(_ window: NSWindow) {
        prepare(window)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 给诊断 / 门禁用的真实呈现判定。只看 isVisible 会被
    /// 「isVisible=true 但屏幕无图」骗过，因此同时要求窗口号有效、
    /// 窗口可见、且 hidesOnDeactivate 确实关闭。
    public static func isPresentable(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.windowNumber > 0 && window.isVisible && !window.hidesOnDeactivate
    }
}
