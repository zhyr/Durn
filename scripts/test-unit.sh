#!/bin/bash
# 单元测试：编译全部库模块 + 最小测试运行器，直接驱动真实模块。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
# 原生引擎单测直接读真实 DDB，先确保 Rust 编译器产出词库。
"$ROOT_DIR/scripts/build-dict.sh"
# 额外产出「仅 Durn 自有 574 条」的精简词库：用于回归「候选不足时的拼音
# 原样上屏位」这一行为，避免它随默认大词库的合并而失去测试覆盖。
TOOL="$ROOT_DIR/tools/durn-dictc/target/release/durn-dictc"
if [[ -x "$TOOL" ]]; then
  "$TOOL" --input "$ROOT_DIR/assets/durn-base.tsv" --format tsv \
    --output "$ROOT_DIR/dist/durn-minimal.ddb" --verify >/dev/null
fi
build_all_modules
# K-040：图标单测要读与打包产物同一份 dist/icons 资源，诊断脚本已有相同约定。
export DURN_PROJECT_ROOT="$ROOT_DIR"
build_test_binary durn-tests-unit \
  DurnRuntime DurnSession DurnIPC DurnStorage DurnCore DurnEngines DurnProtocol DurnInputService DurnSync DurnPlugins \
  -- tests/Unit tests/TestSupport

exec "$BIN_DIR/durn-tests-unit" "$@"
