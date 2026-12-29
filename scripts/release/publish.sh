#!/bin/bash
# 发布 appcast.json + 安装包到你配置的位置。两种方式可同时启用；都没配就只打印指引。
#
#   DURN_GITHUB_REPO="owner/repo"   → gh release create/upload（tag v$VERSION）
#   DURN_PUBLISH_COMMAND="..."      → 自定义上传命令，占位符 {appcast} {pkg} {zip} {version} {checksums}
#
# 唯一合法的 Release 目标是公开仓 haxitag/durn：私有主仓 zhyr/Durn 的 Release 对外不可见，
# 在那里发布等于没发。未配置 DURN_GITHUB_REPO 时默认走公开仓，并拒绝指向私有主仓。
#
# 注意：appcast.json 必须可被客户端通过 DURN_UPDATE_FEED_URL 访问，否则「检查更新」不通。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
durn_init

DURN_PRIVATE_REPO="zhyr/Durn"
if [[ -z "${DURN_GITHUB_REPO:-}" ]]; then
  DURN_GITHUB_REPO="haxitag/durn"
  durn_log "DURN_GITHUB_REPO 未配置，使用公开仓 $DURN_GITHUB_REPO"
fi
if [[ "$DURN_GITHUB_REPO" == "$DURN_PRIVATE_REPO" ]]; then
  durn_die "Release 必须发到公开仓 haxitag/durn；$DURN_PRIVATE_REPO 是私有主仓，对外不可见"
fi

ZIP="$(durn_release_zip)" || durn_die "缺少 zip 产物（先运行 scripts/package.sh）"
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
  # 更新说明固定取 scripts/release/notes/<version>.md；缺文件才退回 GitHub 自动生成，
  # 避免公开仓的历史是「按文件创建时间」重建的提交，自动说明变成一堆 chore 噪音。
  NOTES="$SCRIPT_DIR/notes/$DURN_VERSION.md"
  NOTES_ARGS=(--generate-notes)
  if [[ -f "$NOTES" ]]; then
    NOTES_ARGS=(--notes-file "$NOTES")
  else
    durn_warn "缺少更新说明 $NOTES，改用自动生成"
  fi
  durn_log "GitHub Release: $DURN_GITHUB_REPO $TAG"
  if gh release view "$TAG" --repo "$DURN_GITHUB_REPO" >/dev/null 2>&1; then
    gh release edit "$TAG" --repo "$DURN_GITHUB_REPO" "${NOTES_ARGS[@]}"
    gh release upload "$TAG" "$APPCAST" "$PKG" "$ZIP" "$SUMS" --clobber --repo "$DURN_GITHUB_REPO"
  else
    gh release create "$TAG" "$APPCAST" "$PKG" "$ZIP" "$SUMS" \
      --repo "$DURN_GITHUB_REPO" --title "启椟 Durn $TAG" "${NOTES_ARGS[@]}"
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
