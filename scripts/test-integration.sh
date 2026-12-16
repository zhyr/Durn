#!/bin/bash
# 集成测试：部署/回滚、真实 UDS 往返、真实 durn-core-service 子进程。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_executable DurnCoreService durn-core-service \
  DurnRuntime DurnIPC DurnStorage DurnSession DurnCore DurnEngines DurnProtocol
build_test_binary durn-tests-integration \
  DurnRuntime DurnSession DurnIPC DurnStorage DurnCore DurnEngines DurnProtocol \
  DurnInputService DurnSync DurnPlugins \
  -- tests/Integration tests/TestSupport

export DURN_CORE_SERVICE_BIN="$BIN_DIR/durn-core-service"
exec "$BIN_DIR/durn-tests-integration" "$@"
