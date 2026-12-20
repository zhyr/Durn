import AppKit
import CoreGraphics
import Foundation
import DurnProtocol

// K-039 自检：四个快捷键是否逐字等于需求文本、旧绑定是否真的作废、
// 保存目录 / 另存为 / 输出账本是不是真 IO、窗口与菜单文案是否同步。
//
// 诚实边界：本诊断**不启动系统 screencapture**（真录屏由 --diagnose-capture 覆盖），
// 录屏部分用真实字节文件验证「最近录屏 → 另存为 → 账本」的文件链路，
// 报告里用 recordingBytesAreFixture=true 明确标注，绝不把夹具当录屏成果。

public struct DurnHotKeyDiagnosticsReport: Codable, Equatable {
    public var healthy: Bool
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool

    public var requirementText: String
    public var bindings: [String]
    public var resolved: [String]
    public var oldBindingsRetired: Bool
    public var strict: Bool
    public var capsLockIgnored: Bool
    public var switchesEffective: Bool
    public var settingsCount: Int

    public var carbonHandlerInstalled: Bool
    public var carbonRegistered: [String]
    public var carbonConflictsNotGlobal: Bool
    public var carbonCallbackVerified: Bool
    public var carbonFailures: [String]

    public var saveSettingsPersisted: Bool
    public var saveDirectoryCreated: Bool
    public var saveDirectoryPath: String
    public var screenshotSavedBytes: Int64
    public var screenshotOutputRecordOK: Bool
    public var screenshotExportBytes: Int64
    public var screenshotExportMatches: Bool

    public var recordingBytesAreFixture: Bool
    public var recordingFixtureNote: String
    public var recordingSourceBytes: Int64
    public var recordingExportBytes: Int64
    public var recordingOutputRecordOK: Bool

    public var menuCarriesKeys: Bool
    public var windowCarriesKeys: Bool
    public var actionButtons: [String]
    public var settingTitles: [String]
    public var statusText: String
    public var lastError: String
}

public enum DurnHotKeyDiagnostics {
    private static func failure(_ error: String) -> DurnHotKeyDiagnosticsReport {
        DurnHotKeyDiagnosticsReport(
            healthy: false, page: "", windowMapped: false,
            screenshotSource: "none", screenshotUsable: false,
            requirementText: "", bindings: [], resolved: [],
            oldBindingsRetired: false, strict: false, capsLockIgnored: false,
            switchesEffective: false, settingsCount: 0,
            carbonHandlerInstalled: false, carbonRegistered: [],
            carbonConflictsNotGlobal: false, carbonCallbackVerified: false,
            carbonFailures: [], saveSettingsPersisted: false,
            saveDirectoryCreated: false, saveDirectoryPath: "",
            screenshotSavedBytes: 0, screenshotOutputRecordOK: false,
            screenshotExportBytes: 0, screenshotExportMatches: false,
            recordingBytesAreFixture: true, recordingFixtureNote: error,
            recordingSourceBytes: 0, recordingExportBytes: 0,
            recordingOutputRecordOK: false,
            menuCarriesKeys: false, windowCarriesKeys: false,
            actionButtons: [], settingTitles: [], statusText: "", lastError: error)
    }

