#!/bin/bash
# 生产归档（未签名）：Durn.app + 辅助 CLI，zip + SHA256。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/release/common.sh"
durn_init
APP="$ROOT_DIR/dist/Durn.app"

# 每次归档都重新构建：只在 app 不存在时构建会把上一轮的二进制打进新 zip。
# 同时保证 .build/manual/bin 下的三个辅助 CLI 存在（缓存被清理后也能工作）。
# 发布链路（release.sh）传 DURN_REUSE_APP=1：复用已签名/已 staple 的 app，
# 重建会用 ad-hoc 二进制覆盖 Developer ID 签名与公证 ticket。
if [[ "${DURN_REUSE_APP:-0}" != "1" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi
codesign --verify --strict "$APP" >/dev/null 2>&1 || { echo "app signature invalid" >&2; exit 1; }

VERSION="$DURN_VERSION"
# 归档名由**产物实际架构**决定，不再用 uname -m 冒充（K-025）。
# 同时把 zip 里的三个辅助 CLI 一并纳入门禁：它们随包分发，缺 arm64 slice
# 同样会让 Apple Silicon 用户在 Rosetta 下看到告警。
APP_BINARY="$APP/Contents/MacOS/Durn"
CLI_BINARIES=(
  "$ROOT_DIR/.build/manual/bin/durn-core-service"
  "$ROOT_DIR/.build/manual/bin/durn-data"
  "$ROOT_DIR/.build/manual/bin/durn-replay"
)
"$ROOT_DIR/scripts/verify-universal.sh" "$APP_BINARY" "${CLI_BINARIES[@]}"
ARCH="$(durn_arch_label "$APP_BINARY")"
STAGE="$ROOT_DIR/dist/Durn-$VERSION"
ZIP_NAME="Durn-$VERSION-macos-$ARCH.zip"

rm -rf "$STAGE"
mkdir -p "$STAGE/bin"
ditto "$APP" "$STAGE/Durn.app"
for tool in durn-core-service durn-data durn-replay; do
  binary="$ROOT_DIR/.build/manual/bin/$tool"
  [[ -x "$binary" ]] || { echo "missing CLI: $tool" >&2; exit 1; }
  cp "$binary" "$STAGE/bin/"
done

rm -f "$ROOT_DIR/dist/$ZIP_NAME" "$ROOT_DIR/dist/$ZIP_NAME.sha256"
(
  cd "$ROOT_DIR/dist"
  ditto -c -k --sequesterRsrc --keepParent "Durn-$VERSION" "$ZIP_NAME"
  shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
)

echo "archive: $ROOT_DIR/dist/$ZIP_NAME"
cat "$ROOT_DIR/dist/$ZIP_NAME.sha256"
