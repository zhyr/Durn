#!/bin/bash
# 版本真源同步：scripts/VERSION + scripts/release/.env → Info.plist 模板 + Swift 常量。
# 每次 bump 版本或改 .env 里的 URL 后运行；release.sh 也会自动调用。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/release/common.sh"
durn_init

# 1) 模板里的市场版本与真源保持一致（build number 只在 app 副本里动态注入）。
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $DURN_VERSION" "$DURN_PLIST_TEMPLATE" >/dev/null
plutil -lint "$DURN_PLIST_TEMPLATE" >/dev/null

# 1b) CLI / 诊断二进制内嵌的身份 plist 也必须同步；否则 `durn-imk --diagnose-*`
#     的事件日志会把版本写成上一次构建的旧值，无法判断日志来自哪个版本。
DURN_EMBEDDED_PLIST="$DURN_ROOT_DIR/packaging/embedded-Info.plist"
if [[ -f "$DURN_EMBEDDED_PLIST" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $DURN_VERSION" "$DURN_EMBEDDED_PLIST" >/dev/null
  plutil -lint "$DURN_EMBEDDED_PLIST" >/dev/null
fi

# 2) 生成编译期常量。URL 用 Python 转义，避免 .env 里的特殊字符破坏 Swift 字面量。
DURN_GENERATED_SWIFT_PATH="$DURN_GENERATED_SWIFT" python3 - "$DURN_VERSION" "$DURN_CHANNEL" \
  "$DURN_COMMUNITY_URL" "$DURN_SUPPORT_URL" "$DURN_FEEDBACK_URL" \
  "$DURN_UPDATE_FEED_URL" "$DURN_RELEASE_NOTES_URL" <<'PY'
import json, os, sys
version, channel, community, support, feedback, feed, notes = sys.argv[1:8]

def lit(value):
    # JSON 字符串字面量对 Swift 同样合法（Unicode 转义除外，这里都是 ASCII URL）
    return json.dumps(value, ensure_ascii=False)

lines = [
    "// GENERATED FILE — DO NOT EDIT.",
    "// 由 scripts/sync-version.sh 从 scripts/VERSION + scripts/release/.env 生成。",
    "// 改版本号：./scripts/bump-version.sh X.Y.Z；改发布 URL：编辑 .env 后重跑本脚本。",
    "",
    "import Foundation",
    "",
    "/// 发布期常量。build number 与 git commit 是每次构建的瞬时值，",
    "/// 由 build-app.sh 注入 app 的 Info.plist，运行时经 DurnBuildInfo 读取。",
    "public enum DurnReleaseConfig {",
    f"    public static let version: String = {lit(version)}",
    f"    public static let channel: String = {lit(channel)}",
    f"    public static let communityURL: String = {lit(community)}",
    f"    public static let supportURL: String = {lit(support)}",
    f"    public static let feedbackURL: String = {lit(feedback)}",
    f"    public static let updateFeedURL: String = {lit(feed)}",
    f"    public static let releaseNotesURL: String = {lit(notes)}",
    "}",
    "",
]
with open(os.environ["DURN_GENERATED_SWIFT_PATH"], "w", encoding="utf-8") as f:
    f.write("\n".join(lines))
PY

durn_log "版本真源同步完成: version=$DURN_VERSION channel=$DURN_CHANNEL"
durn_log "  Info.plist 模板 : $DURN_PLIST_TEMPLATE"
durn_log "  Swift 常量      : $DURN_GENERATED_SWIFT"
if [[ "$DURN_ENV_LOADED" != "1" ]]; then
  durn_warn "未找到 scripts/release/.env；使用内置默认 URL。复制 env.example 并填写即可覆盖。"
fi
