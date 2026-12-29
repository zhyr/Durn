#!/bin/bash
# 语音 / 键盘交接回归：真实 DurnInputController 键路由 + 带 UTF-16 选区 / marked range
# 的宿主模型，可控 ASR 后端（continuation，不 sleep），覆盖正常交接、快速交接、
# 光标中间插入、跨字段、会话竞争与边界按键。
# 必须隔离 HOME：控制器会读写真实学习数据。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_replay_cli

mkdir -p "$ROOT_DIR/dist"
ISOLATED_HOME="$(mktemp -d "${TMPDIR:-/tmp}/durn-voice-handoff.XXXXXX")"
trap 'rm -rf "$ISOLATED_HOME"' EXIT
mkdir -p "$ISOLATED_HOME/Library/Application Support/Durn"

CFFIXED_USER_HOME="$ISOLATED_HOME" "$BIN_DIR/durn-replay" \
  --voice-handoff \
  --json "$ROOT_DIR/dist/voice-handoff-report.json" \
  "$@"
