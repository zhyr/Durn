import AppKit
import Foundation
import InputMethodKit
import DurnInputService
import DurnProtocol
import DurnSession

// K-040 回归：用户反馈「偏好设置 / 简繁切换 / 每页候选数改了不生效」，
// 以及要求用 docs/黑色图标.png（浅色）、docs/白色图标.png（深色）替换图标。
// 这里只测纯逻辑与真实 I/O，不弹窗口；窗口与截图证据由 --diagnose-settings
// 与 --diagnose-icons 两个门禁覆盖。

private func k040TempRoot() -> String {
    let root = NSTemporaryDirectory() + "durn-k040-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    return root
}

let k040Suite = TestSuite(name: "K040", cases: [
    TestCase(name: "settings_path_single_source_is_real_json_not_plist") {
        let path = DurnSettingsStore.settingsFileDisplayPath
        try expect(path.hasSuffix("Application Support/Durn/settings.json"),
                   "界面必须显示真实 settings.json 路径：\(path)")
        try expect(!path.contains(".plist"),
                   "界面不能再把偏好路径写成空的 .plist：\(path)")
        try expect(DurnSettingsStore.settingsFileURL.path.hasSuffix("Durn/settings.json"),
                   "URL 与展示文案必须是同一个真源")
    },

    TestCase(name: "page_size_and_output_script_roundtrip_reaches_session") {
        let root = k040TempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = DurnSettingsStore(suiteName: "com.durn.k040.unit.\(UUID().uuidString)",
                                      fileURL: URL(fileURLWithPath: root + "/settings.json"))
        var value = DurnSettings.default
        value.pageSize = 7
        value.outputScript = .traditional
        value.appearanceMode = .dark
        store.save(value)
        let readBack = store.load()
        try expectEqual(readBack.pageSize, 7, "每页候选数必须真读回")
        try expectEqual(readBack.outputScript, .traditional, "繁体输出必须真读回")
        try expectEqual(readBack.appearanceMode, .dark, "深色外观必须真读回")
        try expect(FileManager.default.fileExists(atPath: root + "/settings.json"),
                   "偏好必须真落在 JSON 文件")
        let configured = SessionConfiguration.applying(readBack)
        try expectEqual(configured.pageSize, 7, "会话必须真的按新 pageSize 分页")
        try expectEqual(configured.outputScript, .traditional, "会话必须真的按繁体上屏")
    },

    TestCase(name: "menu_actions_write_the_clicked_values_not_the_window_snapshot") {
        let root = k040TempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let isolated = DurnSettingsStore(suiteName: "com.durn.k040.menu.\(UUID().uuidString)",
                                         fileURL: URL(fileURLWithPath: root + "/settings.json"))
        DurnMenuActions.setStoreForTesting(isolated)
        defer { DurnMenuActions.setStoreForTesting(DurnSettingsStore()) }
        let menu = DurnMenuActions.makeMenu(settings: isolated.load())
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        let assistantItem = find("显示 AI 助手", in: menu.items)
        let mixedItem = find("中英混输自动识别", in: menu.items)
        guard let assistantItem, let mixedItem else {
            throw AssertionFailure(message: "真实菜单树里缺少两个配置入口",
                                   file: #filePath, line: #line)
        }
        // 走真实 IMK 投递路径：菜单项 target 统一为命令端点，点击转成
        // selector + 命令字典交给路由器，再由路由器取回 NSMenuItem 送到动作真源。
        // action 是 @objc internal，测试模块不能直接静态调用。
        func click(_ item: NSMenuItem) throws {
            guard let action = item.action,
                  DurnIMKMenuCommandRouter.handle(
                    action, info: [kIMKCommandMenuItemName: item]) else {
                throw AssertionFailure(message: "菜单项缺少 action 或 IMK 路由失败",
                                       file: #filePath, line: #line)
            }
        }
        try click(assistantItem)
        try expectEqual(isolated.load().showAIAssistant, true, "点「显示 AI 助手」必须写盘")
        let mixedBefore = isolated.load().mixedInputEnabled
        try click(mixedItem)
        try expectEqual(isolated.load().mixedInputEnabled, !mixedBefore,
                        "点「中英混输自动识别」必须写盘")
        try expectEqual(isolated.load().showAIAssistant, true,
                        "改另一个开关不能把前一次点击写回旧值")
    },

    TestCase(name: "light_and_dark_brand_icons_are_two_distinct_real_resources") {
        guard let light = DurnBrandIcon.image(isDark: false),
              let dark = DurnBrandIcon.image(isDark: true) else {
            throw AssertionFailure(message: "浅 / 深两套品牌图必须能从打包资源读到",
                                   file: #filePath, line: #line)
        }
        let lightFP = DurnBrandIcon.fingerprint(light)
        let darkFP = DurnBrandIcon.fingerprint(dark)
        try expect(!lightFP.isEmpty && !darkFP.isEmpty, "两张品牌图都不能是空图")
        try expect(lightFP != darkFP, "浅 / 深不能是同一张图改名字")
        let lightURL = DurnBrandIcon.url(forResource: DurnBrandIcon.lightResourceName,
                                         extension: "png")
        let darkURL = DurnBrandIcon.url(forResource: DurnBrandIcon.darkResourceName,
                                        extension: "png")
        guard let lightURL, let darkURL,
              let lightData = try? Data(contentsOf: lightURL),
              let darkData = try? Data(contentsOf: darkURL) else {
            throw AssertionFailure(message: "两套品牌 PNG 必须真实存在",
                                   file: #filePath, line: #line)
        }
        try expect(lightData != darkData && !lightData.isEmpty && !darkData.isEmpty,
                   "两套品牌 PNG 必须是两份不同的真实文件")
        try expect(DurnBrandIcon.url(forResource: DurnBrandIcon.menuIconName,
                                     extension: "pdf") != nil,
                   "18×18pt 菜单模板必须随包")
        try expect(DurnBrandIcon.url(forResource: DurnBrandIcon.menuIconDarkName,
                                     extension: "pdf") != nil,
                   "深色菜单模板必须随包")
    }
])
