#!/bin/bash
# 一条命令完成 Durn 的正式发布链路（参考 DAGit scripts/release/package.sh）。
#
#   ./scripts/release/release.sh                 # ad-hoc：本机评估包，无签名/公证
#   ./scripts/release/release.sh --sign          # Developer ID 签名（不公证）
#   ./scripts/release/release.sh --notarize       # 签名 + Apple 公证 + staple（正式分发）
#   ./scripts/release/release.sh --notarize --publish
#   ./scripts/release/release.sh --notarize --publish --no-feishu   # 不写飞书版本表
#   ./scripts/release/release.sh --notarize --keep-version # 版本号不变，重打同版本热修
#   ./scripts/release/release.sh --notarize --resume      # 续跑：跳过本版本已完成的阶段，沿用原 build/commit
#   ./scripts/release/release.sh --notarize --from pkg    # 只跑打包后半段（pkg 及其之后），复用现有 app
#
# 正式发布只有一条路径：--notarize --publish 会依次完成
#   签名 → 公证 → pkg/zip → appcast → 飞书版本表 → sync-to-public.sh（源码同步 haxitag/durn）
#   → publish.sh（Release 上传 haxitag/durn）。公开仓 Release 一律由脚本创建，
#   不再手工 gh release，也不允许把 Release 发到私有主仓 zhyr/Durn。
#
# 正式模式在产物生成后自动把版本记录写入飞书多维表格（scripts/release/.feishu.env）；
# 写入失败只告警，不推翻已经签名/公证的本地产物。
#
# 与 DAGit 一致：--notarize 绝不跳过测试门禁；测试失败必须先修，不允许带病发布。
# 续跑只跳过「本版本 + 本 commit 已经成功完成」的阶段；阶段标记与 build 号
# 记录在 dist/.release-state-<version>/，产物缺失或 commit 变化都会要求全新运行。
# 凭据与 URL 全部来自 scripts/release/.env（模板 env.example），由你填写。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$SCRIPT_DIR/../.."
source "$SCRIPT_DIR/common.sh"

CURRENT_STAGE="初始化"
trap 'code=$?; if (( code != 0 )); then echo "FAIL: 发布在阶段「${CURRENT_STAGE}」失败（exit ${code}）" >&2; fi; exit "$code"' EXIT

MODE="adhoc"
DO_PUBLISH=0
KEEP_VERSION=0
FEISHU_MODE="auto"   # auto：正式模式自动写；force：ad-hoc 也写；off：不写
RESUME=0
FROM_STAGE=""
# 阶段顺序即续跑判定顺序；sign/notarize 分别在 app 与 pkg 上各有一次。
# public_sync / publish 只在 --publish 时执行：公开仓源码同步与 Release 上传。
RELEASE_STAGES="sync test build sign_app notarize_app pkg sign_pkg notarize_pkg zip appcast verify public_sync publish"

stage_index() {
  local name="$1" index=0 stage
  for stage in $RELEASE_STAGES; do
    [[ "$stage" == "$name" ]] && { printf '%s' "$index"; return 0; }
    index=$((index + 1))
  done
  return 1
}

normalize_stage() {
  case "$1" in
    config|sync|test|build|pkg|zip|appcast|verify) printf '%s' "$1" ;;
    sign) printf 'sign_app' ;;
    notarize) printf 'notarize_app' ;;
    sign-pkg) printf 'sign_pkg' ;;
    notarize-pkg) printf 'notarize_pkg' ;;
    *) printf '%s' "$1" ;;
  esac
}

