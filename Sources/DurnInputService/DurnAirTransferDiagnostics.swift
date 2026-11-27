import AppKit
import Foundation
import DurnProtocol
import DurnSync

/// K-031 隔空传送自检报告。
/// 与 K-029 的取图守卫同构：窗口真实映射 + 截图非空白 + 动作真源断言。
public struct DurnAirTransferDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    /// 界面 1「设备与功能列表」的独立取图证据，避免只交连接码弹窗当全部证据。
    public var devicesPage: String
    public var devicesScreenshotSource: String
    public var devicesScreenshotUsable: Bool
    /// 诊断绝不主动读 SSID（会触发定位授权弹窗）；nil 在 JSON 里会被省略，故显式布尔化。
    public var ssidNotRead: Bool
    public var pairedDeviceNames: [String]
    public var discoveredDeviceNames: [String]
    public var featureRows: [String]
    public var connectionCode: String
    public var codeIsSixDigits: Bool
    public var codeTTLSeconds: Int
    public var codeRemainingSeconds: Int
    public var codeDigitLabels: [String]
    public var environment: DurnAirTransferEnvironment
    public var actionButtons: [String]
    public var copyWorked: Bool
    public var invalidateWorked: Bool
    public var consumeOnceWorked: Bool
    public var expiredCodeRejected: Bool
    public var invalidInputRejected: Bool
    public var menuHasSingleEntry: Bool
    public var deviceRowsAreFromCoordinator: Bool
    public var healthy: Bool
}

