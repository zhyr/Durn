#!/bin/bash
# 固定语料评测（轨道 A）：真实 DurnInputController 逐段输入，
# 冷态主轮（M/C/T）+ 冷态 P 组逐用例独立配置 + 暖态训练后 P 与 C/M 对照，
# 最后合并成分层报告。必须隔离 HOME：控制器会读写真实学习数据。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
export DURN_ARCHS="${DURN_ARCHS:-$(uname -m)}"
if [[ "${DURN_SKIP_BUILD:-0}" != "1" ]]; then
  build_all_modules
  build_replay_cli
fi

CSV="$ROOT_DIR/docs/Durn-中英文输入法合成评测语料-v0.1.csv"
HOLDOUT_CSV="$ROOT_DIR/docs/Durn-固定语料留出集-v0.1.csv"
OUT_DIR="$ROOT_DIR/dist/corpus-eval"
HOLDOUT_DIR="$ROOT_DIR/dist/corpus-holdout"
HOLDOUT_MD="$ROOT_DIR/docs/Durn-留出集评测报告-v0.1.md"
HOLDOUT_JSON="$ROOT_DIR/dist/Durn-留出集评测报告-v0.1.json"
REPORT_MD="$ROOT_DIR/docs/Durn-固定语料评测报告-v0.1.md"
REPORT_JSON="$ROOT_DIR/dist/Durn-固定语料评测报告-v0.1.json"
BIN="$BIN_DIR/durn-replay"

[[ -f "$CSV" ]] || { echo "缺少语料：$CSV" >&2; exit 1; }
[[ -f "$HOLDOUT_CSV" ]] || { echo "缺少留出集：$HOLDOUT_CSV" >&2; exit 1; }
rm -rf "$OUT_DIR" "$HOLDOUT_DIR"
mkdir -p "$OUT_DIR" "$HOLDOUT_DIR"

HOMES=()
new_home() {
  local home
  home="$(mktemp -d "${TMPDIR:-/tmp}/durn-corpus.XXXXXX")"
  mkdir -p "$home/Library/Application Support/Durn"
  HOMES+=("$home")
  printf '%s' "$home"
}
cleanup() {
  local home
  for home in "${HOMES[@]:-}"; do
    [[ -n "${home:-}" ]] && rm -rf "$home"
  done
  return 0
}
trap cleanup EXIT

run_eval() {
  local home="$1"
  shift
  local status=0
  set +e
  CFFIXED_USER_HOME="$home" "$BIN" "$@" --diagnose-input-latency 2>&1 \
    | awk '!/^\[durn-startup\]/'
  status=${PIPESTATUS[0]}
  set -e
  return "$status"
}

echo "[corpus] 冷态主轮：M / C / T（$((12 + 12 + 16)) 条）"
run_eval "$(new_home)" --corpus-eval --csv "$CSV" --profile cold \
  --json "$OUT_DIR/cold-main.json"

echo "[corpus] 冷态 P 组：逐用例全新配置"
for id in P01 P02 P03 P04 P05 P06 P07 P08; do
  run_eval "$(new_home)" --corpus-eval --csv "$CSV" --profile cold \
    --cases "$id" --json "$OUT_DIR/cold-$id.json"
done

echo "[corpus] 冷态 P 组批处理：同一进程预热，用于和暖态做选字次数/耗时对比"
run_eval "$(new_home)" --corpus-eval --csv "$CSV" --profile cold-batch \
  --cases P01,P02,P03,P04,P05,P06,P07,P08 --json "$OUT_DIR/cold-batch-P.json"

echo "[corpus] 暖态：W01–W04 各确认 3 次，再跑 P 与 C/M 对照"
run_eval "$(new_home)" --corpus-eval --csv "$CSV" --profile warm \
  --json "$OUT_DIR/warm.json"

echo "[corpus] 留出集：独立语料冷态（不参与调参）"
run_eval "$(new_home)" --corpus-eval --csv "$HOLDOUT_CSV" --profile cold \
  --json "$HOLDOUT_DIR/holdout-cold.json"

echo "[corpus] 留出集：修正轨（首选直上 → 真实退格 + 重输，逐键计修正键）"
run_eval "$(new_home)" --corpus-eval --csv "$HOLDOUT_CSV" --profile corrective \
  --correction-track --json "$HOLDOUT_DIR/holdout-corrective.json"

echo "[corpus] 留出集报告"
"$BIN" --corpus-holdout-report --runs-dir "$HOLDOUT_DIR" \
  --md "$HOLDOUT_MD" --json "$HOLDOUT_JSON"

echo "[corpus] 合并分层报告"
"$BIN" --corpus-report --runs-dir "$OUT_DIR" \
  --md "$REPORT_MD" --json "$REPORT_JSON"

echo "[corpus] 完成：${REPORT_MD}、${HOLDOUT_MD}"
