import AppKit
import Carbon
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol

/// 行为策略自检报告：只打印参数与统计，不打印用户输入内容、词库或凭据。
struct DurnBehaviorConfigReport: Codable {
    let selection: SelectionRankingPolicy.Parameters
    let continuous: ContinuousInputParameters
    let offsets: OffsetStatistics
    let bondedWords: Int
    let selectionRecords: Int
    let correctionHabitEntries: Int
    let sampleCorrections: [PinyinCorrection]
}

// 安装辅助子命令：由 pkg 的 postinstall 以登录用户身份调用。
// 参考 Squirrel / HallelujahIM 的实现，只做三件事：注册 bundle、启用 mode、选中 mode。
// 注册结果不代表立即可见（TIS 列表在登录时构建），因此这些命令只负责“尽力而为”。
func inputModeIDs(_ bundle: Bundle) -> [String] {
    guard let modes = bundle.object(forInfoDictionaryKey: "ComponentInputModeDict") as? [String: Any] else {
        // 传统单模式形态：输入源 ID 等于 bundle id
        return [bundle.bundleIdentifier].compactMap { $0 }
    }
    if let ordered = modes["tsVisibleInputModeOrderedArrayKey"] as? [String], !ordered.isEmpty {
        return ordered
    }
    return (modes["tsInputModeListKey"] as? [String: Any]).map { Array($0.keys) } ?? []
}

func stringProperty(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? String ?? ""
}

func boolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Bool ?? false
}

func enableInputSources(_ ids: [String], select: Bool) -> Int32 {
    let list = (TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
    var failures = 0
    for id in ids {
        guard let source = list.first(where: { stringProperty($0, kTISPropertyInputSourceID) == id }) else {
            print("source not found yet: \(id)")
            failures += 1
            continue
        }
        if !boolProperty(source, kTISPropertyInputSourceIsEnabled) {
            let status = TISEnableInputSource(source)
            print("enable \(id) status=\(status)")
            if status != noErr { failures += 1 }
        }
        if select,
           boolProperty(source, kTISPropertyInputSourceIsSelectCapable),
           !boolProperty(source, kTISPropertyInputSourceIsSelected) {
            let status = TISSelectInputSource(source)
            print("select \(id) status=\(status)")
            if status != noErr { failures += 1 }
        }
    }
    return failures == 0 ? 0 : 1
}

let bundle = Bundle.main
let connectionName = bundle.infoDictionary?["InputMethodConnectionName"] as? String ?? "DurnIme_Connection"

if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
    let modes = inputModeIDs(bundle)
    switch command {
    case "--register-input-source":
        let status = TISRegisterInputSource(bundle.bundleURL as CFURL)
        print("TISRegisterInputSource status=\(status)")
        exit(status == noErr ? 0 : 1)
    case "--enable-input-source":
        exit(enableInputSources(modes, select: false))
    case "--select-input-source":
        exit(enableInputSources(modes, select: true))
    case "--settings":
        // 独立于 IMKServer 的设置入口：`open -a Durn --args --settings` 或命令行调试用。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DurnSettingsWindowController.shared.show(tab: .general)
        application.run()
        exit(0)
    case "--print-menu":
        // 菜单结构自检：不弹窗即可打印当前偏好下完整的菜单树（含子菜单、勾选与禁用态）。
        let settings = DurnSettingsStore().load()
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        func dump(_ menu: NSMenu, _ indent: String) {
            for item in menu.items {
                if item.isSeparatorItem { print(indent + "────────"); continue }
                let mark = item.state == .on ? "✓ " : "  "
                let suffix = item.isEnabled ? "" : "（禁用）"
                print("\(indent)\(mark)\(item.title)\(suffix)")
                if let sub = item.submenu { dump(sub, indent + "    ") }
            }
        }
        dump(DurnMenuActions.makeMenu(settings: settings, version: version), "")
        exit(0)
    case "--print-version":
        // 发布链路自检：确认 Info.plist 注入的版本 / build / 渠道 / URL 与真源一致。
        let info = DurnBuildInfo.current
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(info), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(0)
    case "--check-update":
        // 手动检查更新（只向配置的 HTTPS 源发一个 GET，不上传本机数据）。
        // 退出码：0 已是最新 / 3 有新版 / 2 未配置更新源 / 1 检查失败。
        let info = DurnBuildInfo.current
        var outcome: DurnUpdateOutcome = .failed("检查未完成")
        let semaphore = DispatchSemaphore(value: 0)
        DurnUpdateChecker().check(feedURLString: info.updateFeedURL, current: info) { result in
            outcome = result
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 15) == .timedOut {
            outcome = .failed("检查超时（15s）")
        }
        switch outcome {
        case .upToDate(let version):
            print("up-to-date: \(version)")
            exit(0)
        case .available(let release):
            print("available: \(release.version) (build \(release.buildNumber))")
            if let pkg = release.pkgDownload { print("pkg: \(pkg.url) sha256=\(pkg.sha256)") }
            if !release.releaseNotesURL.isEmpty { print("notes: \(release.releaseNotesURL)") }
            exit(3)
        case .unconfigured:
            print("update feed not configured: 在 scripts/release/.env 填 DURN_UPDATE_FEED_URL 后重新打包")
            exit(2)
        case .failed(let message):
            print("update check failed: \(message)")
            exit(1)
        }
    case "--print-behavior-config":
        // 对齐策略用：打印生效的阈值、断句 offset 统计与 celue 的修正候选。
        let policy = SelectionRankingStore.load()
        let model = ContinuousInputStore.load()
        let report = DurnBehaviorConfigReport(
            selection: policy.parameters,
            continuous: model.parameters,
            offsets: model.offsetStatistics,
            bondedWords: model.bonds.count,
            selectionRecords: policy.records.count,
            correctionHabitEntries: PinyinHabitStore.snapshot().count,
            sampleCorrections: PinyinHabitCorrector.corrections(for: "celue", limit: 3)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(0)
    case "--diagnose-panel":
        // 候选窗口自检：验证「候选数据 + 窗口真正映射」，不读取用户输入。
        // 用法："/Library/Input Methods/Durn.app/Contents/MacOS/Durn" --diagnose-panel
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let report = DurnPanelDiagnostics.probe()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            let healthy = report.windowMapped
                && report.candidatesGenerated > 0
                && report.engineIdentifier == "durn.native"
            exit(healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    default:
        print("usage: Durn [--register-input-source|--enable-input-source|--select-input-source|--settings|--diagnose-panel|--print-menu|--print-version|--print-behavior-config|--check-update]")
        exit(2)
    }
}

// IMKServer 通过 Info.plist 的类名反射创建控制器；这里输出一次类名，
// 同时保证控制器符号不被链接器丢弃。
FileHandle.standardError.write("[durn-imk] controller=\(DurnInputController.self)\n".data(using: .utf8)!)

guard let bundleIdentifier = bundle.bundleIdentifier else {
    FileHandle.standardError.write("[durn-imk] missing CFBundleIdentifier\n".data(using: .utf8)!)
    exit(1)
}

guard let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier) else {
    FileHandle.standardError.write("[durn-imk] failed to create IMKServer\n".data(using: .utf8)!)
    exit(1)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
// 启动时按「浅色 / 深色 / 跟随系统」同步 NSApp.appearance 与主题缓存。
AppearanceManager.shared.refresh()
application.run()
_ = server
