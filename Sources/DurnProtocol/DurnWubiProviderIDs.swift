import Foundation

/// 五笔单键简码插件的 Provider 唯一真源。
///
/// 与 `DurnTextAssistProviderIDs` 同一约定：该 ID 默认登记进
/// `DurnSettings.enabledProviders`，但**不**加入 `DurnFeatureID.providers`，
/// 避免数据源页出现第二个开关；用户只在「偏好设置 → 插件 → 五笔单键简码」控制。
/// 插件关闭时由 `DurnPluginRegistry.enabledProviderIDs(from:)` subtract。
public enum DurnWubiProviderIDs {
    /// 一级简码召回：单键 → 常用字。
    public static let singleKey = "wubi.singleKey"
    public static let pluginID = "wubiSingleKey"
}
