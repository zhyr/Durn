#!/usr/bin/env bash
# K-041：菜单结构 / 功能直达快捷键 / 进程内 action 执行 / 窗口可见性自检。
#
# 注意：本脚本只做「进程内自检」——它直接调用 DurnMenuActions / NSApp.sendAction，
# 不经过 TextInputMenuAgent，因此不能证明系统输入法菜单真实点击可用。
# 系统菜单的真实跨进程验收请用 scripts/test-menu-real-click.sh（AX 点击 + durn.log 断言）。
#
# 与只做静态契约检查的单测不同，这里要求诊断真的执行每个菜单项的
# target-action，并验证窗口在输入法 accessory 进程里的呈现属性：
# windowNumber > 0、isVisible、hidesOnDeactivate == false。
# 外部打开类（Finder / 编辑器）与破坏性动作不真执行，必须如实列在
# notExecuted 里并给出原因，绝不静默算作通过。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"
OUT_FILE="$(mktemp -t durn-k041-menu.XXXXXX.json)"
ERR_FILE="$(mktemp -t durn-k041-menu.XXXXXX.err)"
SHOT="$(mktemp -t durn-k041-menu.XXXXXX.png)"
trap 'rm -f "$OUT_FILE" "$ERR_FILE" "$SHOT"' EXIT
rm -f "$SHOT"

if [ ! -x "$BIN" ]; then
  echo "FAIL: 缺少开发二进制 $BIN，请先运行 scripts/build-dev.sh" >&2
  exit 1
fi

DURN_PROJECT_ROOT="$ROOT_DIR" DURN_DIAG_MENU_SCREENSHOT="$SHOT" \
  perl -e 'alarm 180; exec @ARGV' "$BIN" --diagnose-menu-actions \
  >"$OUT_FILE" 2>"$ERR_FILE" || true

if [ ! -s "$OUT_FILE" ]; then
  echo "FAIL: --diagnose-menu-actions 没有输出（可能超时或崩溃）" >&2
  head -20 "$ERR_FILE" >&2 || true
  exit 1
fi

python3 - "$OUT_FILE" "$SHOT" <<'PY'
import json, os, sys

report_path, shot = sys.argv[1], sys.argv[2]
try:
    with open(report_path, encoding="utf-8") as handle:
        d = json.load(handle)
except Exception as exc:
    print("FAIL: 诊断没有输出合法 JSON: %s" % exc, file=sys.stderr)
    sys.exit(1)


def need(condition, message):
    if not condition:
        print("FAIL: " + message, file=sys.stderr)
        sys.exit(1)


need(d.get("healthy") is True, "菜单分区 / 快捷键 / 窗口可见性自检未通过")
need(d.get("flatDuplicates") == [], "菜单不应再有重复条目")

top = d.get("topLevelTitles") or []
# 一级只保留用户确认的 5 类入口 + 关于；功能项必须收进对应二级菜单。
expected_top = ["偏好设置…", "输入习惯…", "AI 优化…", "插件管理…",
                "数据与个性化…", "关于启椟 Durn"]
need(top == expected_top,
     "一级菜单必须严格是 %s，实际 %s" % (expected_top, top))

ai = d.get("aiChildren") or []
plugins = d.get("pluginChildren") or []
data = d.get("dataChildren") or []
about = d.get("aboutChildren") or []
required = {
    "AI 优化…": (ai, ["AI API 配置…", "编程优化…", "快速翻译…"]),
    "插件管理…": (plugins, ["语音输入", "录音笔笔记…", "截图",
                          "截图翻译", "录屏"]),
    "数据与个性化…": (data, ["设备与同步…", "剪贴板历史…", "隔空传送…",
                          "提示词 / 常用语…", "编辑自定义短语…", "打开个性化调频词表…",
                          "重新载入用户数据", "打开数据目录…", "查看日志…",
                          "查看学习习惯模型…", "恢复默认设置…"]),
    "关于启椟 Durn": (about, ["检查更新…", "访问社区", "帮助与反馈",
                            "关于启椟 Durn…"]),
}
for parent, (actual, titles) in required.items():
    for title in titles:
        need(title in actual, "「%s」下一级缺少「%s」" % (parent, title))

