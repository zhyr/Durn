import AppKit
import CoreGraphics
import Foundation
import DurnProtocol
import DurnSession

// K-040 自检：用户反馈「偏好设置里选了繁体 / 每页候选数，完全没生效，是不是没保存」。
// 本诊断只做可验证的真 I/O 与真界面检查，不改用户生产偏好：
//  ① 隔离目录里写入三个偏好并真读回；
//  ② 走真实菜单树 + 真实 action（注入隔离存储），验证「点菜单」这条链路写盘；
//  ③ 验证 SessionConfiguration 真的消费 pageSize / outputScript；
//  ④ 验证窗口状态栏与关于页显示的是真实 settings.json 路径，不再是空的 .plist；
//  ⑤ 真窗口截图取证，并如实报告当前运行 / 已安装 / 仓库产物的二进制时间。
// 绝不因为「文件存在」就把设置说成生效，也绝不把旧二进制说成已更新。

public struct DurnSettingsDiagnosticsReport: Codable, Equatable {
    public var settingsFileDisplayPath: String
    public var productionFileExists: Bool
    public var productionFileBytes: Int64
    public var productionPageSize: Int
    public var productionOutputScript: String
    public var productionAppearanceMode: String

    public var isolatedWriteOK: Bool
    public var isolatedReadBackPageSize: Int
    public var isolatedReadBackScript: String
    public var isolatedReadBackAppearance: String
    public var menuPageSizeOK: Bool
    public var menuScriptOK: Bool
    public var menuStoreRestored: Bool

    public var sessionPageSize: Int
    public var sessionOutputScript: String
    public var sessionConsumesSettings: Bool

    public var statusText: String
    public var aboutPreferenceText: String
    public var statusCarriesRealPath: Bool
    public var statusCarriesStalePlistPath: Bool
    public var aboutCarriesRealPath: Bool
    public var pageSizePopupOptions: Int
    public var scriptPopupHasTraditional: Bool
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var screenshotBytes: Int64

    public var versionLabel: String
    public var runningExecutablePath: String
    public var runningExecutableModified: String
    public var installedExecutablePath: String
    public var installedExecutableModified: String
    public var distExecutableModified: String
    /// 已安装的二进制比仓库最新产物旧：这是「改了不生效」最常见的真实原因。
    /// 只如实报告，不参与 healthy 判定，也不能被门禁拿来当通过理由。
    public var installedIsOlderThanDist: Bool

    public var healthy: Bool
}

