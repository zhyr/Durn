#!/bin/bash
# 性能基准：真实 SQLite/FTS5/会话链路，默认 200 次迭代。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnReplayCLI durn-replay \
  DurnRuntime DurnSession DurnStorage DurnCore DurnEngines DurnProtocol

mkdir -p "$ROOT_DIR/dist"
exec "$BIN_DIR/durn-replay" \
  --bench "${1:-200}" \
  --json "$ROOT_DIR/dist/bench-report.json"
