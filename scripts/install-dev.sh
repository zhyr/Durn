#!/bin/bash
# 开发安装：把 Durn.app 安装到当前用户的输入法目录。
#
# 重要事实（2026-11-25 实测）：
#   1. HIToolbox 的可用输入源列表是「登录时快照」，新写入的 bundle 不会即时出现；
#   2. TISRegisterInputSource 返回 0 不代表注册成功，也不能用紧随其后的
#      TISCreateInputSourceList 判定 bundle 是否有效（用已知可用的 Squirrel 改 ID
#      副本作对照，同样返回 0 且枚举不到）。因此旧版本据此打印 NOT_FOUND 属于误报。
#   3. 只有在「安装之后重新登录/重启」过的会话里，TIS 枚举结果才可信。
#
# 用法：
#   ./scripts/install-dev.sh            安装 + 清理重复 LaunchServices 记录 + 提示下一步
#   ./scripts/install-dev.sh --verify   不安装，只判定当前是否已登录并可见（确定结论）
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/dist/Durn.app"
TARGET_DIR="$HOME/Library/Input Methods"
TARGET_APP="$TARGET_DIR/Durn.app"
STAMP="$TARGET_DIR/.durn-install-stamp"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
TOOL_DIR="$ROOT_DIR/dist/.tools"
TIS_TOOL="$TOOL_DIR/register-input-source"

boot_epoch() {
  sysctl -n kern.boottime | sed -E 's/.*\{ sec = ([0-9]+),.*/\1/'
}

ensure_tis_tool() {
  mkdir -p "$TOOL_DIR"
  if [[ ! -x "$TIS_TOOL" || "$ROOT_DIR/scripts/register-input-source.swift" -nt "$TIS_TOOL" ]]; then
    swiftc "$ROOT_DIR/scripts/register-input-source.swift" -o "$TIS_TOOL" -framework Carbon
  fi
}

source_id() {
  /usr/libexec/PlistBuddy -c "Print :ComponentInputModeDict:tsVisibleInputModeOrderedArrayKey:0" \
    "$1/Contents/Info.plist" 2>/dev/null || true
}

# ---------- 校验模式 ----------
if [[ "${1:-}" == "--verify" ]]; then
  if [[ ! -d "$TARGET_APP" ]]; then
    echo "FAIL: 未安装 $TARGET_APP" >&2
    exit 1
  fi
  sid="$(source_id "$TARGET_APP")"
  stamp=0
  if [[ -f "$STAMP" ]]; then stamp="$(cat "$STAMP")"; fi
  boot="$(boot_epoch)"
  echo "已安装:      $TARGET_APP"
  echo "输入源 ID:   ${sid:-<缺失>}"
  echo "安装时间戳:  $stamp ($(date -r "$stamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?'))"
  echo "本次开机:    $boot ($(date -r "$boot" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?'))"

  if (( stamp > 0 && boot < stamp )); then
    cat >&2 <<EOF

INCONCLUSIVE: 本次登录早于安装，HIToolbox 还没有扫描过这份 bundle。
请先注销并重新登录（或重启），再重新执行：./scripts/install-dev.sh --verify
EOF
    exit 2
  fi

  ensure_tis_tool
  if [[ -n "$sid" ]] && "$TIS_TOOL" find "$sid"; then
    echo "PASS: 系统输入源列表已包含 ${sid}。可到「系统设置 → 键盘 → 输入法」添加「简体中文 → 启椟 Durn」。"
    exit 0
  fi
  echo "FAIL: 已登录扫描仍未列出 ${sid}。请把本命令输出提供给开发者继续定位。" >&2
  exit 1
fi

# ---------- 安装模式 ----------
if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

mkdir -p "$TARGET_DIR"
pkill -f "$TARGET_APP/Contents/MacOS/Durn" 2>/dev/null || true
rm -rf "$TARGET_APP"
ditto "$APP" "$TARGET_APP"

# 1. 静态校验：可执行位、plist、签名
if [[ ! -x "$TARGET_APP/Contents/MacOS/Durn" ]]; then
  echo "错误：$TARGET_APP/Contents/MacOS/Durn 缺失或不可执行" >&2
  exit 1
fi
plutil -lint "$TARGET_APP/Contents/Info.plist" >/dev/null
codesign --verify --strict "$TARGET_APP"

BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$TARGET_APP/Contents/Info.plist")
SOURCE_ID="$(source_id "$TARGET_APP")"

# 2. 输入源 ID 唯一性（bundle 级不得与 mode 级相同）
python3 - "$TARGET_APP/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    plist = plistlib.load(fh)
seen, dup = [], []
top = plist.get("TISInputSourceID")
if isinstance(top, str):
    seen.append(top)
for key, mode in plist.get("ComponentInputModeDict", {}).get("tsInputModeListKey", {}).items():
    mid = mode.get("TISInputSourceID", key)
    if mid in seen:
        dup.append(mid)
    seen.append(mid)
if dup:
    print("错误：输入源 ID 重复：%s" % ", ".join(sorted(set(dup))), file=sys.stderr)
    sys.exit(1)
PY

# 3. 清理指向构建产物的同 ID LaunchServices 记录，避免解析到非安装目录的副本
if [[ -x "$LSREGISTER" ]]; then
  for dup in \
    "$ROOT_DIR/dist/Durn.app" \
    "$ROOT_DIR/dist/pkgroot/Library/Input Methods/Durn.app" \
    "$ROOT_DIR"/dist/Durn-*/Durn.app ; do
    [[ -e "$dup" ]] && "$LSREGISTER" -u "$dup" >/dev/null 2>&1 || true
  done
  "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
fi

# 4. 尽力触发 TIS 注册（返回值不可作为成功判据，仅作提示）
ensure_tis_tool
"$TIS_TOOL" register "$TARGET_APP" >/dev/null 2>&1 || true

# 5. 记录安装时刻，供 --verify 判定「本次登录是否可能扫描过」
date +%s > "$STAMP"

echo "installed: $TARGET_APP"
echo "bundle:    $BUNDLE_ID"
echo "source:    $SOURCE_ID"
cat <<EOF

已完成安装。系统输入源列表在登录时构建，因此：
  1. 注销并重新登录，或重启；
  2. 重新登录后执行：./scripts/install-dev.sh --verify
     只有这一步的 PASS/FAIL 才是确定结论。
  3. 若 PASS，再到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」。
EOF
