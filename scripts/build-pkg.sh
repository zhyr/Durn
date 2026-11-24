#!/bin/bash
# 未签名安装包：安装到 /Library/Input Methods/Durn.app。
# 正式分发必须使用 Developer ID 证书对 app 与 pkg 签名并公证。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/dist/Durn.app"

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
PKG_ROOT="$ROOT_DIR/dist/pkgroot"
PKG="$ROOT_DIR/dist/Durn-$VERSION-unsigned.pkg"

rm -rf "$PKG_ROOT"
mkdir -p "$PKG_ROOT/Library/Input Methods"
ditto "$APP" "$PKG_ROOT/Library/Input Methods/Durn.app"

rm -f "$PKG"
pkgbuild \
  --root "$PKG_ROOT" \
  --identifier com.durn.inputmethod.pkg \
  --version "$VERSION" \
  --install-location "/" \
  "$PKG"

echo "pkg: $PKG"
pkgutil --payload-files "$PKG"
