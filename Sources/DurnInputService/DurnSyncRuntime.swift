import Foundation
import DurnSync

/// 进程级同步运行时：全进程共用同一个 `LocalSyncCoordinator`。
///
/// 0.1.29 反馈的「刚开始正常、后来死活不同步」有一个直接的进程生命周期根因：
/// 网络通道与剪贴板监听以前只在用户打开「设备与同步」设置页（或剪贴板历史窗口）
/// 时才被创建。输入法进程被重启（版本更新、系统重启、崩溃拉起）之后，没有任何
/// 入口再去启动它——TCP 不再监听、Bonjour 不再广播、剪贴板变化也不再被读取，
/// 于是双向都静默失效，而且界面上没有任何提示。
///
/// 这里把「创建 + 接线」提前到进程启动：只要用户明确开启过同步（state.enabled），
/// 启动即恢复通道与剪贴板监听；用户主动停止时写入 enabled=false，重启后不复活。
public enum DurnSyncRuntime {
    private static var instance: LocalSyncCoordinator?

    /// 共享协调器（首次访问时创建并完成与剪贴板历史中心的接线）。
    public static func shared() -> LocalSyncCoordinator {
        if let instance { return instance }
        let coordinator = LocalSyncCoordinator()
        // 录音笔记跨设备落地：同步记录写入 records.json 后，把 .recorder 记录物化到
        // DurnRecorderStore（后台线程，避免阻塞 LAN 接收线程），窗口监听刷新通知。
        coordinator.onRecordsApplied = { records in
            DispatchQueue.global(qos: .utility).async {
                _ = DurnRecorderSyncBridge.apply(records: records, to: DurnRecorderStore())
            }
        }
        // 剪贴板历史中心共用同一协调器：负责接收文本写剪贴板/入库，
        // 以及自动同步开启时监听本机剪贴板变化并广播给对端。
        DurnClipboardHistoryCenter.shared.attachSync(coordinator)
        instance = coordinator
        return coordinator
    }

    /// 进程启动时调用（主线程）：仅当用户明确开启过同步才自启。
    /// - Returns: 同步通道是否真的起来了（TCP 监听成功）。
    @discardableResult
    public static func startIfEnabled() -> Bool {
        startIfEnabled(shared())
    }

    /// 可注入版本：诊断用临时根目录复现「进程重启后是否自愈」，走的是同一条生产逻辑。
    @discardableResult
    public static func startIfEnabled(_ coordinator: LocalSyncCoordinator) -> Bool {
        guard coordinator.syncStore.state().enabled else {
            return false
        }
        coordinator.start()
        return coordinator.lanListenPortForDiagnostics > 0
    }

    /// 设备串码重置后必须丢弃旧协调器：它内部持有旧的 deviceID / 密钥。
    public static func reset() {
        instance?.stop()
        instance = nil
    }

    /// 仅诊断使用：同步是否已在监听（真实 TCP 绑定成功）。
    public static func isListeningForDiagnostics() -> Bool {
        (instance?.lanListenPortForDiagnostics ?? 0) > 0
    }
}
