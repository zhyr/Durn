#!/bin/bash
# 插件运行时隔离回归：注入崩溃 / 挂起 / 超大输出 / 垃圾协议 / 并发首调，
# 以及语音流中途崩溃与跨进程 partial 投递；每次注入后都必须仍能真实输入上屏、
# 真实构建菜单，且 helper 能自动恢复。结论只认 --diagnose-isolation 的 JSON 观测，
# 脚本自身不允许「报错但 PASS」。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }
[[ -x "$ROOT_DIR/.build/manual/bin/durn-plugin-worker" ]] || {
  echo "FAIL: 缺少 durn-plugin-worker，请先运行 scripts/build-dev.sh" >&2; exit 1; }

REPORT="${DURN_ISOLATION_REPORT:-}"
OUTPUT=""
# 180s 硬超时：注入里最长的一段是「挂起 5s + 退避重启」，不允许门禁无限期挂着。
if ! OUTPUT="$(perl -e 'alarm 180; exec @ARGV' "$BIN" --diagnose-isolation 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 隔离自检未通过（注入后输入上屏 / 菜单 / 自动恢复其一失效）" >&2
  exit 1
fi
printf '%s\n' "$OUTPUT"
[[ -n "$REPORT" ]] && printf '%s\n' "$OUTPUT" > "$REPORT"

check() {
  local pattern="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Eq "$pattern"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

# 结论必须由自检自己给出，脚本不另立一套判定口径。
check '"healthy" : true' "自检报告 unhealthy"
check '"name" : "kill9_during_request"' "缺少 kill -9 注入场景"
check '"name" : "hung_helper"' "缺少挂起注入场景"
check '"name" : "oversized_output"' "缺少超大输出注入场景"
check '"name" : "concurrent_first_calls"' "缺少并发首调场景"
check '"name" : "voice_stream_stub"' "缺少语音流式投递场景"
check '"name" : "voice_crash_in_stream"' "缺少语音流崩溃注入场景"
check '"name" : "voice_helper_path"' "缺少生产语音路径场景"
check '"name" : "voice_record_only_stub"' "缺少离线兜底纯录音场景"
check '"name" : "voice_record_crash"' "缺少离线兜底录音崩溃注入场景"
check '"name" : "voice_record_hang"' "缺少离线兜底停止挂起场景"
check '"name" : "local_asr_path"' "缺少离线兜底双路径对照场景"
# 并发首调只允许起一个 helper：spawns 必须为 1。
check '"spawns" : 1' "并发首调起了多个 helper（启动竞态）"
# 超大输出必须在协议层被拒绝并计数，而不是等超时。
check '"outputOverflows" : 1' "超大输出没有被协议上限拦下"
check '"outcome" : "invalidResponse"' "超大输出没有给出明确的协议错误"
# 语音：25 个 partial 必须真的从 helper 跨进程到达调用方，且 stop 能拿到 final。
check '"streamEvents" : 25' "语音 partial 没有全部跨进程到达"
check '"outcome" : "final"' "语音 stop 没有返回 final"
check '"voiceRestartable" : true' "语音在 helper 崩溃后无法重新启动"
# 跨进程流式间隔不得出现断档（上限 500ms，实测 10Hz 约 104ms）。
MAX_GAP="$(printf '%s\n' "$OUTPUT" \
  | sed -n 's/.*"streamMaxGapMilliseconds" : \([0-9][0-9]*\).*/\1/p' \
  | sort -n | tail -1)"
if [[ -z "$MAX_GAP" || "$MAX_GAP" -gt 500 ]]; then
  echo "FAIL: 语音 partial 跨进程投递出现断档（最大间隔 ${MAX_GAP:-未知}ms，上限 500ms）" >&2
  exit 1
fi
# 离线兜底录音：level 事件、落盘字节与真实时长都必须有真实观测值。
check '"recordingLevels" : ' "缺少离线兜底录音的 level 观测"
check '"recordingBytes" : ' "缺少离线兜底录音的落盘字节观测"
check '"comparisonSummary" : ' "缺少离线兜底双路径对照摘要"
BYTES="$(printf '%s\n' "$OUTPUT" \
  | sed -n 's/.*"recordingBytes" : \([0-9][0-9]*\).*/\1/p' \
  | sort -n | tail -1)"
if [[ -z "$BYTES" || "$BYTES" -le 0 ]]; then
  echo "FAIL: 离线兜底录音没有真实落盘（最大 ${BYTES:-未知} 字节）" >&2
  exit 1
fi
RECORD_MS="$(printf '%s\n' "$OUTPUT" \
  | sed -n 's/.*"recordingDurationMilliseconds" : \([0-9][0-9]*\).*/\1/p' \
  | sort -n | tail -1)"
if [[ -z "$RECORD_MS" || "$RECORD_MS" -lt 400 ]]; then
  echo "FAIL: 离线兜底录音时长不可信（最大 ${RECORD_MS:-未知}ms）" >&2
  exit 1
fi
# 停止挂起必须有硬超时，不能把主进程拖住。
check '"outcome" : "timeout"' "停止录音挂起时没有按超时返回"
# 每次注入后都必须有真实上屏结果与可用菜单（当前共 13 个场景）。
if [[ "$(printf '%s\n' "$OUTPUT" | grep -c '"typingCommitted" : "你好"' || true)" -lt 13 ]]; then
  echo "FAIL: 有注入场景之后输入无法上屏" >&2
  exit 1
fi
check '"conclusion" : "PASS' "自检结论不是 PASS"

echo "PASS: 插件隔离边界成立（崩溃 / 挂起 / 超大输出 / 垃圾协议 / 并发首调 / 语音流崩溃 / 离线兜底录音）"
