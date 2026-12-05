#!/bin/bash
# Durn 发布公共层：版本真源、.env 加载、派生变量、日志与校验。
# 参考 DAGit 的 scripts/lib/common.sh / scripts/release/env.example 模式，
# 但按输入法的「app + pkg 双产物」做了扩展。
#
# 用法：source "$(dirname "$0")/common.sh" && durn_init
set -euo pipefail

DURN_ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DURN_VERSION_FILE="$DURN_ROOT_DIR/scripts/VERSION"
DURN_ENV_FILE="$DURN_ROOT_DIR/scripts/release/.env"
DURN_FEISHU_ENV_FILE="$DURN_ROOT_DIR/scripts/release/.feishu.env"
DURN_ENV_EXAMPLE="$DURN_ROOT_DIR/scripts/release/env.example"
DURN_DIST_DIR="$DURN_ROOT_DIR/dist"
DURN_PLIST_TEMPLATE="$DURN_ROOT_DIR/packaging/Info.plist"
DURN_GENERATED_SWIFT="$DURN_ROOT_DIR/Sources/DurnProtocol/DurnReleaseConfig.swift"

durn_log()  { printf '==> %s\n' "$*"; }
durn_warn() { printf '!!  %s\n' "$*" >&2; }
durn_die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
durn_require_cmd() { command -v "$1" >/dev/null 2>&1 || durn_die "缺少命令: $1"; }

## 每次打包构建把版本号尾号 +1（0.1.0 → 0.1.1），并刷新派生哈希。
## 只在正式打包入口调用一次，避免测试 / 诊断也推进版本。
durn_bump_patch_version() {
  local current major minor patch next
  current="$(tr -d '[:space:]' < "$DURN_VERSION_FILE")"
  IFS='.' read -r major minor patch <<< "$current"
  [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ && "$patch" =~ ^[0-9]+$ ]] \
    || durn_die "无法把版本号尾号 +1，当前: $current"
  next="$major.$minor.$((patch + 1))"
  printf '%s\n' "$next" > "$DURN_VERSION_FILE"
  DURN_VERSION="$next"
  DURN_VERSION_HASH="$(printf '%s|%s|%s' \
    "$DURN_VERSION" "$DURN_BUILD_NUMBER" "$DURN_GIT_COMMIT" | shasum -a 256 | cut -c1-8)"
  export DURN_VERSION DURN_VERSION_HASH
  durn_log "版本号已推进到 $DURN_VERSION"
}

## 产物架构标签：从 Mach-O 实际 slice 推断，绝不用 `uname -m` 冒充产物架构。
## 旧实现把构建主机的架构写进 zip 文件名，在 Intel 上编出的 x86_64-only 包
## 会被叫作 macos-x86_64，到 Apple Silicon 上仍被安装（Distribution 允许 arm64），
## 于是触发 Rosetta「需要更新 App」告警（K-025）。
durn_arch_label() {
  local binary="$1" info
  info="$(lipo -info "$binary" 2>/dev/null || true)"
  if printf '%s' "$info" | grep -q 'x86_64' && printf '%s' "$info" | grep -q 'arm64'; then
    printf 'universal'
  elif printf '%s' "$info" | grep -q 'arm64'; then
    printf 'arm64'
  elif printf '%s' "$info" | grep -q 'x86_64'; then
    printf 'x86_64'
  else
    printf 'unknown'
  fi
}

## 定位本版本的 zip 产物，兼容旧的 macos-<arch>.zip 命名。
durn_release_zip() {
  local candidate
  for candidate in \
    "$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-universal.zip" \
    "$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-arm64.zip" \
    "$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-x86_64.zip"; do
    if [[ -f "$candidate" ]]; then printf '%s' "$candidate"; return 0; fi
  done
  return 1
}

