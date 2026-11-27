import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif
#if canImport(CoreWLAN)
import CoreWLAN
#endif
#if canImport(CoreLocation)
import CoreLocation
#endif

/// 隔空传送的「协作环境」真实快照（K-031）。
///
/// 诚实边界：本项目没有云端服务，也没有任何坐标数据库，因此**不使用地理位置识别设备**。
/// 设备身份只来自真实的蓝牙 / 局域网 Bonjour 发现结果与已配对表；
/// 这里读取的只是蓝牙授权状态、Wi-Fi 接口名、定位授权状态这类环境线索，
/// 用于解释「为什么没发现设备」，绝不编造设备名或伪造 proximity。
public struct DurnAirTransferEnvironment: Codable, Equatable {
    public var bluetoothAuthorization: String
    public var lanRunning: Bool
    public var bluetoothChannelRunning: Bool
    public var wifiInterfaceName: String
    public var wifiSSID: String?
    public var locationAuthorization: String
    public var discoveredCount: Int
    public var pairedCount: Int
    /// 给 UI 与诊断看的边界说明，必须原样展示。
    public var note: String

    public init(bluetoothAuthorization: String, lanRunning: Bool,
                bluetoothChannelRunning: Bool, wifiInterfaceName: String,
                wifiSSID: String?, locationAuthorization: String,
                discoveredCount: Int, pairedCount: Int, note: String) {
        self.bluetoothAuthorization = bluetoothAuthorization
        self.lanRunning = lanRunning
        self.bluetoothChannelRunning = bluetoothChannelRunning
        self.wifiInterfaceName = wifiInterfaceName
        self.wifiSSID = wifiSSID
        self.locationAuthorization = locationAuthorization
        self.discoveredCount = discoveredCount
        self.pairedCount = pairedCount
        self.note = note
    }
}

public enum DurnAirTransferEnvironmentProbe {
    public static let boundaryNote =
        "协作设备仅由蓝牙 / 局域网 Bonjour 实际发现；地理位置只显示授权状态，不获取坐标、不用于识别设备、不上传。"

    /// - includeSSID: 默认 NO。macOS 读取 SSID 需要定位授权，自动读取会触发系统弹窗；
    ///   只有用户显式点击「读取当前 Wi-Fi 名称」才传 true。
    public static func snapshot(status: SyncStatus, includeSSID: Bool = false) -> DurnAirTransferEnvironment {
        return DurnAirTransferEnvironment(
            bluetoothAuthorization: bluetoothAuthorizationText(),
            lanRunning: status.lanRunning,
            bluetoothChannelRunning: status.bluetoothRunning,
            wifiInterfaceName: wifiInterfaceName() ?? "不可用",
            wifiSSID: includeSSID ? wifiSSID() : nil,
            locationAuthorization: locationAuthorizationText(),
            discoveredCount: status.discoveredCount,
            pairedCount: status.pairedCount,
            note: boundaryNote
        )
    }

    private static func bluetoothAuthorizationText() -> String {
        #if canImport(CoreBluetooth)
        if #available(macOS 10.15, *) {
            switch CBManager.authorization {
            case .allowedAlways: return "已允许"
            case .denied: return "已拒绝"
            case .restricted: return "受系统限制"
            case .notDetermined: return "尚未授权"
            @unknown default: return "未知"
            }
        }
        #endif
        return "当前系统不支持"
    }

    private static func wifiInterfaceName() -> String? {
        #if canImport(CoreWLAN)
        let name = CWWiFiClient.shared().interface()?.interfaceName
        return (name?.isEmpty == false) ? name : nil
        #else
        return nil
        #endif
    }

    private static func wifiSSID() -> String? {
        #if canImport(CoreWLAN)
        let ssid = CWWiFiClient.shared().interface()?.ssid()
        return (ssid?.isEmpty == false) ? ssid : nil
        #else
        return nil
        #endif
    }

    private static func locationAuthorizationText() -> String {
        #if canImport(CoreLocation)
        // 最低部署目标是 macOS 12，直接用实例属性（类方法在 macOS 11 已废弃）。
        // 只创建 manager 读取状态，绝不调用 requestWhenInUseAuthorization，
        // 因此不会在用户没同意的情况下弹定位授权框。
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways: return "始终允许"
        case .authorizedWhenInUse: return "使用期间允许"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .notDetermined: return "尚未授权（Durn 不主动申请）"
        @unknown default: return "未知"
        }
        #else
        return "当前系统不支持"
        #endif
    }
}
