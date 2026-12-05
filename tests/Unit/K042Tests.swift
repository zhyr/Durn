import AppKit
import Foundation
import InputMethodKit
import DurnInputService
import DurnProtocol

// K-042 回归：IMK 菜单点击的真实入口是
// IMKInputController.doCommand(by:command:)，不是 NSMenuItem.target/action。
// 这些用例锁定「路由器能找到菜单项、能把带 payload 的 NSMenuItem 送到动作、
// 不吞未知 selector」，避免再次出现「诊断全绿但实机点击静默失效」。
// 生产路径的窗口上屏与事件日志由 --diagnose-settings 门禁覆盖，这里不弹窗。

let k042Suite = TestSuite(name: "K042", cases: [
    TestCase(name: "imk_router_finds_preferences_menu_item") {
        // 系统传的是 ObjC selector 字符串；用 NSSelectorFromString 也避免
        // 跨模块引用 internal 动作。
        let selector = NSSelectorFromString("openSettings:")
        let item = DurnIMKMenuCommandRouter.menuItem(for: selector)
        try expect(item != nil, "偏好设置项必须在真实菜单树里")
        try expectEqual(item?.title, "偏好设置…", "应按 action 精确反查，不能按标题猜")
        // 这里反查的是路由器自用的 lookup 菜单（不参与系统投递），
        // 使用进程内端点即可；生产菜单必须以 IMKInputController 为 target，
        // 契约由 MenuClickRegression.production_imk_menu_targets_input_controller 锁定。
        try expect((item?.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                   "lookup 菜单项 target 必须是进程内端点")
        try expect(item?.isEnabled == true, "偏好设置项必须是可点的")
    },

    TestCase(name: "imk_router_rejects_unknown_selector") {
        let unknown = NSSelectorFromString("definitelyNotADurnAction:")
        let handled = DurnIMKMenuCommandRouter.handle(unknown, info: nil)
        try expect(!handled, "未知 selector 必须交回 super，不能被路由器吞掉")
        try expect(!DurnMenuActions.shared.responds(to: unknown), "用例前提：该 selector 不存在")
    },

    TestCase(name: "imk_router_carries_menu_item_payload_to_action") {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-k042-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let store = DurnSettingsStore(
            suiteName: "com.durn.k042.\(UUID().uuidString)",
            fileURL: root.appendingPathComponent("settings.json"))
        var baseline = DurnSettings.default
        baseline.pageSize = 5
        store.save(baseline)
        DurnMenuActions.setStoreForTesting(store)
        defer { DurnMenuActions.setStoreForTesting(DurnSettingsStore()) }

        let menu = DurnMenuActions.makeMenu(settings: store.load())
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        let voice = find("语音输入", in: menu.items)
        try expect(voice != nil, "菜单树里找不到「语音输入」")
        guard let voice, let action = voice.action else { return }
        // 命令字典必须带 NSMenuItem：动作靠 representedObject 取 payload。
        var fired = 0
        let token = NotificationCenter.default.addObserver(
            forName: DurnVoiceInputActions.toggleNotification, object: nil, queue: nil) { _ in
            fired += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let sent = DurnIMKMenuCommandRouter.handle(
            action, info: [kIMKCommandMenuItemName: voice])
        try expect(sent, "IMK 命令没有送达动作")
        try expectEqual(fired, 1, "语音输入的 payload 必须随菜单项送达")
    }
])

