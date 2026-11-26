#!/bin/bash
# 发布 appcast.json + 安装包到你配置的位置。两种方式可同时启用；都没配就只打印指引。
#
#   DURN_GITHUB_REPO="owner/repo"   → gh release create/upload（tag v$VERSION）
#   DURN_PUBLISH_COMMAND="..."      → 自定义上传命令，占位符 {appcast} {pkg} {zip} {version} {checksums}
#
# 注意：appcast.json 必须可被客户端通过 DURN_UPDATE_FEED_URL 访问，否则「检查更新」不通。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
durn_init

ARCH="$(uname -m)"
ZIP="$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-$ARCH.zip"
APPCAST="$DURN_DIST_DIR/appcast.json"
SUMS="$DURN_DIST_DIR/SHA256SUMS-$DURN_VERSION.txt"
PKG=""
for candidate in \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg" \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-signed.pkg" \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-unsigned.pkg"; do
  if [[ -f "$candidate" ]]; then PKG="$candidate"; break; fi
done

[[ -f "$APPCAST" ]] || durn_die "缺少 appcast.json，先运行 release.sh 或 make-appcast.sh"
[[ -f "$ZIP" ]] || durn_die "缺少 zip: $ZIP"
[[ -n "$PKG" ]] || durn_die "缺少 pkg 产物"

DID=0
if [[ -n "${DURN_GITHUB_REPO:-}" ]]; then
  durn_require_cmd gh
  TAG="v$DURN_VERSION"
  durn_log "GitHub Release: $DURN_GITHUB_REPO $TAG"
  if gh release view "$TAG" --repo "$DURN_GITHUB_REPO" >/dev/null 2>&1; then
    gh release upload "$TAG" "$APPCAST" "$PKG" "$ZIP" "$SUMS" --clobber --repo "$DURN_GITHUB_REPO"
  else
    gh release create "$TAG" "$APPCAST" "$PKG" "$ZIP" "$SUMS" \
      --repo "$DURN_GITHUB_REPO" --title "启椟 Durn $TAG" --generate-notes
  fi
  DID=1
fi

if [[ -n "${DURN_PUBLISH_COMMAND:-}" ]]; then
  CMD="$DURN_PUBLISH_COMMAND"
  CMD="${CMD//\{appcast\}/$APPCAST}"
  CMD="${CMD//\{pkg\}/$PKG}"
  CMD="${CMD//\{zip\}/$ZIP}"
  CMD="${CMD//\{version\}/$DURN_VERSION}"
  CMD="${CMD//\{checksums\}/$SUMS}"
  durn_log "执行自定义上传命令（来自 .env）"
  bash -c "$CMD"
  DID=1
fi

if [[ "$DID" == 0 ]]; then
  durn_warn "未配置 DURN_GITHUB_REPO / DURN_PUBLISH_COMMAND，未自动上传"
  echo "  请手动把以下文件上传到 DURN_UPDATE_FEED_URL 所在站点："
  echo "    $APPCAST"
  echo "    $PKG"
  echo "    $ZIP"
  echo "    $SUMS"
else
  durn_log "发布完成。确认 $DURN_UPDATE_FEED_URL 返回的是最新版 appcast.json"
fi
