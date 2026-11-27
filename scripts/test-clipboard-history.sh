#!/bin/bash
# K-032 回归：剪贴板历史必须是 Perch 的真实列表 / 保存 / 搜索机制，
# 两页截图不能是白图，动作必须走真实通道，菜单入口不能重复，
# 且验证脚本自身不能「报错但 PASS」。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-clipboard-shot.XXXXXX")"
# EXIT trap 必须把真实退出码带出去：`|| true` 只用于清理，绝不能覆盖 exit code。
trap 'code=$?; rm -f "$SHOT_DIR/list.png" "$SHOT_DIR/search.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/list.png"
SEARCH_SHOT="$SHOT_DIR/search.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_CLIPBOARD_SCREENSHOT="$SHOT" \
  DURN_DIAG_CLIPBOARD_SEARCH_SCREENSHOT="$SEARCH_SHOT" \
  "$BIN" --diagnose-clipboard-history 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 剪贴板历史自检未通过（窗口 / 列表 / 分页 / 搜索 / 动作 / 菜单 / 截图其一失效）" >&2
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

check '"healthy"[[:space:]]*:[[:space:]]*true' "剪贴板历史整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "历史列表截图是全透明白图"
check '"searchScreenshotUsable"[[:space:]]*:[[:space:]]*true' "搜索结果页截图是全透明白图"
check '"page"[[:space:]]*:[[:space:]]*"history"' "没有先渲染历史列表页"
check '"searchPage"[[:space:]]*:[[:space:]]*"search"' "没有渲染搜索结果页"
check '"statsText"[[:space:]]*:[[:space:]]*"共 20 条 · 显示最近 17 条"' "Perch 统计文案不是由真库数据算出"
check '"totalCount"[[:space:]]*:[[:space:]]*20' "库中原始行数不对"
check '"listedCount"[[:space:]]*:[[:space:]]*17' "去重后展示条数不对"
check '"dayJumpCount"[[:space:]]*:[[:space:]]*2' "按天分桶不对"
check '"firstPageRows"[[:space:]]*:[[:space:]]*10' "第一屏不是每屏 10 条"
check '"secondPageRows"[[:space:]]*:[[:space:]]*4' "第二屏分页不对"
check '"lastPageRows"[[:space:]]*:[[:space:]]*3' "跨天最后一屏不对"
# JSONEncoder 会把 / 写成 \/；grep -E 的 \/ 在 BSD grep 里匹配的是裸斜杠，
# 会误判失败。这里只锁前半段，完整文案由单测的精确字符串断言负责。
check '"firstPageMeta"[[:space:]]*:[[:space:]]*"共 14 条 · 第 1' "「第 X/Y 屏」文案不对"
check '"secondPageMeta"[[:space:]]*:[[:space:]]*"共 14 条 · 第 2' "第二屏页码文案不对"
check '"wildcardEscaped"[[:space:]]*:[[:space:]]*true' "LIKE 的 % 通配符没有转义"
check '"underscoreEscaped"[[:space:]]*:[[:space:]]*true' "LIKE 的 _ 通配符没有转义"
check '"caseInsensitive"[[:space:]]*:[[:space:]]*true' "搜索不是大小写不敏感"
check '"emptyKeywordIsEmpty"[[:space:]]*:[[:space:]]*true' "空关键词没有返回空"
check '"copyWorked"[[:space:]]*:[[:space:]]*true' "复制动作没有真实写入粘贴板"
check '"selfCopyMarkerPresent"[[:space:]]*:[[:space:]]*true' "自我复制标记缺失，会无限增殖历史"
check '"selfCopyDoesNotAddRow"[[:space:]]*:[[:space:]]*true' "自我复制新增了历史行"
check '"commitNotificationWorked"[[:space:]]*:[[:space:]]*true' "上屏动作没有走真实 IMK 通知"
check '"sendResultHonest"[[:space:]]*:[[:space:]]*true' "无配对设备时假装发送成功"
check '"sendResult"[[:space:]]*:[[:space:]]*"没有在线的已配对设备"' "发送结果不是真实同步状态"
check '"clearRemoved"[[:space:]]*:[[:space:]]*20' "清空没有删掉全部真实记录"
check '"afterClearTotal"[[:space:]]*:[[:space:]]*0' "清空后库中仍有残留"
check '"menuHasSingleEntry"[[:space:]]*:[[:space:]]*true' "菜单剪贴板历史入口重复或缺失"
check '"clearRequiresConfirmation"[[:space:]]*:[[:space:]]*true' "清空缺少二次确认"
check '"captureToggleWorks"[[:space:]]*:[[:space:]]*true' "采集开关没有真的启停 0.5s 轮询"
for title in "清空" "返回" "搜索" "刷新" "较新" "较旧" "复制" "上屏" "发送"; do
  check "\"$title\"" "缺少真实动作按钮：$title"
done

SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
SEARCH_BYTES="$(stat -f%z "$SEARCH_SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$SHOT" ]] || (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 历史列表截图未写出真实可见内容（bytes=$SHOT_BYTES）" >&2
  exit 1
fi
if [[ ! -s "$SEARCH_SHOT" ]] || (( SEARCH_BYTES < 2048 )); then
  echo "FAIL: 搜索结果页截图未写出真实可见内容（bytes=$SEARCH_BYTES）" >&2
  exit 1
fi

SOURCE="$(printf '%s\n' "$OUTPUT" | grep -Eo '"screenshotSource"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 || true)"
echo "PASS: 剪贴板历史列表 / 搜索 / 按天分页 / 去重 / 通配符转义 / 四动作 / 菜单去重 / 两页截图均真实 (列表页 ${SHOT_BYTES}B, 搜索页 ${SEARCH_BYTES}B, ${SOURCE})"
