#!/bin/bash
# Durn 构建公共函数。
# 本机 Command Line Tools 缺少 SwiftPM ManifestAPI 与 XCTest，因此提供基于 swiftc 的
# 可复现构建路径；模块边界与 Package.swift 保持一致。

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${DURN_BUILD_DIR:-$ROOT_DIR/.build/manual}"
MODULE_DIR="$BUILD_ROOT/modules"
LIB_DIR="$BUILD_ROOT/lib"
OBJ_DIR="$BUILD_ROOT/obj"
BIN_DIR="$BUILD_ROOT/bin"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"
SWIFT_TARGET="${DURN_SWIFT_TARGET:-$(uname -m)-apple-macos12.0}"
SWIFT_FLAGS=(-sdk "$SDK_PATH" -target "$SWIFT_TARGET" -I "$MODULE_DIR" \
  -I "$ROOT_DIR/Sources/DurnRimeC/include" -I "$ROOT_DIR/Sources/DurnEngineC/include" -swift-version 5)
SWIFT_OPT_FLAGS=()

if [[ "${DURN_RELEASE:-0}" == "1" ]]; then
  SWIFT_OPT_FLAGS=(-O -whole-module-optimization)
fi

log() { printf "[durn] %s\n" "$*"; }

# bash 3.2 (macOS 自带) 在 set -u 下展开空数组会报 unbound variable。
expand_array() { if [[ $# -gt 0 ]]; then printf '%s\n' "$@"; fi; }

require_toolchain() {
  command -v swiftc >/dev/null || { echo "swiftc not found" >&2; exit 127; }
  command -v ar >/dev/null || { echo "ar not found" >&2; exit 127; }
}

build_module() {
  local name="$1"; shift || true
  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing module sources: $src" >&2; exit 1; }

  local files=("$src"/*.swift)
  mkdir -p "$MODULE_DIR" "$OBJ_DIR/$name" "$LIB_DIR"

  log "module $name"
  swiftc -parse-as-library -emit-module -module-name "$name" \
    -emit-module-path "$MODULE_DIR/$name.swiftmodule" \
    "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" "${files[@]}"

  # 整模块一次编译（同模块内部类型可见），但不再 `rm -f ./*.o`：
  # 批量删除会在受限环境里被安全钩子拦截；残留旧 .o 则由下面的显式对象列表排除，
  # 不会被通配符一起链进生产包。
  (
    cd "$OBJ_DIR/$name"
    swiftc -parse-as-library -c -module-name "$name" "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" "${files[@]}"
  )
  local objects=()
  for file in "${files[@]}"; do
    objects+=("$OBJ_DIR/$name/$(basename "${file%.swift}").o")
  done
  /usr/bin/libtool -static -o "$LIB_DIR/lib$name.a" "${objects[@]}"
}

# build_c_module <name>：编译 Sources/<name> 下的 C 源文件，头文件与 module.modulemap 位于 include/。
build_c_module() {
  local name="$1"
  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing c module sources: $src" >&2; exit 1; }

  mkdir -p "$MODULE_DIR" "$OBJ_DIR/$name" "$LIB_DIR"
  rm -f "$OBJ_DIR/$name"/*.o

  log "module $name (c)"
  for file in "$src"/*.c; do
    clang -c "$file" -I "$src/include" -I "$ROOT_DIR/vendor/rime" \
      -fPIC -O2 -o "$OBJ_DIR/$name/$(basename "${file%.c}").o"
  done
  /usr/bin/libtool -static -o "$LIB_DIR/lib$name.a" "$OBJ_DIR/$name"/*.o
}

# build_cpp_module <name>：编译 Sources/<name> 下的 C++17 源，头文件与 modulemap 位于 include/。
# 显式对象列表，不批量删除 .o：批量 rm 在受限环境会被安全钩子拦截，
# 而残留旧 .o 又会被通配符链进生产包。
build_cpp_module() {
  local name="$1"
  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing c++ module sources: $src" >&2; exit 1; }

  mkdir -p "$MODULE_DIR" "$OBJ_DIR/$name" "$LIB_DIR"
  log "module $name (c++)"
  local objects=()
  for file in "$src"/*.cpp; do
    local object="$OBJ_DIR/$name/$(basename "${file%.cpp}").o"
    clang++ -std=c++17 -O2 -fPIC -Wall -I "$src/include" -c "$file" -o "$object"
    objects+=("$object")
  done
  /usr/bin/libtool -static -o "$LIB_DIR/lib$name.a" "${objects[@]}"
}

# 所有可执行 / 测试目标都要链入 C++ 运行时与原生引擎静态库。
NATIVE_LINK_ARGS=(-lDurnEngineC -lc++)

# build_all_modules：按依赖顺序编译全部库模块。测试与打包脚本复用同一顺序。
build_all_modules() {
  build_cpp_module DurnEngineC
  build_c_module DurnRimeC
  build_module DurnProtocol
  build_module DurnEngines
  build_module DurnStorage
  build_module DurnCore
  build_module DurnIPC
  build_module DurnSession
  build_module DurnRuntime
  build_module DurnPlugins
  build_module DurnSync
  build_module DurnInputService
}

# build_executable <target-dir> <output-name> <dep1> <dep2> ... -- <extra swiftc flags...>
build_executable() {
  local name="$1"; shift
  local output="$1"; shift
  local deps=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    deps+=("$1"); shift
  done
  [[ $# -gt 0 && "$1" == "--" ]] && shift
  local extra=("$@")

  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing executable sources: $src" >&2; exit 1; }
  mkdir -p "$BIN_DIR"

  local link_args=()
  for dep in "${deps[@]}"; do
    link_args+=("-l$dep")
  done
  link_args+=("${NATIVE_LINK_ARGS[@]}")

  log "executable $output"
  swiftc "${src}"/*.swift \
    "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" \
    -L "$LIB_DIR" "${link_args[@]}" "${extra[@]+"${extra[@]}"}" \
    -o "$BIN_DIR/$output"
}

# build_test_binary <name> <dep...> -- <test source dirs...>
build_test_binary() {
  local name="$1"; shift
  local deps=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    deps+=("$1"); shift
  done
  [[ $# -gt 0 && "$1" == "--" ]] && shift
  local dirs=("$@")

  mkdir -p "$BIN_DIR"
  local link_args=()
  for dep in "${deps[@]}"; do
    link_args+=("-l$dep")
  done
  link_args+=("${NATIVE_LINK_ARGS[@]}")

  local files=()
  for dir in "${dirs[@]}"; do
    while IFS= read -r file; do files+=("$file"); done < <(find "$ROOT_DIR/$dir" -name "*.swift" | sort)
  done
  [[ ${#files[@]} -gt 0 ]] || { echo "no test sources" >&2; exit 1; }

  log "tests $name"
  swiftc "${files[@]}" \
    "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" \
    -L "$LIB_DIR" "${link_args[@]}" \
    -framework AppKit -framework MultipeerConnectivity \
    -o "$BIN_DIR/$name"
}
