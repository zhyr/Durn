import AppKit
import Foundation
import InputMethodKit
import DurnProtocol

// K-041：菜单重组 + 功能可达性的真运行时诊断。
//
// 诚实边界：本诊断只在 Durn 进程内构造菜单树并执行 action，属于「进程内自检」，
// 不覆盖 TextInputMenuAgent → IMKInputController 的真实跨进程投递。
// 系统输入菜单的实机验收必须走 scripts/test-menu-real-click.sh 的 AX 点击，
// 不能拿本诊断的通过作为二级/功能菜单在系统宿主下可用的证据。
//
// 与「只检查 responds(to:)」的静态契约测试不同，这里会：
//   ① 构造真实菜单树，验证一级只保留 5 类入口 + 关于、功能项全部收进对应二级菜单；
//   ② 逐个构造真实按键快照，验证 Ctrl+Option+字母 精确解析、Caps Lock 豁免、
//      多按修饰键拒绝，并且菜单项的 action / keyEquivalent / modifierMask 同源；
//   ③ 真执行 NSMenuItem 的 target-action（走生产 show()），检查窗口号、
//      isVisible、以及 hidesOnDeactivate 已关闭——这正是用户实机「点了没反应」
//      的那一层；④ 对通知类动作真监听通知。
//
// 诚实边界：打开 Finder / 文本编辑器的三个外部动作与「恢复默认设置…」
// 不在诊断里真执行（避免弹窗干扰与破坏用户偏好），只验证 target/action
// 与真实目标路径，并在报告里逐项写明未执行原因，绝不计入通过。

public struct DurnMenuShortcutReport: Codable, Equatable {
    public var id: String
    public var label: String
    public var title: String
    public var resolved: Bool
    public var capsLockIgnored: Bool
    public var extraModifierRejected: Bool
    public var menuItemFound: Bool
    public var actionMatches: Bool
    public var keyEquivalentMatches: Bool
    public var modifierMaskMatches: Bool
    public var executed: Bool
}

public struct DurnWindowActionReport: Codable, Equatable {
    public var title: String
    public var windowNumber: Int
    public var isVisible: Bool
    public var hidesOnDeactivate: Bool
    public var presentable: Bool
}

/// 菜单点击后偏好设置窗口真正切换到的 tab。
/// 只看 `executed=true` 无法发现「动作跑了但 tab 没切」的回归，必须读真实选中项。
public struct DurnSettingsTabReport: Codable, Equatable {
    public var id: String
    public var expectedTab: String
    public var actualTab: String
    public var windowVisible: Bool
    public var passed: Bool
}

public struct DurnMenuActionDiagnosticsReport: Codable, Equatable {
    public var topLevelTitles: [String]
    public var aiChildren: [String]
    public var pluginChildren: [String]
    public var dataChildren: [String]
    public var aboutChildren: [String]
    public var flatDuplicates: [String]
    public var shortcutReports: [DurnMenuShortcutReport]
    public var windowReports: [DurnWindowActionReport]
    public var settingsTabReports: [DurnSettingsTabReport]
    public var sideEffectActionsVerified: [String]
    public var notExecuted: [String]
    public var notExecutedReason: String
    public var screenshotBytes: Int64
    public var screenshotSource: String
    public var healthy: Bool

    public static var empty: DurnMenuActionDiagnosticsReport {
        DurnMenuActionDiagnosticsReport(
            topLevelTitles: [], aiChildren: [], pluginChildren: [], dataChildren: [],
            aboutChildren: [], flatDuplicates: [],
            shortcutReports: [], windowReports: [], settingsTabReports: [],
            sideEffectActionsVerified: [],
            notExecuted: [], notExecutedReason: "", screenshotBytes: 0,
            screenshotSource: "none", healthy: false)
    }
}

public enum DurnMenuActionDiagnostics {
    /// 会打开 Finder / 文本编辑器的动作：只验证接线与目标路径，不在诊断里真弹窗。
    private static let externalOpenIDs: Set<DurnFunctionShortcutID> = [
        .dataFolder, .logs, .frequency
    ]

