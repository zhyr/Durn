#!/bin/bash
# Durn 构建公共函数。
# 本机 Command Line Tools 缺少 SwiftPM ManifestAPI 与 XCTest，因此提供基于 swiftc 的
# 可复现构建路径；模块边界与 Package.swift 保持一致。
#
# 架构（Apple 官方《Building a universal macOS binary》与 2026 年
# 《Upcoming changes to Rosetta support for Intel-based macOS apps》）：
#   仅 x86_64 的 app 在 Apple 芯片上必须经 Rosetta 转译；macOS 26.4+ 启动时会弹
#   「需要更新 App / 下个主要版本 macOS 28 中无法打开」，macOS 27 是最后一个
#   支持 Rosetta 的版本。官方要求：以 universal binary 构建并分发，
#   让 Apple 芯片与 Intel Mac 都原生运行。
#   实现：按 DURN_ARCHS 分别用 -target/-arch 编译，再用 lipo -create 合并；
#   静态库、命令行工具同样需要对应架构。默认就是双架构（打包必须），
#   本地调试可用 DURN_ARCHS="$(uname -m)" 缩到单架构加速。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${DURN_BUILD_DIR:-$ROOT_DIR/.build/manual}"
BIN_DIR="$BUILD_ROOT/bin"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"

DURN_HOST_ARCH="$(uname -m)"
# 默认双架构：产物必须能在 Apple Silicon 与 Intel 上原生运行。
# 旧默认值 `uname -m` 让 Intel 构建机产出 x86_64-only 包，正是 K-025 的根因。
DURN_ARCHS="${DURN_ARCHS:-arm64 x86_64}"
DURN_MACOS_TARGET="${DURN_MACOS_TARGET:-12.0}"

# 这些变量由 use_arch 按当前架构重设；测试与打包脚本都通过它们取路径。
CURRENT_ARCH="$DURN_HOST_ARCH"
MODULE_DIR=""
LIB_DIR=""
OBJ_DIR=""
SWIFT_TARGET=""
SWIFT_FLAGS=()
SWIFT_OPT_FLAGS=()

if [[ "${DURN_RELEASE:-0}" == "1" ]]; then
  SWIFT_OPT_FLAGS=(-O -whole-module-optimization)
fi

log() { printf "[durn] %s\n" "$*"; }

