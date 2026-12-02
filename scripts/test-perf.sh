#!/bin/bash
# 输入法实时性门禁：按键→候选（选词）与选中→提交（数据上屏）。
# 阈值来自 PRD「普通候选查询 P95 ≤ 50ms、本地模糊召回 P95 ≤ 100ms」。
# 同时禁止 rime_* 场景出现：Durn 不再创建 Rime 实例，策略已在自有内核内闭环。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$ROOT_DIR/.workbuddy"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/perf-gate.log"

"$ROOT_DIR/scripts/bench.sh" "${DURN_BENCH_ITERATIONS:-60}" > "$LOG" 2>&1 || {
  echo "bench failed; tail of $LOG:" >&2
  tail -40 "$LOG" >&2
  exit 1
}

python3 - "$ROOT_DIR/dist/bench-report.json" <<'PY'
import json
import sys

report_path = sys.argv[1]
with open(report_path, encoding="utf-8") as handle:
    report = json.load(handle)

scenarios = {item["name"]: item for item in report.get("scenarios", [])}
# 场景名 → (P95 上限 ms, 说明)。上屏单独计时，只含 space 提交这一步。
budgets = {
    "ime_candidate_refresh_per_key": (50.0, "普通候选查询 / 选词刷新"),
    "ime_text_commit": (50.0, "数据上屏提交"),
    "durn_native_engine_query_nihao": (50.0, "普通候选查询"),
    "durn_native_engine_query_typo_dna": (100.0, "本地模糊召回 / 误拼派生"),
}

failed = []
print("== perf gate (P95) ==")
for name, (budget, label) in budgets.items():
    item = scenarios.get(name)
    if item is None:
        failed.append(f"{name}: 场景缺失（不可静默跳过）")
        continue
    p95 = float(item["p95Ms"])
    status = "PASS" if p95 <= budget else "FAIL"
    print(f"{status} {name:38s} p95={p95:8.3f}ms <= {budget:6.1f}ms  {label}")
    if status == "FAIL":
        failed.append(f"{name}: p95={p95:.3f}ms > {budget:.1f}ms")

rime_scenarios = [name for name in scenarios if name.startswith("rime_")]
if rime_scenarios:
    # 只在真的无 rime 场景时打印 PASS；否则会同时输出 PASS 和 FAIL，
    # 自相矛盾的诊断会让人误判门禁状态（2026-12-02 实测 P2）。
    failed.append(f"仍然运行 Rime 实例场景: {rime_scenarios}")
    print(f"FAIL no Rime instance scenario in bench report")
else:
    print(f"PASS no Rime instance scenario in bench report")

if failed:
    for message in failed:
        print(f"FAIL {message}", file=sys.stderr)
    sys.exit(1)
print("perf gate passed")
PY
