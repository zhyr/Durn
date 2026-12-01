#!/bin/bash
# 发布配置体检：只输出「已配置 / 缺失」，绝不打印密钥、密码或 .p8 内容。
#   ./scripts/release/check-config.sh            # 体检
#   ./scripts/release/check-config.sh --strict   # 签名 + 公证全必需，缺一即失败
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
durn_init

STRICT=0
[[ "${1:-}" == "--strict" ]] && STRICT=1

echo "=== Durn 发布配置体检 ==="
echo "版本真源 : scripts/VERSION = $DURN_VERSION"
echo "构建号   : $DURN_BUILD_NUMBER"
echo "Git 提交 : $DURN_GIT_COMMIT"
echo "渠道     : $DURN_CHANNEL"
echo ".env     : $([[ "$DURN_ENV_LOADED" == 1 ]] && echo '已加载' || echo '未创建（复制 env.example）')"

echo
echo "--- 1. 代码签名身份 ---"
durn_env_state DURN_SIGN_IDENTITY
durn_env_state DURN_PKG_SIGN_IDENTITY
durn_env_state DURN_TEAM_ID

echo
echo "--- 2. Apple 公证认证（三选一）---"
durn_env_state DURN_NOTARY_PROFILE
durn_env_state APPLE_ID
durn_env_state APPLE_TEAM_ID
durn_env_state APPLE_APP_SPECIFIC_PASSWORD
durn_env_state APPLE_API_KEY
durn_env_state APPLE_API_ISSUER
durn_env_state APPLE_API_KEY_PATH
if [[ -n "${APPLE_API_KEY_PATH:-}" ]]; then
  if [[ -f "$APPLE_API_KEY_PATH" ]]; then echo "  .p8 文件                      [存在]"
  else echo "  .p8 文件                      [缺失: $APPLE_API_KEY_PATH]"; fi
fi

echo
echo "--- 3. 更新源与社区入口 ---"
durn_env_state DURN_UPDATE_FEED_URL
durn_env_state DURN_DOWNLOAD_BASE_URL
durn_env_state DURN_DOWNLOAD_URL
durn_env_state DURN_RELEASE_NOTES_URL
durn_env_state DURN_COMMUNITY_URL
durn_env_state DURN_SUPPORT_URL
durn_env_state DURN_FEEDBACK_URL

echo
echo "--- 4. 发布通道（可选）---"
durn_env_state DURN_GITHUB_REPO
durn_env_state DURN_PUBLISH_COMMAND

echo
echo "--- 5. 飞书版本表（版本更新管理）---"
durn_load_feishu_env
durn_env_state FEISHU_APP_ID
durn_env_state FEISHU_APP_SECRET
durn_env_state FEISHU_BITABLE_TOKEN
durn_env_state FEISHU_VERSION_TABLE_ID
if durn_feishu_configured; then
  echo "  .feishu.env                    [已加载]；连通性: ./scripts/release/feishu.sh check"
else
  echo "  .feishu.env                    [缺失或不完整]；客户端将只能用 appcast 兜底"
fi

echo
echo "--- 6. 本机工具链 ---"
for tool in codesign productsign pkgbuild productbuild xcrun ditto gh; do
  if command -v "$tool" >/dev/null 2>&1; then printf '  %-16s [可用]\n' "$tool"
  else printf '  %-16s [缺失]\n' "$tool"; fi
done
if xcrun --find notarytool >/dev/null 2>&1; then printf '  %-16s [可用]\n' "notarytool"
else printf '  %-16s [缺失]\n' "notarytool"; fi
if [[ -n "${DURN_SIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$DURN_SIGN_IDENTITY"; then
    printf '  %-16s [钥匙串命中]\n' "app 证书"
  else
    printf '  %-16s [钥匙串未命中]\n' "app 证书"
  fi
fi

echo
MISSING=0
if [[ "$STRICT" == 1 ]]; then
  durn_has_signing_identity || { durn_warn "缺少签名身份"; MISSING=1; }
  if ! durn_notary_auth_args >/dev/null 2>&1; then MISSING=1; fi
  [[ "$MISSING" == 0 ]] || durn_die "配置不完整：请把 scripts/release/.env 里对应项填好后再发布"
  durn_log "STRICT PASS：签名与公证所需的配置齐备"
else
  if [[ "$DURN_ENV_LOADED" != 1 ]]; then
    durn_warn "尚未创建 .env —— 当前只能产出 ad-hoc 未签名包"
  fi
  # 常见半配置状态：填了 Apple 凭据但没填签名证书；此时提交公证必然 Invalid。
  if ! durn_has_signing_identity && durn_notary_auth_args >/dev/null 2>&1; then
    durn_warn "公证凭据已配置，但签名身份缺失：请先填 DURN_SIGN_IDENTITY / DURN_PKG_SIGN_IDENTITY，否则提交会被 Apple 判为 Invalid"
    echo "  查看本机证书: security find-identity -v -p codesigning"
  fi
  durn_log "体检完成（非 strict：未配置项不会阻断 ad-hoc 打包）"
fi
