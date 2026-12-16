#!/bin/bash
# 语音输入回归：⌃⌥V 必须是「按一次开始听、说完再按一次直接上屏」的听写交互，
# 悬浮条真实可见、文案面向使用者、断句标点算法仍真实生效，不是占位 UI。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-voice-shot.XXXXXX")"
# 必须把真实退出码带出 EXIT trap：否则 trap 末尾的 `|| true` 会把失败覆盖成 0，
# 让「脚本报错但 test-all 依然 PASS」这种假通过溜进回归门禁。
trap 'code=$?; rm -f "$SHOT_DIR/voice.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/voice.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_VOICE_SCREENSHOT="$SHOT" \
  "$BIN" --diagnose-voice 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 听写悬浮条自检未通过（可见性 / 文案 / 算法 / 截图其一失效）" >&2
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

check '"hudActive"[[:space:]]*:[[:space:]]*true' "听写悬浮条没有真的显示在窗口里"
check '"recordingStarted"[[:space:]]*:[[:space:]]*false' "诊断不应偷偷占用麦克风"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "听写悬浮条截图是全透明白图"
check '"hudTitle"[[:space:]]*:[[:space:]]*"正在听写"' "悬浮条没有显示正在听写"
check '"hudActionTitle"[[:space:]]*:[[:space:]]*"完成"' "悬浮条缺少结束入口"
check '"hudHint"[[:space:]]*:[[:space:]]*"[^"]*⌃⌥V' "悬浮条没有说明怎么结束"
check '"plainLanguage"[[:space:]]*:[[:space:]]*true' "文案里仍有开发者术语"
check '"failureTitle"[[:space:]]*:[[:space:]]*"麦克风没有授权"' "权限失败没有面向使用者的说明"
check '"insertedTitle"[[:space:]]*:[[:space:]]*"已插入 12 个字"' "上屏结果提示不是使用者的说法"
check '"hasPunctuation"[[:space:]]*:[[:space:]]*true' "离线整段文本没有按口语节奏加标点"
check '"flushAt15"[[:space:]]*:[[:space:]]*"target_15_chars"' "15 字断句阈值未生效"
check '"flushAt20"[[:space:]]*:[[:space:]]*"max_20_chars"' "20 字上限断句未生效"

SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$SHOT" ]] || (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 听写悬浮条截图未写出真实可见内容（bytes=$SHOT_BYTES）" >&2
  exit 1
fi

ROUTE="$(printf '%s\n' "$OUTPUT" | grep -Eo '"route"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 || true)"
echo "PASS: 听写悬浮条 / ⌃⌥V 结束 / 使用者文案 / 10-15-20 字断句标点 / 截图均真实 (${SHOT_BYTES}B, ${ROUTE})"
