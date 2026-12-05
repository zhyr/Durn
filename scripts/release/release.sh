#!/bin/bash
# 一条命令完成 Durn 的正式发布链路（参考 DAGit scripts/release/package.sh）。
#
#   ./scripts/release/release.sh                 # ad-hoc：本机评估包，无签名/公证
#   ./scripts/release/release.sh --sign          # Developer ID 签名（不公证）
#   ./scripts/release/release.sh --notarize       # 签名 + Apple 公证 + staple（正式分发）
#   ./scripts/release/release.sh --notarize --publish
#   ./scripts/release/release.sh --notarize --no-feishu   # 不写飞书版本表
#   ./scripts/release/release.sh --notarize --keep-version # 版本号不变，重打同版本热修
#
# 正式模式在产物生成后自动把版本记录写入飞书多维表格（scripts/release/.feishu.env）；
# 写入失败只告警，不推翻已经签名/公证的本地产物。
#
# 与 DAGit 一致：--notarize 绝不跳过测试门禁；测试失败必须先修，不允许带病发布。
# 凭据与 URL 全部来自 scripts/release/.env（模板 env.example），由你填写。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$SCRIPT_DIR/../.."
source "$SCRIPT_DIR/common.sh"
durn_init

CURRENT_STAGE="初始化"
trap 'code=$?; if (( code != 0 )); then echo "FAIL: 发布在阶段「${CURRENT_STAGE}」失败（exit ${code}）" >&2; fi; exit "$code"' EXIT

MODE="adhoc"
DO_PUBLISH=0
KEEP_VERSION=0
FEISHU_MODE="auto"   # auto：正式模式自动写；force：ad-hoc 也写；off：不写
for arg in "$@"; do
  case "$arg" in
    --notarize) MODE="notarize" ;;
    --sign) MODE="sign" ;;
    --adhoc-only) MODE="adhoc" ;;
    --publish) DO_PUBLISH=1 ;;
    --keep-version) KEEP_VERSION=1 ;;
    --feishu) FEISHU_MODE="force" ;;
    --no-feishu) FEISHU_MODE="off" ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) durn_die "未知参数: $arg" ;;
  esac
done

# 每次真实打包默认推进尾号；--keep-version 用于同版本热修（版本号不变，构建号与哈希变化）。
if [[ "$KEEP_VERSION" == 1 ]]; then
  durn_log "保持版本号 ${DURN_VERSION}（同版本重打）"
else
  durn_bump_patch_version
fi

durn_log "发布模式=$MODE version=$DURN_VERSION build=$DURN_BUILD_NUMBER channel=$DURN_CHANNEL"

# 1) 配置体检：正式模式必须齐备，ad-hoc 不阻断。
CURRENT_STAGE="配置体检"
if [[ "$MODE" != "adhoc" ]]; then
  "$SCRIPT_DIR/check-config.sh" --strict
else
  "$SCRIPT_DIR/check-config.sh" | tail -12 || true
fi

# 2) 版本真源 → Info.plist 模板 + Swift 编译期常量（先同步，测试才会编译到新版本）。
CURRENT_STAGE="同步版本"
"$ROOT/scripts/sync-version.sh"

# 3) 全量门禁：正式发布不允许跳过。
CURRENT_STAGE="全量门禁 test-all.sh"
durn_log "全量回归（test-all.sh）"
"$ROOT/scripts/test-all.sh"

# 4) app：build-app.sh 会注入动态 build number / commit / 发布 URL 并做 ad-hoc 签名。
CURRENT_STAGE="构建 app"
durn_log "构建 app"
DURN_REUSE_APP=0 "$ROOT/scripts/build-app.sh"

UNSIGNED_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-unsigned.pkg"
SIGNED_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-signed.pkg"
FINAL_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg"

# 5) Developer ID 签名 → 6) app 公证（staple 到 app 本体，pkg/zip 才能带上 ticket）。
if [[ "$MODE" != "adhoc" ]]; then
  CURRENT_STAGE="Developer ID 签名 app"
  "$SCRIPT_DIR/sign.sh" --app
