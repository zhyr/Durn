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
BASE_WIDTH="$(printf '%s\n' "$OUTPUT" | grep -Eo '"basePanelWidth"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
AI_WIDTH="$(printf '%s\n' "$OUTPUT" | grep -Eo '"aiPanelWidth"[[:space:]]*:[[:space:]]*[0-9]+' | grep -Eo '[0-9]+$' || true)"
if [[ -z "$BASE_WIDTH" || -z "$AI_WIDTH" ]] || (( AI_WIDTH < BASE_WIDTH + 100 )); then
  echo "FAIL: 第三列未使面板变宽（base=$BASE_WIDTH ai=$AI_WIDTH）" >&2
  exit 1
fi
echo "PASS: 候选已生成，两列 / 三列窗口在屏幕上均真实可见（$BASE_WIDTH → $AI_WIDTH pt）"
