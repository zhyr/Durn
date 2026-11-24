#!/bin/bash
# 开发安装：把 Durn.app 安装到当前用户的输入法目录。
# 安装后需要注销/重新登录，并在「系统设置 → 键盘 → 输入法」中添加并启用 Durn。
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

cat <<EOF
installed: $TARGET_APP

下一步（必须由人工完成）：
1. 注销并重新登录 macOS（输入法缓存需要刷新）。
2. 打开「系统设置 → 键盘 → 输入法 → 编辑」，添加「简体中文 → 启椟 Durn」。
3. 使用 Ctrl+Space 切换到 Durn，在文本框中输入 nihao 验证候选与上屏。
EOF
