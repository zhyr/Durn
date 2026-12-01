#!/bin/bash
# K-040 回归：偏好设置「改了不生效」的完整链路必须真实可验证。
# 隔离目录写盘回读 / 真实菜单 action / 会话消费 / 界面真实路径文案 / 真窗口截图。
# 已安装二进制落后于仓库产物时如实 WARN，不把它算成代码失败，也不把它算成通过。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-settings-shot.XXXXXX")"
trap 'code=$?; rm -f "$SHOT_DIR/settings.png" "$SHOT_DIR/plugins.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/settings.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_SETTINGS_SCREENSHOT="$SHOT" \
  perl -e 'alarm 120; exec @ARGV' "$BIN" --diagnose-settings 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 偏好设置保存链路自检未通过" >&2
  exit 1
fi
printf '%s\n' "$OUTPUT"

check() {
  local pattern="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Eq "$pattern"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "偏好设置保存链路整体自检未通过"
check '"isolatedWriteOK"[[:space:]]*:[[:space:]]*true' "隔离目录写入的三个偏好没有真读回"
check '"isolatedReadBackPageSize"[[:space:]]*:[[:space:]]*7' "每页候选数没有真写盘"
check '"isolatedReadBackScript"[[:space:]]*:[[:space:]]*"traditional"' "繁体输出模式没有真写盘"
check '"menuPageSizeOK"[[:space:]]*:[[:space:]]*true' "点菜单「每页候选数 → 7 个」没有写进设置"
check '"menuScriptOK"[[:space:]]*:[[:space:]]*true' "点菜单「中 / 英文切换 → 繁体中文」没有写进设置"
check '"menuStoreRestored"[[:space:]]*:[[:space:]]*true' "诊断注入隔离存储后没有把生产存储域放回去"
check '"imkMenuActionBound"[[:space:]]*:[[:space:]]*true' "「偏好设置…」菜单项的 target/action 没有绑定到动作真源"
check '"imkMenuCommandRouted"[[:space:]]*:[[:space:]]*true' "IMK 菜单命令没有把带 payload 的 NSMenuItem 送到动作"
check '"imkMenuOpenSettingsSent"[[:space:]]*:[[:space:]]*true' "IMK 菜单命令没有送达「偏好设置…」动作"
check '"imkMenuOpensWindow"[[:space:]]*:[[:space:]]*true' "IMK 菜单命令执行后偏好设置窗口没有真正上屏"
check '"imkMenuEventLogged"[[:space:]]*:[[:space:]]*true' "IMK 菜单命令没有在事件日志里留下真实记录"
check '"sessionConsumesSettings"[[:space:]]*:[[:space:]]*true' "输入会话没有真的消费 pageSize / outputScript"
check '"sessionPageSize"[[:space:]]*:[[:space:]]*7' "会话里的每页候选数不是 7"
check '"statusCarriesRealPath"[[:space:]]*:[[:space:]]*true' "状态栏没有显示真实 settings.json 路径"
check '"statusCarriesStalePlistPath"[[:space:]]*:[[:space:]]*false' "状态栏仍在误导用户去看空的 .plist"
check '"aboutCarriesRealPath"[[:space:]]*:[[:space:]]*true' "关于页仍在把偏好路径写成 .plist"
check '"pageSizePopupOptions"[[:space:]]*:[[:space:]]*10' "每页候选数 popup 的 1~10 选项不完整"
check '"scriptPopupHasTraditional"[[:space:]]*:[[:space:]]*true' "输出模式 popup 缺少繁体中文"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "偏好设置窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "偏好设置窗口截图是空白图"
check '"screenshotBytes"[[:space:]]*:[[:space:]]*[1-9]' "偏好设置窗口截图没有真实字节"
check '"applyButtonTitle"[[:space:]]*:[[:space:]]*"应用设置"' "底部没有「应用设置」入口"
check '"applyButtonWired"[[:space:]]*:[[:space:]]*true' "「应用设置」没有绑定真实写盘动作"
check '"textFieldsCommitOnEndEditing"[[:space:]]*:[[:space:]]*true' "文本框在结束编辑时不会提交最新值"
check '"pluginAuthorizationButtons"[[:space:]]*:[[:space:]]*[1-9]' "插件页没有「点击激活授权」按钮"
check '"aiConfigEntryPresent"[[:space:]]*:[[:space:]]*true' "偏好设置没有 AI API 配置入口"

# 插件页单独取证：重排后的行栅格与授权按钮必须在真实窗口里上屏。
PLUGIN_SHOT="$SHOT_DIR/plugins.png"
if ! PLUGIN_OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_SETTINGS_TAB=plugins \
  DURN_DIAG_SETTINGS_SCREENSHOT="$PLUGIN_SHOT" \
  perl -e 'alarm 120; exec @ARGV' "$BIN" --diagnose-settings 2>/dev/null)"; then
  printf '%s\n' "$PLUGIN_OUTPUT"
  echo "FAIL: 插件页自检未通过" >&2
  exit 1