# 飞书凭据单独放在 .feishu.env：只在需要时加载，避免所有脚本都拿到 app_secret。
# 文件可能被外部工具改写成非 KEY=VALUE 文本，因此逐行校验，绝不直接 source。
durn_load_feishu_env() {
  [[ -f "$DURN_FEISHU_ENV_FILE" ]] || return 0
  local line key value
  while IFS='=' read -r key value; do
    key="${key%%[[:space:]]}"
    [[ -z "$key" || "$key" == \#* ]] && continue
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || continue
    value="${value%\"}"; value="${value#\"}"
    value="${value%\'}"; value="${value#\'}"
    export "$key=$value"
  done < "$DURN_FEISHU_ENV_FILE"
}

durn_feishu_configured() {
  [[ -n "${FEISHU_APP_ID:-}" && -n "${FEISHU_APP_SECRET:-}" \
    && -n "${FEISHU_BITABLE_TOKEN:-}" && -n "${FEISHU_VERSION_TABLE_ID:-}" ]]
}

# 只报告「已配置 / 缺失」，绝不打印密钥内容。
durn_env_state() {
  local name="$1"
  local value="${!name:-}"
  if [[ -n "$value" ]]; then printf '  %-32s [已配置]\n' "$name"
  else printf '  %-32s [未配置]\n' "$name"; fi
}

# 校验 URL 必须是 https（留空视为未配置）；拒绝把 http/本地路径写进发布配置。
durn_check_https() {
  local name="$1"
  local value="${!name:-}"
  [[ -z "$value" ]] && return 0
  [[ "$value" == https://* ]] || durn_die "$name 必须是 https:// 开头，当前值不合法"
}

durn_init() {
  # 调用方显式传入的 build 优先于 .env；后者里的空占位符不能把命令行覆盖掉。
  local requested_build_number="${DURN_BUILD_NUMBER:-}"
  [[ -f "$DURN_VERSION_FILE" ]] || durn_die "缺少版本真源 $DURN_VERSION_FILE"
  DURN_VERSION="$(tr -d '[:space:]' < "$DURN_VERSION_FILE")"
  [[ "$DURN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ ]] || \
    durn_die "scripts/VERSION 格式应为 X.Y.Z（可选 -beta.1），当前: $DURN_VERSION"

  # shellcheck disable=SC1090
  if [[ -f "$DURN_ENV_FILE" ]]; then
    set -a
    source "$DURN_ENV_FILE"
    set +a
    DURN_ENV_LOADED=1
  else
    DURN_ENV_LOADED=0
  fi

  # build 号优先取用户显式配置；只有 release.sh 显式复用已签名 app 时才继承
  # 旧 CFBundleVersion，保证公证前后一致。普通构建必须生成新号，否则改了源码、
  # 重打了 pkg，菜单里却仍显示上一轮 build，无法辨认用户究竟装了哪一版。
  local app_plist="$DURN_ROOT_DIR/dist/Durn.app/Contents/Info.plist"
  if [[ -n "$requested_build_number" ]]; then
    DURN_BUILD_NUMBER="$requested_build_number"
  fi
  if [[ -z "${DURN_BUILD_NUMBER:-}" && "${DURN_REUSE_APP:-0}" == "1" && -f "$app_plist" ]]; then
    DURN_BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_plist" 2>/dev/null || true)"
  fi
  DURN_BUILD_NUMBER="${DURN_BUILD_NUMBER:-$(date +%Y%m%d%H%M%S)}"
  DURN_GIT_COMMIT="$(git -C "$DURN_ROOT_DIR" rev-parse --short=7 HEAD 2>/dev/null || printf 'unknown')"
  # 同版本重打：版本号可以不变，但每次构建必须换一个 8 位哈希，客户端据此判断热修。
  # release.sh 会把计算值导出给子脚本，保证 app 与飞书表写的是同一个哈希。
  DURN_VERSION_HASH="${DURN_VERSION_HASH:-}"
  if [[ -z "$DURN_VERSION_HASH" ]]; then
    DURN_VERSION_HASH="$(printf '%s|%s|%s' "$DURN_VERSION" "$DURN_BUILD_NUMBER" "$DURN_GIT_COMMIT" | shasum -a 256 | cut -c1-8)"
  fi
  DURN_CHANNEL="${DURN_CHANNEL:-stable}"
  DURN_COMMUNITY_URL="${DURN_COMMUNITY_URL:-https://haxitag.com/community/durn}"
  # 支持与反馈未填时回退到社区页：关于页永远不会有「点了没反应」的按钮。
  DURN_SUPPORT_URL="${DURN_SUPPORT_URL:-$DURN_COMMUNITY_URL}"
  DURN_FEEDBACK_URL="${DURN_FEEDBACK_URL:-$DURN_COMMUNITY_URL}"
  DURN_RELEASE_NOTES_URL="${DURN_RELEASE_NOTES_URL:-$DURN_COMMUNITY_URL}"
  DURN_UPDATE_FEED_URL="${DURN_UPDATE_FEED_URL:-}"
  DURN_DOWNLOAD_BASE_URL="${DURN_DOWNLOAD_BASE_URL:-}"
  # 精确下载地址（网盘分享页 / 直链）：填写后优先于 BASE_URL，原样写入不拼接包名。
  DURN_DOWNLOAD_URL="${DURN_DOWNLOAD_URL:-}"

  durn_check_https DURN_COMMUNITY_URL
  durn_check_https DURN_SUPPORT_URL
  durn_check_https DURN_FEEDBACK_URL
  durn_check_https DURN_UPDATE_FEED_URL
  durn_check_https DURN_DOWNLOAD_BASE_URL
  durn_check_https DURN_DOWNLOAD_URL

  export DURN_ROOT_DIR DURN_VERSION DURN_BUILD_NUMBER DURN_GIT_COMMIT DURN_VERSION_HASH DURN_CHANNEL
  export DURN_COMMUNITY_URL DURN_SUPPORT_URL DURN_FEEDBACK_URL DURN_RELEASE_NOTES_URL
  export DURN_UPDATE_FEED_URL DURN_DOWNLOAD_BASE_URL DURN_DOWNLOAD_URL DURN_DIST_DIR DURN_ENV_LOADED
}

# notarytool 认证参数：profile > App Store Connect API Key > Apple ID。
# 以「每行一个参数」输出，调用方用 mapfile / while read 组装数组。
durn_notary_auth_args() {
  if [[ -n "${DURN_NOTARY_PROFILE:-}" ]]; then
    printf '%s\n' --keychain-profile "$DURN_NOTARY_PROFILE"
    return 0
  fi
  if [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_ISSUER:-}" && -n "${APPLE_API_KEY_PATH:-}" ]]; then
    printf '%s\n' --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY" --issuer "$APPLE_API_ISSUER"
    return 0
  fi
  if [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    printf '%s\n' --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD"
    return 0
  fi
  durn_warn "未配置公证认证：填 DURN_NOTARY_PROFILE，或 APPLE_ID 三件套，或 APPLE_API_* 三件套"
  return 1
}

durn_has_signing_identity() {
  [[ -n "${DURN_SIGN_IDENTITY:-}" && -n "${DURN_PKG_SIGN_IDENTITY:-}" ]]
}

durn_require_signing_config() {
  durn_has_signing_identity || durn_die "签名需要 DURN_SIGN_IDENTITY 与 DURN_PKG_SIGN_IDENTITY（见 scripts/release/env.example）"
  durn_require_cmd codesign
  durn_require_cmd productsign
  durn_require_cmd security
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$DURN_SIGN_IDENTITY"; then
    durn_warn "钥匙串里没找到 app 签名身份（请确认证书已安装）: $DURN_SIGN_IDENTITY"
  fi
  if ! security find-identity -v -p basic 2>/dev/null | grep -Fq "$DURN_PKG_SIGN_IDENTITY"; then
    durn_warn "钥匙串里没找到 pkg 签名身份（Developer ID Installer）: $DURN_PKG_SIGN_IDENTITY"
  fi
}

# 同名 Developer ID 证书可能同时存在于 System 与 login keychain，`codesign --sign <名字>`
# 会报 ambiguous 并直接失败。这里按名字找到所有 SHA-1 指纹；多个时优先选择
# login keychain 中真正带私钥的那一个，把稳定的指纹交给 codesign。
durn_codesign_identity() {
  local wanted="${1:-$DURN_SIGN_IDENTITY}"
  local hashes count login_hash
  hashes="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -v name="$wanted" 'index($0, name) { print $2 }' | sort -u)"
  count="$(printf '%s\n' "$hashes" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "$count" == "1" ]]; then
    printf '%s\n' "$hashes"
    return 0
  fi
  if [[ "$count" -gt 1 ]]; then
    login_hash="$(security find-certificate -a -c "$wanted" -Z \
      "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
      | awk '/SHA-1 hash:/ { print $3; exit }')"
    if [[ -n "$login_hash" ]] && printf '%s\n' "$hashes" | grep -qx "$login_hash"; then
      printf '%s\n' "$login_hash"
      return 0
    fi
    printf '%s\n' "$hashes" | head -1
    return 0
  fi
  printf '%s\n' "$wanted"
}

durn_require_notarize_config() {
  durn_require_cmd xcrun
  durn_require_cmd ditto
  xcrun --find notarytool >/dev/null 2>&1 || durn_die "当前 Xcode/CLT 不含 notarytool，需要 Xcode 13+ 或对应 Command Line Tools"
  [[ -n "${DURN_NOTARY_PROFILE:-}" ]] && return 0
  if [[ -n "${APPLE_API_KEY_PATH:-}" && -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
    [[ -f "$APPLE_API_KEY_PATH" ]] || durn_die "APPLE_API_KEY_PATH 指向的 .p8 不存在: $APPLE_API_KEY_PATH"
    return 0
  fi
  if [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    return 0
  fi
  durn_die "公证缺少认证凭据，请在 scripts/release/.env 填 A 组或 B 组（见 env.example）"
}

# 把版本 / build / 渠道 / 发布 URL 注入到 app 的 Info.plist。
# 只改 app 内副本，不动 packaging/Info.plist 模板（模板由 sync-version.sh 维护）。
durn_inject_info_plist() {
  local plist="$1"
  local pb=/usr/libexec/PlistBuddy
  "$pb" -c "Set :CFBundleShortVersionString $DURN_VERSION" "$plist"
  "$pb" -c "Set :CFBundleVersion $DURN_BUILD_NUMBER" "$plist"
  local pair
  for pair in \
    "DurnGitCommit|$DURN_GIT_COMMIT" \
    "DurnVersionHashCode|$DURN_VERSION_HASH" \
    "DurnReleaseChannel|$DURN_CHANNEL" \
    "DurnCommunityURL|$DURN_COMMUNITY_URL" \
    "DurnSupportURL|$DURN_SUPPORT_URL" \
    "DurnFeedbackURL|$DURN_FEEDBACK_URL" \
    "DurnUpdateFeedURL|$DURN_UPDATE_FEED_URL" \
    "DurnReleaseNotesURL|$DURN_RELEASE_NOTES_URL"; do
    local key="${pair%%|*}" value="${pair#*|}"
    if "$pb" -c "Print :$key" "$plist" >/dev/null 2>&1; then
      "$pb" -c "Set :$key $value" "$plist"
    else
      "$pb" -c "Add :$key string $value" "$plist"
    fi
  done

  # 飞书版本表（版本更新管理）：客户端「检查更新」优先直连多维表格，失败回退 appcast。
  # 凭据只注入 app 内的 Info.plist，不写进源码模板；未配置时整组跳过。
  durn_load_feishu_env
  if durn_feishu_configured; then
    for pair in \
      "DurnFeishuAppID|$FEISHU_APP_ID" \
      "DurnFeishuAppSecret|$FEISHU_APP_SECRET" \
      "DurnFeishuBitableToken|$FEISHU_BITABLE_TOKEN" \
      "DurnFeishuVersionTableID|$FEISHU_VERSION_TABLE_ID"; do
      local key="${pair%%|*}" value="${pair#*|}"
      if "$pb" -c "Print :$key" "$plist" >/dev/null 2>&1; then
        "$pb" -c "Set :$key $value" "$plist"
      else
        "$pb" -c "Add :$key string $value" "$plist"
      fi
    done
  fi
  plutil -lint "$plist" >/dev/null
}
