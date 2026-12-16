#!/bin/bash
# 选中文字直译 vs 框选抓屏 + OCR 的真机对照：
# 启动一个真实窗口并选中英文，再让 durn-imk 读辅助功能选区 / 抓屏 OCR，
# 输出同一段文字的 p50、p95 与节省比例。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${DURN_IMK_BIN:-$ROOT_DIR/.build/manual/bin/durn-imk}"
WORKER="${DURN_PLUGIN_WORKER:-$ROOT_DIR/.build/manual/bin/durn-plugin-worker}"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }
[[ -x "$WORKER" ]] || { echo "FAIL: 缺少 $WORKER，请先运行 scripts/build-dev.sh" >&2; exit 1; }

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-ax-translation.XXXXXX")"
FIXTURE="$TMP_DIR/ax-selected-text-fixture"
FIXTURE_PID=""
cleanup() {
  code=$?
  if [[ -n "$FIXTURE_PID" ]]; then kill "$FIXTURE_PID" 2>/dev/null || true; fi
  rm -rf "$TMP_DIR"
  exit "$code"
}
trap cleanup EXIT

swiftc -O "$ROOT_DIR/scripts/ax-selected-text-fixture.swift" -o "$FIXTURE"

# 前台焦点可能被别的窗口抢走：最多重试三次，每次重新拉起选区窗口。
OUTPUT=""
PROBE_EXIT=1
for attempt in 1 2 3; do
  "$FIXTURE" &
  FIXTURE_PID=$!
  sleep 2
  set +e
  OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
    DURN_PLUGIN_WORKER="$WORKER" \
    DURN_DIAG_AX_PID="$FIXTURE_PID" \
    "$BIN" --diagnose-ax-translation 2>/dev/null)"
  PROBE_EXIT=$?
  set -e
  kill "$FIXTURE_PID" 2>/dev/null || true
  FIXTURE_PID=""
  if [[ $PROBE_EXIT -eq 0 ]]; then break; fi
  echo "第 $attempt 次没读到前台选区，重试…" >&2
  sleep 1
done

printf '%s\n' "$OUTPUT"
if [[ $PROBE_EXIT -ne 0 ]]; then
  echo "FAIL: 三次都没能在前台选区上跑通（请确认没有别的应用抢占焦点）" >&2
  exit 1
fi

check() {
  local pattern="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Eq "$pattern"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "两条路径没有同时跑通"
check '"axP50Ms"[[:space:]]*:[[:space:]]*[1-9]' "AX 直译没有耗时数据"
check '"ocrP50Ms"[[:space:]]*:[[:space:]]*[1-9]' "抓屏 + OCR 没有耗时数据"
check '"ocrTextMatched"[[:space:]]*:[[:space:]]*true' "OCR 读到的不是同一段文字"
check '"axTranslated"[[:space:]]*:[[:space:]]*"[^"]+' "AX 直译没有译文"
check '"ocrTranslated"[[:space:]]*:[[:space:]]*"[^"]+' "抓屏路径没有译文"
check '"selectedChars"[[:space:]]*:[[:space:]]*[1-9]' "没有读到真实选区"

AX_P50="$(printf '%s\n' "$OUTPUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["axP50Ms"])')"
OCR_P50="$(printf '%s\n' "$OUTPUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["ocrP50Ms"])')"
echo "PASS: 同一段文字 AX 直译 p50=${AX_P50}ms，抓屏 + OCR p50=${OCR_P50}ms"
