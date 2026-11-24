#!/bin/bash
# 仿真输入日志重放：用例目录 tests/replay/cases，报告写入 dist/replay-report.json。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnReplayCLI durn-replay \
  DurnRuntime DurnSession DurnStorage DurnCore DurnEngines DurnProtocol

mkdir -p "$ROOT_DIR/dist"
exec "$BIN_DIR/durn-replay" \
  --cases "$ROOT_DIR/tests/replay/cases" \
  --json "$ROOT_DIR/dist/replay-report.json" \
  "$@"
