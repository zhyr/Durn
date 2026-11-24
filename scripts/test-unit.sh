#!/bin/bash
# 单元测试：编译全部库模块 + 最小测试运行器，直接驱动真实模块。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_test_binary durn-tests-unit \
  DurnRuntime DurnSession DurnIPC DurnStorage DurnCore DurnEngines DurnProtocol DurnInputService \
  -- tests/Unit tests/TestSupport

exec "$BIN_DIR/durn-tests-unit" "$@"
