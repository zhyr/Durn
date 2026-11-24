#!/bin/bash
# 系统级安装包：/Library/Input Methods/Durn.app + postinstall 注册输入源。
# 未签名版本仅用于本机验证；正式分发必须用 Developer ID 对 app 与 pkg 签名并公证（K-010）。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/dist/Durn.app"

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
PKG_ROOT="$ROOT_DIR/dist/pkgroot"
COMPONENT="$ROOT_DIR/dist/Durn-component.pkg"
PKG="$ROOT_DIR/dist/Durn-$VERSION-unsigned.pkg"
DISTRIBUTION="$ROOT_DIR/dist/Distribution-versioned.xml"

rm -rf "$PKG_ROOT" "$COMPONENT" "$PKG" "$DISTRIBUTION"
mkdir -p "$PKG_ROOT"
ditto "$APP" "$PKG_ROOT/Durn.app"
chmod +x "$ROOT_DIR/packaging/scripts/postinstall"

pkgbuild \
  --root "$PKG_ROOT" \
  --identifier com.durn.inputmethod.pkg \
  --version "$VERSION" \
  --install-location "/Library/Input Methods" \
  --component-plist "$ROOT_DIR/packaging/Durn-component.plist" \
  --scripts "$ROOT_DIR/packaging/scripts" \
  "$COMPONENT"

sed "s/@VERSION@/${VERSION}/" "$ROOT_DIR/packaging/Distribution" > "$DISTRIBUTION"
productbuild \
  --distribution "$DISTRIBUTION" \
  --package-path "$ROOT_DIR/dist" \
  "$PKG"

echo "pkg: $PKG"
pkgutil --payload-files "$COMPONENT"
