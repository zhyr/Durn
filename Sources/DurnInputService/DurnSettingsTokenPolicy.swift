import Foundation

/// P1-1：设置变更令牌的消费口径。
///
/// 非激活的 IMK 控制器必须**保留旧令牌**，否则菜单在 Finder 等无输入上下文场景
/// 改完偏好后，通知把 token 标记为已消费却不 apply；随后 activateServer 看到
/// token 相同会跳过重载，用户看到「勾选变了但没生效」。
public enum DurnSettingsTokenPolicy {
    /// 返回 true 才允许把新 token 写入 settingsToken 并 apply 设置。
    public static func shouldConsume(token: String, current: String, isInputContextActive: Bool) -> Bool {
        token != current && isInputContextActive
    }
}
