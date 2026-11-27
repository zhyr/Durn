#!/bin/bash
# K-037 回归：Caps Lock 中英互切必须在事件层、会话层、宿主 marked text、
# 英文 ASCII 硬约束、大小写归一、系统层开关这六处都真实生效。
# 验证脚本自身不能「报错但 PASS」：EXIT trap 只做清理，绝不覆盖退出码。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" "$BIN" --diagnose-caps-lock 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: Caps Lock 自检未通过（边沿 / 干净会话 / marked text / ASCII / 大小写 / 系统开关其一失效）" >&2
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
literal() {
  local text="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Fq "$text"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "Caps Lock 整体自检未通过"
check '"capsOnEdgeFires"[[:space:]]*:[[:space:]]*true' "按下（灯亮）没有触发切换"
check '"capsOffEdgeFires"[[:space:]]*:[[:space:]]*true' "再按一次（灯灭）没有触发切换"
check '"duplicateFlagsIgnored"[[:space:]]*:[[:space:]]*true' "系统重复投递同一电平会误切"
check '"shiftEdgeSwitchesWhenEnabled"[[:space:]]*:[[:space:]]*true' "旧「单击 Shift」设置被改坏了"
check '"shiftWithCapsOnStillWorks"[[:space:]]*:[[:space:]]*true' "Caps Lock 灯亮时单击 Shift 失效"
check '"shiftReleaseDoesNotSwitch"[[:space:]]*:[[:space:]]*true' "松开 Shift 又切了一次"
check '"shiftDisabledByDefault"[[:space:]]*:[[:space:]]*true' "默认不该接管单击 Shift"
check '"controlBlocksShiftShortcut"[[:space:]]*:[[:space:]]*true' "Control+Shift 被误判为切换快捷键"
check '"compositionBefore"[[:space:]]*:[[:space:]]*"nihao"' "没有先造出真实的中文组合串"
check '"compositionAfter"[[:space:]]*:[[:space:]]*""' "切换后组合串没清干净"
check '"rawCompositionAfter"[[:space:]]*:[[:space:]]*""' "切换后原始组合串没清干净"
check '"candidatesAfter"[[:space:]]*:[[:space:]]*0' "切换后候选列表没清干净"
check '"stateAfter"[[:space:]]*:[[:space:]]*"idle"' "切换后会话没有回到 idle"
check '"modeAfter"[[:space:]]*:[[:space:]]*"english"' "没有切到英文输入状态"
check '"outputScriptAfter"[[:space:]]*:[[:space:]]*"english"' "英文态没有接上只输出 ASCII 的硬约束"
check '"markedTextWasCleared"[[:space:]]*:[[:space:]]*true' "宿主输入框的 marked text 没有被真正清空"
check '"englishCandidatesAllASCII"[[:space:]]*:[[:space:]]*true' "英文态漏出了汉字候选"
check '"chineseCandidateFiltered"[[:space:]]*:[[:space:]]*true' "中文候选没有被过滤"
check '"capsLockLetterIsLowercase"[[:space:]]*:[[:space:]]*true' "Caps Lock 灯亮时仍输出了全大写"
check '"shiftLetterIsUppercase"[[:space:]]*:[[:space:]]*true' "Shift 大写被误伤"
check '"capsLockModifierRemoved"[[:space:]]*:[[:space:]]*true' "事件层没有抹掉 capsLock 修饰位"
check '"toggleRoundTrip"[[:space:]]*:[[:space:]]*true' "再按一次没有干净地切回中文"
check '"legacyShortcutOptionRemoved"[[:space:]]*:[[:space:]]*true' "旧的无效 Caps Lock 设置项仍在"
check '"legacyJSONFallback"[[:space:]]*:[[:space:]]*"optionSpace"' "历史 settings.json 没有安全回退"
check '"quickTranslateHotKeyWithCapsOn"[[:space:]]*:[[:space:]]*true' "英文态灯亮时四个快捷键有失效的"
check '"systemCapabilityDisabled"[[:space:]]*:[[:space:]]*true' "系统仍在抢 Caps Lock 事件（TICapsLockLanguageSwitchCapable 必须为 false）"
check '"engineStubUsed"[[:space:]]*:[[:space:]]*true' "诊断必须如实标注使用了固定候选集"

# 逐帧重放证据：开→关两个边沿都要出现在报告里，不能只有布尔 true。
literal 'caps off→on|capsLock' "缺少按下边沿的逐帧证据"
literal 'caps on→off|capsLock' "缺少再按一次边沿的逐帧证据"
literal 'same caps level re-delivered|none' "缺少重复投递去重的逐帧证据"
literal '"hello"' "英文态没有给出真实英文候选"
# JSONEncoder 会把路径里的 / 转义成 \/，不能用纯文本字面量比对路径。
# 解析 JSON 数组做精确比对，既避开转义，又不放宽断言。
if ! printf '%s\n' "$OUTPUT" | python3 -c '
import json, sys
report = json.load(sys.stdin)
checks = report.get("systemCapabilityChecks", [])
required = ["packaging/Info.plist=false", "dist/Durn.app/Contents/Info.plist=false"]
missing = [item for item in required if item not in checks]
if missing:
    print("missing: " + ", ".join(missing))
    sys.exit(1)
'; then
  echo "FAIL: 模板或打包 app 的 Info.plist 里系统级 Caps Lock 抢占没关掉" >&2
  exit 1
fi

# 最终打包 app 内再跑一次：Bundle.main 的 Info.plist 也必须真是 false。
APP_BIN="$ROOT_DIR/dist/Durn.app/Contents/MacOS/Durn"
if [[ -x "$APP_BIN" ]]; then
  if ! APP_OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" "$APP_BIN" --diagnose-caps-lock 2>/dev/null)"; then
    printf '%s\n' "$APP_OUTPUT"
    echo "FAIL: 最终打包 app 内 Caps Lock 自检未通过" >&2
    exit 1
  fi
  if ! printf '%s\n' "$APP_OUTPUT" | grep -Fq 'Bundle.main=false'; then
    echo "FAIL: 打包 app 的 Info.plist 里 TICapsLockLanguageSwitchCapable 不是 false" >&2
    exit 1
  fi
  echo "PASS: 最终打包 app 内 Bundle.main 也已关闭系统级 Caps Lock 抢占"
else
  echo "WARN: 尚无 dist/Durn.app，跳过打包 app 内复验（先运行 scripts/package.sh）"
fi

echo "PASS: Caps Lock 中英互切全链路真实有效（双向边沿 / 干净会话 / 纯英文 / 忽略大写锁定）"
