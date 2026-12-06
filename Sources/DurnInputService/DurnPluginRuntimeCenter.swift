import Foundation
import DurnPlugins

/// L3 插件运行时的最小隔离边界与单向状态上报。
/// 当前渐进方案：每个插件一条独立串行执行队列；截图 / 录屏 / 语音 / 翻译的真实工作
/// 不再直接占用 IMK 主线程。状态只写进本中心并通过通知单向广播，插件 UI 不反向阻塞宿主。
public enum DurnPluginRuntimeID: String, Codable, CaseIterable, Equatable, Sendable {
    case screenshot
    case screenRecording
    case voiceInput
    case translation

    var title: String {
        switch self {
        case .screenshot: return "截图"
        case .screenRecording: return "录屏"
        case .voiceInput: return "语音输入"
        case .translation: return "翻译"
        }
    }

    init?(pluginID: String) {
        self.init(rawValue: pluginID)
    }
}

public enum DurnPluginRuntimePhase: String, Codable, Equatable, Sendable {
    case idle
    case starting
    case running
    case stopping
    case failed
    case disabled
}

public struct DurnPluginRuntimeReport: Codable, Equatable, Sendable {
    public var pluginID: String
    public var state: DurnPluginRuntimePhase
    public var message: String
    public var updatedAt: TimeInterval

    public init(pluginID: String, state: DurnPluginRuntimePhase,
                message: String, updatedAt: TimeInterval = Date().timeIntervalSince1970) {
        self.pluginID = pluginID
        self.state = state
        self.message = message
        self.updatedAt = updatedAt
    }
}

public final class DurnPluginRuntimeCenter: @unchecked Sendable {
    public static let shared = DurnPluginRuntimeCenter()

    public static let didChangeStateNotification =
        Notification.Name("com.durn.pluginRuntime.didChangeState")

    private let lock = NSLock()
    private var reports: [String: DurnPluginRuntimeReport] = [:]
    private let queues: [DurnPluginRuntimeID: DispatchQueue]
    private var observer: NSObjectProtocol?

    private init() {
        var queues: [DurnPluginRuntimeID: DispatchQueue] = [:]
        for id in DurnPluginRuntimeID.allCases {
            queues[id] = DispatchQueue(label: "com.durn.plugin.runtime.\(id.rawValue)",
                                       qos: .userInitiated)
        }
        self.queues = queues
        observer = NotificationCenter.default.addObserver(
            forName: DurnPluginActions.didChangeEnabledNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let pluginID = note.userInfo?[DurnPluginActions.pluginIDKey] as? String,
                  let enabled = note.userInfo?[DurnPluginActions.enabledKey] as? Bool else { return }
            self.applyPluginEnabled(pluginID: pluginID, enabled: enabled)
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func health(_ id: DurnPluginRuntimeID) -> DurnPluginRuntimeReport {
        lock.lock(); defer { lock.unlock() }
        return reports[id.rawValue]
            ?? DurnPluginRuntimeReport(pluginID: id.rawValue, state: .idle,
                                       message: "尚未启动")
    }

    public func allHealth() -> [DurnPluginRuntimeReport] {
        lock.lock(); defer { lock.unlock() }
        return DurnPluginRuntimeID.allCases.map { id in
            reports[id.rawValue]
                ?? DurnPluginRuntimeReport(pluginID: id.rawValue, state: .idle,
                                           message: "尚未启动")
        }
    }

    /// 在插件自己的串行队列执行真实工作；调用方（主线程）只 await 结果。
    /// 失败只影响该插件，并单向上报 failed，不会把异常抛回宿主 UI 线程。
    public func perform<T>(_ id: DurnPluginRuntimeID,
                           _ work: @escaping () throws -> T) async throws -> T {
        report(id, .starting, "准备执行\(id.title)")
        let queue = queues[id]!
        do {
            let value = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<T, Error>) in
                queue.async {
                    self.report(id, .running, "\(id.title)运行中")
                    do {
                        continuation.resume(returning: try work())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            report(id, .idle, "\(id.title)完成")
            return value
        } catch {
            report(id, .failed, error.localizedDescription)
            throw error
        }
    }

    public func report(_ id: DurnPluginRuntimeID,
                       _ state: DurnPluginRuntimePhase,
                       _ message: String) {
        let report = DurnPluginRuntimeReport(pluginID: id.rawValue,
                                             state: state, message: message)
        lock.lock()
        reports[id.rawValue] = report
        lock.unlock()
        // 单向、非阻塞：宿主/UI 只收到通知，不需要插件等待任何回调。
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: DurnPluginRuntimeCenter.didChangeStateNotification,
                object: nil,
                userInfo: ["report": report])
        }
    }

    /// 插件开关的真实回调：禁用时停止运行时，而不是只改一个偏好标志位。
    public func applyPluginEnabled(pluginID: String, enabled: Bool) {
        guard let id = DurnPluginRuntimeID(pluginID: pluginID) else { return }
        if enabled {
            if id == .translation {
                DurnQuickTranslateCenter.shared.setRuntimeEnabled(true)
                DurnPluginWorkerHost.shared(.translation).setEnabled(true)
            }
            if id == .screenshot {
                DurnPluginWorkerHost.shared(.screenshot).setEnabled(true)
            }
            if id == .screenRecording {
                DurnPluginWorkerHost.shared(.screenRecording).setEnabled(true)
            }
            if id == .voiceInput {
                DurnPluginWorkerHost.shared(.voiceInput).setEnabled(true)
            }
            report(id, .idle, "\(id.title)已启用")
        } else {
            stop(id, reason: "插件已禁用")
        }
    }

    public func stop(_ id: DurnPluginRuntimeID, reason: String) {
        report(id, .stopping, reason)
        switch id {
        case .screenshot:
            DurnPluginWorkerHost.shared(.screenshot).setEnabled(false)
            report(id, .disabled, reason)
        case .screenRecording:
            Task { @MainActor in
                // 先终止 helper（含 screencapture 子进程），再让会话状态如实复位。
                DurnPluginWorkerHost.shared(.screenRecording).setEnabled(false)
                if DurnCaptureCenter.shared.recording.isRecording {
                    _ = await DurnCaptureCenter.shared.cancelRecording()
                }
                self.report(id, .disabled, reason)
            }
        case .voiceInput:
            DurnVoiceInputSession.shared.exitVoiceMode()
            DurnPluginWorkerHost.shared(.voiceInput).setEnabled(false)
            report(id, .disabled, reason)
        case .translation:
            DurnQuickTranslateCenter.shared.setRuntimeEnabled(false)
            DurnPluginWorkerHost.shared(.translation).setEnabled(false)
            report(id, .disabled, reason)
        }
    }
}
