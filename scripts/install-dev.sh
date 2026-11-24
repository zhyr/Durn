#!/bin/bash
# 开发安装：把 Durn.app 安装到当前用户的输入法目录，并尝试让系统立即识别它。
# 若系统仍未识别，则需要注销/重新登录后在「系统设置 → 键盘 → 输入法」中启用 Durn。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/dist/Durn.app"

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

TARGET_DIR="$HOME/Library/Input Methods"
TARGET_APP="$TARGET_DIR/Durn.app"
mkdir -p "$TARGET_DIR"

pkill -f "$TARGET_APP/Contents/MacOS/Durn" 2>/dev/null || true
rm -rf "$TARGET_APP"
ditto "$APP" "$TARGET_APP"

# 1. 校验复制结果：可执行文件、plist、签名
if [[ ! -x "$TARGET_APP/Contents/MacOS/Durn" ]]; then
  echo "错误：$TARGET_APP/Contents/MacOS/Durn 缺失或不可执行" >&2
  exit 1
fi
plutil -lint "$TARGET_APP/Contents/Info.plist" >/dev/null
codesign --verify --strict "$TARGET_APP"

# 2. 校验输入源 ID 唯一：bundle 级 TISInputSourceID 不得与任一输入模式 ID 相同。
#    重复 ID 会让 HIToolbox 无法为该 bundle 建立输入源，表现为系统里完全看不到该输入法。
python3 - "$TARGET_APP/Contents/Info.plist" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    plist = plistlib.load(handle)

seen = []
duplicates = []
top_level = plist.get("TISInputSourceID")
if isinstance(top_level, str):
    seen.append(top_level)

modes = plist.get("ComponentInputModeDict", {}).get("tsInputModeListKey", {})
for mode_key, mode in modes.items():
    mode_id = mode.get("TISInputSourceID", mode_key)
    if mode_id in seen:
        duplicates.append(mode_id)
    seen.append(mode_id)

if duplicates:
    print("错误：输入源 ID 重复：%s" % ", ".join(sorted(set(duplicates))), file=sys.stderr)
    print("顶层 TISInputSourceID 只能用于 bundle 级输入源，不能与输入模式 ID 相同。", file=sys.stderr)
    sys.exit(1)
PY

SOURCE_ID=$(/usr/libexec/PlistBuddy -c "Print :ComponentInputModeDict:tsVisibleInputModeOrderedArrayKey:0" \
  "$TARGET_APP/Contents/Info.plist" 2>/dev/null || true)
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$TARGET_APP/Contents/Info.plist")

# 3. 刷新 LaunchServices 并触发 TIS 注册（可能免去注销）
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
fi

TOOL_DIR="$ROOT_DIR/dist/.tools"
mkdir -p "$TOOL_DIR"
TIS_TOOL="$TOOL_DIR/register-input-source"
if [[ ! -x "$TIS_TOOL" || "$ROOT_DIR/scripts/register-input-source.swift" -nt "$TIS_TOOL" ]]; then
  swiftc "$ROOT_DIR/scripts/register-input-source.swift" -o "$TIS_TOOL" -framework Carbon
fi
"$TIS_TOOL" register "$TARGET_APP" || true

echo "installed: $TARGET_APP"
echo "bundle:    $BUNDLE_ID"
echo "source:    $SOURCE_ID"

if [[ -n "$SOURCE_ID" ]] && "$TIS_TOOL" find "$SOURCE_ID"; then
  cat <<EOF

系统已识别该输入源，无需注销重登。下一步（人工）：
1. 打开「系统设置 → 键盘 → 输入法 → 编辑」，添加「简体中文 → 启椟 Durn」。
2. 用「输入法」菜单或 Ctrl+Space 切换到 Durn，在文本框中输入 nihao 验证候选与上屏。
EOF
else
  cat <<EOF

系统尚未列出该输入源。请按顺序处理：
1. 注销并重新登录 macOS（HIToolbox 在登录时扫描 ~/Library/Input Methods）。
2. 重新登录后再次执行本脚本，确认输出中出现 "found id=$SOURCE_ID"。
3. 打开「系统设置 → 键盘 → 输入法 → 编辑」，添加「简体中文 → 启椟 Durn」。
EOF
fi
