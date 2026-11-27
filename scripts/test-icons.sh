#!/bin/bash
# K-040 回归：用户指定的浅 / 深两套图标必须真进包、真不同、深色那套真是白色前景，
# 菜单模板合规 18×18pt，关于页真按主题换图，并产出真窗口截图。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-icons-shot.XXXXXX")"
trap 'code=$?; rm -f "$SHOT_DIR/about.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/about.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_ICONS_SCREENSHOT="$SHOT" \
  perl -e 'alarm 120; exec @ARGV' "$BIN" --diagnose-icons 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 图标浅 / 深两态自检未通过" >&2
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

check '"healthy"[[:space:]]*:[[:space:]]*true' "图标浅 / 深两态整体自检未通过"
check '"lightSourceSize"[[:space:]]*:[[:space:]]*"1536x1536"' "浅色源图 docs/黑色图标.png 缺失或尺寸不对"
check '"darkSourceSize"[[:space:]]*:[[:space:]]*"1536x1536"' "深色源图 docs/白色图标.png 缺失或尺寸不对"
check '"menuIconPointSize"[[:space:]]*:[[:space:]]*"18x18pt"' "菜单栏模板不是 18×18pt"
check '"menuIconsDiffer"[[:space:]]*:[[:space:]]*true' "浅 / 深两套菜单模板是同一份文件改了名字"
check '"brandImagesDiffer"[[:space:]]*:[[:space:]]*true' "浅 / 深两张品牌图像素完全相同"
check '"darkBrandIsLighter"[[:space:]]*:[[:space:]]*true' "深色模式那套不是白色前景"
check '"icnsBytes"[[:space:]]*:[[:space:]]*[1-9]' "Durn.icns 没有真实字节"
check '"aboutBrandVisible"[[:space:]]*:[[:space:]]*true' "关于页没有显示品牌图标"
check '"aboutBrandFollowsTheme"[[:space:]]*:[[:space:]]*true' "关于页显示的不是当前主题对应的图标"
check '"aboutBrandSwitchesWithTheme"[[:space:]]*:[[:space:]]*true' "切换主题后品牌图没有真的换图"
check '"aboutMentionsBothSources"[[:space:]]*:[[:space:]]*true' "关于页没有说明两张设计稿与明暗对应关系"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "关于页窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "关于页窗口截图是空白图"
check '"screenshotBytes"[[:space:]]*:[[:space:]]*[1-9]' "关于页窗口截图没有真实字节"

# 平均亮度与路径用真实 JSON 解析，避开 \/ 转义与 grep 数字误判。
if ! printf '%s\n' "$OUTPUT" | python3 -c '
import json, sys
r = json.load(sys.stdin)
assert r["brandLightMeanLuma"] < 60, r["brandLightMeanLuma"]
assert r["brandDarkMeanLuma"] > 180, r["brandDarkMeanLuma"]
assert r["lightSourcePath"].endswith("docs/黑色图标.png"), r["lightSourcePath"]
assert r["darkSourcePath"].endswith("docs/白色图标.png"), r["darkSourcePath"]
assert r["lightSourceBytes"] > 0 and r["darkSourceBytes"] > 0
'; then
  echo "FAIL: 浅 / 深图标明暗关系或源图对应关系不对" >&2
  exit 1
fi

if [[ ! -s "$SHOT" ]] || (( $(stat -f%z "$SHOT" 2>/dev/null || echo 0) < 2048 )); then
  echo "FAIL: 关于页窗口截图未写出真实可见内容" >&2
  exit 1
fi

echo "PASS: 黑色图标(浅)/白色图标(深) 两套资源真进包、真不同、关于页真随主题换图（截图 $(stat -f%z "$SHOT")B）；菜单栏模板由 macOS 按明暗自动着色"
