#!/bin/bash
# K-031 回归：隔空传送必须是真实设备发现 + 6 位 / 5 分钟连接码 + 真实动作，
# 窗口截图不能是白图，菜单入口不能重复，且验证脚本自身不能「报错但 PASS」。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-air-shot.XXXXXX")"
# EXIT trap 必须把真实退出码带出去：`|| true` 只用于清理，绝不能覆盖 exit code。
trap 'code=$?; rm -f "$SHOT_DIR/air.png" "$SHOT_DIR/devices.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
SHOT="$SHOT_DIR/air.png"
DEVICES_SHOT="$SHOT_DIR/devices.png"

if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_AIR_TRANSFER_SCREENSHOT="$SHOT" \
  DURN_DIAG_AIR_TRANSFER_DEVICES_SCREENSHOT="$DEVICES_SHOT" \
  "$BIN" --diagnose-air-transfer 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 隔空传送自检未通过（窗口 / 连接码 / 动作 / 菜单 / 截图其一失效）" >&2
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

check '"healthy"[[:space:]]*:[[:space:]]*true' "隔空传送整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"screenshotUsable"[[:space:]]*:[[:space:]]*true' "窗口截图是全透明白图"
check '"page"[[:space:]]*:[[:space:]]*"code"' "没有打开本机匹配码页"
check '"devicesPage"[[:space:]]*:[[:space:]]*"devices"' "没有先渲染界面 1 设备列表"
check '"devicesScreenshotUsable"[[:space:]]*:[[:space:]]*true' "设备列表截图是全透明白图"
check '"codeIsSixDigits"[[:space:]]*:[[:space:]]*true' "连接码不是 6 位数字"
check '"codeTTLSeconds"[[:space:]]*:[[:space:]]*300' "连接码不是 5 分钟有效期"
check '"copyWorked"[[:space:]]*:[[:space:]]*true' "复制动作没有真实写入剪贴板"
check '"invalidateWorked"[[:space:]]*:[[:space:]]*true' "作废动作没有真的让码失效"
check '"consumeOnceWorked"[[:space:]]*:[[:space:]]*true' "连接码没有单次消费护栏"
check '"expiredCodeRejected"[[:space:]]*:[[:space:]]*true' "过期连接码没有被拒绝"
check '"invalidInputRejected"[[:space:]]*:[[:space:]]*true' "非法连接码输入没有被拒绝"
check '"menuHasSingleEntry"[[:space:]]*:[[:space:]]*true' "菜单隔空传送入口重复或缺失"
check '"deviceRowsAreFromCoordinator"[[:space:]]*:[[:space:]]*true' "设备列表出现编造数据"
check '"ssidNotRead"[[:space:]]*:[[:space:]]*true' "诊断不应主动触发定位授权读取 SSID"
check '"localModelRecognized"[[:space:]]*:[[:space:]]*true' "本机 hw.model 型号识别未通过"
# 本地网络权限弹窗会显示进程 bundle 身份：必须是「启椟 Durn」，不能是 <unknown>。
check '"processIdentityResolved"[[:space:]]*:[[:space:]]*true' \
  "进程身份未解析（本地网络权限弹窗会显示 <unknown>）"
check '"processBundleName"[[:space:]]*:[[:space:]]*"启椟 Durn"' \
  "进程自报名不是「启椟 Durn」"
check '"processBundleIdentifier"[[:space:]]*:[[:space:]]*"com\.durn\.inputmethod\.durn"' \
  "进程 bundle id 缺失或错误"
check '"localNetworkUsageDeclared"[[:space:]]*:[[:space:]]*true' \
  "缺少 NSLocalNetworkUsageDescription，系统无法显示权限用途"
HW_MODEL="$(sysctl -n hw.model 2>/dev/null || echo unknown)"
check "\"localDeviceModelIdentifier\"[[:space:]]*:[[:space:]]*\"${HW_MODEL}\"" \
  "设备列表显示的本机型号与 sysctl hw.model 不一致（期望 ${HW_MODEL}）"
check '"localDeviceModelName"[[:space:]]*:[[:space:]]*"[^"]+"' "本机型号市场名为空"
check '"localDeviceModelYear"[[:space:]]*:[[:space:]]*[0-9][0-9][0-9][0-9]' "本机型号年份缺失"

# 2022 款映射在真实窗口链路上验证：用 DURN_HW_MODEL 覆盖只读取型号标识，不伪造任何设备。
MODEL_2022="$(DURN_PROJECT_ROOT="$ROOT_DIR" DURN_HW_MODEL="Mac14,2" \
  perl -e 'alarm 180; exec @ARGV' "$BIN" --diagnose-air-transfer 2>/dev/null || true)"
if ! printf '%s\n' "$MODEL_2022" | grep -Eq '"localDeviceModelYear"[[:space:]]*:[[:space:]]*2022'; then
  echo "FAIL: Mac14,2 没有识别为 2022 款（预期 MacBook Air (M2, 2022)）" >&2
  exit 1
fi
if ! printf '%s\n' "$MODEL_2022" | grep -Eq '"localDeviceModelName"[[:space:]]*:[[:space:]]*"MacBook Air \(M2, 2022\)"'; then
  echo "FAIL: Mac14,2 的市场名映射错误" >&2
  exit 1
fi
for title in "生成本机连接码…" "发送剪贴板文本" "复制" "重新生成" "作废" "连接"; do
  check "\"$title\"" "缺少真实动作按钮：$title"
done

SHOT_BYTES="$(stat -f%z "$SHOT" 2>/dev/null || echo 0)"
DEVICES_BYTES="$(stat -f%z "$DEVICES_SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$SHOT" ]] || (( SHOT_BYTES < 2048 )); then
  echo "FAIL: 连接码窗口截图未写出真实可见内容（bytes=$SHOT_BYTES）" >&2
  exit 1
fi
if [[ ! -s "$DEVICES_SHOT" ]] || (( DEVICES_BYTES < 2048 )); then
  echo "FAIL: 设备列表窗口截图未写出真实可见内容（bytes=$DEVICES_BYTES）" >&2
  exit 1
fi

SOURCE="$(printf '%s\n' "$OUTPUT" | grep -Eo '"screenshotSource"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 || true)"
echo "PASS: 隔空传送设备列表 / 6 位 5 分钟连接码 / 四动作 / 菜单去重 / 截图均真实 (设备页 ${DEVICES_BYTES}B, 连接码页 ${SHOT_BYTES}B, ${SOURCE})"
