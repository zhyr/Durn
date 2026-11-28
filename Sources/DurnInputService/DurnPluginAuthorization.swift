import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import DurnPlugins

/// 插件权限的可见状态。只描述真实能力，不声称「已授权」除非系统确实返回授权。
public enum DurnPluginPermissionState: String, Codable, Equatable {
    case notRequired
    case authorized
    case notDetermined
    case denied
    case managed

    /// 展示在插件行的状态徽标；nil 表示不需要展示。
    public var displayName: String? {
        switch self {
        case .notRequired: return nil
        case .authorized: return "已授权"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝"
        case .managed: return "按需授权"
        }
    }
}

/// 插件授权入口的唯一真源。
///
/// 麦克风与屏幕录制直接调用系统授权 API；本地网络 / 剪贴板 / 远程模型的
/// 授权动作由设置窗口执行对应真实动作（启动 Bonjour、打开剪贴板窗口、
/// 打开 AI API 配置），这里只返回状态与提示，不伪造授权成功。
public enum DurnPluginAuthorizationCenter {
    /// 需要「点击激活授权」的插件：已交付、确实声明了系统权限，且不是规划中的 Agent 能力。
    public static func canAuthorize(_ descriptor: DurnPluginDescriptor) -> Bool {
        descriptor.availability == .requiresSetup
            && descriptor.permission != .none
            && descriptor.permission != .agentExecution
    }

    public static func state(for permission: DurnPluginPermission) -> DurnPluginPermissionState? {
        switch permission {
        case .none:
            return nil
        case .microphone:
            return microphoneState()
        case .screenCapture:
            return CGPreflightScreenCaptureAccess() ? .authorized : .notDetermined
        case .clipboardRead, .localNetwork, .bluetooth, .remoteModel:
            return .managed
        case .agentExecution:
            return nil
        }
    }

    public static func request(
        _ permission: DurnPluginPermission,
        completion: @escaping (DurnPluginPermissionState, String) -> Void
    ) {
        switch permission {
        case .none:
            completion(.notRequired, "当前版本无需额外授权")
        case .microphone:
            requestMicrophone(completion)
        case .screenCapture:
            requestScreenCapture(completion)
        case .clipboardRead:
            completion(.managed, "已开启剪贴板读取，只采集文本")
        case .localNetwork, .bluetooth:
            completion(.managed, "本地网络通道由设置窗口启动")
        case .remoteModel:
            completion(.managed, "请在 AI API 配置里保存服务地址与 API Key")
        case .agentExecution:
            completion(.notDetermined, "该能力尚未开放授权")
        }
    }

    // MARK: - 真实系统授权

    private static func microphoneState() -> DurnPluginPermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private static func requestMicrophone(
        _ completion: @escaping (DurnPluginPermissionState, String) -> Void
    ) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(.authorized, "麦克风已授权")
        case .denied, .restricted:
            openPrivacy("Privacy_Microphone")
            completion(.denied, "麦克风权限被拒绝，已打开系统设置；允许后重新点击")
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                completion(granted ? .authorized : .denied,
                           granted ? "麦克风已授权" : "麦克风授权被拒绝")
            }
        @unknown default:
            completion(.notDetermined, "麦克风授权状态未知，请在系统设置里检查")
        }
    }

    private static func requestScreenCapture(
        _ completion: @escaping (DurnPluginPermissionState, String) -> Void
    ) {
        if CGPreflightScreenCaptureAccess() {
            completion(.authorized, "屏幕录制已授权")
            return
        }
        if CGRequestScreenCaptureAccess() {
            completion(.authorized, "屏幕录制已授权")
            return
        }
        openPrivacy("Privacy_ScreenCapture")
        completion(.notDetermined, "已发起系统授权请求，请允许屏幕录制后重新点击")
    }

    private static func openPrivacy(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
