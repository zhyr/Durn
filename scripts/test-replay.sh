#!/bin/bash
# 仿真输入日志重放：会话级用例目录 tests/replay/cases，报告写入 dist/replay-report.json；
# 控制器生命周期用例目录 tests/replay/lifecycle，报告写入 dist/replay-lifecycle-report.json。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_replay_cli

mkdir -p "$ROOT_DIR/dist"
"$BIN_DIR/durn-replay" \
  --cases "$ROOT_DIR/tests/replay/cases" \
  --json "$ROOT_DIR/dist/replay-report.json" \
  "$@"

LIFECYCLE_DIR="$ROOT_DIR/tests/replay/lifecycle"
if [[ -d "$LIFECYCLE_DIR" ]]; then
  # 控制器会读写真实学习数据：生命周期回放必须用 CFFIXED_USER_HOME 指向隔离目录。
  # 不隔离时 durn-replay 会直接拒绝执行，避免污染本机模型。
  ISOLATED_HOME="$(mktemp -d "${TMPDIR:-/tmp}/durn-lifecycle.XXXXXX")"
  trap 'rm -rf "$ISOLATED_HOME"' EXIT
  mkdir -p "$ISOLATED_HOME/Library/Application Support/Durn"
  CFFIXED_USER_HOME="$ISOLATED_HOME" "$BIN_DIR/durn-replay" \
    --lifecycle-cases "$LIFECYCLE_DIR" \
    --json "$ROOT_DIR/dist/replay-lifecycle-report.json" \
    "$@"
fi
