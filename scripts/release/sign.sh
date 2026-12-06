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
  # 只签 app 不应被「pkg 签名身份缺失」阻断：两者是不同证书、不同阶段。
  # 完整发布链路由 check-config.sh --strict 统一要求两者齐备；这里只校验
  # app 阶段真正需要的东西，并把「钥匙串命中」从 warn 升级为 fail-fast。
  [[ -n "${DURN_SIGN_IDENTITY:-}" ]] || \
    durn_die "签名 app 需要 DURN_SIGN_IDENTITY（见 scripts/release/env.example）"
  durn_require_cmd codesign
  durn_require_cmd security
  security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$DURN_SIGN_IDENTITY" || \
    durn_die "钥匙串里没有 app 签名身份: $DURN_SIGN_IDENTITY"
  [[ -d "$APP" ]] || durn_die "app 不存在: $APP"
  [[ -f "$ENTITLEMENTS" ]] || durn_die "缺少 entitlements: $ENTITLEMENTS"
  local resolved
  resolved="$(durn_codesign_identity "$DURN_SIGN_IDENTITY")"
  durn_log "Developer ID Application 签名: $DURN_SIGN_IDENTITY ($resolved)"
  # Durn.app 内除主可执行文件外，还有插件隔离 helper（Contents/MacOS/durn-plugin-worker）。
  # 辅助可执行文件必须先用同一身份与 entitlements 单独签名，再签外层 app；
  # 否则 helper 无签名，TCC 屏幕录制/麦克风权限也不会稳定归属 Durn。
  local helper="$APP/Contents/MacOS/durn-plugin-worker"
  if [[ -f "$helper" ]]; then
    codesign --force --sign "$resolved" \
      --options runtime --timestamp \
      --entitlements "$ENTITLEMENTS" \
      "$helper"
    codesign --verify --strict --verbose=2 "$helper"
  else
    durn_die "缺少插件隔离 helper: $helper"
  fi
  codesign --force --sign "$resolved" \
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
