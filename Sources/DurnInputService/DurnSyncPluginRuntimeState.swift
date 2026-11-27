import Foundation
import DurnPlugins
import DurnSync

/// 把「本地跨设备同步 / 剪贴板同步 / 隔空传送」三个插件开关接到真实运行状态。
///
/// K-026 之后仍留着一个假实现：这三个开关只写 `DurnSettings.roadmapFeatures`，
/// 而真实行为由 `SyncState.enabled` 决定，点开关等于什么都没做。
/// 这里让三者共用同一个真源：打开 = 启用本机发现（Bonjour + TCP / Multipeer），
/// 关闭 = 立即停止广播与端口，绝不写一个只有 UI 在读的标志位。
public final class DurnSyncPluginRuntimeState: DurnPluginRuntimeState {
    public static let managedIDs: Set<String> = ["sync", "clipboard", "airTransfer"]

    /// 状态变化通知：已打开的窗口据此重启发现 / 刷新界面。
    public static let didChangeNotification = Notification.Name("com.durn.sync.pluginStateDidChange")

    private let store: SyncStore

    public init(store: SyncStore = SyncStore()) {
        self.store = store
    }

    public func runtimeIsEnabled(_ id: String) -> Bool? {
        guard Self.managedIDs.contains(id) else { return nil }
        return store.state().enabled
    }

    public func runtimeSetEnabled(_ id: String, _ enabled: Bool) -> Bool {
        guard Self.managedIDs.contains(id) else { return false }
        store.updateState { state in
            state.enabled = enabled
            if enabled {
                state.lanEnabled = true
                state.bluetoothEnabled = true
                // 剪贴板 / 隔空传送走 transferRequest，不依赖 syncNow 的导出范围，
                // 但把 .clipboard 加进 scopes 能让「同步数据」也带上剪贴板条目。
                if id == "clipboard" || id == "airTransfer" { state.scopes.insert(.clipboard) }
            }
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        return true
    }
}