# bash 3.2 (macOS 自带) 在 set -u 下展开空数组会报 unbound variable。
expand_array() { if [[ $# -gt 0 ]]; then printf '%s\n' "$@"; fi; }

## 切到指定架构：Swift module / 静态库 / 对象文件都放在独立的 arch 目录，
## 避免 arm64 与 x86_64 的 .swiftmodule、.o 相互覆盖。
use_arch() {
  local arch="$1"
  CURRENT_ARCH="$arch"
  SWIFT_TARGET="${arch}-apple-macos${DURN_MACOS_TARGET}"
  MODULE_DIR="$BUILD_ROOT/modules/$arch"
  LIB_DIR="$BUILD_ROOT/lib/$arch"
  OBJ_DIR="$BUILD_ROOT/obj/$arch"
  SWIFT_FLAGS=(-sdk "$SDK_PATH" -target "$SWIFT_TARGET" \
    -module-cache-path "$BUILD_ROOT/module-cache/$arch" \
    -I "$MODULE_DIR" \
    -I "$ROOT_DIR/Sources/DurnEngineC/include" \
    -swift-version 5)
  mkdir -p "$MODULE_DIR" "$LIB_DIR" "$OBJ_DIR" "$BIN_DIR" "$BUILD_ROOT/module-cache/$arch"
}

require_toolchain() {
  command -v swiftc >/dev/null || { echo "swiftc not found" >&2; exit 127; }
  command -v ar >/dev/null || { echo "ar not found" >&2; exit 127; }
  command -v lipo >/dev/null || { echo "lipo not found" >&2; exit 127; }
}

build_module() {
  local name="$1"; shift || true
  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing module sources: $src" >&2; exit 1; }

  local files=("$src"/*.swift)
  mkdir -p "$MODULE_DIR" "$OBJ_DIR/$name" "$LIB_DIR"

  log "module $name [$CURRENT_ARCH]"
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
  log "module $name (c) [$CURRENT_ARCH]"
  local objects=()
  for file in "$src"/*.c; do
    local object="$OBJ_DIR/$name/$(basename "${file%.c}").o"
    clang -arch "$CURRENT_ARCH" -mmacosx-version-min="$DURN_MACOS_TARGET" \
      -c "$file" -I "$src/include" -I "$ROOT_DIR/vendor/rime" \
      -fPIC -O2 -o "$object"
    objects+=("$object")
  done
  /usr/bin/libtool -static -o "$LIB_DIR/lib$name.a" "${objects[@]}"
}

# build_cpp_module <name>：编译 Sources/<name> 下的 C++17 源，头文件与 modulemap 位于 include/。
# 显式对象列表，不批量删除 .o：批量 rm 在受限环境会被安全钩子拦截，
# 而残留旧 .o 又会被通配符链进生产包。
build_cpp_module() {
  local name="$1"
  local src="$ROOT_DIR/Sources/$name"
  [[ -d "$src" ]] || { echo "missing c++ module sources: $src" >&2; exit 1; }

  mkdir -p "$MODULE_DIR" "$OBJ_DIR/$name" "$LIB_DIR"
  log "module $name (c++) [$CURRENT_ARCH]"
  local objects=()
  for file in "$src"/*.cpp; do
    local object="$OBJ_DIR/$name/$(basename "${file%.cpp}").o"
    # 必须显式设置最低部署目标：否则 clang++ 用 SDK 默认值（本机 26.0），
    # 链接到 minos 12.0 的 Swift 产物时产生「built for newer macOS」警告；
    # 一旦内核用到高版本 API，12.x 机器上会运行时崩溃。
    clang++ -arch "$CURRENT_ARCH" -mmacosx-version-min="$DURN_MACOS_TARGET" \
      -std=c++17 -O2 -fPIC -Wall -I "$src/include" \
      -c "$file" -o "$object"
    objects+=("$object")
  done
  /usr/bin/libtool -static -o "$LIB_DIR/lib$name.a" "${objects[@]}"
}

# 所有可执行 / 测试目标都要链入 C++ 运行时与原生引擎静态库。
NATIVE_LINK_ARGS=(-lDurnEngineC -lc++)

# 模块编译缓存：20 步门禁里每个测试脚本都会调 build_all_modules，
# 无缓存时重复编译 12 模块 × 2 架构，实测全量门禁耗时 27 分钟。
# 缓存键 = 所有源文件/头文件/构建脚本的最新 mtime + 架构集合。
# 任何输入变化都让缓存失效，避免旧二进制冒充新代码。
_MODULES_STAMP="$BUILD_ROOT/.modules-current"
_MODULES_ARCH_STAMP="$BUILD_ROOT/.modules-archs"

modules_are_current() {
  [[ -f "$_MODULES_STAMP" ]] || return 1
  local arch_key
  arch_key=$(echo "$DURN_ARCHS" | tr ' ' ',')
  [[ -f "$_MODULES_ARCH_STAMP" ]] || return 1
  [[ "$(cat "$_MODULES_ARCH_STAMP")" == "$arch_key" ]] || return 1

  local stamp_time
  stamp_time=$(stat -f %m "$_MODULES_STAMP" 2>/dev/null || echo 0)
  local f t
  while IFS= read -r f; do
    t=$(stat -f %m "$f" 2>/dev/null || echo 0)
    (( t > stamp_time )) && return 1
  done < <(find "$ROOT_DIR/Sources" -type f \
    \( -name '*.swift' -o -name '*.c' -o -name '*.cpp' -o -name '*.h' -o -name '*.modulemap' \) 2>/dev/null)
  t=$(stat -f %m "$ROOT_DIR/scripts/lib.sh" 2>/dev/null || echo 0)
  (( t > stamp_time )) && return 1

  # 关键库必须齐全，否则视为缓存不完整。
  local arch
  for arch in $DURN_ARCHS; do
    [[ -f "$BUILD_ROOT/lib/$arch/libDurnCore.a" ]] || return 1
    [[ -f "$BUILD_ROOT/lib/$arch/libDurnInputService.a" ]] || return 1
  done
  return 0
}

# build_all_modules：按依赖顺序编译全部库模块；每个架构独立目录。
build_all_modules() {
  if modules_are_current; then
    log "modules up to date, skip rebuild"
    use_arch "$DURN_HOST_ARCH"
    return 0
  fi
  local arch
  for arch in $DURN_ARCHS; do
    use_arch "$arch"
    log "architecture $arch ($SWIFT_TARGET)"
    build_cpp_module DurnEngineC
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
  done
  echo "$(echo "$DURN_ARCHS" | tr ' ' ',')" > "$_MODULES_ARCH_STAMP"
  touch "$_MODULES_STAMP"
  # 后续测试二进制固定链接本机架构的静态库。
  use_arch "$DURN_HOST_ARCH"
}

# build_executable <target-dir> <output-name> <dep1> <dep2> ... -- <extra swiftc flags...>
# 每个架构单独编译一次，再用 lipo 合成 universal；单架构时直接复制。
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

  # 内嵌进程身份：本地网络权限弹窗按「责任进程」的 bundle 名显示应用名。
  # 系统输入法守护进程 / 诊断 CLI 未从 .app 启动时，没有内嵌 plist 就会显示
  # "<unknown>"；这里把同一份身份写进 __TEXT,__info_plist，任何启动方式都能识别。
  local embedded_plist="$ROOT_DIR/packaging/embedded-Info.plist"
  [[ -f "$embedded_plist" ]] || { echo "missing embedded plist: $embedded_plist" >&2; exit 1; }
  local identity_args=(
    -Xlinker -sectcreate
    -Xlinker __TEXT
    -Xlinker __info_plist
    -Xlinker "$embedded_plist"
  )

  local slices=()
  local arch
  for arch in $DURN_ARCHS; do
    use_arch "$arch"
    local slice="$BUILD_ROOT/bin/slices/$arch/$output"
    mkdir -p "$(dirname "$slice")"
    log "executable $output [$arch]"
    swiftc "${src}"/*.swift \
      "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" \
      -L "$LIB_DIR" "${link_args[@]}" "${identity_args[@]}" "${extra[@]+"${extra[@]}"}" \
      -o "$slice"
    slices+=("$slice")
  done

  if [[ ${#slices[@]} -eq 1 ]]; then
    cp "${slices[0]}" "$BIN_DIR/$output"
  else
    log "lipo create $output (${slices[*]})"
    lipo -create -output "$BIN_DIR/$output" "${slices[@]}"
    lipo -info "$BIN_DIR/$output"
  fi
  chmod +x "$BIN_DIR/$output"
  use_arch "$DURN_HOST_ARCH"
}

# DurnReplayCLI 同时承载会话回放、生命周期回放与 bench，生命周期回放直接驱动
# DurnInputController，因此必须链接输入服务模块与 IMK/AppKit 等系统框架。
# 统一收口，避免 bench / resources / 门禁脚本各自维护依赖列表而漂移。
build_replay_cli() {
  build_executable DurnReplayCLI durn-replay \
    DurnInputService DurnSync DurnPlugins DurnRuntime DurnStorage DurnSession DurnCore DurnEngines DurnProtocol DurnIPC \
    -- -framework AppKit -framework InputMethodKit -framework Carbon -framework MultipeerConnectivity \
       -framework CoreBluetooth -framework CoreWLAN -framework CoreLocation
}

# build_test_binary <name> <dep...> -- <test source dirs...>
# 测试二进制只在本机架构运行，固定链接本机静态库。
build_test_binary() {
  local name="$1"; shift
  local deps=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    deps+=("$1"); shift
  done
  [[ $# -gt 0 && "$1" == "--" ]] && shift
  local dirs=("$@")

  use_arch "$DURN_HOST_ARCH"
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

  log "tests $name [$DURN_HOST_ARCH]"
  swiftc "${files[@]}" \
    "${SWIFT_FLAGS[@]}" "${SWIFT_OPT_FLAGS[@]+"${SWIFT_OPT_FLAGS[@]}"}" \
    -L "$LIB_DIR" "${link_args[@]}" \
    -framework AppKit -framework MultipeerConnectivity \
    -framework CoreBluetooth -framework CoreWLAN -framework CoreLocation \
    -framework Carbon \
    -o "$BIN_DIR/$name"
}

use_arch "$DURN_HOST_ARCH"
