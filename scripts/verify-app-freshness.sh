#!/bin/bash
# 交付新鲜度门禁：`dist/Durn.app` 内的主二进制必须与刚构建出的 `durn-imk`
# 逐字节一致，否则用户安装到的是旧内核（候选策略、词典、bug 修复全都不生效）。
#
# 根因背景（2026-12-02 实测）：test-all.sh 第 1 步只跑 build-dev.sh 构建 CLI，
# 从不重建 Durn.app；结果 durn-imk 已是新内核（含正字法 / Rime algebra），
# 而 dist/Durn.app/Contents/MacOS/Durn 还是当天 06:26 的旧版，两者 hash 不同。
# 全量门禁 21 步全绿，但交付物与源码脱钩——这是假通过，必须门禁拦截。
#
# release 流程（DURN_REUSE_APP=1）复用已完成签名/公证的 app，跳过本门禁，
# 因为那条路径的 app 是被有意保留的已签名产物，不应被开发构建覆盖。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "${DURN_REUSE_APP:-0}" == "1" ]]; then
  echo "SKIP: release 流程复用已签名 app，不做新鲜度校验"
  exit 0
fi

APP_BINARY="$ROOT_DIR/dist/Durn.app/Contents/MacOS/Durn"
CLI_BINARY="$ROOT_DIR/.build/manual/bin/durn-imk"

for binary in "$APP_BINARY" "$CLI_BINARY"; do
  if [[ ! -f "$binary" ]]; then
    echo "FAIL: 缺少可执行文件 $binary（先跑 build-app.sh）" >&2
    exit 1
  fi
done

# 不能直接 hash 比对：ad-hoc/Developer ID 签名会改写二进制末尾的 CodeDirectory，
# 因此 app 内 Durn 与 durn-imk 的原始 hash 必然不同。正确口径是 build-app.sh 在
# 签名前写入 bundle 的源二进制 hash stamp。
STAMP="$ROOT_DIR/dist/Durn.app/Contents/Resources/.durn-source-hash"
if [[ ! -f "$STAMP" ]]; then
  echo "FAIL: 交付 app 缺少源二进制 hash stamp（旧版 build-app.sh 产物，必须重建）" >&2
  exit 1
fi
app_src_hash="$(tr -d '[:space:]' < "$STAMP")"
cli_hash="$(shasum -a 256 "$CLI_BINARY" | awk '{print $1}')"

if [[ "$app_src_hash" != "$cli_hash" ]]; then
  echo "FAIL: 交付 app 内核已过期" >&2
  echo "  app 构建时的源 hash : $app_src_hash" >&2
  echo "  当前 durn-imk hash  : $cli_hash" >&2
  echo "  → test-all 跑了 build-dev 但没重建 app，用户将装到不含最新策略的旧输入法" >&2
  echo "  → 修复：把 build-app.sh 纳入门禁构建步骤" >&2
  exit 1
fi

# 部署目标一致性：app 主二进制的 minos 必须与 CLI 目标（DURN_MACOS_TARGET）一致。
# C++/C 模块若漏设 -mmacosx-version-min，会用 SDK 默认（本机 26.0），
# 链接到 minos 12.0 的 Swift 产物时产生「built for newer macOS」警告，
# 且一旦内核用到高版本 API，在 12.x 机器上会运行时崩溃。
target="${DURN_MACOS_TARGET:-12.0}"
app_minos="$(vtool -show-build "$APP_BINARY" 2>/dev/null | grep -m1 -i minos | awk '{print $2}' || true)"
if [[ -z "$app_minos" ]]; then
  echo "FAIL: 无法读取 app 的 minos（vtool 不可用或二进制损坏）" >&2
  exit 1
fi
# 允许 patch 位一致即可（12.0 vs 12.1 视为同代），主版本必须相同。
app_major="${app_minos%%.*}"
target_major="${target%%.*}"
if [[ "$app_major" != "$target_major" ]]; then
  echo "FAIL: app 最低系统版本 $app_minos 与目标 $target 不一致" >&2
  exit 1
fi

echo "PASS: 交付 app 与最新 durn-imk 同源 (sha256=${cli_hash:0:12}), minos=$app_minos"
