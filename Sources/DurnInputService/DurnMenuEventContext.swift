import AppKit

/// 菜单点击日志的统一上下文。
///
/// 一条日志要能回答：点的是哪一级、哪一项、哪个 selector、菜单项 target 是谁。
/// 系统输入法菜单由 TextInputMenuAgent 跨进程托管，投递回来的 NSMenuItem 可能
/// 已脱离原菜单树；此时层级记为 `?`，不为了日志给菜单项写 `tag`。
/// 真实层级只在 menu() 构建时按菜单树深度记录。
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
        let levelText = context.level.map(String.init) ?? "?"
        return "route=\(route) selector=\(selectorText) expected=\(expected) "
            + "level=\(levelText) path=\"\(context.path)\" title=\"\(item.title)\" "
            + "target=\(targetName(item.target)) enabled=\(item.isEnabled)"
    }

    static func levelAndPath(of item: NSMenuItem) -> (level: Int?, path: String) {
        guard let menu = item.menu else {
            return (nil, item.title)
        }
        var level = 1
        var titles = [item.title]
        var current = menu
        var guardCount = 0
        while let parent = current.supermenu, guardCount < 8 {
            level += 1
            guardCount += 1
            if let parentItem = parent.items.first(where: { $0.submenu === current }) {
                titles.insert(parentItem.title, at: 0)
            }
            current = parent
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
