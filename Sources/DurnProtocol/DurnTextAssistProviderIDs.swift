import Foundation

/// K-038「编程优化」三个 Provider 的唯一真源。
///
/// 这三个 ID 会作为默认项登记进 `DurnSettings.enabledProviders`，
/// 但故意**不**加入 `DurnFeatureID.providers`：数据源页不重复暴露开关，
/// 用户只在「偏好设置 → 插件 → 编程优化」一处启用/关闭（K-026 去重约定）。
/// 插件禁用时由 `DurnPluginRegistry.enabledProviderIDs(from:)` 统一 subtract。
public enum DurnTextAssistProviderIDs {
    public static let command = "command.completion"
    public static let url = "url.completion"
    public static let email = "email.completion"
    public static let all: [String] = [command, url, email]
    public static let pluginID = "programmingAssist"
}
