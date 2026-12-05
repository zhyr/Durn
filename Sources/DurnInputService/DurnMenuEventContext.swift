import AppKit

/// 菜单点击日志的统一上下文。
///
/// 一条日志要能回答：点的是哪一级、哪一项、哪个 selector、菜单项 target 是谁。
/// 系统输入法菜单由 TextInputMenuAgent 跨进程托管，投递回来的 NSMenuItem 可能
/// 已脱离原菜单树；此时用构造期写入的 `tag` 兜底，仍然能区分一级 / 二级。
enum DurnMenuEventContext {
    static func describe(item: NSMenuItem?,
                         selector: Selector?,
                         route: String) -> String {
        let selectorText = selector.map(NSStringFromSelector) ?? "nil"
        guard let item else {
            return "route=\(route) selector=\(selectorText) "
                + "level=? path=\"?\" title=\"?\" expected=nil target=nil enabled=false"
        }
        let context = levelAndPath(of: item)
        let expected = item.action.map(NSStringFromSelector) ?? "nil"
        return "route=\(route) selector=\(selectorText) expected=\(expected) "
            + "level=\(context.level) path=\"\(context.path)\" title=\"\(item.title)\" "
            + "target=\(targetName(item.target)) enabled=\(item.isEnabled)"
    }

    static func levelAndPath(of item: NSMenuItem) -> (level: Int, path: String) {
        var level = 1
        var titles = [item.title]
        var menu = item.menu
        var guardCount = 0
        while let current = menu, let parent = current.supermenu, guardCount < 8 {
            level += 1
            guardCount += 1
            if let parentItem = parent.items.first(where: { $0.submenu === current }) {
                titles.insert(parentItem.title, at: 0)
            }
            menu = parent
        }
        if level == 1, item.tag > 1 {
            level = item.tag
        }
        return (level, titles.joined(separator: " > "))
    }

    private static func targetName(_ target: Any?) -> String {
        guard let target else { return "nil" }
        if target is DurnInputController { return "DurnInputController" }
        if target is DurnMenuCommandEndpoint { return "DurnMenuCommandEndpoint" }
        return String(describing: type(of: target))
    }
}
