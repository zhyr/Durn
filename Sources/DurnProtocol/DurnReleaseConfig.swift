// GENERATED FILE — DO NOT EDIT.
// 由 scripts/sync-version.sh 从 scripts/VERSION + scripts/release/.env 生成。
// 改版本号：./scripts/bump-version.sh X.Y.Z；改发布 URL：编辑 .env 后重跑本脚本。

import Foundation

/// 发布期常量。build number 与 git commit 是每次构建的瞬时值，
/// 由 build-app.sh 注入 app 的 Info.plist，运行时经 DurnBuildInfo 读取。
public enum DurnReleaseConfig {
    public static let version: String = "0.1.47"
    public static let channel: String = "stable"
    public static let communityURL: String = "https://haxitag.com/community/durn"
    public static let supportURL: String = "https://haxitag.com/community/durn"
    public static let feedbackURL: String = "https://haxitag.com/community/durn"
    public static let updateFeedURL: String = ""
    public static let releaseNotesURL: String = "https://haxitag.com/community/durn"
}
