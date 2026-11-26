#!/bin/bash
# Apple 公证：notarytool submit --wait → stapler staple → stapler validate。
# 参考 DAGit scripts/macos/notarize.sh，按 Durn 的 app + pkg 双产物扩展。
#
# 认证三选一（scripts/release/.env）：
#   DURN_NOTARY_PROFILE / APPLE_API_KEY+ISSUER+KEY_PATH / APPLE_ID+TEAM_ID+专用密码
#
#   ./scripts/release/notarize.sh --app                    # zip → 提交 → staple 到 dist/Durn.app
#   ./scripts/release/notarize.sh --pkg in.pkg out.pkg    # 提交 pkg → staple 到 out.pkg
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
durn_init
durn_require_notarize_config

AUTH=()
while IFS= read -r arg; do AUTH+=("$arg"); done < <(durn_notary_auth_args)

notarize_app() {
  local app="${DURN_APP_PATH:-$DURN_DIST_DIR/Durn.app}"
  [[ -d "$app" ]] || durn_die "app 不存在: $app"
  require_developer_id_signature "$app"
  local submit="$DURN_DIST_DIR/Durn-$DURN_VERSION-notarize-submit.zip"
  rm -f "$submit"
  ditto -c -k --keepParent --sequesterRsrc "$app" "$submit"
  durn_log "提交 app 到 Apple 公证服务（可能等待数分钟）…"
  submit_and_check "$submit" "app"
  rm -f "$submit"
  durn_log "staple ticket -> $app"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl -a -vv -t execute "$app" 2>&1 | tail -6 || durn_warn "spctl 校验未通过（检查是否用 Developer ID 签名）"
  durn_log "app 公证完成"
}

# ad-hoc / 未签名 app 提交后一定是 Invalid，既浪费一次 Apple 提交又给出误导性错误。
require_developer_id_signature() {
  local app="$1"
  local detail
  detail="$(codesign -dv --verbose=4 "$app" 2>&1 || true)"
  [[ "$detail" == *"Developer ID Application"* ]] || \
    durn_die "app 未使用 Developer ID Application 签名（当前是 ad-hoc / 无签名）。公证要求 Developer ID + Hardened Runtime，请先运行 scripts/release/sign.sh --app"
}

# notarytool submit --wait 即使 status: Invalid 也可能返回 0；必须解析输出确认 Accepted。
submit_and_check() {
  local file="$1" label="$2"
  local log="$DURN_DIST_DIR/Durn-$DURN_VERSION-notarize-$label.log"
  if ! xcrun notarytool submit "$file" "${AUTH[@]}" --wait 2>&1 | tee "$log"; then
    durn_warn "notarytool 提交失败，日志: $log"
    exit 1
  fi
  if ! grep -q "status: Accepted" "$log"; then
    local submission_id
    submission_id="$(grep -m1 '  id: ' "$log" | awk '{print $2}')"
    durn_warn "公证未通过（status 不是 Accepted）。查看具体原因："
    echo "  xcrun notarytool log ${submission_id:-<id>} <认证参数>（认证参数见 .env，勿贴到日志里）"
    tail -12 "$log"
    exit 1
  fi
}

notarize_pkg() {
  local input="$1" output="$2"
  [[ -f "$input" ]] || durn_die "pkg 不存在: $input"
  pkgutil --check-signature "$input" 2>&1 | grep -q "Developer ID Installer" || \
    durn_die "pkg 未使用 Developer ID Installer 签名，请先运行 scripts/release/sign.sh --pkg"
  rm -f "$output"
  cp "$input" "$output"
  durn_log "提交 pkg 到 Apple 公证服务（可能等待数分钟）…"
  submit_and_check "$output" "pkg"
  durn_log "staple ticket -> $output"
  xcrun stapler staple "$output"
  xcrun stapler validate "$output"
  spctl -a -vv -t install "$output" 2>&1 | tail -6 || durn_warn "spctl install 校验未通过"
  durn_log "pkg 公证完成: $output"
}

case "${1:-}" in
  --preflight|--dry-run)
    # 只检查配置与签名前置条件，绝不向 Apple 提交（避免误触发一次真实公证）。
    require_developer_id_signature "${DURN_APP_PATH:-$DURN_DIST_DIR/Durn.app}"
    durn_log "preflight OK：认证齐备且 app 已用 Developer ID 签名"
    ;;
  --app) notarize_app ;;
  --pkg)
    [[ $# -ge 3 ]] || durn_die "用法: notarize.sh --pkg <input.pkg> <output.pkg>"
    notarize_pkg "$2" "$3"
    ;;
  -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
  *) durn_die "未知参数: ${1:-}（--app / --pkg <in> <out>）" ;;
esac