    @MainActor
    public static func probe(screenshotPath: String? = nil) -> DurnMenuActionDiagnosticsReport {
        guard let controller = DurnInputController(server: nil, delegate: nil, client: nil) else {
            return .empty
        }
        // 系统输入菜单现在只留精简入口；完整分组树由自有 NSMenu 使用。
        // 本诊断检查的是后者（也是用户点「功能菜单…」后真正看到的树）。
        let menu = DurnMenuActions.makeMenu(
            settings: DurnSettingsStore().load(),
            target: controller,
            scope: .functionPanel
        )
        let topItems = menu.items.filter { !$0.isSeparatorItem }
        let topLevel = topItems.map(\.title)

        func submenu(_ title: String) -> NSMenu? {
            topItems.first { $0.title == title }?.submenu
        }
        func childTitles(_ sub: NSMenu?) -> [String] {
            (sub?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
        }
        let aiChildren = childTitles(submenu("AI 优化…"))
        let pluginChildren = childTitles(submenu("插件管理…"))
        let dataChildren = childTitles(submenu("数据与个性化…"))
        let aboutChildren = childTitles(submenu("关于启椟 Durn"))

        /// 整棵菜单树的可执行项（父项只作为分组，不参与动作校验）。
        func flatten(_ menu: NSMenu) -> [NSMenuItem] {
            var result: [NSMenuItem] = []
            for item in menu.items where !item.isSeparatorItem {
                if let sub = item.submenu {
                    result.append(contentsOf: flatten(sub))
                } else {
                    result.append(item)
                }
            }
            return result
        }
        let allChildren = flatten(menu)

        // 一级结构必须严格是：偏好设置 / 输入习惯 / 三个分类父菜单 / 关于。
        let expectedTop = ["偏好设置…", "输入习惯…",
                           "AI 优化…", "插件管理…", "数据与个性化…", "关于启椟 Durn"]
        let topStructureOK = topLevel == expectedTop

        // 每个功能项必须出现在自己对应的二级菜单里，且不能在顶层重复。
        let sectionTitles: [DurnMenuSection: [String]] = [
            .ai: aiChildren, .plugins: pluginChildren, .data: dataChildren
        ]
        let sectionMembershipOK = DurnFunctionShortcutCatalog.all.allSatisfy { id in
            let visible = allChildren.contains { $0.title == id.title }
            guard visible else { return true }
            return sectionTitles[id.section]?.contains(id.title) == true
        }

        // 标题在全树只能出现一次（父菜单与叶子各计一次，版本信息行同样唯一）。
        var titleCounts: [String: Int] = [:]
        func countTitles(_ menu: NSMenu) {
            for item in menu.items where !item.isSeparatorItem {
                titleCounts[item.title, default: 0] += 1
                if let sub = item.submenu { countTitles(sub) }
            }
        }
        countTitles(menu)
        let flatDuplicates = titleCounts.filter { $0.value > 1 }.keys.sorted()

        var reloadCount = 0
        var voiceCount = 0
        let reloadToken = NotificationCenter.default.addObserver(
            forName: DurnMenuActions.reloadDataNotification, object: nil, queue: nil) { _ in
            reloadCount += 1
        }
        let voiceToken = NotificationCenter.default.addObserver(
            forName: DurnVoiceInputActions.toggleNotification, object: nil, queue: nil) { _ in
            voiceCount += 1
        }
        defer {
            NotificationCenter.default.removeObserver(reloadToken)
            NotificationCenter.default.removeObserver(voiceToken)
        }

        var shortcutReports: [DurnMenuShortcutReport] = []
        var windowReports: [DurnWindowActionReport] = []
        var sideEffects: [String] = []
        var notExecuted: [String] = []

        // 以菜单里真实出现的标题为准：管理全部插件 / 管理用户自定义词典属于
        // 纯配置项，只留在偏好设置里，不能因为 selector 相同就被误算进快捷键报告。
        let visibleTitles = Set(allChildren.map(\.title))
        for id in DurnFunctionShortcutCatalog.all
            where visibleTitles.contains(id.title) {
            let snapshot = DurnFunctionShortcutCatalog.snapshot(for: id)
            let resolved = DurnFunctionShortcutCatalog.resolve(snapshot) == id
            var capsSnapshot = snapshot
            capsSnapshot.modifiers.insert(.capsLock)
            let capsOK = DurnFunctionShortcutCatalog.resolve(capsSnapshot) == id
            var extraSnapshot = snapshot
            extraSnapshot.modifiers.insert(.shift)
            let strictOK = DurnFunctionShortcutCatalog.resolve(extraSnapshot) == nil

            let entry = allChildren.first { $0.title == id.title }
            let found = entry != nil
            let actionOK = entry?.action == id.selector && entry?.isEnabled == true
            let keyOK = entry?.keyEquivalent == id.character
            let maskOK = entry.map {
                $0.keyEquivalentModifierMask.intersection([.control, .option]) == [.control, .option]
            } ?? false

            var executed = false
            if let entry, actionOK, !externalOpenIDs.contains(id) {
                executed = DurnMenuActionRunner.run(entry)
                if id == .reloadData, reloadCount > 0 {
                    sideEffects.append("重新载入用户数据:reloadDataNotification")
                }
                if id == .voice, voiceCount > 0 {
                    sideEffects.append("语音输入:voiceToggleNotification")
                }
                if let window = window(for: id) {
                    windowReports.append(DurnWindowActionReport(
                        title: id.title,
                        windowNumber: window.windowNumber,
                        isVisible: window.isVisible,
                        hidesOnDeactivate: window.hidesOnDeactivate,
                        presentable: DurnWindowPresentation.isPresentable(window)))
                } else {
                    sideEffects.append(id.title + ":noWindowByDesign")
                }
            } else if externalOpenIDs.contains(id) {
                // 真接线 + 真目标路径，但不弹 Finder / 编辑器。
                let rootExists = FileManager.default.fileExists(atPath: DurnDataPaths.root)
                if actionOK, rootExists { sideEffects.append(id.title + ":actionAndPathVerified") }
                notExecuted.append(id.title)
            }

            shortcutReports.append(DurnMenuShortcutReport(
                id: id.rawValue, label: id.label, title: id.title,
                resolved: resolved, capsLockIgnored: capsOK,
                extraModifierRejected: strictOK, menuItemFound: found,
                actionMatches: actionOK, keyEquivalentMatches: keyOK,
                modifierMaskMatches: maskOK, executed: executed))
        }

        // 破坏性动作：验证它确实是可点的菜单项，但绝不真执行。
        // 完整功能菜单 tree 由 makeMenu(scope: .functionPanel) 构造，
        // target 必须是当前控制器实例，与系统菜单一级入口的投递契约一致。
        if let reset = allChildren.first(where: { $0.title == "恢复默认设置…" }),
           reset.isEnabled, reset.action == #selector(DurnMenuActions.resetSettings(_:)),
           (reset.target as? DurnInputController) === controller {
            sideEffects.append("恢复默认设置…:actionVerified")
        }
        notExecuted.append("恢复默认设置…")

        // 逐项确认菜单动作真的把偏好设置切到对应 tab。
        // 只看动作返回值会在「窗口可见但 tab 没变」时误报通过。
        // 直接执行生产菜单树里的真实 item（同一个 makeMenu / 同一个 target），
        // 不再另造探针菜单，避免「诊断树有效、生产树无效」的假绿。
        var tabReports: [DurnSettingsTabReport] = []
        func findItem(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = findItem(title, in: sub.items) {
                    return found
                }
            }
            return nil
        }
        func verifyTab(_ title: String, expected: DurnSettingsTab) {
            guard let item = findItem(title, in: menu.items), let action = item.action else {
                tabReports.append(DurnSettingsTabReport(
                    id: title, expectedTab: expected.title, actualTab: "missing",
                    windowVisible: false, passed: false))
                return
            }
            let sent = NSApp.sendAction(action, to: item.target, from: item)
            let window = DurnSettingsWindowController.shared.window
            let actual = DurnSettingsWindowController.shared.selectedTabForDiagnostics
            tabReports.append(DurnSettingsTabReport(
                id: title,
                expectedTab: expected.title,
                actualTab: actual?.title ?? "nil",
                windowVisible: window?.isVisible == true,
                passed: sent && actual == expected && window?.isVisible == true))
        }
        verifyTab("偏好设置…", expected: .general)
        verifyTab("输入习惯…", expected: .general)
        verifyTab("偏好设置 → 候选与扩展", expected: .candidates)
        verifyTab("偏好设置 → 插件", expected: .plugins)
        verifyTab("偏好设置 → 数据管理", expected: .data)
        let tabsOK = tabReports.count == 5 && tabReports.allSatisfy(\.passed)

        // 截图中未包含在快捷键目录里的独立窗口，也必须经生产控制器真实打开。
        func verifyIndependentWindow(_ menuTitle: String, windowTitle: String) {
            let sent = findItem(menuTitle, in: menu.items).map(DurnMenuActionRunner.run) ?? false
            let window = NSApp.windows.first { $0.title == windowTitle }
            windowReports.append(DurnWindowActionReport(
                title: menuTitle,
                windowNumber: window?.windowNumber ?? -1,
                isVisible: window?.isVisible == true,
                hidesOnDeactivate: window?.hidesOnDeactivate ?? true,
                presentable: sent && DurnWindowPresentation.isPresentable(window)))
        }
        verifyIndependentWindow("AI 助手改写…", windowTitle: "启椟 Durn · AI 助手与文本改写")
        verifyIndependentWindow("Prompt 执行…", windowTitle: "启椟 Durn · Prompt 执行 / Agent 调用")
        verifyIndependentWindow("语义召回…", windowTitle: "启椟 Durn · 语义召回")
        verifyIndependentWindow("第三方插件…", windowTitle: "启椟 Durn · 第三方插件与 Agent Connector")

        // 偏好页里的 AI 辅助优化按钮与菜单改写入口共用真实窗口，不占第三列。
        DurnSettingsWindowController.shared.show(tab: .candidates)
        func findButton(_ title: String, in view: NSView?) -> NSButton? {
            guard let view else { return nil }
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.compactMap { findButton(title, in: $0) }.first
        }
        let preferenceAIButton = findButton(
            "AI 辅助优化…", in: DurnSettingsWindowController.shared.window?.contentView)
        let preferenceAISent = preferenceAIButton?.isEnabled == true
        if preferenceAISent { preferenceAIButton?.performClick(nil) }
        let preferenceAIWindow = NSApp.windows.first { $0.title == "启椟 Durn · AI 助手与文本改写" }
        windowReports.append(DurnWindowActionReport(
            title: "偏好设置 → AI 辅助优化",
            windowNumber: preferenceAIWindow?.windowNumber ?? -1,
            isVisible: preferenceAIWindow?.isVisible == true,
            hidesOnDeactivate: preferenceAIWindow?.hidesOnDeactivate ?? true,
            presentable: preferenceAISent && DurnWindowPresentation.isPresentable(preferenceAIWindow)))

        // 每个二级菜单必须收齐对应功能项；「关于」必须有更新 / 帮助 / 关于入口。
        let requiredSections: [String: [String]] = [
            "AI 优化…": ["AI API 配置…", "编程优化…", "快速翻译…"],
            "插件管理…": ["语音输入", "录音笔笔记…", "截图", "截图翻译", "录屏"],
            "数据与个性化…": ["设备与同步…", "剪贴板历史…", "隔空传送…",
                            "提示词 / 常用语…", "编辑自定义短语…", "打开个性化调频词表…",
                            "重新载入用户数据", "打开数据目录…", "查看日志…",
                            "查看学习习惯模型…", "恢复默认设置…"],
            "关于启椟 Durn": ["检查更新…", "访问社区", "帮助与反馈", "关于启椟 Durn…"]
        ]
        let sectionChildren: [String: [String]] = [
            "AI 优化…": aiChildren, "插件管理…": pluginChildren,
            "数据与个性化…": dataChildren, "关于启椟 Durn": aboutChildren
        ]
        let groupsOK = requiredSections.allSatisfy { parent, children in
            children.allSatisfy { sectionChildren[parent]?.contains($0) == true }
        }

        // 二级菜单之外的条目不能出现在第一层（区域 1 之外的旧平铺项必须已收走）。
        let allowedTop = Set(expectedTop)
        let topLevelLeak = topLevel.contains { !allowedTop.contains($0) }

        let externalIDs = Set(externalOpenIDs.map(\.rawValue))
        let shortcutsOK = shortcutReports.allSatisfy {
            $0.resolved && $0.capsLockIgnored && $0.extraModifierRejected
                && $0.menuItemFound && $0.actionMatches && $0.keyEquivalentMatches
                && $0.modifierMaskMatches
                && ($0.executed || externalIDs.contains($0.id))
        }
        let windowsOK = !windowReports.isEmpty && windowReports.allSatisfy { $0.presentable }
        let sideEffectsOK = sideEffects.contains("重新载入用户数据:reloadDataNotification")
            && sideEffects.contains("语音输入:voiceToggleNotification")
            && sideEffects.contains("恢复默认设置…:actionVerified")

        var screenshotBytes: Int64 = 0
        var screenshotSource = "none"
        // 截图 / 录屏菜单项现在直接执行动作而不是打开窗口，诊断不能再依赖截图窗口存在。
        // 依次回退到刚被真实打开的功能窗口（快速翻译 / 偏好设置），保证证据仍是真窗口。
        let probeWindow = DurnCaptureWindowController.shared.windowForDiagnostics
            ?? DurnQuickTranslateWindowController.shared.windowForDiagnostics
            ?? DurnSettingsWindowController.shared.windowForDiagnostics
        if let path = screenshotPath, let window = probeWindow {
            let capture = DurnWindowCapture.capture(windowNumber: window.windowNumber,
                                                    contentView: window.contentView)
            screenshotSource = capture.source
            if capture.isUsable, DurnWindowCapture.writePNG(capture.image, to: path),
               let attributes = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attributes[.size] as? NSNumber {
                screenshotBytes = size.int64Value
            }
        }

        return DurnMenuActionDiagnosticsReport(
            topLevelTitles: topLevel,
            aiChildren: aiChildren,
            pluginChildren: pluginChildren,
            dataChildren: dataChildren,
            aboutChildren: aboutChildren,
            flatDuplicates: flatDuplicates,
            shortcutReports: shortcutReports,
            windowReports: windowReports,
            settingsTabReports: tabReports,
            sideEffectActionsVerified: sideEffects,
            notExecuted: notExecuted,
            notExecutedReason: "外部打开类（Finder / 编辑器）只验证 target/action 与真实目标路径，不在诊断中弹窗；恢复默认设置是破坏性动作，只验证菜单接线，绝不真执行。",
            screenshotBytes: screenshotBytes,
            screenshotSource: screenshotSource,
            healthy: flatDuplicates.isEmpty && groupsOK && shortcutsOK
                && windowsOK && sideEffectsOK && tabsOK
                && topStructureOK && sectionMembershipOK && !topLevelLeak)
    }

    /// 每个窗口类动作对应的真实窗口；通知 / 外部打开类返回 nil。
    private static func window(for id: DurnFunctionShortcutID) -> NSWindow? {
        switch id {
        case .recorder: return DurnRecorderWindowController.shared.windowForDiagnostics
        case .airTransfer: return DurnAirTransferWindowController.shared.windowForDiagnostics
        case .clipboard: return DurnClipboardHistoryWindowController.shared.windowForDiagnostics
        case .quickTranslate: return DurnQuickTranslateWindowController.shared.windowForDiagnostics
        case .aiConfig: return DurnAIConfigWindowController.shared.windowForDiagnostics
        case .textAssist: return DurnTextAssistWindowController.shared.windowForDiagnostics
        case .snippets, .phrases: return DurnSnippetLibraryWindowController.shared.windowForDiagnostics
        case .sync, .dictionary, .managePlugins: return DurnSettingsWindowController.shared.windowForDiagnostics
        case .voice, .reloadData, .dataFolder, .logs, .frequency: return nil
        }
    }
}