while (($#)); do
  case "$1" in
    --notarize) MODE="notarize" ;;
    --sign) MODE="sign" ;;
    --adhoc-only) MODE="adhoc" ;;
    --publish) DO_PUBLISH=1 ;;
    --keep-version) KEEP_VERSION=1 ;;
    --feishu) FEISHU_MODE="force" ;;
    --no-feishu) FEISHU_MODE="off" ;;
    --resume) RESUME=1 ;;
    --from)
      [[ $# -ge 2 ]] || durn_die "--from 需要阶段名（${RELEASE_STAGES}）"
      FROM_STAGE="$(normalize_stage "$2")"
      shift
      ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) durn_die "未知参数: $1" ;;
  esac
  shift
done

if [[ -n "$FROM_STAGE" ]]; then
  stage_index "$FROM_STAGE" >/dev/null || durn_die "未知阶段: $FROM_STAGE（可选：${RELEASE_STAGES}）"
  KEEP_VERSION=1   # 后半段复用既有版本与 build，不再推进尾号
fi

# 公开 Release 只接受已公证产物：未公证的包发到 haxitag/durn 会让用户下载后被 Gatekeeper 拦截。
if [[ "$DO_PUBLISH" == 1 && "$MODE" != "notarize" ]]; then
  durn_die "--publish 必须与 --notarize 一起使用（公开仓只发布已公证的包）"
fi

# 续跑 state 必须在 durn_init 之前读入：build 号要沿用上一轮，
# 否则 DURN_VERSION_HASH / CFBundleVersion 会漂移，产物与 commit 对不上。
EARLY_VERSION="$(tr -d '[:space:]' < "$DURN_VERSION_FILE")"
STATE_DIR="$DURN_DIST_DIR/.release-state-$EARLY_VERSION"
STATE_FILE="$STATE_DIR/state.env"
STATE_VERSION=""
STATE_BUILD=""
STATE_COMMIT=""
FROM_APP_COMMIT=""
if [[ "$RESUME" == 1 || -n "$FROM_STAGE" ]]; then
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
    [[ "$STATE_VERSION" == "$EARLY_VERSION" ]] || \
      durn_die "续跑状态版本 $STATE_VERSION 与 scripts/VERSION $EARLY_VERSION 不一致，请去掉 --resume/--from 全新运行"
    [[ -n "$STATE_BUILD" ]] || durn_die "续跑状态缺少 build 号：$STATE_FILE"
    export DURN_BUILD_NUMBER="$STATE_BUILD"
    KEEP_VERSION=1
  elif [[ "$RESUME" == 1 ]]; then
    durn_die "没有找到续跑状态 $STATE_FILE：本版本还没有成功跑过任何阶段，请先完整运行一次"
  else
    APP_PLIST="$DURN_DIST_DIR/Durn.app/Contents/Info.plist"
    [[ -f "$APP_PLIST" ]] || \
      durn_die "--from $FROM_STAGE 需要已构建的 $APP_PLIST，或先完整运行一次生成续跑状态"
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PLIST" 2>/dev/null || true)"
    APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PLIST" 2>/dev/null || true)"
    APP_COMMIT="$(/usr/libexec/PlistBuddy -c 'Print :DurnGitCommit' "$APP_PLIST" 2>/dev/null || true)"
    [[ "$APP_VERSION" == "$EARLY_VERSION" ]] || \
      durn_die "dist/Durn.app 版本 $APP_VERSION 与 scripts/VERSION $EARLY_VERSION 不一致"
    [[ -n "$APP_BUILD" ]] || durn_die "dist/Durn.app 缺少 CFBundleVersion"
    export DURN_BUILD_NUMBER="$APP_BUILD"
    FROM_APP_COMMIT="$APP_COMMIT"
    STATE_VERSION="$EARLY_VERSION"
    STATE_BUILD="$APP_BUILD"
    STATE_COMMIT="$APP_COMMIT"
  fi
fi

durn_init

if [[ -n "$STATE_COMMIT" && "$STATE_COMMIT" != "$DURN_GIT_COMMIT" ]]; then
  durn_die "续跑状态 commit $STATE_COMMIT 与当前 HEAD $DURN_GIT_COMMIT 不一致；产物 commit 必须等于 HEAD，请去掉 --resume/--from 全新运行"
fi
if [[ -n "$FROM_APP_COMMIT" && "$FROM_APP_COMMIT" != "$DURN_GIT_COMMIT" ]]; then
  durn_die "dist/Durn.app 的 commit $FROM_APP_COMMIT 与当前 HEAD $DURN_GIT_COMMIT 不一致，请先重新构建"
fi

# 每次真实打包默认推进尾号；--keep-version 用于同版本热修（版本号不变，构建号与哈希变化）。
if [[ "$KEEP_VERSION" == 1 ]]; then
  durn_log "保持版本号 ${DURN_VERSION}（同版本重打 / 续跑）"
else
  durn_bump_patch_version
fi

# 版本推进后重建 state 路径；全新运行清空旧标记，续跑保留已完成标记。
STATE_DIR="$DURN_DIST_DIR/.release-state-$DURN_VERSION"
STATE_FILE="$STATE_DIR/state.env"
if [[ "$RESUME" == 0 && -z "$FROM_STAGE" ]]; then
  rm -rf "$STATE_DIR"
fi
mkdir -p "$STATE_DIR"
if [[ ! -f "$STATE_FILE" ]]; then
  {
    printf 'STATE_VERSION=%s\n' "$DURN_VERSION"
    printf 'STATE_BUILD=%s\n' "$DURN_BUILD_NUMBER"
    printf 'STATE_COMMIT=%s\n' "$DURN_GIT_COMMIT"
  } > "$STATE_FILE"
fi

stage_marker() { printf '%s/%s.done' "$STATE_DIR" "$1"; }
mark_stage() {
  printf '%s build=%s commit=%s\n' "$(date '+%F %T')" "$DURN_BUILD_NUMBER" "$DURN_GIT_COMMIT" \
    > "$(stage_marker "$1")"
}

app_matches_state() {
  local plist="$DURN_DIST_DIR/Durn.app/Contents/Info.plist"
  [[ -f "$plist" ]] || return 1
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null)" == "$DURN_VERSION" ]] || return 1
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist" 2>/dev/null)" == "$DURN_BUILD_NUMBER" ]] || return 1
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :DurnGitCommit' "$plist" 2>/dev/null)" == "$DURN_GIT_COMMIT" ]] || return 1
}

