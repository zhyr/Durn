import AppKit

// 仅供 `--diagnose-ax-translation` 使用：开一个真实窗口并选中一段英文，
// 让输入法进程能通过辅助功能读到真实选区，再对比「选中文字直译」与
// 「抓屏 + OCR」两条路径的耗时。手动运行：
//   swift scripts/ax-selected-text-fixture.swift
// 然后在另一个终端执行 .build/manual/bin/durn-imk --diagnose-ax-translation。

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var textView: NSTextView?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 760, height: 260),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Durn 选区测试"
        window.center()
        // 共享桌面可能被别的测试窗口盖住：置顶后抓屏才稳定读到这段文字。
        window.level = .floating

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 260))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 760, height: 260))
        text.font = NSFont.systemFont(ofSize: 30)
        text.string = "Good morning, have a nice day"
        text.isEditable = true
        scroll.documentView = text
        window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        text.selectAll(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        self.textView = text

        // 诊断会跑十几秒，期间焦点可能被别的窗口抢走：持续把窗口和选区抢回来。
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let window = self?.window, let text = self?.textView else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(text)
            if text.selectedRange().length == 0 { text.selectAll(nil) }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = FixtureDelegate()
app.delegate = delegate
app.run()
