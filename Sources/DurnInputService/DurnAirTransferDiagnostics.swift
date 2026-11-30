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
    /// 本机型号识别证据：hw.model、市场名与年份；空值或与 sysctl 不一致都算未通过。
    public var localDeviceName: String
    public var localDeviceModelIdentifier: String
    public var localDeviceModelName: String
    public var localDeviceModelYear: Int?
    public var localModelRecognized: Bool
    /// 进程自报的应用名 / bundle id（本地网络权限弹窗显示的就是它）。
    public var processBundleName: String
    public var processBundleIdentifier: String
    /// 是否带本地网络用途说明；缺失时系统弹窗只能显示 <unknown>。
    public var localNetworkUsageDeclared: Bool
    public var processIdentityResolved: Bool
    public var pairedDeviceNames: [String]
    public var pairedDeviceModels: [String]
    public var discoveredDeviceNames: [String]
    public var discoveredDeviceModels: [String]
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
            && state.pairedDeviceModels.count == state.pairedDeviceNames.count
            && state.discoveredDeviceModels.count == state.discoveredDeviceNames.count
            && !state.pairedDeviceNames.contains(where: fabricatedNames.contains)
            && !state.discoveredDeviceNames.contains(where: fabricatedNames.contains)

        // 型号识别必须来自真实 sysctl：诊断不传 DURN_HW_MODEL 时，
        // 窗口展示的 identifier 必须与当前机器一致，市场名不能为空。
        let liveIdentifier = DeviceModel.currentIdentifier()
        let localModelRecognized = !state.localDeviceModelIdentifier.isEmpty
            && state.localDeviceModelIdentifier == liveIdentifier
            && !state.localDeviceModelName.isEmpty
            && DeviceModel.resolve(identifier: state.localDeviceModelIdentifier)
                .displayName == state.localDeviceModelName

        let requiredActions = ["生成本机连接码…", "发送剪贴板文本", "刷新", "设置…",
                               "复制", "重新生成", "作废", "连接", "关闭"]
        let actionsPresent = requiredActions.allSatisfy { state.actionTitles.contains($0) }

        // 本地网络权限弹窗里的应用名来自进程 bundle 身份。系统输入法进程 / 诊断 CLI
        // 不一定从 .app 启动，必须靠二进制内嵌 __info_plist 才能显示「启椟 Durn」，
        // 否则用户看到的是 "<unknown>"。
        let processName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ""
        let processBundleID = Bundle.main.bundleIdentifier ?? ""
        let localNetworkText = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String ?? ""
        let identityResolved = !processName.isEmpty && processName != "<unknown>"
            && processName != "durn-imk"
            && !processBundleID.isEmpty && !localNetworkText.isEmpty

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
            && localModelRecognized
            && identityResolved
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
            localDeviceName: state.localDeviceName,
            localDeviceModelIdentifier: state.localDeviceModelIdentifier,
            localDeviceModelName: state.localDeviceModelName,
            localDeviceModelYear: state.localDeviceModelYear,
            localModelRecognized: localModelRecognized,
            processBundleName: processName,
            processBundleIdentifier: processBundleID,
            localNetworkUsageDeclared: !localNetworkText.isEmpty,
            processIdentityResolved: identityResolved,
            pairedDeviceNames: state.pairedDeviceNames,
            pairedDeviceModels: state.pairedDeviceModels,
            discoveredDeviceNames: state.discoveredDeviceNames,
            discoveredDeviceModels: state.discoveredDeviceModels,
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
        // 隔空传送收在「数据与个性化」下一级：全树只应有一个直达项，且不能再有旧的假开关。
        return count("隔空传送…", in: menu.items) == 1
            && count("隔空传送", in: menu.items) == 0
    }
}