    private static func snap(_ keyCode: UInt16,
                             _ mods: KeyEventModifiers) -> DurnKeyEventSnapshot {
        DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                             charactersIgnoringModifiers: nil, modifiers: mods)
    }

    /// 必须 @MainActor：会真的创建 NSWindow、取窗口截图并注册 Carbon 热键。
    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnHotKeyDiagnosticsReport {
        let root = NSTemporaryDirectory() + "durn-hotkeys-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let quick = DurnQuickTranslateCenter.shared
        quick.configure(root: root)
        defer { quick.configure(root: nil) }

        // ① 需求文本 / 绑定 / 路由。
        let requirementText = DurnHotKeyCatalog.requirementText
        let bindings = DurnHotKeyCatalog.all.map { id in
            let binding = DurnHotKeyCatalog.binding(id)
            return "\(id.rawValue)|\(binding.label)|\(binding.keyCode)|\(binding.modifierBits)"
        }
        let expected: [(DurnHotKeyID, UInt16, KeyEventModifiers)] = [
            (.copyTranslate, 0, .control),
            (.screenshotTranslate, 1, .command),
            (.screenshot, 18, .control),
            (.screenRecording, 1, [.control, .command])
        ]
        let resolved = expected.map { item -> String in
            let (id, keyCode, mods) = item
            return "\(id.rawValue):\(DurnHotKeyCatalog.resolve(snap(keyCode, mods))?.rawValue ?? "nil")"
        }
        let allResolved = expected.allSatisfy { item in
            let (id, keyCode, mods) = item
            return DurnHotKeyCatalog.resolve(snap(keyCode, mods)) == id
        }
        let oldBindingsRetired = DurnHotKeyCatalog.resolve(snap(1, .control)) == nil
            && DurnQuickTranslateRouter.action(for: snap(1, .control)) == nil
            && DurnQuickTranslateRouter.action(for: snap(18, .control)) == nil
        let strict = DurnHotKeyCatalog.resolve(snap(0, [.control, .shift])) == nil
            && DurnHotKeyCatalog.resolve(snap(1, [.command, .shift])) == nil
            && DurnHotKeyCatalog.resolve(snap(1, [])) == nil
            && DurnHotKeyCatalog.resolve(snap(18, [.control, .option])) == nil
        let capsLockIgnored = DurnHotKeyCatalog.all.allSatisfy { id in
            let binding = DurnHotKeyCatalog.binding(id)
            let bits = binding.modifierBits | KeyEventModifiers.capsLock.rawValue
            return DurnHotKeyCatalog.resolve(
                snap(binding.keyCode, KeyEventModifiers(rawValue: bits))) == id
        }
        var off = DurnQuickTranslateSettings.default
        off.captureHotKeyEnabled = false
        off.recordingHotKeyEnabled = false
        let switchesEffective = DurnHotKeyCatalog.resolve(snap(18, .control), settings: off) == nil
            && DurnHotKeyCatalog.resolve(snap(1, [.control, .command]), settings: off) == nil
            && DurnHotKeyCatalog.resolve(snap(18, .control),
                                         settings: .default) == .screenshot

        // ② Carbon：默认只全局注册截图与录屏，回调验证如实为 false。
        // 覆盖检查必须按当前 settings 里的真实绑定走：用户可以把截图热键改成
        // Ctrl+2 等非默认组合，只要截图与录屏都真的注册成功就算覆盖，不能硬编码 Ctrl+1。
        let hotKeySettings = DurnSettingsStore().load()
        let carbon = quick.registerGlobalHotKeys()
        let carbonConflictsNotGlobal = !carbon.registeredActions.contains {
            $0.hasPrefix("Ctrl+A") || $0.hasPrefix("Command+S")
        }
        let screenshotLabel = DurnHotKeyCatalog.optionalBinding(
            .screenshot, settings: hotKeySettings)?.label
        let recordingLabel = DurnHotKeyCatalog.optionalBinding(
            .screenRecording, settings: hotKeySettings)?.label
        let carbonCoversCapture = screenshotLabel.map {
            carbon.registeredActions.contains("\($0):\(DurnHotKeyID.screenshot.rawValue)")
        } ?? false
        let carbonCoversRecording = recordingLabel.map {
            carbon.registeredActions.contains("\($0):\(DurnHotKeyID.screenRecording.rawValue)")
        } ?? false

        // ③ 保存目录配置：真写隔离 JSON、真建目录、真回到 Center 路径。
        let chosenRoot = root + "/My Local Shots"
        let settingsSaved = DurnCaptureSaveSettingsStore.save(
            DurnCaptureSaveSettings(root: chosenRoot), root: root)
        let settingsLoaded = DurnCaptureSaveSettingsStore.load(root: root)
        let saveSettingsPersisted = settingsSaved && settingsLoaded.root == chosenRoot
            && DurnCapturePaths.resolved(root: root).root == chosenRoot
        let paths = DurnCapturePaths(root: root + "/capture")
        let center = DurnCaptureCenter(paths: paths)
        let directorySwitched = center.setSaveRoot(chosenRoot, configurationRoot: root)
        var isDirectory: ObjCBool = false
        let saveDirectoryCreated = directorySwitched
            && FileManager.default.fileExists(atPath: center.paths.screenshots,
                                              isDirectory: &isDirectory)
            && isDirectory.boolValue

        // ④ 截图真 PNG + 输出账本 + 另存为真复制。
        guard let image = DurnCaptureDiagnostics.makeTestImage(),
              let saved = center.loadForDiagnostics(image, label: "K-039 落盘证据") else {
            return failure("测试图生成或 PNG 落盘失败")
        }
        let screenshotSavedBytes = DurnCaptureOutputStore.fileSize(saved.path)
        let screenshotOutputRecordOK = DurnCaptureOutputStore.load(center.paths).contains {
            $0.action == "screenshot" && $0.ok && $0.bytes == screenshotSavedBytes
        }
        let screenshotDestination = URL(fileURLWithPath: root)
            .appendingPathComponent("exports/My Screenshot.png")
        let screenshotExport = center.saveCurrentImage(to: screenshotDestination)
        let screenshotExportBytes = DurnCaptureOutputStore.fileSize(screenshotDestination.path)
        let screenshotExportMatches = screenshotExport.ok
            && screenshotExportBytes == screenshotSavedBytes
            && screenshotExportBytes > 1_000

        // ⑤ 录屏文件链路（夹具，明确标注，不冒充真录屏）。
        let recordingFixtureNote =
            "本诊断不启动系统 screencapture；用真实字节文件验证「最近录屏 → 另存为 → 输出账本」的文件链路。真录屏落盘由 --diagnose-capture 覆盖。"
        let mov = URL(fileURLWithPath: center.paths.recordings)
            .appendingPathComponent("k039-export-fixture.mov")
        let payload = Data((0..<8192).map { UInt8($0 % 251) })
        do {
            try FileManager.default.createDirectory(atPath: center.paths.recordings,
                                                    withIntermediateDirectories: true)
            try payload.write(to: mov)
        } catch {
            return failure("录屏文件夹具写入失败：\(error.localizedDescription)")
        }
        _ = DurnCaptureOutputStore.append(
            DurnCaptureOutputRecord(action: "screenRecording", path: mov.path,
                                    bytes: Int64(payload.count), ok: true,
                                    note: "K-039 文件链路夹具"), paths: center.paths)
        center.injectRecordingURLForDiagnostics(mov)
        let recordingDestination = URL(fileURLWithPath: root)
            .appendingPathComponent("exports/My Recording.mov")
        let recordingExport = center.saveLastRecording(to: recordingDestination)
        let recordingSourceBytes = DurnCaptureOutputStore.fileSize(mov.path)
        let recordingExportBytes = DurnCaptureOutputStore.fileSize(recordingDestination.path)
        let recordingOutputRecordOK = recordingExport.ok
            && recordingExportBytes == recordingSourceBytes
            && DurnCaptureOutputStore.load(center.paths).contains {
                $0.action == "exportRecording" && $0.path == recordingDestination.path
            }

        // ⑥ 窗口 / 菜单文案必须逐字带上需求文本的四个组合键。
        let controller = DurnQuickTranslateWindowController.shared
        controller.showForDiagnostics()
        try? await Task.sleep(nanoseconds: 220_000_000)
        let state = controller.stateForDiagnostics()
        let capture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }
        let keys = ["Ctrl+A", "Command+S", "Ctrl+1", "Ctrl+Command+S"]
        let windowText = state.settingTitles.joined(separator: " | ")
        let windowCarriesKeys = keys.allSatisfy { windowText.contains($0) }
            && state.settingTitles.count == 8
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        // K-041 之后菜单快捷键的唯一真源是 DurnFunctionShortcutID：14 个功能项
        // 各带 Ctrl+Option+字母，由 NSMenuItem.keyEquivalent 展示、IMK 路由。
        // K-039 的四个输入态业务热键不属于菜单 keyEquivalent（Ctrl+A 是宿主
        // 「移到行首」、Command+S 是宿主「保存」），真实展示位置是设置窗口，
        // 由上面的 windowCarriesKeys 覆盖。这里逐项核对真源，不再在菜单文字里
        // 找已经不存在的 "Ctrl+A" 字样，也不放宽为「只要非空就算通过」。
        let shortcuts = DurnFunctionShortcutID.allCases
        // 以菜单里真实出现的标题为准：管理全部插件 / 管理用户自定义词典属于
        // 纯配置项，只留在偏好设置里，不能因为 selector 相同就被误算进来。
        // 菜单已按用户要求分成二级子菜单，标题必须递归收集；
        // 只看第一层会把几乎所有功能项漏掉，误判 menus 未携带快捷键。
        var menuTitles = Set<String>()
        func collectTitles(_ target: NSMenu) {
            for item in target.items {
                menuTitles.insert(item.title)
                if let sub = item.submenu { collectTitles(sub) }
            }
        }
        collectTitles(menu)
        let visibleShortcuts = shortcuts.filter { menuTitles.contains($0.title) }
        var matchedShortcuts = Set<String>()
        func collectShortcuts(_ target: NSMenu) {
            for item in target.items {
                if let id = shortcuts.first(where: { $0.title == item.title }) {
                    let mods = item.keyEquivalentModifierMask
                    if item.keyEquivalent == id.character
                        && mods.contains(.control) && mods.contains(.option)
                        && !mods.contains(.command) && !mods.contains(.shift)
                        && item.action != nil {
                        matchedShortcuts.insert(id.rawValue)
                    }
                }
                if let sub = item.submenu { collectShortcuts(sub) }
            }
        }
        collectShortcuts(menu)
        let menuCarriesKeys = !visibleShortcuts.isEmpty
            && matchedShortcuts.count == visibleShortcuts.count

        let healthy = allResolved && oldBindingsRetired && strict && capsLockIgnored
            && switchesEffective
            && carbon.healthy && !carbon.callbackVerified && carbonConflictsNotGlobal
            && carbonCoversCapture && carbonCoversRecording
            && saveSettingsPersisted && saveDirectoryCreated
            && screenshotSavedBytes > 1_000 && screenshotOutputRecordOK
            && screenshotExportMatches
            && recordingSourceBytes > 0 && recordingExportBytes == recordingSourceBytes
            && recordingOutputRecordOK
            && windowCarriesKeys && menuCarriesKeys
            && capture.isUsable && capture.windowMapped

        return DurnHotKeyDiagnosticsReport(
            healthy: healthy, page: "hotkeys",
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source, screenshotUsable: capture.isUsable,
            requirementText: requirementText, bindings: bindings, resolved: resolved,
            oldBindingsRetired: oldBindingsRetired, strict: strict,
            capsLockIgnored: capsLockIgnored, switchesEffective: switchesEffective,
            settingsCount: state.settingTitles.count,
            carbonHandlerInstalled: carbon.handlerInstalled,
            carbonRegistered: carbon.registeredActions,
            carbonConflictsNotGlobal: carbonConflictsNotGlobal,
            carbonCallbackVerified: carbon.callbackVerified,
            carbonFailures: carbon.registrationFailures,
            saveSettingsPersisted: saveSettingsPersisted,
            saveDirectoryCreated: saveDirectoryCreated,
            saveDirectoryPath: center.paths.root,
            screenshotSavedBytes: screenshotSavedBytes,
            screenshotOutputRecordOK: screenshotOutputRecordOK,
            screenshotExportBytes: screenshotExportBytes,
            screenshotExportMatches: screenshotExportMatches,
            recordingBytesAreFixture: true, recordingFixtureNote: recordingFixtureNote,
            recordingSourceBytes: recordingSourceBytes,
            recordingExportBytes: recordingExportBytes,
            recordingOutputRecordOK: recordingOutputRecordOK,
            menuCarriesKeys: menuCarriesKeys, windowCarriesKeys: windowCarriesKeys,
            actionButtons: state.actionButtons, settingTitles: state.settingTitles,
            statusText: state.statusText,
            lastError: healthy ? "" : "见各布尔字段；任一为 false 都不放宽断言")
    }
}