# 除一级入口外，任何功能项都不能再平铺在第一层。
allowed_top = set(expected_top)
need(not any(t not in allowed_top for t in top),
     "仍有功能项残留在第一层（应为二级子菜单）")

reports = d.get("shortcutReports") or []
# 16 条功能直达快捷键里，管理词典 / 管理全部插件属于纯配置项，只在偏好设置里。
need(len(reports) == 14, "功能直达快捷键应有 14 条菜单项，实际 %d 条" % len(reports))
external = {"打开数据目录…", "查看日志…", "打开个性化调频词表…"}
for r in reports:
    tag = r.get("label", r.get("id", "?"))
    for key in ("resolved", "capsLockIgnored", "extraModifierRejected",
                "menuItemFound", "actionMatches", "keyEquivalentMatches",
                "modifierMaskMatches"):
        need(r.get(key) is True, "%s 的 %s 未通过" % (tag, key))
    if r.get("title") not in external:
        need(r.get("executed") is True, "%s 没有真执行菜单 action" % tag)

windows = d.get("windowReports") or []
need(len(windows) >= 9, "窗口类动作真执行数量不足：%d" % len(windows))
for w in windows:
    need(w.get("presentable") is True,
         "「%s」窗口在输入法进程里不可见（windowNumber=%s isVisible=%s hidesOnDeactivate=%s）"
         % (w.get("title"), w.get("windowNumber"), w.get("isVisible"), w.get("hidesOnDeactivate")))
    need(w.get("hidesOnDeactivate") is False,
         "「%s」窗口仍未关闭 hidesOnDeactivate，实机点开会被 WindowServer 隐藏" % w.get("title"))

tabs = d.get("settingsTabReports") or []
need(len(tabs) == 5, "偏好设置 tab 切换证据缺失：期望 5 项，实际 %d 项" % len(tabs))
for t in tabs:
    need(t.get("passed") is True,
         "点「%s」后窗口没有真的切到「%s」（实际：%s，窗口可见=%s）"
         % (t.get("id"), t.get("expectedTab"), t.get("actualTab"), t.get("windowVisible")))

side = d.get("sideEffectActionsVerified") or []
need("重新载入用户数据:reloadDataNotification" in side, "重新载入用户数据通知没有真实发出")
need("语音输入:voiceToggleNotification" in side, "语音输入切换通知没有真实发出")
need("恢复默认设置…:actionVerified" in side, "恢复默认设置菜单接线没有验证")

not_executed = d.get("notExecuted") or []
need(set(not_executed) == external | {"恢复默认设置…"},
     "未执行项必须如实列出 3 个外部打开动作 + 1 个破坏性动作")
need(bool(d.get("notExecutedReason")), "未执行原因不能为空")

need(d.get("screenshotBytes", 0) > 0, "缺少真实窗口截图字节数")
need(d.get("screenshotSource") in ("window-server", "view-cache"),
     "窗口截图来源不真实：%s" % d.get("screenshotSource"))
need(os.path.exists(shot) and os.path.getsize(shot) > 0, "截图文件没有真落盘")

tab_summary = "、".join("%s→%s" % (t["id"], t["actualTab"]) for t in tabs)
print("PASS(进程内自检): 一级 5 类入口 + 关于 / 功能项正确归入二级子菜单 / 14 条直达快捷键 / "
      "每个 action 真执行 / %d 个窗口真实可见 / 偏好设置真实切 tab（%s，截图 %dB；"
      "外部打开与破坏性动作已如实标注未执行）"
      % (len(windows), tab_summary, d["screenshotBytes"]))
PY
