#!/bin/bash
# 构建 Android 端词典资产（mobile/android/app/src/main/assets/durn-base.ddb）。
#
# 复用 scripts/build-dict.sh 的语料清单与 stamp 缓存机制，只是：
#   - 固定 tier <= 1（移动端不打包 tier2 扩展词库，控制 APK 体积与首启加载）；
#   - 输出到 .build/mobile-dict，再在内容变化时原子替换到 assets。
# 这样 assets 里的 DDB 不再靠手工复制，领域词（assets/domains/*.tsv 与
# assets/office-domain.tsv，均为 tier1）随清单自动内置。
#
# 环境变量：DURN_MOBILE_LEXICON_TIER 覆盖移动端语料层级（默认 1）；
# 其余透传 build-dict.sh（DURN_FORCE_DICT / DURN_SKIP_FETCH 等）。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ASSET_DIR="$ROOT_DIR/mobile/android/app/src/main/assets"
ASSET="$ASSET_DIR/durn-base.ddb"
BUILD_DIR="$ROOT_DIR/.build/mobile-dict"
TIER="${DURN_MOBILE_LEXICON_TIER:-1}"

mkdir -p "$BUILD_DIR" "$ASSET_DIR"

DURN_LEXICON_TIER="$TIER" \
DURN_DICT_OUTPUT="$BUILD_DIR/durn-base.ddb" \
DURN_DICT_STATS="$BUILD_DIR/durn-base.sources.json" \
DURN_DICT_STAMP="$BUILD_DIR/.durn-dict-stamp" \
  "$ROOT_DIR/scripts/build-dict.sh"

if [[ ! -f "$BUILD_DIR/durn-base.ddb" ]]; then
  echo "[mobile-assets] 缺少编译产物 $BUILD_DIR/durn-base.ddb" >&2
  exit 1
fi
if [[ -f "$ASSET" ]] && cmp -s "$BUILD_DIR/durn-base.ddb" "$ASSET"; then
  echo "[mobile-assets] 词典未变化，复用 $ASSET"
  exit 0
fi

TEMP="$ASSET.tmp.$$"
trap 'rm -f "$TEMP"' EXIT
cp "$BUILD_DIR/durn-base.ddb" "$TEMP"
mv -f "$TEMP" "$ASSET"
trap - EXIT
echo "[mobile-assets] 已更新 ${ASSET}（tier <= ${TIER}，$(du -h "$ASSET" | cut -f1)）"
