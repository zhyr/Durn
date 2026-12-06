#!/bin/bash
# 输入法实时性门禁：按键→候选（选词）与选中→提交（数据上屏）。
# 阈值来自 PRD「普通候选查询 P95 ≤ 50ms、本地模糊召回 P95 ≤ 100ms」。
# 逐键与整段刷新分开计时：ime_per_key_latency 是真单键，ime_phrase_refresh_8_keys
# 是 8 键整段刷新，不能用一个场景代替另一个。
# 抗噪：先等负载回落，再跑多轮取中位数；门禁同时要求 P95 变异系数 ≤15%。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnReplayCLI durn-replay \
  DurnRuntime DurnSession DurnStorage DurnCore DurnEngines DurnProtocol

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$ROOT_DIR/.workbuddy"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/perf-gate.log"
RUNS="${DURN_PERF_RUNS:-3}"
ITERATIONS="${DURN_BENCH_ITERATIONS:-60}"
MAX_LOAD="${DURN_PERF_MAX_LOAD:-$(sysctl -n hw.ncpu)}"
QUIET_TIMEOUT="${DURN_PERF_QUIET_TIMEOUT:-120}"
MAX_CV="${DURN_PERF_MAX_CV:-15}"
# 亚毫秒场景的绝对抖动会被噪声放大；CV 只在有意义的 p95 上强制执行。
CV_MIN_P95_MS="${DURN_PERF_CV_MIN_P95_MS:-0.5}"
TMP="$(mktemp -d -t durn-perf-gate.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

: > "$LOG"

echo "== perf precondition ==" | tee -a "$LOG"
echo "waiting for 1-min load <= ${MAX_LOAD} (timeout ${QUIET_TIMEOUT}s)" | tee -a "$LOG"
deadline=$((SECONDS + QUIET_TIMEOUT))
while (( SECONDS < deadline )); do
  load1="$(sysctl -n vm.loadavg | awk '{print $2}')"
  if awk -v l="$load1" -v t="$MAX_LOAD" 'BEGIN { exit !(l <= t) }'; then
    echo "load1=${load1} <= ${MAX_LOAD}" | tee -a "$LOG"
    break
  fi
  sleep 5
done
if ! awk -v l="${load1:-0}" -v t="$MAX_LOAD" 'BEGIN { exit !(l <= t) }'; then
  # 不在高负载下假装通过：继续跑，但 CV 门禁会决定本轮是否可信。
  echo "WARN: load1=${load1:-?} 仍高于 ${MAX_LOAD}，继续运行；若 P95 变异 >${MAX_CV}% 将失败" \
    | tee -a "$LOG" >&2
fi

for ((i = 1; i <= RUNS; i++)); do
  load="$(sysctl -n vm.loadavg)"
  echo "== bench run ${i}/${RUNS} load=${load} ==" | tee -a "$LOG"
  "$BIN_DIR/durn-replay" --bench "$ITERATIONS" --json "$TMP/run${i}.json" >>"$LOG" 2>&1 || {
    echo "bench run ${i} failed; tail of $LOG:" >&2
    tail -40 "$LOG" >&2
    exit 1
  }
  printf '%s\n' "$load" > "$TMP/load${i}.txt"
done

python3 - "$TMP" "$RUNS" "$MAX_CV" "$CV_MIN_P95_MS" "$ROOT_DIR/dist/bench-report.json" <<'PY'
import json
import os
import statistics
import sys

tmp, runs, max_cv = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
cv_floor, output = float(sys.argv[4]), sys.argv[5]
reports = []
for index in range(1, runs + 1):
    path = os.path.join(tmp, "run%d.json" % index)
    with open(path, encoding="utf-8") as handle:
        reports.append(json.load(handle))

scenario_runs = {}
order = []
for report in reports:
    for item in report.get("scenarios", []):
        name = item["name"]
        if name not in scenario_runs:
            scenario_runs[name] = []
            order.append(name)
        scenario_runs[name].append(item)

# 场景名 → (P95 上限 ms, P99 上限 ms 或 None, 说明)。
# 上屏单独计时，只含 space 提交这一步；逐键与整段刷新必须分开报告。
budgets = {
    "ime_per_key_latency": (50.0, 16.0, "真逐键：按键→候选"),
    "ime_phrase_refresh_8_keys": (50.0, None, "8 键整段刷新"),
    "ime_text_commit": (50.0, None, "数据上屏提交"),
    "session_full_pinyin_11_chars_commit": (50.0, 80.0, "11 键整句（含上屏）"),
    "durn_native_engine_query_nihao": (50.0, None, "普通候选查询"),
    "durn_native_engine_query_typo_dna": (100.0, None, "本地模糊召回 / 误拼派生"),
}

