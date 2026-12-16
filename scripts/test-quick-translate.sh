#!/bin/bash
# K-035 / K-039 回归：Ctrl+A / Command+S 的事件路由、不破坏行首、设置真写盘、
# 系统默认翻译与 LLM 兜底的诚实性、窗口动作、菜单唯一入口都必须真实。
# 验证脚本自身不能「报错但 PASS」：EXIT trap 只做清理，绝不覆盖退出码。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-quick-translate-shot.XXXXXX")"
trap 'code=$?; rm -f "$SHOT_DIR/quick-translate.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/quick-translate.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_QUICK_TRANSLATE_SCREENSHOT="$SHOT" \
  "$BIN" --diagnose-quick-translate 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 快速翻译自检未通过（路由 / 翻译链路 / 窗口 / 菜单 / 编辑动作其一失效）" >&2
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

# 含 Ctrl+A / Command+S 的标题必须按字面量匹配：grep -E 会把 + 当成量词。
# 只匹配标题子串本身，不要求紧跟引号：JSON 里的 "选中 / 复制" 会把 / 转义成 \/。
check_literal() {
  local literal="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Fq "$literal"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "快速翻译整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "窗口截图是全透明白图"
check '"hotKeyCopyTranslate"[[:space:]]*:[[:space:]]*"copyTranslate"' "Ctrl+A 没有路由到复制翻译"
check '"hotKeyScreenshotTranslate"[[:space:]]*:[[:space:]]*"screenshotTranslate"' "Command+S 没有路由到截屏翻译"
check '"hotKeyScreenshot"[[:space:]]*:[[:space:]]*"screenshot"' "Ctrl+1 没有路由到截图动作"
check '"hotKeyScreenRecording"[[:space:]]*:[[:space:]]*"screenRecording"' "Ctrl+Command+S 没有路由到录屏动作"
check '"oldBindingsRetired"[[:space:]]*:[[:space:]]*true' "K-035 旧键 Ctrl+S / Ctrl+1 仍残留在翻译路由"
check '"capsLockIgnored"[[:space:]]*:[[:space:]]*true' "Caps Lock 亮灯时热键失效"
check '"routerStrict"[[:space:]]*:[[:space:]]*true' "多余修饰键 / 普通按键被误当成热键"
check '"passThroughWithoutText"[[:space:]]*:[[:space:]]*true' "没有文本时不放行，会吞掉宿主保存"
check '"passThroughStaleClipboard"[[:space:]]*:[[:space:]]*true' "剪贴板旧内容被误判为刚复制"
check '"consumeAXSelection"[[:space:]]*:[[:space:]]*true' "选中文字没有接管 Ctrl+A"
check '"consumeFreshClipboard"[[:space:]]*:[[:space:]]*true' "刚复制的文本没有接管 Ctrl+A"
check '"consumeScreenshot"[[:space:]]*:[[:space:]]*true' "Command+S 截屏翻译没有接管"
check '"throttleDedupes"[[:space:]]*:[[:space:]]*true' "IMK 与 Carbon 双通道没有去重"
check '"settingsPersisted"[[:space:]]*:[[:space:]]*true' "快捷键设置没有真写盘"
check '"settingsAffectDecision"[[:space:]]*:[[:space:]]*true' "关掉设置后热键仍然生效"
check '"clipboardFallbackWorks"[[:space:]]*:[[:space:]]*true' "辅助功能未授权时剪贴板兜底失效"
check '"carbonHandlerInstalled"[[:space:]]*:[[:space:]]*true' "Carbon 全局热键处理器没有安装"
check '"carbonCallbackVerified"[[:space:]]*:[[:space:]]*false' "诊断不得谎称 Carbon 回调已验证"
check '"carbonSelectionNotGloballyRegistered"[[:space:]]*:[[:space:]]*true' "默认不能全局接管 Ctrl+A / Command+S"
check '"systemServicesHaveTranslation"[[:space:]]*:[[:space:]]*false' "系统 Services 翻译服务结论与实测不符"
check '"translationFrameworkPresent"[[:space:]]*:[[:space:]]*true' "系统 Translation.framework 缺失"
check '"appleHonest"[[:space:]]*:[[:space:]]*true' "系统翻译通道伪造了成功状态"
check '"selectionNeverUsedLLM"[[:space:]]*:[[:space:]]*true' "Ctrl+A 拿 LLM 译文冒充了系统默认翻译"
check '"ocrRecognized"[[:space:]]*:[[:space:]]*true' "Vision OCR 没有识别出真实绘制的文字"
# 截图翻译的新方向：系统 OCR → 系统翻译，整条链路不经过 AI / 用户 AI 配置。
check '"screenshotUsesAI"[[:space:]]*:[[:space:]]*false' "截图翻译链路仍然走了 AI"
check '"chineseSourceNotTranslated"[[:space:]]*:[[:space:]]*true' "中文原文被硬翻"
check '"blankImageNoFakeText"[[:space:]]*:[[:space:]]*true' "空白图被填入了占位文字"
check '"garbageOCRRejected"[[:space:]]*:[[:space:]]*true' "乱码 / 纯符号 OCR 结果没有被拦住"
check '"regionCancelHonest"[[:space:]]*:[[:space:]]*true' "取消框选没有如实结束"
check '"regionCropCorrect"[[:space:]]*:[[:space:]]*true' "框选区域没有被真正裁剪（整屏 OCR）"
check '"systemStatusEnglish"[[:space:]]*:[[:space:]]*"[a-zA-Z]+' "系统翻译可用性没有真实查询"
check '"systemStatusChinese"[[:space:]]*:[[:space:]]*"[a-zA-Z]+' "系统翻译可用性没有真实查询"
check '"screenshotElapsedMs"[[:space:]]*:[[:space:]]*[0-9]+' "截图翻译没有记录真实耗时"
# 语言包装好后，截图翻译必须真的产出中文译文（同一份报告，语言包缺失时跳过）。
if printf '%s\n' "$OUTPUT" | grep -Eq '"screenshotChannel"[[:space:]]*:[[:space:]]*"系统翻译"'; then
  check '"screenshotTranslatedText"[[:space:]]*:[[:space:]]*"[^"]+' "系统翻译成功却没有中文译文"
fi
# 第二列：系统优先 + AI 补充，必须在有限时间内落到终止态。
check '"englishColumnTerminal"[[:space:]]*:[[:space:]]*true' "第二列英文翻译没有在硬超时内结束"
check '"englishColumnNewElapsedMs"[[:space:]]*:[[:space:]]*[0-9]+' "第二列没有记录真实耗时"
check '"englishColumnNewStatus"[[:space:]]*:[[:space:]]*"(ready|unavailable)' "第二列状态不明确"
check '"screenshotSavedBytes"[[:space:]]*:[[:space:]]*[1-9]' "截屏没有真实落盘 PNG"
check '"menuCount"[[:space:]]*:[[:space:]]*1' "快速翻译菜单入口重复或缺失"
check '"menuActionIsReal"[[:space:]]*:[[:space:]]*true' "菜单入口没有指向真实窗口动作"
check '"editedTranslationCopied"[[:space:]]*:[[:space:]]*true' "复制的不是编辑后的译文"
check '"sendTextNotificationText"[[:space:]]*:[[:space:]]*"诊断编辑后的译文 ABC"' "上屏通知没有发出编辑后的译文"

# 系统翻译真成功时，译文必须不同于原文，否则就是回填原文冒充翻译。
if printf '%s\n' "$OUTPUT" | grep -Eq '"appleStatusSelection"[[:space:]]*:[[:space:]]*"ok"'; then
  check '"selectionTranslatedText"[[:space:]]*:[[:space:]]*"[^"]+' "系统翻译成功却没有译文"
fi

for title in "重新翻译当前原文" "复制译文" "上屏译文" "清空" "关闭" \
             "申请辅助功能授权…" "打开系统翻译设置…" "重新注册全局热键" "试跑 Command+S 链路"; do
  check_literal "$title" "缺少真实动作按钮：$title"
done
for title in "启用 Ctrl+A 复制翻译" "启用 Command+S 截图翻译" \
             "启用 Ctrl+1 截图并存到本地" "启用 Ctrl+Command+S 录屏并存到本地" \
             "全局注册 Ctrl+1 和 Ctrl+Command+S" "全局注册 Ctrl+A 和 Command+S" \
             "允许 LLM API 兜底" "保护行首"; do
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

echo "PASS: Ctrl+A / Command+S 快速翻译全链路真实有效（窗口截图 ${SHOT_BYTES}B，Carbon 回调需实机物理按键验收）"
