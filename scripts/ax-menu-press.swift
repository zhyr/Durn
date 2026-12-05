import ApplicationServices
import AppKit

// 真实跨进程菜单点击助手（仅用于实机验收，不参与产品运行）。
//
// 用法：
//   ax-menu-press input <TextInputMenuAgent-pid> <title...>
//   ax-menu-press app   <Durn-pid>             <title...>
//
// input 模式先在 TextInputMenuAgent 的菜单栏扩展里找到输入法图标并 AXPress，
// 再逐级 AXPress 指定标题；app 模式在目标进程的 AX 树里逐级 AXPress。
// 任何一步定位不到都以退出码 2（BLOCKED）结束，绝不伪造 PASS。

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
        ? value : nil
}

func stringValue(_ element: AXUIElement, _ name: String) -> String {
    (attribute(element, name) as? String) ?? ""
}

func childElements(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func role(_ element: AXUIElement) -> String {
    stringValue(element, kAXRoleAttribute)
}

func findTitle(in element: AXUIElement,
               title: String,
               deadline: Date,
               budget: inout Int,
               depth: Int = 0) -> AXUIElement? {
    if Date() > deadline || budget <= 0 || depth > 40 { return nil }
    budget -= 1
    let currentRole = role(element)
    if currentRole == kAXMenuItemRole as String || currentRole == kAXMenuBarItemRole as String {
        let label = stringValue(element, kAXTitleAttribute)
        let desc = stringValue(element, kAXDescriptionAttribute)
        if label == title || desc == title { return element }
    }
    for child in childElements(element) {
        if let hit = findTitle(in: child, title: title, deadline: deadline, budget: &budget, depth: depth + 1) {
            return hit
        }
    }
    return nil
}

func waitForTitle(from root: AXUIElement, title: String, timeout: TimeInterval = 6) -> AXUIElement? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() <= deadline {
        var budget = 20000
        if let hit = findTitle(in: root, title: title, deadline: deadline, budget: &budget) {
            return hit
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return nil
}

func press(_ element: AXUIElement) -> Bool {
    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
}

func appElement(pid: pid_t) -> AXUIElement {
    AXUIElementCreateApplication(pid)
}

func looksLikeInputMenu(_ element: AXUIElement) -> Bool {
    let label = stringValue(element, kAXTitleAttribute)
    let desc = stringValue(element, kAXDescriptionAttribute)
    let help = stringValue(element, kAXHelpAttribute)
    let labelLower = label.lowercased()
    let haystack = "\(label) \(desc) \(help)".lowercased()
    // 排除 TextInputMenuAgent 自己的应用菜单项（它名字里也含 input）。
    if labelLower.contains("textinputmenuagent") { return false }
    if haystack.contains("启椟") || haystack.contains("durn") { return true }
    if haystack.contains("输入法") || haystack.contains("拼音") || haystack.contains("五笔") {
        return true
    }
    // ABC / 英文输入源的标题通常就是 "ABC"。
    return labelLower == "abc"
}

func findInputMenuBarItem(pid: pid_t) -> AXUIElement? {
    let app = appElement(pid: pid)

    // 1) 标准菜单栏扩展入口（部分 macOS 版本暴露 AXExtrasMenuBar）。
    if let extras = attribute(app, "AXExtrasMenuBar") {
        let bar = extras as! AXUIElement
        for item in childElements(bar) where role(item) == kAXMenuBarItemRole as String {
            if looksLikeInputMenu(item) { return item }
        }
    }

    // 2) 有些版本把输入法状态项挂在应用自己的 AXMenuBar 下。
    if let menuBar = attribute(app, kAXMenuBarAttribute) {
        let bar = menuBar as! AXUIElement
        for item in childElements(bar) where role(item) == kAXMenuBarItemRole as String {
            if looksLikeInputMenu(item) { return item }
        }
    }

    // 3) 按屏幕坐标扫描菜单栏右侧，找 AXMenuBarItem。
    let system = AXUIElementCreateSystemWide()
    guard let screen = NSScreen.screens.first else { return nil }
    let y = Float(10)
    var x = Float(screen.frame.width - 4)
    while x > Float(screen.frame.width - 900) {
        var element: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, x, y, &element) == .success,
           let element, role(element) == kAXMenuBarItemRole as String {
            if looksLikeInputMenu(element) { return element }
        }
        x -= 6
    }
    return nil
}

let args = CommandLine.arguments
guard args.count >= 4 else {
    FileHandle.standardError.write(
        "usage: ax-menu-press input|app <pid> <title> [<title> ...]\n".data(using: .utf8)!)
    exit(1)
}
guard AXIsProcessTrusted() else {
    FileHandle.standardError.write(
        "BLOCKED: 当前进程没有辅助功能权限，无法做真实 AX 点击\n".data(using: .utf8)!)
    exit(2)
}

let mode = args[1]
guard let pidValue = pid_t(args[2]) else {
    FileHandle.standardError.write("BLOCKED: 非法 pid \(args[2])\n".data(using: .utf8)!)
    exit(2)
}
let titles = Array(args.dropFirst(3))
let root = appElement(pid: pidValue)

var searchRoots: [AXUIElement] = []
if mode == "input" {
    guard let inputItem = findInputMenuBarItem(pid: pidValue) else {
        FileHandle.standardError.write(
            "BLOCKED: 当前会话无法从 TextInputMenuAgent 的 AX 树/菜单栏定位输入法状态项；"
                .data(using: .utf8)!)
        FileHandle.standardError.write(
            "请在交互式登录会话（非 headless / 非受限远程会话）重跑本脚本\n".data(using: .utf8)!)
        exit(2)
    }
    FileHandle.standardError.write(
        ("input menu item: title=\(stringValue(inputItem, kAXTitleAttribute)) "
            + "desc=\(stringValue(inputItem, kAXDescriptionAttribute))\n").data(using: .utf8)!)
    guard press(inputItem) else {
        FileHandle.standardError.write("BLOCKED: 输入法状态项 AXPress 失败\n".data(using: .utf8)!)
        exit(2)
    }
    Thread.sleep(forTimeInterval: 0.4)
    // 打开后的菜单通常是状态项的 AX 子节点；同时保留应用根节点作为兜底。
    searchRoots.append(inputItem)
}
searchRoots.append(root)

for title in titles {
    var found: AXUIElement?
    for candidateRoot in searchRoots {
        if let hit = waitForTitle(from: candidateRoot, title: title, timeout: 3) {
            found = hit
            break
        }
    }
    guard let item = found else {
        FileHandle.standardError.write(
            "BLOCKED: 在 pid=\(pidValue) 的 AX 树里找不到「\(title)」\n".data(using: .utf8)!)
        exit(2)
    }
    guard press(item) else {
        FileHandle.standardError.write(
            "BLOCKED: 找到「\(title)」但 AXPress 失败\n".data(using: .utf8)!)
        exit(2)
    }
    FileHandle.standardError.write("pressed: \(title)\n".data(using: .utf8)!)
    Thread.sleep(forTimeInterval: 0.35)
}

exit(0)
