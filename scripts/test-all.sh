#!/bin/bash
# 全量验证：开发构建 → 单元测试 → 集成测试 → 仿真重放 → 候选窗口映射 → 语音 composer
# → 隔空传送窗口 / 连接码 → 剪贴板历史窗口 → 提示词 / 常用语窗口
# → 截图 / 翻译 / 录屏窗口 → 快速翻译 → AI API 配置与服务联通
# → 同步配置 / 剪贴板 / AI / 个性化 / 文件传输端到端
# → Caps Lock 中英互切 → 四动作快捷键与本地文件保存
# → 偏好设置保存链路 → 浅 / 深品牌图标 → 菜单层级与功能快捷键
# → 设计系统色板 / 对比度 / 文案门禁 → universal 架构门禁（20 步）。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "== 1/20 build-dev =="
"$ROOT_DIR/scripts/build-dev.sh"

echo "== 2/20 unit tests =="
"$ROOT_DIR/scripts/test-unit.sh"

echo "== 3/20 integration tests =="
"$ROOT_DIR/scripts/test-integration.sh"

echo "== 4/20 replay =="
"$ROOT_DIR/scripts/test-replay.sh"

echo "== 5/20 candidate panel window regression =="
"$ROOT_DIR/scripts/test-panel.sh"

echo "== 6/20 composer voice input regression =="
"$ROOT_DIR/scripts/test-voice.sh"

echo "== 7/20 air transfer window and pairing code regression =="
"$ROOT_DIR/scripts/test-air-transfer.sh"

echo "== 8/20 clipboard history window regression =="
"$ROOT_DIR/scripts/test-clipboard-history.sh"

echo "== 9/20 snippet library window regression =="
"$ROOT_DIR/scripts/test-snippets.sh"

echo "== 10/20 capture, annotation and translation window regression =="
"$ROOT_DIR/scripts/test-capture.sh"

echo "== 11/20 quick translate hotkeys and fallback chain regression =="
"$ROOT_DIR/scripts/test-quick-translate.sh"

echo "== 12/20 AI API config and service connectivity regression =="
"$ROOT_DIR/scripts/test-ai.sh"

echo "== 13/20 sync config, clipboard, AI config, personalization and file transfer =="
"$ROOT_DIR/scripts/test-sync.sh"

echo "== 14/20 caps lock mode switch regression =="
"$ROOT_DIR/scripts/test-caps-lock.sh"

echo "== 15/20 four hotkeys and local file saving regression =="
"$ROOT_DIR/scripts/test-hotkeys.sh"

echo "== 16/20 preference settings persistence regression =="
"$ROOT_DIR/scripts/test-settings.sh"

echo "== 17/20 light / dark brand icons regression =="
"$ROOT_DIR/scripts/test-icons.sh"

echo "== 18/20 menu hierarchy, function shortcuts and real window visibility =="
"$ROOT_DIR/scripts/test-menu-actions.sh"

echo "== 19/20 design system palette, contrast, copy and icon discipline =="
"$ROOT_DIR/scripts/test-design-system.sh"

echo "== 20/20 universal binary architecture gate =="
"$ROOT_DIR/scripts/verify-universal.sh" \
  "$ROOT_DIR/.build/manual/bin/durn-imk" \
  "$ROOT_DIR/.build/manual/bin/durn-core-service" \
  "$ROOT_DIR/.build/manual/bin/durn-replay" \
  "$ROOT_DIR/.build/manual/bin/durn-data"

echo "== all checks passed =="
