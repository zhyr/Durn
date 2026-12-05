#!/usr/bin/env bash
# 系统输入法菜单的真实跨进程验收。
#
# 与 test-menu-actions.sh 的进程内自检不同，本脚本用辅助功能（AX）真实点击
# TextInputMenuAgent 托管的一级入口，再点击 Durn 自有 NSMenu 的分组项，
# 最后只认 durn.log 里的真实投递证据：
#   · menu route start ... selector=openFunctionMenu: ... level=1
#   · function menu show ...
#   · menu route start ... selector=openAIConfig: ... level=2
#   · open ai config
#   · window shown name="启椟 Durn · AI API 配置" visible=true
#
# 任何一步定位/点击失败都以 BLOCKED（退出码 2）结束，绝不把进程内诊断当 PASS。
#
# 前置条件：Durn 已安装并作为当前输入法、终端具备辅助功能权限、交互式登录会话。
# 需要针对开发二进制时可用 DURN_PID / DURN_LOG 覆盖。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG="${DURN_LOG:-$HOME/Library/Application Support/Durn/logs/durn.log}"
HELPER_SRC="$ROOT_DIR/scripts/ax-menu-press.swift"
HELPER_BIN="$(mktemp -t durn-ax-menu-press.XXXXXX)"
trap 'rm -f "$HELPER_BIN"' EXIT

if [ ! -f "$HELPER_SRC" ]; then
  echo "FAIL: 缺少 $HELPER_SRC" >&2
  exit 1
fi
if [ ! -r "$LOG" ]; then
  echo "BLOCKED: 读不到 durn.log（$LOG）" >&2
  exit 2
fi

xcrun swiftc -O "$HELPER_SRC" -o "$HELPER_BIN"

TIMA_PID="${TIMA_PID:-$(pgrep -x TextInputMenuAgent | head -1 || true)}"
DURN_PID="${DURN_PID:-$(pgrep -f '/Library/Input Methods/Durn.app/Contents/MacOS/Durn' | head -1 || true)}"

if [ -z "${TIMA_PID:-}" ]; then
  echo "BLOCKED: 找不到 TextInputMenuAgent 进程" >&2
  exit 2
fi
if [ -z "${DURN_PID:-}" ]; then
  echo "BLOCKED: 找不到已安装的 Durn 输入法进程（可用 DURN_PID 指定）" >&2
  exit 2
fi

START_LINE="$(wc -l < "$LOG" | tr -d ' ')"

echo "== AX 真实点击：TextInputMenuAgent(pid=$TIMA_PID) → 功能菜单… =="
"$HELPER_BIN" input "$TIMA_PID" "功能菜单…" || exit $?
sleep 0.6

echo "== AX 真实点击：Durn(pid=$DURN_PID) 自有菜单 → AI 优化… → AI API 配置… =="
"$HELPER_BIN" app "$DURN_PID" "AI 优化…" "AI API 配置…" || exit $?

# 上面两次点击各自会写日志；给窗口呈现与异步落盘留出时间。
sleep 1.2
NEW_LOG="$(mktemp -t durn-real-click.XXXXXX.log)"
trap 'rm -f "$HELPER_BIN" "$NEW_LOG"' EXIT
tail -n "+$((START_LINE + 1))" "$LOG" > "$NEW_LOG" || true

fail() {
  echo "FAIL: $1" >&2
  echo "---- 新增 durn.log ----" >&2
  cat "$NEW_LOG" >&2
  exit 1
}

grep -Eq 'menu route start .*selector=openFunctionMenu: .*level=1' "$NEW_LOG" \
  || fail "一级「功能菜单…」没有产生真实 route 日志"
grep -q 'function menu show' "$NEW_LOG" \
  || fail "自有 NSMenu 没有弹出（缺 function menu show）"
grep -Eq 'menu route start .*selector=openAIConfig: .*level=2' "$NEW_LOG" \
  || fail "自有菜单二级项「AI API 配置…」没有产生真实 route 日志"
grep -q 'open ai config' "$NEW_LOG" \
  || fail "openAIConfig 动作没有执行"
grep -q 'window shown name="启椟 Durn · AI API 配置"' "$NEW_LOG" \
  || fail "AI API 配置窗口没有真正呈现"

echo "PASS: 系统一级入口真实投递 + 自有 NSMenu 二级点击执行 + 窗口真实呈现"
