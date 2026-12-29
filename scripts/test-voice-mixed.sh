#!/bin/bash
# 中英混输后处理评测：同一份合成语料、同一台机器，对比 v0.1.41 口径与当前口径。
# 语料只覆盖「识别结果 → 上屏文本」的后处理链路，不冒充设备端识别率。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
build_all_modules
build_replay_cli

mkdir -p "$ROOT_DIR/dist"
"$BIN_DIR/durn-replay" \
  --asr-mixed-eval "$ROOT_DIR/tests/data/voice-mixed-corpus.json" \
  --json "$ROOT_DIR/dist/voice-mixed-eval.json" \
  "$@"