failed = []
merged = []
cv_by_name = {}
print("== perf gate (median of %d runs) ==" % runs)
for name in order:
    items = scenario_runs[name]
    if len(items) != runs:
        failed.append("%s: 只在 %d/%d 轮出现" % (name, len(items), runs))
    p50 = statistics.median(float(item["p50Ms"]) for item in items)
    p90 = statistics.median(float(item["p90Ms"]) for item in items)
    p95_values = [float(item["p95Ms"]) for item in items]
    p99_values = [float(item["p99Ms"]) for item in items]
    p95 = statistics.median(p95_values)
    p99 = statistics.median(p99_values)
    maximum = statistics.median(float(item["maxMs"]) for item in items)
    average = statistics.median(float(item["averageMs"]) for item in items)
    iterations = int(statistics.median(int(item["iterations"]) for item in items))
    if runs > 1 and statistics.mean(p95_values) > 0:
        cv = statistics.stdev(p95_values) / statistics.mean(p95_values) * 100
    else:
        cv = 0.0
    cv_by_name[name] = cv
    merged.append({
        "name": name, "iterations": iterations,
        "p50Ms": p50, "p90Ms": p90, "p95Ms": p95, "p99Ms": p99,
        "maxMs": maximum, "averageMs": average,
    })

for name, (p95_budget, p99_budget, label) in budgets.items():
    if name not in scenario_runs or len(scenario_runs[name]) != runs:
        failed.append("%s: 场景缺失（不可静默跳过）" % name)
        continue
    item = next(entry for entry in merged if entry["name"] == name)
    p95 = float(item["p95Ms"])
    p99 = float(item["p99Ms"])
    cv = cv_by_name[name]
    status = "PASS" if p95 <= p95_budget else "FAIL"
    per_run = ", ".join("%.3f" % float(run["p95Ms"]) for run in scenario_runs[name])
    print("%s %-38s p95=%8.3fms <= %6.1fms  cv=%5.1f%%  [%s]  %s"
          % (status, name, p95, p95_budget, cv, per_run, label))
    if status == "FAIL":
        failed.append("%s: p95=%.3fms > %.1fms" % (name, p95, p95_budget))
    if p99_budget is not None:
        p99_status = "PASS" if p99 <= p99_budget else "FAIL"
        print("%s %-38s p99=%8.3fms <= %6.1fms  %s"
              % (p99_status, name, p99, p99_budget, label))
        if p99_status == "FAIL":
            failed.append("%s: p99=%.3fms > %.1fms" % (name, p99, p99_budget))
    if cv > max_cv:
        if p95 >= cv_floor:
            failed.append("%s: P95 变异 %.1f%% > %.1f%%（环境噪声过大，本轮不可作为基线）"
                          % (name, cv, max_cv))
        else:
            print("SKIP %-38s cv=%5.1f%%  但 p95=%.3fms < %.1fms，亚毫秒场景不强制 CV"
                  % (name, cv, p95, cv_floor))

if "ime_candidate_refresh_per_key" in scenario_runs:
    failed.append("旧场景 ime_candidate_refresh_per_key 仍在报告中，逐键/整段口径未拆分")
    print("FAIL 旧场景 ime_candidate_refresh_per_key 仍然存在")
else:
    print("PASS 逐键与整段刷新场景已拆分")

rime_scenarios = [name for name in scenario_runs if name.startswith("rime_")]
if rime_scenarios:
    failed.append("仍然运行 Rime 实例场景: %s" % rime_scenarios)
    print("FAIL no Rime instance scenario in bench report")
else:
    print("PASS no Rime instance scenario in bench report")

loads = []
for index in range(1, runs + 1):
    with open(os.path.join(tmp, "load%d.txt" % index), encoding="utf-8") as handle:
        loads.append(handle.read().strip())
report = {
    "scenarios": merged,
    "generatedAt": reports[-1].get("generatedAt", ""),
    "runs": runs,
    "p95CvPercent": cv_by_name,
    "loadAverages": loads,
}
with open(output, "w", encoding="utf-8") as handle:
    json.dump(report, handle, ensure_ascii=False, indent=2, sort_keys=True)
print("[perf-gate] merged report written to %s" % output)

if failed:
    for message in failed:
        print("FAIL " + message, file=sys.stderr)
    sys.exit(1)
print("perf gate passed")
PY
