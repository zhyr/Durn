#!/bin/bash
# K-039 回归：四个快捷键逐字对齐需求文本、旧绑定作废、Carbon 注册不吞宿主保存、
# 截图/录屏文件真落本地、保存目录可配置、另存为真复制、输出账本不伪造。
# 验证脚本自身不能「报错但 PASS」：EXIT trap 只做清理，绝不覆盖退出码。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-hotkeys-shot.XXXXXX")"
trap 'code=$?; rm -f "$SHOT_DIR/hotkeys.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/hotkeys.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_HOTKEYS_SCREENSHOT="$SHOT" \
  "$BIN" --diagnose-hotkeys 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 快捷键 / 本地保存自检未通过（绑定 / 路由 / Carbon / 落盘 / 文案其一失效）" >&2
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

# 含 + 的需求文本必须按字面量匹配：grep -E 会把 + 当成量词。
check_literal() {
  local literal="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Fq "$literal"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "快捷键与本地保存整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "窗口截图是全透明白图"

for key in "Ctrl+A" "Command+S" "Ctrl+1" "Ctrl+Command+S"; do
  check_literal "$key" "需求文本 / 界面 / 绑定里缺少快捷键 $key"
done
check_literal '"copyTranslate:copyTranslate"' "Ctrl+A 没有路由到复制翻译"
check_literal '"screenshotTranslate:screenshotTranslate"' "Command+S 没有路由到截图翻译"
check_literal '"screenshot:screenshot"' "Ctrl+1 没有路由到截图"
check_literal '"screenRecording:screenRecording"' "Ctrl+Command+S 没有路由到录屏"

check '"oldBindingsRetired"[[:space:]]*:[[:space:]]*true' "K-035 旧映射 Ctrl+S / Ctrl+1 仍残留"
check '"strict"[[:space:]]*:[[:space:]]*true' "多余修饰键被误当成热键"
check '"capsLockIgnored"[[:space:]]*:[[:space:]]*true' "Caps Lock 亮灯时热键失效（K-037 回归）"
check '"switchesEffective"[[:space:]]*:[[:space:]]*true' "关闭开关后热键仍生效"
check '"settingsCount"[[:space:]]*:[[:space:]]*8' "四个动作的八个配置开关没有全部落地"

check '"carbonHandlerInstalled"[[:space:]]*:[[:space:]]*true' "Carbon 全局热键处理器没有安装"
check '"carbonConflictsNotGlobal"[[:space:]]*:[[:space:]]*true' "默认全局接管了 Ctrl+A / Command+S"
check '"carbonCallbackVerified"[[:space:]]*:[[:space:]]*false' "诊断不得谎称 Carbon 回调已验证"
# 注册项按用户实际绑定的键位输出：默认是 Ctrl+1 / Ctrl+Command+S，
# 用户改键后仍应看到截图与录屏各注册成功，不能把默认键位写死。
check '"[^"]*:screenshot"' "截图热键没有全局注册"
check '"[^"]*:screenRecording"' "录屏热键没有全局注册"

check '"saveSettingsPersisted"[[:space:]]*:[[:space:]]*true' "保存目录配置没有真写盘 / 读回"
check '"saveDirectoryCreated"[[:space:]]*:[[:space:]]*true' "用户选择的保存目录没有真创建"
check '"screenshotSavedBytes"[[:space:]]*:[[:space:]]*[1-9]' "截图没有真实落盘 PNG"
check '"screenshotOutputRecordOK"[[:space:]]*:[[:space:]]*true' "截图输出账本没有记真实字节"
check '"screenshotExportMatches"[[:space:]]*:[[:space:]]*true' "截图另存为不是真复制"
check '"screenshotExportBytes"[[:space:]]*:[[:space:]]*[1-9]' "另存的截图为 0 字节"

check '"recordingBytesAreFixture"[[:space:]]*:[[:space:]]*true' "录屏文件链路夹具没有如实标注"
check '"recordingSourceBytes"[[:space:]]*:[[:space:]]*[1-9]' "录屏源文件没有真实字节"
check '"recordingExportBytes"[[:space:]]*:[[:space:]]*[1-9]' "录屏另存为没有真实字节"
check '"recordingOutputRecordOK"[[:space:]]*:[[:space:]]*true' "录屏另存为没有写入输出账本"

check '"menuCarriesKeys"[[:space:]]*:[[:space:]]*true' "菜单功能项没有与 14 个 Ctrl+Option 直达快捷键真源逐项对齐（标题 / 键位 / 修饰键 / action）"
check '"windowCarriesKeys"[[:space:]]*:[[:space:]]*true' "窗口文案没有同步四个快捷键"

for title in "启用 Ctrl+A 复制翻译" "启用 Command+S 截图翻译" \
             "启用 Ctrl+1 截图并存到本地" "启用 Ctrl+Command+S 录屏并存到本地" \
             "全局注册 Ctrl+1 和 Ctrl+Command+S" "全局注册 Ctrl+A 和 Command+S" \
             "Ctrl+A 系统翻译失败时允许 LLM API 兜底" \
             "没读到文本时放行 Ctrl+A，保护行首"; do
  check_literal "$title" "缺少真实设置项：$title"
done

# 截图证据本身必须是真 PNG，不能只有「报告说成功」。
if [[ ! -s "$SHOT" ]]; then
  echo "FAIL: 没有生成窗口截图证据" >&2
  exit 1
fi
SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
if (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 窗口截图只有 ${SHOT_BYTES}B，疑似全透明白图" >&2
  exit 1
fi

echo "PASS: 四动作快捷键 / 旧键作废 / 保存目录与另存为真 IO / 输出账本 / 菜单与窗口文案（窗口截图 ${SHOT_BYTES}B；Carbon 回调与系统录屏需实机验收）"
