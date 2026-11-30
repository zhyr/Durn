import AppKit
import Foundation
import InputMethodKit
import DurnProtocol

// K-041：菜单重组 + 功能可达性的真运行时诊断。
//
// 与「只检查 responds(to:)」的静态契约测试不同，这里会：
//   ① 构造真实菜单树，验证两个父菜单下一级收齐全部功能、顶层无平铺重复；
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
    public var pluginChildren: [String]
    public var dataChildren: [String]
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
            topLevelTitles: [], pluginChildren: [], dataChildren: [], flatDuplicates: [],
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
        let menu = DurnMenuActions.makeMenu(settings: DurnSettingsStore().load())
        let topLevel = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let pluginMenu = menu.items.first { $0.title == "更多功能" }?.submenu
        let dataMenu = menu.items.first { $0.title == "更多功能" }?.submenu
        let pluginChildren = (pluginMenu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
        let dataChildren = (dataMenu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
        let flatDuplicates = DurnFunctionShortcutCatalog.all.map(\.title)
            .filter { title in menu.items.contains { $0.title == title } }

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

        let allChildren = (pluginMenu?.items ?? []) + (dataMenu?.items ?? [])
        var shortcutReports: [DurnMenuShortcutReport] = []
        var windowReports: [DurnWindowActionReport] = []
        var sideEffects: [String] = []
        var notExecuted: [String] = []

        for id in DurnFunctionShortcutCatalog.all {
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
        if let reset = dataMenu?.items.first(where: { $0.title == "恢复默认设置…" }),
           reset.isEnabled, reset.action == #selector(DurnMenuActions.resetSettings),
           (reset.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared {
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
        verifyTab("AI 优化…", expected: .candidates)
        verifyTab("插件管理…", expected: .plugins)
        verifyTab("数据与个性化…", expected: .data)
        verifyTab("管理用户自定义词典…", expected: .data)
        verifyTab("配置 AI 助手的提示词…", expected: .candidates)
        let tabsOK = tabReports.count == 7 && tabReports.allSatisfy(\.passed)

        let expectedPlugin = DurnFunctionShortcutCatalog.all
            .filter { $0.group == .plugins }.map(\.title)
        let expectedData = DurnFunctionShortcutCatalog.all
            .filter { $0.group == .data }.map(\.title) + ["恢复默认设置…"]
        let groupsOK = expectedPlugin.allSatisfy { pluginChildren.contains($0) }
            && expectedData.allSatisfy { dataChildren.contains($0) }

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
        if let path = screenshotPath,
           let window = DurnCaptureWindowController.shared.windowForDiagnostics {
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
            pluginChildren: pluginChildren,
            dataChildren: dataChildren,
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
                && windowsOK && sideEffectsOK && tabsOK)
    }

    /// 每个窗口类动作对应的真实窗口；通知 / 外部打开类返回 nil。
    private static func window(for id: DurnFunctionShortcutID) -> NSWindow? {
        switch id {
        case .recorder: return DurnRecorderWindowController.shared.windowForDiagnostics
        case .airTransfer: return DurnAirTransferWindowController.shared.windowForDiagnostics
        case .clipboard: return DurnClipboardHistoryWindowController.shared.windowForDiagnostics
        case .capture: return DurnCaptureWindowController.shared.windowForDiagnostics
        case .quickTranslate: return DurnQuickTranslateWindowController.shared.windowForDiagnostics
        case .aiConfig: return DurnAIConfigWindowController.shared.windowForDiagnostics
        case .textAssist: return DurnTextAssistWindowController.shared.windowForDiagnostics
        case .snippets, .phrases: return DurnSnippetLibraryWindowController.shared.windowForDiagnostics
        case .sync, .dictionary, .managePlugins: return DurnSettingsWindowController.shared.windowForDiagnostics
        case .voice, .reloadData, .dataFolder, .logs, .frequency: return nil
        }
    }
}
