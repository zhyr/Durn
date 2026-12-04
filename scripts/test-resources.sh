#!/bin/bash
# 资源占用与连续输入延迟：分阶段内存 footprint/RSS + 每键/上屏 p50/p90/p95/p99。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnReplayCLI durn-replay \
  DurnRuntime DurnSession DurnStorage DurnCore DurnEngines DurnProtocol

mkdir -p "$ROOT_DIR/dist"
DURN_PROJECT_ROOT="$ROOT_DIR" exec "$BIN_DIR/durn-replay" \
  --resources "${1:-40}" \
  --json "$ROOT_DIR/dist/resource-report.json"
