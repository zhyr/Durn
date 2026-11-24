#!/bin/bash
# 开发构建：按依赖顺序编译全部模块与可执行文件。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain

build_all_modules

# IMKServer 通过 Info.plist 的类名反射创建控制器。入口 main.swift 显式输出控制器类名，
# 保证静态归档中的控制器（及其 Rime 依赖）不会被链接器 dead-strip。
build_executable DurnIMK durn-imk DurnInputService DurnSession DurnCore DurnEngines DurnProtocol DurnIPC \
  -- -framework AppKit -framework InputMethodKit -framework Carbon
build_executable DurnCoreService durn-core-service DurnRuntime DurnIPC DurnStorage DurnSession DurnCore DurnEngines DurnProtocol
build_executable DurnReplayCLI durn-replay DurnRuntime DurnSession DurnStorage DurnCore DurnEngines DurnProtocol
build_executable DurnDataCLI durn-data DurnStorage DurnProtocol

log "build complete: $BIN_DIR"