require_app_current() {
  app_matches_state || durn_die "dist/Durn.app 与本次 version=$DURN_VERSION build=$DURN_BUILD_NUMBER commit=$DURN_GIT_COMMIT 不一致，不能继续打包（请从 build 阶段重跑）"
}

stage_inputs_ok() {
  case "$1" in
    sync) return 0 ;;
    test) [[ -f "$DURN_DIST_DIR/replay-report.json" && -f "$DURN_DIST_DIR/replay-lifecycle-report.json" ]] ;;
    build) app_matches_state ;;
    sign_app|notarize_app) [[ -f "$DURN_DIST_DIR/Durn.app/Contents/Info.plist" ]] ;;
    pkg) [[ -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-unsigned.pkg" ]] ;;
    sign_pkg) [[ -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-signed.pkg" ]] ;;
    notarize_pkg) [[ -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg" ]] ;;
    zip) [[ -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-universal.zip" ]] ;;
    appcast) [[ -f "$DURN_DIST_DIR/appcast.json" && -f "$DURN_DIST_DIR/SHA256SUMS-$DURN_VERSION.txt" ]] ;;
    public_sync) return 0 ;;
    publish) [[ -f "$DURN_DIST_DIR/appcast.json" \
      && -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-macos-universal.zip" \
      && -f "$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg" ]] ;;
    *) return 0 ;;
  esac
}

# 返回 0 表示需要运行，1 表示跳过。
should_run_stage() {
  local name="$1" from_index stage_index_value
  if [[ -n "$FROM_STAGE" ]]; then
    from_index="$(stage_index "$FROM_STAGE")"
    stage_index_value="$(stage_index "$name")"
    (( stage_index_value < from_index )) && return 1
    return 0
  fi
  if [[ "$RESUME" == 1 && -f "$(stage_marker "$name")" ]] && stage_inputs_ok "$name"; then
    durn_log "续跑：跳过已完成阶段 $name"
    return 1
  fi
  return 0
}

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
if should_run_stage sync; then
  "$ROOT/scripts/sync-version.sh"
  mark_stage sync
fi

# 3) 全量门禁：正式发布不允许跳过（续跑只在上一轮该阶段已成功时跳过）。
CURRENT_STAGE="全量门禁 test-all.sh"
if should_run_stage test; then
  durn_log "全量回归（test-all.sh）"
  "$ROOT/scripts/test-all.sh"
  mark_stage test
fi

# 4) app：build-app.sh 会注入动态 build number / commit / 发布 URL 并做 ad-hoc 签名。
CURRENT_STAGE="构建 app"
if should_run_stage build; then
  durn_log "构建 app"
  DURN_REUSE_APP=0 "$ROOT/scripts/build-app.sh"
  mark_stage build
fi

UNSIGNED_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-unsigned.pkg"
SIGNED_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-signed.pkg"
FINAL_PKG="$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg"

# 5) Developer ID 签名 → 6) app 公证（staple 到 app 本体，pkg/zip 才能带上 ticket）。
if [[ "$MODE" != "adhoc" ]]; then
  CURRENT_STAGE="Developer ID 签名 app"
  if should_run_stage sign_app; then
    require_app_current
    "$SCRIPT_DIR/sign.sh" --app
    mark_stage sign_app
  fi
fi
if [[ "$MODE" == "notarize" ]]; then
  CURRENT_STAGE="公证 app"
  if should_run_stage notarize_app; then
    require_app_current
    "$SCRIPT_DIR/notarize.sh" --app
    mark_stage notarize_app
  fi
fi

# 7) 从「本次已签名/已 staple」的 app 打 pkg：DURN_REUSE_APP=1 阻止 build-pkg.sh
#    重建 app，否则新的 ad-hoc 二进制会覆盖签名与公证 ticket（发布链路 P0 陷阱）。
CURRENT_STAGE="构建 pkg"
if should_run_stage pkg; then
  require_app_current
  durn_log "构建 pkg（复用当前 app，不重建以免覆盖签名）"
  DURN_REUSE_APP=1 "$ROOT/scripts/build-pkg.sh"
  mark_stage pkg
fi

if [[ "$MODE" != "adhoc" ]]; then
  CURRENT_STAGE="Developer ID 签名 pkg"
  if should_run_stage sign_pkg; then
    "$SCRIPT_DIR/sign.sh" --pkg "$UNSIGNED_PKG" "$SIGNED_PKG"
    mark_stage sign_pkg
  fi
fi
if [[ "$MODE" == "notarize" ]]; then
  CURRENT_STAGE="公证 pkg"
  if should_run_stage notarize_pkg; then
    "$SCRIPT_DIR/notarize.sh" --pkg "$SIGNED_PKG" "$FINAL_PKG"
    mark_stage notarize_pkg
  fi
fi

# 9) zip 归档同样复用已 staple 的 app。
CURRENT_STAGE="构建 zip"
if should_run_stage zip; then
  require_app_current
  durn_log "构建 zip 归档（复用当前 app，不重建以免覆盖签名）"
  DURN_REUSE_APP=1 "$ROOT/scripts/package.sh"
  mark_stage zip
fi

# 10) 产物哈希 → appcast.json（客户端检查更新的兜底数据源）。
CURRENT_STAGE="生成 appcast"
if should_run_stage appcast; then
  "$SCRIPT_DIR/make-appcast.sh"
  mark_stage appcast
fi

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

# 11) 最终自检：签名、plist、原生引擎、候选窗。校验永远执行，不做续跑跳过。
CURRENT_STAGE="最终校验"
durn_log "最终校验"
require_app_current
codesign --verify --deep --strict "$DURN_DIST_DIR/Durn.app"
plutil -lint "$DURN_DIST_DIR/Durn.app/Contents/Info.plist" >/dev/null
"$DURN_DIST_DIR/Durn.app/Contents/MacOS/Durn" --print-version
"$DURN_DIST_DIR/Durn.app/Contents/MacOS/Durn" --diagnose-panel 2>/dev/null | grep -E "conclusion|engineIdentifier" || \
  durn_warn "候选窗自检未输出结论（无 GUI 环境下可忽略）"
mark_stage verify

if [[ "$DO_PUBLISH" == 1 ]]; then
  # 12) 公开仓源码快照：先让 haxitag/durn 的代码与本次发布一致，Release 才指向对的提交。
  CURRENT_STAGE="同步公开仓"
  if should_run_stage public_sync; then
    durn_log "同步公开仓源码（sync-to-public.sh）"
    "$ROOT/scripts/sync-to-public.sh"
    mark_stage public_sync
  fi
  # 13) Release 上传：publish.sh 固定发到 haxitag/durn，拒绝私有主仓。
  CURRENT_STAGE="发布公开 Release"
  if should_run_stage publish; then
    "$SCRIPT_DIR/publish.sh"
    mark_stage publish
  fi
fi

echo
durn_log "发布产物 ($MODE):"
ls -lh "$DURN_DIST_DIR"/Durn-"$DURN_VERSION"* "$DURN_DIST_DIR/appcast.json" "$DURN_DIST_DIR"/SHA256SUMS-"$DURN_VERSION".txt 2>/dev/null || true
[[ "$MODE" == "notarize" ]] && durn_log "公证包: ${FINAL_PKG}（install-dev.sh 会优先使用它）"
durn_log "完成。版本记录以飞书版本表为准；appcast.json 仅作客户端兜底，可上传到 DURN_UPDATE_FEED_URL。"