fi
if [[ "$MODE" == "notarize" ]]; then
  CURRENT_STAGE="公证 app"
  "$SCRIPT_DIR/notarize.sh" --app
fi

# 7) 从「本次已签名/已 staple」的 app 打 pkg：DURN_REUSE_APP=1 阻止 build-pkg.sh
#    重建 app，否则新的 ad-hoc 二进制会覆盖签名与公证 ticket（发布链路 P0 陷阱）。
CURRENT_STAGE="构建 pkg"
durn_log "构建 pkg（复用当前 app，不重建以免覆盖签名）"
DURN_REUSE_APP=1 "$ROOT/scripts/build-pkg.sh"

if [[ "$MODE" != "adhoc" ]]; then
  CURRENT_STAGE="Developer ID 签名 pkg"
  "$SCRIPT_DIR/sign.sh" --pkg "$UNSIGNED_PKG" "$SIGNED_PKG"
fi
if [[ "$MODE" == "notarize" ]]; then
  CURRENT_STAGE="公证 pkg"
  "$SCRIPT_DIR/notarize.sh" --pkg "$SIGNED_PKG" "$FINAL_PKG"
fi

# 9) zip 归档同样复用已 staple 的 app。
CURRENT_STAGE="构建 zip"
durn_log "构建 zip 归档（复用当前 app，不重建以免覆盖签名）"
DURN_REUSE_APP=1 "$ROOT/scripts/package.sh"

# 10) 产物哈希 → appcast.json（客户端检查更新的兜底数据源）。
CURRENT_STAGE="生成 appcast"
"$SCRIPT_DIR/make-appcast.sh"

# 10.1) 写入飞书多维表格版本表（客户端优先读它；失败不推翻本地产物）。
if [[ "$FEISHU_MODE" != "off" && ( "$MODE" != "adhoc" || "$FEISHU_MODE" == "force" ) ]]; then
  durn_load_feishu_env
  if durn_feishu_configured; then
    durn_log "写入飞书版本表"
    if "$SCRIPT_DIR/feishu.sh" ensure-schema; then
      "$SCRIPT_DIR/feishu.sh" publish || durn_warn "飞书版本表写入失败（本地发布产物不受影响）"
    else
      durn_warn "飞书版本表建列失败，跳过写入"
    fi
  else
    durn_warn "未配置 scripts/release/.feishu.env，跳过飞书版本表"
  fi
fi

# 11) 最终自检：签名、plist、原生引擎、候选窗。
CURRENT_STAGE="最终校验"
durn_log "最终校验"
codesign --verify --deep --strict "$DURN_DIST_DIR/Durn.app"
plutil -lint "$DURN_DIST_DIR/Durn.app/Contents/Info.plist" >/dev/null
"$DURN_DIST_DIR/Durn.app/Contents/MacOS/Durn" --print-version
"$DURN_DIST_DIR/Durn.app/Contents/MacOS/Durn" --diagnose-panel 2>/dev/null | grep -E "conclusion|engineIdentifier" || \
  durn_warn "候选窗自检未输出结论（无 GUI 环境下可忽略）"

if [[ "$DO_PUBLISH" == 1 ]]; then
  "$SCRIPT_DIR/publish.sh"
fi

echo
durn_log "发布产物 ($MODE):"
ls -lh "$DURN_DIST_DIR"/Durn-"$DURN_VERSION"* "$DURN_DIST_DIR/appcast.json" "$DURN_DIST_DIR"/SHA256SUMS-"$DURN_VERSION".txt 2>/dev/null || true
[[ "$MODE" == "notarize" ]] && durn_log "公证包: ${FINAL_PKG}（install-dev.sh 会优先使用它）"
durn_log "完成。版本记录以飞书版本表为准；appcast.json 仅作客户端兜底，可上传到 DURN_UPDATE_FEED_URL。"
