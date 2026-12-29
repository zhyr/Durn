#!/bin/bash
# 全量验证：开发构建 → 单元测试 → 集成测试 → 仿真重放 → 候选窗口映射 → 语音 composer
# → 隔空传送窗口 / 连接码 → 剪贴板历史窗口 → 提示词 / 常用语窗口
# → 截图 / 翻译 / 录屏窗口 → 快速翻译 → AI API 配置与服务联通
# → 同步配置 / 剪贴板 / AI / 个性化 / 文件传输端到端
# → Caps Lock 中英互切 → 四动作快捷键与本地文件保存
# → 偏好设置保存链路 → 浅 / 深品牌图标 → 菜单层级与功能快捷键
# → 设计系统色板 / 对比度 / 文案门禁 → universal 架构门禁
# → 选词 / 上屏延迟门禁 → 交付 app 新鲜度门禁（22 步）。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 任一步失败立刻把真实命令与退出码打到 stderr，避免只看到一个没有上下文的 exit 1。
trap 'code=$?; if (( code != 0 )); then echo "FAIL: 门禁命令失败（exit ${code}），见上方最近一个 == N/22 == 步骤" >&2; fi; exit "$code"' EXIT

echo "== 1/22 build-dev + deliverable app =="
"$ROOT_DIR/scripts/build-dev.sh"
# 交付物必须与源码同步构建：只构建 CLI 会让 dist/Durn.app 停留在旧内核，
# 门禁全绿但用户装到的是不含最新策略的旧输入法（2026-12-02 实测 P0）。
# build-app.sh 内部复用已构建的 CLI，含词库编译器校验；DURN_REUSE_APP=1
# 的 release 流程会提前 exit，不会覆盖已签名的公证产物。
"$ROOT_DIR/scripts/build-app.sh"

echo "== 2/22 unit tests =="
"$ROOT_DIR/scripts/test-unit.sh"

echo "== 3/22 integration tests =="
"$ROOT_DIR/scripts/test-integration.sh"

echo "== 4/22 replay =="
"$ROOT_DIR/scripts/test-replay.sh"
# 语音 / 键盘交接：真实控制器键路由 + 真实文本宿主模型（不 sleep、可控 ASR）
"$ROOT_DIR/scripts/test-voice-handoff.sh"
# 中英混输后处理：同一语料对比 v0.1.41 口径与当前口径
"$ROOT_DIR/scripts/test-voice-mixed.sh"

echo "== 5/22 candidate panel window regression =="
"$ROOT_DIR/scripts/test-panel.sh"

echo "== 6/22 composer voice input regression =="
"$ROOT_DIR/scripts/test-voice.sh"

echo "== 7/22 air transfer window and pairing code regression =="
"$ROOT_DIR/scripts/test-air-transfer.sh"

echo "== 8/22 clipboard history window regression =="
"$ROOT_DIR/scripts/test-clipboard-history.sh"

echo "== 9/22 snippet library window regression =="
"$ROOT_DIR/scripts/test-snippets.sh"

echo "== 10/22 capture, annotation and translation window regression =="
"$ROOT_DIR/scripts/test-capture.sh"

echo "== 11/22 quick translate hotkeys and fallback chain regression =="
"$ROOT_DIR/scripts/test-quick-translate.sh"

echo "== 12/22 AI API config and service connectivity regression =="
"$ROOT_DIR/scripts/test-ai.sh"

echo "== 13/22 sync config, clipboard, AI config, personalization and file transfer =="
"$ROOT_DIR/scripts/test-sync.sh"

echo "== 14/22 caps lock mode switch regression =="
"$ROOT_DIR/scripts/test-caps-lock.sh"

echo "== 15/22 four hotkeys and local file saving regression =="
"$ROOT_DIR/scripts/test-hotkeys.sh"

echo "== 16/22 preference settings persistence regression =="
"$ROOT_DIR/scripts/test-settings.sh"

echo "== 17/22 light / dark brand icons regression =="
"$ROOT_DIR/scripts/test-icons.sh"

echo "== 18/22 menu hierarchy, function shortcuts and real window visibility =="
"$ROOT_DIR/scripts/test-menu-actions.sh"

echo "== 19/22 design system palette, contrast, copy and icon discipline =="
"$ROOT_DIR/scripts/test-design-system.sh"

echo "== 20/22 universal binary architecture gate =="
"$ROOT_DIR/scripts/verify-universal.sh" \
  "$ROOT_DIR/.build/manual/bin/durn-imk" \
  "$ROOT_DIR/.build/manual/bin/durn-core-service" \
  "$ROOT_DIR/.build/manual/bin/durn-replay" \
  "$ROOT_DIR/.build/manual/bin/durn-data"

echo "== 21/22 selection and commit latency gate =="
"$ROOT_DIR/scripts/test-perf.sh"

# 资源占用报告（非门禁）：内存分阶段采样 + 每键/上屏 p50/p90/p95/p99。
echo "== resource footprint and per-key latency report =="
"$ROOT_DIR/scripts/test-resources.sh"

echo "== 22/22 deliverable app freshness gate =="
"$ROOT_DIR/scripts/verify-app-freshness.sh"

echo "== all checks passed =="
