#!/bin/bash
# 全量验证：开发构建 → 单元测试 → 集成测试 → 仿真重放 → 候选窗口映射回归。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "== 1/5 build-dev =="
"$ROOT_DIR/scripts/build-dev.sh"

echo "== 2/5 unit tests =="
"$ROOT_DIR/scripts/test-unit.sh"

echo "== 3/5 integration tests =="
"$ROOT_DIR/scripts/test-integration.sh"

echo "== 4/5 replay =="
"$ROOT_DIR/scripts/test-replay.sh"

echo "== 5/5 candidate panel window regression =="
"$ROOT_DIR/scripts/test-panel.sh"

echo "== all checks passed =="
