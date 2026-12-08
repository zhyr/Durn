#!/bin/bash
# K-033 回归：提示词 / 常用语必须有真管理窗口、真 CRUD、真标题与编码召回、
# 右侧全文、正文上屏；两页截图不能是白图；内置清单必须与 durn-base.tsv 一致；
# 菜单入口唯一且 action 真实。验证脚本自身也不能「报错但 PASS」。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

# 内置清单唯一真源：生成文件必须能从 assets/durn-base.tsv 原样重现。
python3 "$ROOT_DIR/scripts/gen-snippet-builtins.py" --check >&2

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-snippet-shot.XXXXXX")"
# EXIT trap 必须把真实退出码带出去：`|| true` 只用于清理，绝不能覆盖 exit code。
trap 'code=$?; rm -f "$SHOT_DIR/list.png" "$SHOT_DIR/editor.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
LIST_SHOT="$SHOT_DIR/list.png"
EDITOR_SHOT="$SHOT_DIR/editor.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_SNIPPET_LIST_SCREENSHOT="$LIST_SHOT" \
  DURN_DIAG_SNIPPET_EDITOR_SCREENSHOT="$EDITOR_SHOT" \
  "$BIN" --diagnose-snippets 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 提示词 / 常用语自检未通过（窗口 / CRUD / 召回 / 全文 / 上屏 / 菜单 / 截图其一失效）" >&2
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

check '"healthy"[[:space:]]*:[[:space:]]*true' "提示词 / 常用语整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"listScreenshotUsable"[[:space:]]*:[[:space:]]*true' "列表页截图是全透明白图"
check '"editorScreenshotUsable"[[:space:]]*:[[:space:]]*true' "新增 / 编辑表单页截图是全透明白图"
# JSONEncoder 把 / 写成 \/，BSD grep -E 的 \/ 匹配的是裸斜杠，这里只锁前缀。
check '"builtinSource"[[:space:]]*:[[:space:]]*"assets' "内置清单不是由 TSV 派生"
check '"builtinCount"[[:space:]]*:[[:space:]]*14' "内置条目数不是 14"
check '"statsText"[[:space:]]*:[[:space:]]*"内置 14 条' "统计文案不是由真库数据算出"
check '"editorPage"[[:space:]]*:[[:space:]]*"editor"' "没有渲染新增 / 编辑表单页"
check '"editorCode"[[:space:]]*:[[:space:]]*"review_fix"' "表单没有读入真实编码"
check '"afterAddCount"[[:space:]]*:[[:space:]]*15' "新增没有真写入 SQLite"
check '"editKeepsSameID"[[:space:]]*:[[:space:]]*true' "编辑产生了重复记录或换了 ID"
check '"duplicateCode"[[:space:]]*:[[:space:]]*"[a-z]+"' "内置项「复制为自定义」没有产生新记录"
check '"restoredCount"[[:space:]]*:[[:space:]]*1' "恢复内置没有补回被删的条目"
check '"recallByCode"[[:space:]]*:[[:space:]]*true' "输入编码召不回提示词"
check '"recallByTitle"[[:space:]]*:[[:space:]]*true' "输入标题召不回提示词"
check '"recallPhraseByCode"[[:space:]]*:[[:space:]]*true' "输入编码召不回常用语"
check '"recalledPrimary"[[:space:]]*:[[:space:]]*"审查并修复"' "候选栏仍显示名称（这是对的，上屏才用正文）"
check '"detailMatchesCommitText"[[:space:]]*:[[:space:]]*true' "右侧全文与上屏正文不是同一真源"
check '"nativeDetailFullText"[[:space:]]*:[[:space:]]*"请审查以下代码并给出改进建议"' "输入内置缩写码时右侧没有显示指令全文"
check '"menuHasSingleEntry"[[:space:]]*:[[:space:]]*true' "菜单提示词 / 常用语入口重复或缺失"
check '"menuActionIsReal"[[:space:]]*:[[:space:]]*true' "菜单入口没有指向真实窗口动作"
check '"searchHits"[[:space:]]*:[[:space:]]*1' "搜索不是本机真过滤"
for title in "新增…" "恢复内置" "编辑" "删除" "取消" "保存" "刷新" "上屏选中" "关闭"; do
  check "\"$title\"" "缺少真实动作按钮：$title"
done

LIST_BYTES="$(stat -f%z "$LIST_SHOT" 2>/dev/null || echo 0)"
EDITOR_BYTES="$(stat -f%z "$EDITOR_SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$LIST_SHOT" ]] || (( LIST_BYTES < 2048 )); then
  echo "FAIL: 列表页截图未写出真实可见内容（bytes=$LIST_BYTES）" >&2
  exit 1
fi
if [[ ! -s "$EDITOR_SHOT" ]] || (( EDITOR_BYTES < 2048 )); then
  echo "FAIL: 表单页截图未写出真实可见内容（bytes=$EDITOR_BYTES）" >&2
  exit 1
fi

SOURCE="$(printf '%s\n' "$OUTPUT" | grep -Eo '"listScreenshotSource"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 || true)"
echo "PASS: 提示词 / 常用语内置清单 / 新增编辑删除恢复 / 标题编码召回 / 右侧全文 / 正文上屏 / 菜单去重 / 两页截图均真实 (列表页 ${LIST_BYTES}B, 表单页 ${EDITOR_BYTES}B, ${SOURCE})"
