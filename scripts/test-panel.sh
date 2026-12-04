#!/bin/bash
# P0 回归：候选窗口必须「真正映射到屏幕」，而不只是 isVisible == true。
#
# 背景见 reports/KNOWN_ISSUES.md K-021：输入法进程是 LSUIElement/accessory，
# NSPanel.hidesOnDeactivate=true 会让 WindowServer 直接隐藏窗口，但 isVisible
# 和 CGWindowList 仍然显示一切正常。因此用 CGWindowListCreateImage 判定映射，
# 由 durn-imk --diagnose-panel 输出结构化报告。
# 同时断言候选来自 `durn.native`（Bundle/项目 dist 里的预编译 DDB），
# 防止「兜底 PinyinEngine 能出候选」掩盖自有引擎或词库没进包的问题。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

# 不要用 screencapture 探测「有无窗口服务器」：全屏截屏还需要「屏幕录制」权限，
# 未授权时会失败（could not create image from display），但按窗口号取图仍可成功。
# 实测本机 screencapture 失败、--diagnose-panel 却真实 PASS，用它做门禁会误判成 SKIP，
# 反而把 P0 回归掩盖掉。因此默认严格断言，只在无 GUI 的 CI 里显式跳过。
if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

# 显式给出项目根：dev 二进制不在 app bundle 内，靠 DURN_PROJECT_ROOT 定位 dist/durn-base.ddb；
# 打包后的 Durn.app 则走 Bundle.main Resources。两者都必须是 Durn 自有 C++17 引擎。
if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" "$BIN" --diagnose-panel 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 候选窗口自检未通过（候选为空、未走原生引擎或窗口未映射到屏幕）" >&2
  exit 1
fi
printf '%s\n' "$OUTPUT"

if ! printf '%s\n' "$OUTPUT" | grep -Eq '"engineIdentifier"[[:space:]]*:[[:space:]]*"durn.native"'; then
  echo "FAIL: 候选窗自检没有使用 Durn 自有 C++17 引擎" >&2
  exit 1
fi
if ! printf '%s\n' "$OUTPUT" | grep -Eq '"dictionaryEntries"[[:space:]]*:[[:space:]]*[1-9][0-9]*'; then
  echo "FAIL: 自检未加载到预编译 DDB 词库" >&2
  exit 1
fi
# 三列布局回归：开启「AI 优化（第三列）」后窗口必须变宽且仍真实映射。
if ! printf '%s\n' "$OUTPUT" | grep -Eq '"aiWindowMapped"[[:space:]]*:[[:space:]]*true'; then
  echo "FAIL: 开启第三列后候选窗口未映射到屏幕" >&2
  exit 1
fi
if ! printf '%s\n' "$OUTPUT" | grep -Eq '"compositionText"[[:space:]]*:[[:space:]]*"nihao"'; then
  echo "FAIL: 候选窗顶部组合串没有显示输入字符" >&2
  exit 1
fi
# K-029 守卫：诊断截图不能是「全透明白图」。
# CGWindowListCreateImage 在窗口被遮挡时会返回尺寸正确但 alpha 全 0 的 backing store，
# 曾让 dist/candidate-panel-tuozhuai.png 变成一张什么都没有的白图仍被当成证据。
# 现在取图统一走 DurnWindowCapture，空白时回退真实视图层重绘，来源写进报告。
if ! printf '%s\n' "$OUTPUT" | grep -Eq '"screenshotSource"[[:space:]]*:[[:space:]]*"(window-server|view-cache)"'; then
  echo "FAIL: 候选窗基础截图来源无效（可能是全透明白图）" >&2
  exit 1
fi
if ! printf '%s\n' "$OUTPUT" | grep -Eq '"aiScreenshotSource"[[:space:]]*:[[:space:]]*"(window-server|view-cache)"'; then
  echo "FAIL: 候选窗三列截图来源无效（可能是全透明白图）" >&2
  exit 1
