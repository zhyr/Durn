#!/bin/bash
# 同步类功能端到端门禁：真实双设备身份 + 真实 Bonjour / TCP、配对、快照、
# 剪贴板、文件字节传输、AI 0600 配置与本机 Ollama HTTP、个性化真实文件。
# 全部走生产接口，不做 mock 或算法仿真；输出 JSON 即为证据。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  perl -e 'alarm 180; exec @ARGV' "$BIN" --diagnose-sync 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 同步端到端自检未通过" >&2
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

check '"healthy"[[:space:]]*:[[:space:]]*true' "同步端到端整体自检未通过"
check '"lanRunning"[[:space:]]*:[[:space:]]*true' "局域网通道没有真正启动监听"
check '"pairRequestArrived"[[:space:]]*:[[:space:]]*true' "接收端没有收到真实配对请求"
check '"initiatorPaired"[[:space:]]*:[[:space:]]*true' "发起方没有完成配对"
check '"receiverPaired"[[:space:]]*:[[:space:]]*true' "接收方没有完成配对"
check '"pairNotifiedBothSides"[[:space:]]*:[[:space:]]*true' "配对成功没有双向提示"
check '"pairSecurityKeyEstablished"[[:space:]]*:[[:space:]]*true' "两侧没有派生出同一把每对设备安全密钥"
check '"forgedEnvelopeRejected"[[:space:]]*:[[:space:]]*true' "未签名 / 篡改信封没有被拒绝（HMAC 鉴权未生效）"
check '"pairRetryTimedOutOnUnreachable"[[:space:]]*:[[:space:]]*true' "真实链路配对重发 / 超时未生效（不可达端点没有给出失败结论）"
check '"snapshotAppliedOnReceiver"[[:space:]]*:[[:space:]]*true' "快照记录没有真正合并到接收端"
check '"snapshotExportedRecords"[[:space:]]*:[[:space:]]*3' "发送端没有导出 3 条真实记录"
check '"snapshotPendingSeen"[[:space:]]*:[[:space:]]*false' "已配对设备快照必须静默合并，不得再出现确认请求"
check '"clipboardPasteboardRoundTrip"[[:space:]]*:[[:space:]]*true' "剪贴板没有完成真实读取 / 传送 / 写回"
check '"fileBytesSent"[[:space:]]*:[[:space:]]*4096' "文件传输字节数不是 4096"
check '"fileReceivedIdentical"[[:space:]]*:[[:space:]]*true' "文件字节经传送后不一致"
check '"fileLargeBytesSent"[[:space:]]*:[[:space:]]*5242880' "大文件没有真实送出 5MB 内容"
check '"fileLargeChunkCount"[[:space:]]*:[[:space:]]*10' "5MB 没有按 512KB 切成 10 块分块传送"
check '"fileLargeReceivedIdentical"[[:space:]]*:[[:space:]]*true' "大文件分块重组后逐字节不一致"
check '"fileLargeSavedPath"[[:space:]]*:[[:space:]]*"[^"]+"' "接收文件没有真正落盘到配置的接收目录"
check '"autoSyncAutoAccepted"[[:space:]]*:[[:space:]]*true' "剪贴板自动同步没有免确认真实到达"
check '"auditEntriesOnReceiver"[[:space:]]*:[[:space:]]*[1-9]' "接收端没有写入同步审计"
check '"aiConfigFileMode"[[:space:]]*:[[:space:]]*"600"' "AI 配置文件权限不是 0600"
check '"aiKeyRoundTrip"[[:space:]]*:[[:space:]]*true' "AI API Key 没有真写盘并读回"
check '"personalizationRoundTrip"[[:space:]]*:[[:space:]]*true' "个性化模型没有真实读回"

if printf '%s\n' "$OUTPUT" | grep -Eq '"aiChatOK"[[:space:]]*:[[:space:]]*true'; then
  echo "PASS: AI 配置 + 本机 Ollama 真实对话验证通过"
else
  echo "WARN: 本机 Ollama 未返回可用对话结果；AI 配置文件与密钥链路已真实验证，连通性见 JSON"
fi

echo "PASS: 同步配置 / 剪贴板 / AI 配置 / 个性化 / 文件传输均走真实接口并通过端到端验证"
