#!/bin/bash
# 飞书多维表格版本表管理（版本更新的唯一人工台账，客户端优先读它）。
#
#   ./scripts/release/feishu.sh check          # 验证凭据与表访问
#   ./scripts/release/feishu.sh ensure-schema  # 建列 + 清理默认列/空行（幂等）
#   ./scripts/release/feishu.sh publish        # 按 scripts/VERSION 写入当前版本
#   ./scripts/release/feishu.sh list           # 查看版本记录
#   ./scripts/release/feishu.sh delete-empty   # 只清理空行
#
# 凭据在 scripts/release/.feishu.env（已被 .gitignore 忽略，绝不打印）。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
durn_init

durn_load_feishu_env
if ! durn_feishu_configured; then
  durn_die "飞书版本表未配置：检查 scripts/release/.feishu.env 的 4 个变量是否齐全"
fi
durn_require_cmd python3

# 下载地址：优先 DURN_DOWNLOAD_BASE_URL + 本次 pkg 文件名；否则回读 appcast.json。
durn_feishu_download_url() {
  # 精确地址优先：人工在 .env 或飞书表里维护的分享页 / 直链，原样使用不拼接。
  if [[ -n "${DURN_DOWNLOAD_URL:-}" ]]; then
    printf '%s' "$DURN_DOWNLOAD_URL"
    return 0
  fi
  local base="${DURN_DOWNLOAD_BASE_URL:-}" pkg="" candidate
  for candidate in notarized signed unsigned; do
    if [[ -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-$candidate.pkg" ]]; then
      pkg="$DURN_DIST_DIR/Durn-$DURN_VERSION-$candidate.pkg"
      break
    fi
  done
  if [[ -n "$base" && -n "$pkg" ]]; then
    printf '%s/%s' "${base%/}" "$(basename "$pkg")"
    return 0
  fi
  local url="" appcast="$DURN_DIST_DIR/appcast.json"
  if [[ -f "$appcast" ]]; then
    url="$(python3 - "$appcast" <<'PY'
import json, sys
try:
    feed = json.load(open(sys.argv[1], encoding="utf-8"))
    for download in feed.get("releases", [{}])[0].get("downloads", []):
        if download.get("kind") == "pkg" and download.get("url"):
            print(download["url"])
            break
except Exception:
    pass
PY
)"
  fi
  if [[ -n "$url" ]]; then printf '%s' "$url"; return 0; fi
  # 还没配下载根地址时回退到发布页：至少让客户端「可更新」提示有可打开的地址。
  if [[ -n "${DURN_RELEASE_NOTES_URL:-}" ]]; then
    durn_warn "未配置 DURN_DOWNLOAD_BASE_URL，下载地址回退到发布页 $DURN_RELEASE_NOTES_URL"
    printf '%s' "$DURN_RELEASE_NOTES_URL"
  fi
}

# 更新说明：优先 scripts/release/notes/<version>.md，否则取最近一次提交标题。
durn_feishu_notes() {
  local note="$SCRIPT_DIR/notes/$DURN_VERSION.md"
  if [[ -f "$note" ]]; then
    head -c 2000 "$note"
  else
    git -C "$DURN_ROOT_DIR" log -1 --pretty=%s 2>/dev/null || printf 'Durn %s' "$DURN_VERSION"
  fi
}

if [[ "${1:-}" == "publish" ]]; then
  # 以实际打包产物里的哈希为准：单独补写时也能和客户端安装的包对上。
  plist="$DURN_DIST_DIR/Durn.app/Contents/Info.plist"
  if [[ -f "$plist" ]]; then
    built_hash="$(/usr/libexec/PlistBuddy -c 'Print :DurnVersionHashCode' "$plist" 2>/dev/null || true)"
    [[ -n "$built_hash" ]] && export DURN_VERSION_HASH="$built_hash"
  fi
  feishu_url="$(durn_feishu_download_url)"
  export DURN_FEISHU_DOWNLOAD_URL="$feishu_url"
  # 地址为空或只是发布页回退值时，标记出来：表格里已有手填的真实地址（如网盘链接）要保留。
  if [[ -z "$feishu_url" || ( -n "${DURN_RELEASE_NOTES_URL:-}" && "$feishu_url" == "$DURN_RELEASE_NOTES_URL" ) ]]; then
    export DURN_FEISHU_URL_FALLBACK=1
  fi
  export DURN_FEISHU_NOTES="$(durn_feishu_notes)"
  export DURN_FEISHU_STATUS="${DURN_CHANNEL:-stable}"
fi

exec python3 "$SCRIPT_DIR/feishu_bitable.py" "$@"
