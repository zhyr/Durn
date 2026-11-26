#!/bin/bash
# Developer ID 签名：app 用 Developer ID Application + Hardened Runtime，pkg 用 Developer ID Installer。
# 所有身份只从 scripts/release/.env 读取，绝不硬编码或猜证书名。
#
#   ./scripts/release/sign.sh --app                       # 对 dist/Durn.app 签名
#   ./scripts/release/sign.sh --pkg in.pkg out.pkg       # 对组件/产品包签名
#   ./scripts/release/sign.sh --verify                    # 只校验现有产物签名
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
durn_init

APP="${DURN_APP_PATH:-$DURN_DIST_DIR/Durn.app}"
ENTITLEMENTS="$DURN_ROOT_DIR/packaging/entitlements.plist"

sign_app() {
  durn_require_signing_config
  [[ -d "$APP" ]] || durn_die "app 不存在: $APP"
  [[ -f "$ENTITLEMENTS" ]] || durn_die "缺少 entitlements: $ENTITLEMENTS"
  durn_log "Developer ID Application 签名: $DURN_SIGN_IDENTITY"
  # Durn.app 内只有一个主可执行文件（无嵌套 framework / helper），
  # 一次签名即可；--deep 与 entitlements 同用会污染嵌套签名，不使用。
  codesign --force --sign "$DURN_SIGN_IDENTITY" \
    --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  codesign --display --entitlements - "$APP" 2>/dev/null | grep -q "disable-library-validation" \
    || durn_warn "entitlements 里未检测到 disable-library-validation（可选 Rime 路径可能失效）"
  durn_log "app 签名完成（公证前 spctl 仍会拒绝，这是预期行为）"
}

sign_pkg() {
  local input="$1" output="$2"
  durn_require_signing_config
  [[ -f "$input" ]] || durn_die "pkg 不存在: $input"
  [[ "$input" != "$output" ]] || durn_die "输入与输出不能是同一个文件"
  durn_log "Developer ID Installer 签名: $DURN_PKG_SIGN_IDENTITY"
  rm -f "$output"
  productsign --sign "$DURN_PKG_SIGN_IDENTITY" "$input" "$output"
  pkgutil --check-signature "$output"
  durn_log "pkg 签名完成: $output"
}

case "${1:-}" in
  --app) sign_app ;;
  --pkg)
    [[ $# -ge 3 ]] || durn_die "用法: sign.sh --pkg <input.pkg> <output.pkg>"
    sign_pkg "$2" "$3"
    ;;
  --verify)
    [[ -d "$APP" ]] || durn_die "app 不存在: $APP"
    codesign --verify --deep --strict --verbose=2 "$APP"
    codesign -dv --verbose=4 "$APP" 2>&1 | grep -E "Authority|TeamIdentifier|Signature|Runtime Version|flags" || true
    for f in "$DURN_DIST_DIR"/*.pkg; do
      [[ -f "$f" ]] || continue
      echo "--- $(basename "$f")"
      pkgutil --check-signature "$f" 2>&1 | head -8 || true
    done
    ;;
  -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
  *) durn_die "未知参数: ${1:-}（--app / --pkg <in> <out> / --verify）" ;;
esac
