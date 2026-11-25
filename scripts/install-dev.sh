#!/bin/bash
# 开发安装：以 pkg 形式安装到系统级 /Library/Input Methods。
# 依据（2026-11-25，见 reports/INSTALL_MECHANISM.md）：
#   1. Squirrel 与 HallelujahIM 都通过 pkg 安装到 /Library/Input Methods；
#   2. HallelujahIM 的 postinstall 会主动删除 ~/Library/Input Methods 下的旧副本；
#   3. 本机实测：用户级目录里的 Durn.app 在 LaunchServices 记录中带 launch-disabled，
#      登录扫描后仍不在 TIS 列表中，而系统级安装的 Squirrel/WeType 没有该标志。
#
# 用法：
#   ./scripts/install-dev.sh           构建 pkg；非 root 时打印需要执行的 sudo 命令
#   sudo ./scripts/install-dev.sh      安装到 /Library/Input Methods
#   ./scripts/install-dev.sh --verify  只判定本次登录会话是否已包含输入源（确定结论）
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/packaging/Info.plist")"
PKG="$ROOT_DIR/dist/Durn-$VERSION-unsigned.pkg"
TARGET_DIR="/Library/Input Methods"
TARGET_APP="$TARGET_DIR/Durn.app"
STAMP="$TARGET_DIR/.durn-install-stamp"
TOOL_DIR="$ROOT_DIR/dist/.tools"
TIS_TOOL="$TOOL_DIR/register-input-source"
PKG_ID="com.durn.ime.pkg"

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
  # 传统单模式形态没有 ComponentInputModeDict，输入源 ID 等于 bundle id
  local mode_id
  mode_id="$(/usr/libexec/PlistBuddy -c "Print :ComponentInputModeDict:tsVisibleInputModeOrderedArrayKey:0" \
    "$1/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -n "$mode_id" ]]; then
    printf '%s\n' "$mode_id"
    return 0
  fi
  /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$1/Contents/Info.plist" 2>/dev/null || true
}

console_user_home() {
  local user home
  user="$(/usr/bin/stat -f%Su /dev/console)"
  if [[ -z "$user" || "$user" == "root" || "$user" == "loginwindow" ]]; then
    return 1
  fi
  home="$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
  [[ -n "$home" ]] && printf '%s\n' "$home"
}

# ---------- 校验模式 ----------
if [[ "${1:-}" == "--verify" ]]; then
  if [[ ! -d "$TARGET_APP" ]]; then
    echo "FAIL: 未安装 ${TARGET_APP}（当前是用户级安装？本仓库已改为系统级 pkg 安装）" >&2
    exit 1
  fi
  sid="$(source_id "$TARGET_APP")"
  stamp=0
  if [[ -f "$STAMP" ]]; then stamp="$(cat "$STAMP")"; fi
  boot="$(boot_epoch)"
  echo "已安装:      $TARGET_APP"
  echo "安装回执:    $(pkgutil --pkg-info "$PKG_ID" 2>/dev/null | sed -n 's/^version: /pkg /p' || true)"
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
if [[ "$(id -u)" -ne 0 ]]; then
  "$ROOT_DIR/scripts/build-pkg.sh"
  cat <<EOF

Durn 现在按参考实现安装到系统级目录，需要管理员权限。
请执行：

  sudo "$ROOT_DIR/scripts/install-dev.sh"

安装完成后注销并重新登录，再执行：

  "$ROOT_DIR/scripts/install-dev.sh" --verify
EOF
  exit 3
fi

if [[ ! -f "$PKG" ]]; then
  echo "错误：缺少 ${PKG}。请先以普通用户运行 ./scripts/build-pkg.sh。" >&2
  exit 1
fi

# 清理上次失败安装可能重定位到工作区的 root 副本，避免它继续作为同 ID 目标
rm -rf "$ROOT_DIR/dist/Durn-0.1.0"

# 清理用户级旧副本（HallelujahIM 的 postinstall 也做同样的事），避免同 ID 双份输入源
if home="$(console_user_home)"; then
  rm -rf "$home/Library/Input Methods/Durn.app"
  rm -f "$home/Library/Input Methods/.durn-install-stamp"
fi

/usr/sbin/installer -pkg "$PKG" -target /

# 4. 静态校验：可执行位、plist、签名、安装回执
if [[ ! -x "$TARGET_APP/Contents/MacOS/Durn" ]]; then
  echo "错误：$TARGET_APP/Contents/MacOS/Durn 缺失或不可执行" >&2
  exit 1
fi
plutil -lint "$TARGET_APP/Contents/Info.plist" >/dev/null
codesign --verify --strict "$TARGET_APP"

# 5. 记录安装时刻，供 --verify 判定「本次登录是否可能扫描过」
date +%s > "$STAMP"

echo "installed: $TARGET_APP"
echo "bundle:    $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET_APP/Contents/Info.plist")"
echo "source:    $(source_id "$TARGET_APP")"
echo "pkg:       $(pkgutil --pkg-info "$PKG_ID" 2>/dev/null | sed -n 's/^version: /pkg /p' || true)"
cat <<EOF

安装完成。系统输入源列表在登录时构建，因此：
  1. 注销并重新登录，或重启；
  2. 重新登录后执行：./scripts/install-dev.sh --verify
     只有这一步的 PASS/FAIL 才是确定结论。
  3. 若 PASS，再到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」。
EOF
