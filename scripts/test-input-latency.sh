#!/bin/bash
# 逐键端到端延迟门禁：IMK handle 入口 → marked text → 候选窗测量 / 视图重建 /
# 布局 / 排序前端 / 强制绘制。与 test-perf.sh 的分工：
#   test-perf.sh 用 durn-replay 守「引擎 / 会话」函数耗时；
#   本脚本守「用户在屏幕上真正能感知的那一段」，两者不能互相替代。
#
# 口径：3 轮 × 16 轮输入（每键间隔 80ms，模拟正常中文输入），
# 以每轮 key.total 的 p95 / p99 / max 与「超过 50ms 的按键数」判定。
# 需要可用的 WindowServer 会话（候选窗是真实 NSPanel）；锁屏时也能跑，
# 因为诊断进程会跳过依赖安全输入状态的守卫。
# 只在本机验证延迟时可加 DURN_ARCHS=arm64 省掉另一半架构的编译时间。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnIMK durn-imk DurnInputService DurnSync DurnPlugins DurnRuntime DurnStorage DurnSession DurnCore DurnEngines DurnProtocol DurnIPC \
  -- -framework AppKit -framework InputMethodKit -framework Carbon -framework MultipeerConnectivity \
     -framework CoreBluetooth -framework CoreWLAN -framework CoreLocation

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$ROOT_DIR/.workbuddy"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/input-latency-gate.log"
RUNS="${DURN_INPUT_LATENCY_RUNS:-3}"
ROUNDS="${DURN_INPUT_LATENCY_ROUNDS:-16}"
INTERVAL_MS="${DURN_INPUT_LATENCY_INTERVAL_MS:-80}"
MAX_LOAD="${DURN_INPUT_LATENCY_MAX_LOAD:-$(sysctl -n hw.ncpu)}"
TMP="$(mktemp -d -t durn-input-latency.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
: > "$LOG"

echo "== 逐键端到端延迟门禁（%d 轮 × %d 次输入，键间隔 %sms）==" "$RUNS" "$ROUNDS" "$INTERVAL_MS" | tee -a "$LOG"
NOISY=0
for ((i = 1; i <= RUNS; i++)); do
  load1="$(sysctl -n vm.loadavg | awk '{print $2}')"
  if awk -v l="$load1" -v t="$MAX_LOAD" 'BEGIN { exit !(l > t) }'; then
    NOISY=1
  fi
  echo "== run ${i}/${RUNS} load=${load1} ==" | tee -a "$LOG"
  DURN_INPUT_LATENCY_LOG=1 \
  DURN_INPUT_LATENCY_PATH="$TMP/run${i}.ndjson" \
  DURN_LAT_ROUNDS="$ROUNDS" \
  DURN_LAT_INTERVAL_MS="$INTERVAL_MS" \
    "$BIN_DIR/durn-imk" --diagnose-input-latency > "$TMP/run${i}.json" 2>>"$LOG" || {
      echo "run ${i} 失败；$LOG 末尾：" >&2
      tail -30 "$LOG" >&2
      exit 1
    }
done

python3 - "$TMP" "$RUNS" "$ROOT_DIR/dist/input-latency-report.json" "$NOISY" "$MAX_LOAD" <<'PY'
import json
import os
import sys

tmp, runs, output = sys.argv[1], int(sys.argv[2]), sys.argv[3]
# 抗噪口径与 test-perf.sh 一致：load1 高于核数时只告警延迟超标，
# 「候选为空 / 没有逐键记录」这类功能性问题仍然硬失败。
noisy = sys.argv[4] == "1"
max_load = float(sys.argv[5])
# 预算：单键 p95 / p99 / max。改造前基线（本机 2026-12，候选窗真实绘制）
# p50≈154ms、p95≈220ms，且每 8 键出现一次 ≈200ms 的索引重建尖峰。
BUDGET = {"p95Ms": 50.0, "p99Ms": 80.0, "maxMs": 150.0}
failed = []
warned = []
merged = []
for index in range(1, runs + 1):
    path = os.path.join(tmp, "run%d.json" % index)
    with open(path, encoding="utf-8") as handle:
        report = json.load(handle)
    total = next((item for item in report["stages"] if item["name"] == "key.total"), None)
    if total is None:
        failed.append("run%d: 缺少 key.total 分段" % index)
        continue
    if not report.get("conclusion", "").startswith("PASS"):
        failed.append("run%d: %s" % (index, report.get("conclusion")))
    if not report.get("candidatesNonEmpty"):
        failed.append("run%d: 候选为空，未走到真实候选窗渲染" % index)
    merged.append({"run": index, "total": total,
                   "keys": report.get("keys", 0),
                   "firstKeyMs": report.get("firstKeyMs", 0)})
    status = "PASS"
    for field, budget in BUDGET.items():
        if float(total[field]) > budget:
            status = "WARN" if noisy else "FAIL"
            message = "run%d: %s=%.1fms > %.0fms" % (index, field, float(total[field]), budget)
            (warned if noisy else failed).append(message)
    print("%s run%d keys=%d p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms firstKey=%.1fms"
          % (status, index, report.get("keys", 0), total["p50Ms"], total["p95Ms"],
             total["p99Ms"], total["maxMs"], report.get("firstKeyMs", 0)))

with open(output, "w", encoding="utf-8") as handle:
    json.dump({"runs": merged, "budget": BUDGET, "noisy": noisy,
               "maxLoad": max_load}, handle, ensure_ascii=False, indent=2)
print("[input-latency-gate] 报告写入 %s" % output)
for message in warned:
    print("WARN %s（noisy=true，load1 > %.0f，仅告警）" % (message, max_load))
if failed:
    for message in failed:
        print("FAIL " + message, file=sys.stderr)
    sys.exit(1)
if noisy:
    print("input latency gate passed (noisy=true：主机负载高，延迟超标仅告警)")
else:
    print("input latency gate passed")
PY