fi
SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-panel-shot.XXXXXX")"
# 同 test-voice.sh：EXIT trap 必须保留脚本真实退出码，不能被清理命令的 || true 覆盖。
trap 'code=$?; rm -f "$SHOT_DIR"/*.png "$SHOT_DIR"/*.json; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/base.png"
SHOT_OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_BASE_SCREENSHOT="$SHOT" "$BIN" --diagnose-panel 2>/dev/null || true)"
SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$SHOT" ]] || (( SHOT_BYTES < 2048 )); then
  printf '%s\n' "$SHOT_OUTPUT"
  echo "FAIL: 候选窗截图未写出真实可见内容（bytes=$SHOT_BYTES）" >&2
  exit 1
fi
echo "PASS: 候选窗视觉证据来自真实窗口渲染，非全透明白图（${SHOT_BYTES}B）"
BASE_WIDTH="$(printf '%s\n' "$OUTPUT" | grep -Eo '"basePanelWidth"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
AI_WIDTH="$(printf '%s\n' "$OUTPUT" | grep -Eo '"aiPanelWidth"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
if [[ -z "$BASE_WIDTH" || -z "$AI_WIDTH" ]] || (( AI_WIDTH < BASE_WIDTH + 100 )); then
  echo "FAIL: 第三列未使面板变宽（base=${BASE_WIDTH} ai=${AI_WIDTH}）" >&2
  exit 1
fi
echo "PASS: 候选已生成，两列 / 三列窗口在屏幕上均真实可见（$BASE_WIDTH → $AI_WIDTH pt）"

# 第三列功能回归：即使旧设置/诊断仍带辅助提示词，也不能再挤掉原 AI 优化结果。
DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_LONG_PROMPTS=1 DURN_DIAG_AI_STATE=ready \
  DURN_DIAG_SCREENSHOT="$SHOT_DIR/ai-optimization-restored.png" "$BIN" --diagnose-panel \
  > "$SHOT_DIR/ai-optimization-restored.json" 2>/dev/null || true
python3 - "$SHOT_DIR/ai-optimization-restored.json" <<'PY' || {
import json, sys
report = json.load(open(sys.argv[1]))
text = report.get("aiOptimizationRenderedText") or ""
unwrapped = text.replace("\n", "")
assert "请把这段文字改写得更清楚" in unwrapped, "原 AI 优化结果没有真实渲染：%r" % text
assert report.get("aiPromptItemsRendered") == 0, "辅助提示词仍占用第三列"
assert report.get("aiWindowMapped"), "恢复后的第三列窗口未映射"
PY
  echo "FAIL: 第三列原 AI 优化结果恢复验证未通过" >&2
  exit 1
}
echo "PASS: 第三列真实渲染原 AI 优化结果，辅助提示词条目已移出候选窗"

# K-026 回归：用户反馈「设置候选为 7 完全无效」。
# 同一份词库、同一个输入串，只改每页候选数，真实会话链路必须渲染出 7 行。
# 这同时守住「诊断探针不再硬编码 limit: 5」和「pageSize 真的影响可见行数」两件事。
PAGE5="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_PAGE_SIZE=5 "$BIN" --diagnose-panel 2>/dev/null \
  | grep -Eo '"renderedCandidateCount"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
PAGE7_OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_PAGE_SIZE=7 "$BIN" --diagnose-panel 2>/dev/null || true)"
PAGE7="$(printf '%s\n' "$PAGE7_OUTPUT" \
  | grep -Eo '"renderedCandidateCount"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
if [[ "$PAGE5" != "5" || "$PAGE7" != "7" ]]; then
  printf '%s\n' "$PAGE7_OUTPUT"
  echo "FAIL: 每页候选数未生效（设 5 → $PAGE5 行，设 7 → $PAGE7 行）" >&2
  exit 1
fi
echo "PASS: 每页候选数真实生效（5 → $PAGE5 行，7 → $PAGE7 行）"
