#!/bin/bash
# 全量验证：开发构建 → 单元测试 → 集成测试 → 仿真重放。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "== 1/4 build-dev =="
"$ROOT_DIR/scripts/build-dev.sh"

echo "== 2/4 unit tests =="
"$ROOT_DIR/scripts/test-unit.sh"

echo "== 3/4 integration tests =="
"$ROOT_DIR/scripts/test-integration.sh"

echo "== 4/4 replay =="
"$ROOT_DIR/scripts/test-replay.sh"

echo "== all checks passed =="
