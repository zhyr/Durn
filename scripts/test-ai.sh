#!/bin/bash
# K-036 回归：统一 AI API 配置与真实服务联通。
# 32 个厂商预设 / URL 拼接 / 0600 与密钥不泄漏 / 本机 Ollama 真 HTTP
# GET /api/tags + POST /api/chat / 模型拉取 / 窗口动作 / 菜单唯一入口都必须真实。
# 诊断只连 127.0.0.1，绝不向远程厂商发请求；EXIT trap 不得覆盖真实退出码。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-ai-config-shot.XXXXXX")"
trap 'code=$?; rm -f "$SHOT_DIR/ai-config.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/ai-config.png"
ERR="$SHOT_DIR/ai-config.err"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_AI_SCREENSHOT="$SHOT" \
  "$BIN" --diagnose-ai 2>"$ERR")"; then
  printf '%s\n' "$OUTPUT"
  [[ -s "$ERR" ]] && sed 's/^/stderr: /' "$ERR" >&2
  echo "FAIL: AI 配置自检未通过（预设 / URL / 配置真源 / HTTP 联通 / 窗口 / 菜单 / 截图其一失效）" >&2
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

check_literal() {
  local literal="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Fq "$literal"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

# JSONEncoder 会把 URL 里的 / 写成 \/，不能用字符串 grep 硬匹配完整 URL。
json_value() {
  printf '%s\n' "$OUTPUT" | python3 -c \
    'import json, sys; d = json.load(sys.stdin); print(d.get(sys.argv[1], ""))' "$1"
}

MODEL_WARNING="$(json_value modelWarning)"
MODEL_FALLBACK=0
if printf '%s\n' "$OUTPUT" | grep -Eq '"modelFallbackUsed"[[:space:]]*:[[:space:]]*true'; then
  MODEL_FALLBACK=1
fi
HAS_MODELS=1
if printf '%s\n' "$OUTPUT" | grep -Eq '"connectionModels"[[:space:]]*:[[:space:]]*\[[[:space:]]*\]'; then
  HAS_MODELS=0
fi
if [[ -n "$MODEL_WARNING" ]]; then
  echo "WARN: ${MODEL_WARNING}（不阻断打包）" >&2
fi
check_json_equal() {
  local key="$1" expected="$2" message="$3"
  if [[ "$(json_value "$key")" != "$expected" ]]; then
    echo "FAIL: $message（实际：$(json_value "$key")）" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "AI 配置整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "配置窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "配置窗口截图是全透明白图"
check '"vendorCatalogCount"[[:space:]]*:[[:space:]]*32' "厂商预设没有与 DocCraft 的 32 条对齐"
check '"localVendorCount"[[:space:]]*:[[:space:]]*5' "本地预设数量不对"
check '"remoteVendorCount"[[:space:]]*:[[:space:]]*27' "远程预设数量不对"
check '"searchLocalCount"[[:space:]]*:[[:space:]]*5' "「本地」关键词筛选失效"
check '"searchRemoteCount"[[:space:]]*:[[:space:]]*27' "「远程」关键词筛选失效"
check '"aliasResolves"[[:space:]]*:[[:space:]]*true' "中文别名 / kimi 没有解析到规范厂商 id"
check '"urlRulesCorrect"[[:space:]]*:[[:space:]]*true' "chat / models URL 自动拼接规则不符合 DocCraft 口径"
check '"anthropicNoteHonest"[[:space:]]*:[[:space:]]*true' "Anthropic 原生接口被谎称为可直接联通"
check '"ollamaNativeStyle"[[:space:]]*:[[:space:]]*true' "本机 Ollama 没走原生 /api/chat（思考型模型会超时）"
check_json_equal ollamaChatURL "http://127.0.0.1:11434/api/chat" "Ollama 对话端点不对"
check_json_equal ollamaModelsURL "http://127.0.0.1:11434/api/tags" "Ollama 模型端点不对"
check '"configSaved"[[:space:]]*:[[:space:]]*true' "配置没有真写盘"
check '"configLoaded"[[:space:]]*:[[:space:]]*true' "配置写盘后读不回来"
check '"configFileMode"[[:space:]]*:[[:space:]]*"600"' "含密钥的配置文件不是 0600"
check '"safeSummaryNoKey"[[:space:]]*:[[:space:]]*true' "安全摘要泄漏了密钥"
check '"keyNotInReport"[[:space:]]*:[[:space:]]*true' "完整 JSON 诊断报告里出现了诊断密钥明文"
check '"legacyProjectionWorks"[[:space:]]*:[[:space:]]*true' "K-034 旧 LLM 配置没有正确投影到统一真源"
check '"connectionOK"[[:space:]]*:[[:space:]]*true' "测试连接没有真正连通本机推理服务"
check '"connectionHTTP"[[:space:]]*:[[:space:]]*200' "测试连接不是真实 HTTP 200"
if (( HAS_MODELS == 1 )); then
  check '"chatOK"[[:space:]]*:[[:space:]]*true' "测试对话没有真正成功（本机有模型，说明模型解析或请求失败）"
  check '"chatHTTP"[[:space:]]*:[[:space:]]*200' "测试对话不是真实 HTTP 200"
  if (( MODEL_FALLBACK == 1 )); then
    # 回落模型不一定按提示词只回复「正常」，只要求解析出非空可见答案。
    if [[ -z "$(json_value chatAnswer)" ]]; then
      echo "FAIL: 回落模型测试对话没有解析出可见答案" >&2
      exit 1
    fi
  else
    check '"chatAnswer"[[:space:]]*:[[:space:]]*"正常"' "测试对话没有解析出可见答案"
  fi
else
  echo "WARN: 本机推理服务没有返回任何对话模型，跳过严格对话断言（不阻断打包）" >&2
fi
check '"reasoningNeverAnAnswer"[[:space:]]*:[[:space:]]*true' "把 reasoning / thinking 当成了答案"
check '"menuCount"[[:space:]]*:[[:space:]]*1' "AI API 配置菜单入口重复或缺失"
check '"menuActionIsReal"[[:space:]]*:[[:space:]]*true' "菜单入口没有指向真实窗口动作"
check '"requestStyle"[[:space:]]*:[[:space:]]*"ollamaNative"' "窗口里的协议展示与真实请求样式不一致"
check '"chatDetail"[[:space:]]*:[[:space:]]*"[^"]*127\.0\.0\.1' "诊断向非本机地址发了请求"

# 模型列表必须来自真 HTTP 响应，不能是硬编码占位；但「没有模型」只告警，
# 不阻断打包，用户可以在偏好设置里随时补模型。
if (( HAS_MODELS == 1 )); then
  if ! printf '%s\n' "$OUTPUT" | grep -Eq '"connectionModels"[[:space:]]*:[[:space:]]*\[' || \
     ! printf '%s\n' "$OUTPUT" | grep -Eq '"modelChoicesAfterFetch"[[:space:]]*:[[:space:]]*\['; then
    echo "FAIL: 缺少真 HTTP 拉取的模型列表" >&2
    exit 1
  fi
else
  echo "WARN: 测试连接没有解析出任何模型，已跳过模型列表断言" >&2
fi

for title in "测试连接" "拉取模型" "发送测试对话" "保存配置" "恢复默认" \
             "打开配置文件…" "在截图翻译里试跑" "关闭"; do
  check_literal "$title" "缺少真实动作按钮：$title"
done

# 截图证据本身必须是真 PNG，不能只有「报告说成功」。
if [[ ! -s "$SHOT" ]]; then
  echo "FAIL: 没有生成配置窗口截图证据" >&2
  exit 1
fi
SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
if (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 配置窗口截图只有 ${SHOT_BYTES}B，疑似全透明白图" >&2
  exit 1
fi

echo "PASS: AI API 配置与服务联通真实有效（32 预设 / 本机 Ollama HTTP 200 / 窗口截图 ${SHOT_BYTES}B）"
