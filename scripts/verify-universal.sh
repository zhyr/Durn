#!/bin/bash
# 架构门禁：校验随包分发的每个可执行文件都是 universal (arm64 + x86_64)。
#
# 依据 Apple 官方：
#   · 《Building a universal macOS binary》—— 以 universal binary 构建并分发，
#     Apple 芯片与 Intel Mac 都原生运行；
#   · developer.apple.com/news/?id=w5ngl9k2 —— macOS 26.4+ 对依赖 Rosetta 的
#     App 弹「需要更新 App」通知，macOS 27 是最后一版支持 Rosetta，
#     此后 Intel-only App 在 Apple 芯片上无法运行；
#   · support.apple.com/102527 —— 通知里的「macOS 28」与「开发者网站上可能有
#     适用于 Apple 芯片的更新」措辞即出自此处。
#
# 输入法还有一层特殊性：IMK 输入法 bundle 由宿主进程加载，宿主是 arm64 原生时
# 不会为了一个 x86_64 插件把整个 App 降级到 Rosetta，因此缺 arm64 slice 的后果
# 比普通 App 更严重（候选窗不可见 / 输入源不可用），不能靠 Rosetta 兜底。
#
# 用法：verify-universal.sh <binary> [binary ...]
set -euo pipefail

[[ $# -gt 0 ]] || { echo "FAIL: 至少需要一个待校验的二进制路径" >&2; exit 1; }

failed=0
for binary in "$@"; do
  if [[ ! -f "$binary" ]]; then
    echo "FAIL: 缺少可执行文件 $binary" >&2
    failed=1
    continue
  fi
  if ! info="$(lipo -info "$binary" 2>&1)"; then
    echo "FAIL: 无法读取架构 $binary: $info" >&2
    failed=1
    continue
  fi
  # macOS BSD grep 不支持 \| 交替；分开判断，并且不把 uname -m 当证据。
  if ! (printf '%s' "$info" | grep -q 'arm64') ||
     ! (printf '%s' "$info" | grep -q 'x86_64'); then
    echo "FAIL: $binary 不是 universal binary → $info" >&2
    failed=1
  else
    echo "OK  : $(basename "$binary") → arm64 + x86_64"
  fi
done

if [[ "$failed" -ne 0 ]]; then
  echo "FAIL: 存在单架构产物，禁止打包 / 发布。用 DURN_ARCHS=\"arm64 x86_64\" 重新构建。" >&2
  exit 1
fi
echo "PASS: $# 个可执行文件均为 universal binary"