fi
printf '%s\n' "$PLUGIN_OUTPUT" | grep -Eq '"pluginAuthorizationButtons"[[:space:]]*:[[:space:]]*[1-9]' \
  || { echo "FAIL: 插件页没有渲染出授权按钮" >&2; exit 1; }
# 用户要求：不点授权按钮也要能直接看到是否已授权。
for badge in "本地网络：按需授权" "麦克风：" "屏幕录制："; do
  printf '%s\n' "$PLUGIN_OUTPUT" | grep -Fq "$badge" \
    || { echo "FAIL: 插件行缺少常显授权状态「${badge}」" >&2; exit 1; }
done
printf '%s\n' "$PLUGIN_OUTPUT" | grep -Eq '"windowMapped"[[:space:]]*:[[:space:]]*true' \
  || { echo "FAIL: 插件页窗口没有真正映射到屏幕" >&2; exit 1; }
if [[ ! -s "$PLUGIN_SHOT" ]] || (( $(stat -f%z "$PLUGIN_SHOT" 2>/dev/null || echo 0) < 2048 )); then
  echo "FAIL: 插件页截图未写出真实可见内容" >&2
  exit 1
fi

# K-042：实机点击走的是 IMKInputController.doCommand(by:command:)，
# 不是 NSMenuItem.target/action。少了这个 override，菜单点击会静默失效。
if ! grep -q 'override func doCommand(by' \
    "$ROOT_DIR/Sources/DurnInputService/DurnInputController.swift"; then
  echo "FAIL: IMKInputController 没有 override doCommand，菜单点击不会送达动作" >&2
  exit 1
fi

# JSON 里的 / 会被转义成 \/，路径断言用真实 JSON 解析而不是 grep 字面量。
if ! printf '%s\n' "$OUTPUT" | python3 -c '
import json, sys
r = json.load(sys.stdin)
p = r["settingsFileDisplayPath"]
assert p.endswith("Application Support/Durn/settings.json"), p
assert ".plist" not in p, p
'; then
  echo "FAIL: 界面展示的偏好路径不是真实 settings.json" >&2
  exit 1
fi

if [[ ! -s "$SHOT" ]] || (( $(stat -f%z "$SHOT" 2>/dev/null || echo 0) < 2048 )); then
  echo "FAIL: 偏好设置窗口截图未写出真实可见内容" >&2
  exit 1
fi

if printf '%s\n' "$OUTPUT" | grep -Eq '"installedIsOlderThanDist"[[:space:]]*:[[:space:]]*true'; then
  echo "WARN: /Library/Input Methods/Durn.app 的二进制比仓库 dist/Durn.app 旧；当前系统里运行的仍是旧版，改好代码不会自动生效。需重新打包安装并注销重登。"
fi

echo "PASS: 偏好设置写入→回读→菜单 action→会话消费全链路真实有效；界面路径与窗口截图均可查（截图 $(stat -f%z "$SHOT")B）"
