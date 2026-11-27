#!/bin/bash
# K-030 回归：菜单「语音输入」必须把 composer 整体切成两栏语音样式，
# 且四个动作 / 断句标点算法 / 截图证据都真实有效，不是占位 UI。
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
  echo "FAIL: composer 语音输入自检未通过（两栏 / 动作 / 算法 / 截图其一失效）" >&2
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

check '"voiceModeActive"[[:space:]]*:[[:space:]]*true' "composer 没有切进语音模式"
check '"recordingStarted"[[:space:]]*:[[:space:]]*false' "诊断不应偷偷占用麦克风"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "语音面板截图是全透明白图"
check '"copyWorked"[[:space:]]*:[[:space:]]*true' "复制动作没有真实写入剪贴板"
check '"clearWorked"[[:space:]]*:[[:space:]]*true' "清空动作没有真的清空真源"
check '"hasPunctuation"[[:space:]]*:[[:space:]]*true' "离线整段文本没有按口语节奏加标点"
check '"flushAt15"[[:space:]]*:[[:space:]]*"target_15_chars"' "15 字断句阈值未生效"
check '"flushAt20"[[:space:]]*:[[:space:]]*"max_20_chars"' "20 字上限断句未生效"
for title in "编辑" "复制" "发送" "清空" "返回键盘输入"; do
  check "\"$title\"" "缺少真实动作按钮：$title"
done

SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$SHOT" ]] || (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 语音面板截图未写出真实可见内容（bytes=$SHOT_BYTES）" >&2
  exit 1
fi

ROUTE="$(printf '%s\n' "$OUTPUT" | grep -Eo '"route"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 || true)"
echo "PASS: composer 语音输入两栏 / 四动作 / 10-15-20 字断句标点 / 截图均真实 (${SHOT_BYTES}B, ${ROUTE})"
