#!/bin/bash
# 组装可运行的 Durn.app（InputMethodKit 输入法），并做 ad-hoc 签名与校验。
# 注意：未签名 / ad-hoc 签名只适合本机开发验证，不满足正式分发要求。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_toolchain
"$ROOT_DIR/scripts/build-dev.sh"

APP="$ROOT_DIR/dist/Durn.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/durn-imk" "$APP/Contents/MacOS/Durn"
cp "$ROOT_DIR/packaging/Info.plist" "$APP/Contents/Info.plist"
# 传统形态用 tsInputMethodIconFileKey=Durn.png 指向 Resources 里的图标
cp "$ROOT_DIR/docs/启椟Durn.png" "$APP/Contents/Resources/Durn.png"
chmod +x "$APP/Contents/MacOS/Durn"

plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"

log "app bundle ready: $APP"
