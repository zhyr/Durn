#!/bin/bash
# 版本升级唯一入口：改 scripts/VERSION 并同步 Info.plist 模板与 Swift 常量。
#   ./scripts/bump-version.sh 0.2.0
#   ./scripts/bump-version.sh 0.2.0-beta.1
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/release/common.sh"

NEW="${1:-}"
if [[ -z "$NEW" || "$NEW" == "-h" || "$NEW" == "--help" ]]; then
  echo "用法: ./scripts/bump-version.sh <X.Y.Z[-suffix]>"
  echo "当前版本: $(tr -d '[:space:]' < "$DURN_VERSION_FILE")"
  exit 0
fi
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ ]] || \
  durn_die "版本号格式应为 X.Y.Z（可选 -beta.1），收到: $NEW"
OLD="$(tr -d '[:space:]' < "$DURN_VERSION_FILE")"
[[ "$NEW" != "$OLD" ]] || durn_die "新版本与当前版本相同: $OLD"

printf '%s\n' "$NEW" > "$DURN_VERSION_FILE"
"$SCRIPT_DIR/sync-version.sh"

durn_log "版本已更新: $OLD -> $NEW"
durn_log "下一步: 编辑 scripts/release/.env 的下载 URL（通常含版本号），再运行 ./scripts/release/release.sh --notarize"