public enum DurnAirTransferDiagnostics {
    /// 用隔离的临时目录跑完整链路，不污染真机 identity / state / 连接码文件。
    /// 不启动 Bonjour / socket / MCSession，因此设备列表为空是真实状态而非占位数据。
    public static func probe(screenshotPath: String? = nil) -> DurnAirTransferDiagnosticsReport {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-air-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let identityStore = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
        let syncStore = SyncStore(root: root)
        let codes = DurnAirTransferCodeStore(url: root.appendingPathComponent("air-transfer-code.json"))
        let coordinator = LocalSyncCoordinator(
            identityStore: identityStore, store: syncStore, airTransferCodes: codes)

        let controller = DurnAirTransferWindowController(coordinator: coordinator)
        // 先取证界面 1：真实设备列表 + 环境线索 + 每台设备的功能。
        // 隔离的 SyncState 默认关闭发现，因此空列表是真实状态，不是占位数据。
        controller.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let devicesState = controller.stateForDiagnostics()
        let devicesCapture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let devicesPath = ProcessInfo.processInfo.environment["DURN_DIAG_AIR_TRANSFER_DEVICES_SCREENSHOT"] {
            _ = DurnWindowCapture.writePNG(devicesCapture.image, to: devicesPath)
        }

        controller.showCodePageForDiagnostics()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))

        let state = controller.stateForDiagnostics()
        let capture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }

        let copyWorked = controller.copyCodeForDiagnostics()
        let invalidMessage = controller.connectResultForDiagnostics("12x")
        let invalidateWorked = controller.invalidateCodeForDiagnostics()

        // 连接码真源：单次消费、过期拒绝、非法输入拒绝，都用真实 store / coordinator。
        let now = Date().timeIntervalSince1970
        let onceRoot = root.appendingPathComponent("once", isDirectory: true)
        let onceCodes = DurnAirTransferCodeStore(url: onceRoot.appendingPathComponent("code.json"))
        let issued = onceCodes.issue(deviceID: "diag-a", deviceName: "诊断设备 A", now: now)
        let first = onceCodes.consumeIfMatching(digest: issued.digest, at: now)
        let second = onceCodes.consumeIfMatching(digest: issued.digest, at: now)
        let consumeOnceWorked = first && !second

        let expiredRoot = root.appendingPathComponent("expired", isDirectory: true)
        let expiredCodes = DurnAirTransferCodeStore(url: expiredRoot.appendingPathComponent("code.json"))
        let expired = expiredCodes.issue(deviceID: "diag-b", deviceName: "诊断设备 B", now: now - 400)
        // issue 以传入 now 为基准；把 expiresAt 改成过去，验证 5 分钟 TTL 真的被检查。
        var stale = expired
        stale.expiresAt = now - 100
        let expiredRejected = !stale.isActive(at: now)
            && expiredCodes.consumeIfMatching(
                digest: DeviceCode.digest(stale.code), at: now) == false

        let invalidInputRejected = !DurnAirTransferCodePolicy.isValidInput("12x")
            && !DurnAirTransferCodePolicy.isValidInput("12345")
            && DurnAirTransferCodePolicy.isValidInput("779 512")
            && coordinator.connect(withAirTransferCode: "12x", peerKey: nil) == .invalidCode
            && invalidMessage.contains("格式不正确")

        let menuHasSingleEntry = menuEntryIsUnique()
        let rowsHonest = state.featureRows.count == state.pairedDeviceNames.count
            && !state.pairedDeviceNames.contains(where: fabricatedNames.contains)
            && !state.discoveredDeviceNames.contains(where: fabricatedNames.contains)

        let requiredActions = ["生成本机连接码…", "发送剪贴板文本", "刷新", "设置…",
                               "复制", "重新生成", "作废", "连接", "关闭"]
        let actionsPresent = requiredActions.allSatisfy { state.actionTitles.contains($0) }

        let healthy = capture.windowMapped && capture.isUsable
            && devicesCapture.isUsable && devicesState.page == "devices"
            && state.page == "code"
            && state.codeIsSixDigits && state.codeTTLSeconds == 300
            && state.codeRemainingSeconds > 0
            && state.codeDigitLabels.count == 6
            && state.codeDigitLabels.allSatisfy { $0.count == 1 && $0.allSatisfy { $0.isNumber } }
            && copyWorked && invalidateWorked
            && consumeOnceWorked && expiredRejected && invalidInputRejected
            && menuHasSingleEntry && rowsHonest && actionsPresent
            && !state.environment.note.isEmpty
            && state.environment.wifiSSID == nil

        return DurnAirTransferDiagnosticsReport(
            page: state.page,
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source,
            screenshotUsable: capture.isUsable,
            devicesPage: devicesState.page,
            devicesScreenshotSource: devicesCapture.source,
            devicesScreenshotUsable: devicesCapture.isUsable,
            ssidNotRead: state.environment.wifiSSID == nil,
            pairedDeviceNames: state.pairedDeviceNames,
            discoveredDeviceNames: state.discoveredDeviceNames,
            featureRows: state.featureRows,
            connectionCode: state.connectionCode,
            codeIsSixDigits: state.codeIsSixDigits,
            codeTTLSeconds: state.codeTTLSeconds,
            codeRemainingSeconds: state.codeRemainingSeconds,
            codeDigitLabels: state.codeDigitLabels,
            environment: state.environment,
            actionButtons: state.actionTitles,
            copyWorked: copyWorked,
            invalidateWorked: invalidateWorked,
            consumeOnceWorked: consumeOnceWorked,
            expiredCodeRejected: expiredRejected,
            invalidInputRejected: invalidInputRejected,
            menuHasSingleEntry: menuHasSingleEntry,
            deviceRowsAreFromCoordinator: rowsHonest,
            healthy: healthy
        )
    }

    /// 参考图里的示例设备名，绝不允许出现在真实设备列表里。
    private static let fabricatedNames: Set<String> = [
        "Zhang 的 MacBook Pro", "Rye'ZFold", "Macbook2015-1T", "示例设备", "Demo Device"
    ]

    private static func menuEntryIsUnique() -> Bool {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func count(_ title: String, in items: [NSMenuItem]) -> Int {
            items.reduce(0) { total, item in
                total + (item.title == title ? 1 : 0)
                    + (item.submenu.map { count(title, in: $0.items) } ?? 0)
            }
        }
        guard count("隔空传送…", in: menu.items) == 1 else { return false }
        // 插件子菜单里不能再出现一个同名开关（K-026 去重口径）。
        guard let plugins = menu.items.first(where: { $0.title == "插件管理…" })?.submenu else {
            return false
        }
        return !plugins.items.contains { $0.title == "隔空传送" }
    }
}
