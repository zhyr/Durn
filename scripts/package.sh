#!/bin/bash
# 生产归档（未签名）：Durn.app + 辅助 CLI，zip + SHA256。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/dist/Durn.app"

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ARCH="$(uname -m)"
STAGE="$ROOT_DIR/dist/Durn-$VERSION"
ZIP_NAME="Durn-$VERSION-macos-$ARCH.zip"

rm -rf "$STAGE"
mkdir -p "$STAGE/bin"
ditto "$APP" "$STAGE/Durn.app"
cp "$ROOT_DIR/.build/manual/bin/durn-core-service" "$STAGE/bin/"
cp "$ROOT_DIR/.build/manual/bin/durn-data" "$STAGE/bin/"

rm -f "$ROOT_DIR/dist/$ZIP_NAME" "$ROOT_DIR/dist/$ZIP_NAME.sha256"
(
  cd "$ROOT_DIR/dist"
  ditto -c -k --sequesterRsrc --keepParent "Durn-$VERSION" "$ZIP_NAME"
  shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
)

echo "archive: $ROOT_DIR/dist/$ZIP_NAME"
cat "$ROOT_DIR/dist/$ZIP_NAME.sha256"