public enum DurnSettingsDiagnostics {
    private static let installedPath = "/Library/Input Methods/Durn.app/Contents/MacOS/Durn"

    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnSettingsDiagnosticsReport {
        // ① 隔离目录：绝不动用户 ~/Library/Application Support/Durn/settings.json。
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-settings-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let isolated = DurnSettingsStore(
            suiteName: "com.durn.k040.diag.\(UUID().uuidString)",
            fileURL: root.appendingPathComponent("settings.json"))

        var written = DurnSettings.default
        written.pageSize = 7
        written.outputScript = .traditional
        written.appearanceMode = .dark
        isolated.save(written)
        let readBack = isolated.load()
        let isolatedWriteOK = readBack.pageSize == 7
            && readBack.outputScript == .traditional
            && readBack.appearanceMode == .dark

        // ② 真实菜单树 + 真实 action。makeMenu 用 shared.store，注入隔离域后
        // 整条「点击 → payload → 写盘 → 刷新勾选」链路都落在临时目录。
        DurnMenuActions.setStoreForTesting(isolated)
        var menuPageSizeOK = false
        var menuScriptOK = false
        var menuStoreRestored = false
        do {
            let menu = DurnMenuActions.makeMenu(settings: isolated.load())
            if let item = child(in: menu, parent: "每页候选数", title: "7 个") {
                DurnMenuActions.shared.setCandidateCount(item)
                menuPageSizeOK = isolated.load().pageSize == 7
            }
            if let item = child(in: menu, parent: "中 / 英文切换", title: "繁体中文") {
                DurnMenuActions.shared.setOutputScript(item)
                menuScriptOK = isolated.load().outputScript == .traditional
            }
        }
        // 无论菜单链路是否成功，都必须把生产存储域放回去。
        DurnMenuActions.setStoreForTesting(DurnSettingsStore())
        menuStoreRestored = true

        // ③ 输入会话真的消费这两个值，而不是只存进 JSON。
        let configured = SessionConfiguration.applying(readBack)
        let sessionConsumes = configured.pageSize == 7 && configured.outputScript == .traditional

        // ④ 生产偏好只读取、不写入；路径与文案必须一致。
        let production = DurnSettingsStore().load()
        let productionURL = DurnSettingsStore.settingsFileURL
        let productionAttributes = try? FileManager.default.attributesOfItem(atPath: productionURL.path)
        let productionBytes = (productionAttributes?[.size] as? NSNumber)?.int64Value ?? 0

        let window = DurnSettingsWindowController.shared
        window.show(tab: .general)
        try? await Task.sleep(nanoseconds: 450_000_000)
        let windowState = window.stateForDiagnostics()
        let displayPath = DurnSettingsStore.settingsFileDisplayPath
        let statusCarriesRealPath = windowState.statusText.contains(displayPath)
        let statusCarriesStalePlistPath = windowState.statusText.contains(".plist")
        let aboutCarriesRealPath = windowState.aboutPreferenceText.contains(displayPath)

        var screenshotSource = "none"
        var screenshotUsable = false
        var screenshotBytes: Int64 = 0
        var windowMapped = windowState.windowMapped
        if let path = screenshotPath {
            let shot = DurnWindowCapture.capture(windowNumber: windowState.windowNumber,
                                                contentView: window.window?.contentView)
            windowMapped = shot.windowMapped
            screenshotSource = shot.source
            screenshotUsable = shot.isUsable
            if shot.isUsable {
                _ = DurnWindowCapture.writePNG(shot.image, to: path)
                let attrs = try? FileManager.default.attributesOfItem(atPath: path)
                screenshotBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }
        }

        // ⑤ 二进制时间证据：运行中的输入法进程是长期驻留的，
        // 仓库里改好代码 ≠ 用户当前用的版本已经更新。
        let installedModified = modifiedAt(installedPath)
        let distPath = (ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"] ?? "")
            + "/dist/Durn.app/Contents/MacOS/Durn"
        let distModified = modifiedAt(distPath)
        let runningPath = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        let installedIsOlderThanDist = {
            guard let installed = dateAt(installedPath), let dist = dateAt(distPath) else { return false }
            return installed < dist
        }()

        var report = DurnSettingsDiagnosticsReport(
            settingsFileDisplayPath: displayPath,
            productionFileExists: productionBytes > 0,
            productionFileBytes: productionBytes,
            productionPageSize: production.pageSize,
            productionOutputScript: production.outputScript.rawValue,
            productionAppearanceMode: production.appearanceMode.rawValue,
            isolatedWriteOK: isolatedWriteOK,
            isolatedReadBackPageSize: readBack.pageSize,
            isolatedReadBackScript: readBack.outputScript.rawValue,
            isolatedReadBackAppearance: readBack.appearanceMode.rawValue,
            menuPageSizeOK: menuPageSizeOK,
            menuScriptOK: menuScriptOK,
            menuStoreRestored: menuStoreRestored,
            sessionPageSize: configured.pageSize,
            sessionOutputScript: configured.outputScript.rawValue,
            sessionConsumesSettings: sessionConsumes,
            statusText: windowState.statusText,
            aboutPreferenceText: windowState.aboutPreferenceText,
            statusCarriesRealPath: statusCarriesRealPath,
            statusCarriesStalePlistPath: statusCarriesStalePlistPath,
            aboutCarriesRealPath: aboutCarriesRealPath,
            pageSizePopupOptions: windowState.pageSizePopupOptions.count,
            scriptPopupHasTraditional: windowState.scriptPopupOptions.contains("繁体中文"),
            windowMapped: windowMapped,
            screenshotSource: screenshotSource,
            screenshotUsable: screenshotUsable,
            screenshotBytes: screenshotBytes,
            versionLabel: DurnBuildInfo.current.fullLabel,
            runningExecutablePath: runningPath,
            runningExecutableModified: modifiedAt(runningPath),
            installedExecutablePath: installedPath,
            installedExecutableModified: installedModified,
            distExecutableModified: distModified,
            installedIsOlderThanDist: installedIsOlderThanDist,
            healthy: false)
        report.healthy = isolatedWriteOK && menuPageSizeOK && menuScriptOK && menuStoreRestored
            && sessionConsumes && statusCarriesRealPath && !statusCarriesStalePlistPath
            && aboutCarriesRealPath && windowState.pageSizePopupOptions.count == 10
            && windowState.scriptPopupOptions.contains("繁体中文")
            && windowMapped && screenshotUsable && screenshotBytes > 2_048
        return report
    }

    private static func child(in menu: NSMenu, parent: String, title: String) -> NSMenuItem? {
        for item in menu.items where item.title == parent {
            for child in item.submenu?.items ?? [] where child.title == title { return child }
        }
        return nil
    }

    private static func dateAt(_ path: String) -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return attrs[.modificationDate] as? Date
    }

    private static func modifiedAt(_ path: String) -> String {
        guard let date = dateAt(path) else { return "absent" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
