#!/bin/bash
# 用户级安装对照实验：判断「~/Library/Input Methods 是否被扫描」与「Durn bundle 是否被拒」。
#
# 背景（2026-11-25 已观测）：
#   安装时间 06:05:41，登录/开机 06:06:39（扫描晚于安装），`--verify` 仍 FAIL。
#   即：Durn 在登录扫描时确实没有被 HIToolbox 接受。探针误报已被排除。
#
# 设计（把需要重启的步骤压到一次）：
#   A. 对照组：/Library/Input Methods/Squirrel.app 的副本，改写为唯一 bundle ID / 连接名 / mode ID，
#      放进 ~/Library/Input Methods。若它出现，说明用户级目录可被扫描且 IMK plist 结构有效。
#   B. 实验组：Durn.app 的副本，补上「两个可用输入法都有、Durn 缺失、且可能影响输入源构建」的基础键
#      + 真实图标资源（补键依据见 reports/KNOWN_ISSUES.md K-019），同样放进该目录。
#   C. 一次重启后，`verify` 同时检查三者：探针、实验组、原 Durn。
#
# 判定：
#   probe=PASS exp=PASS → 用户级目录正常，补键足以注册；差异回到 Durn 原 bundle 的代码/资源。
#   probe=PASS exp=FAIL → 用户级目录正常，问题在 Durn 的键/资源/代码。
#   probe=FAIL           → 用户级目录在本机不可用（或需系统级安装）；转 /Library 对照（见 K-018）。
#
# 用法：
#   ./scripts/experiment-user-level.sh prepare   # 生成探针与实验组（需在用户终端执行，沙箱禁止写该目录）
#   # 注销并重新登录，或重启
#   ./scripts/experiment-user-level.sh verify    # 给出判定矩阵
#   ./scripts/experiment-user-level.sh cleanup  # 删除探针与实验组
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${DURN_IM_DEST:-$HOME/Library/Input Methods}"
PROBE="$DEST/DurnProbe.app"
EXP="$DEST/DurnExp.app"
STAMP="$DEST/.durn-exp-stamp"
SQUIRREL="/Library/Input Methods/Squirrel.app"
ICON_SRC="$ROOT_DIR/docs/启椟Durn.png"
TOOL_DIR="$ROOT_DIR/dist/.tools"
TIS_TOOL="$TOOL_DIR/register-input-source"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

PROBE_ID="com.durn.probe.hans"
EXP_ID="com.durn.experiment.zh"
DURN_ID="com.durn.inputmethod.zh"

say() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

boot_epoch() { sysctl -n kern.boottime | sed -E 's/.*\{ sec = ([0-9]+),.*/\1/'; }

ensure_tis_tool() {
  mkdir -p "$TOOL_DIR"
  if [[ ! -x "$TIS_TOOL" || "$ROOT_DIR/scripts/register-input-source.swift" -nt "$TIS_TOOL" ]]; then
    swiftc "$ROOT_DIR/scripts/register-input-source.swift" -o "$TIS_TOOL" -framework Carbon
  fi
}

make_icons() { # $1 = Resources 目录
  local res="$1" iconset sizes s d
  [[ -f "$ICON_SRC" ]] || return 0
  sips -s format png -z 32 32 "$ICON_SRC" --out "$res/InputMethodIcon.png" >/dev/null 2>&1 || true
  iconset="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$iconset"
  for s in 16 32 128 256 512; do
    sips -z "$s" "$s" "$ICON_SRC" --out "$iconset/icon_${s}x${s}.png" >/dev/null 2>&1 || true
    d=$((s * 2))
    sips -z "$d" "$d" "$ICON_SRC" --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null 2>&1 || true
  done
  iconutil -c icns "$iconset" -o "$res/AppIcon.icns" >/dev/null 2>&1 || true
}

prepare() {
  [[ -d "$SQUIRREL" ]] || die "找不到对照源 $SQUIRREL"
  [[ -d "$ROOT_DIR/dist/Durn.app" ]] || "$ROOT_DIR/scripts/build-app.sh"
  mkdir -p "$DEST"
  rm -rf "$PROBE" "$EXP"

  # --- A. 对照组：Squirrel 副本，仅改标识 ---
  ditto "$SQUIRREL" "$PROBE"
  python3 - "$PROBE" <<'PY'
import os, plistlib, sys
p = os.path.join(sys.argv[1], "Contents", "Info.plist")
with open(p, "rb") as fh:
    d = plistlib.load(fh)
d["CFBundleIdentifier"] = "com.durn.probe"
d["CFBundleName"] = "DurnProbe"
d["CFBundleDisplayName"] = "Durn 探针"
d["InputMethodConnectionName"] = "DurnProbe_1_Connection"
cid = d["ComponentInputModeDict"]
modes = cid["tsInputModeListKey"]
new = {}
for key, mode in modes.items():
    nk = "com.durn.probe.hans" if key.endswith("Hans") else "com.durn.probe.hant"
    mode["TISInputSourceID"] = nk
    new[nk] = mode
cid["tsInputModeListKey"] = new
cid["tsVisibleInputModeOrderedArrayKey"] = list(new)
with open(p, "wb") as fh:
    plistlib.dump(d, fh)
print("probe modes:", list(new))
PY
  plutil -lint "$PROBE/Contents/Info.plist" >/dev/null
  codesign --force --deep --sign - "$PROBE" >/dev/null 2>&1 || true

  # --- B. 实验组：Durn 副本 + 有依据的基础键 + 图标 ---
  ditto "$ROOT_DIR/dist/Durn.app" "$EXP"
  mkdir -p "$EXP/Contents/Resources"
  make_icons "$EXP/Contents/Resources"
  python3 - "$EXP" <<'PY'
import os, plistlib, sys
root = sys.argv[1]
p = os.path.join(root, "Contents", "Info.plist")
res = os.path.join(root, "Contents", "Resources")
with open(p, "rb") as fh:
    d = plistlib.load(fh)
d["CFBundleIdentifier"] = "com.durn.experiment"
d["CFBundleName"] = "DurnExp"
d["CFBundleDisplayName"] = "Durn 实验"
d["InputMethodConnectionName"] = "DurnExp_1_Connection"
# 依据：Squirrel 与 WeType 都有；IMKServer 的 delegate 类，缺省为 nil
d["InputMethodServerDelegateClass"] = "DurnInputController"
# 依据：Squirrel 与 WeType 都有；LaunchServices 标准键
d["CFBundleSupportedPlatforms"] = ["MacOSX"]
# 依据：Squirrel 与 WeType 都有真实图标文件；输入法图标影响输入源在菜单/设置中的呈现
if os.path.exists(os.path.join(res, "InputMethodIcon.png")):
    d["tsInputMethodIconFileKey"] = "InputMethodIcon.png"
if os.path.exists(os.path.join(res, "AppIcon.icns")):
    d["CFBundleIconFile"] = "AppIcon"
    d["CFBundleIconName"] = "AppIcon"
cid = d["ComponentInputModeDict"]
modes = cid["tsInputModeListKey"]
new = {}
for key, mode in modes.items():
    nk = "com.durn.experiment.zh"
    mode["TISInputSourceID"] = nk
    if "tsInputMethodIconFileKey" in d:
        mode["tsInputModeMenuIconFileKey"] = "InputMethodIcon.png"
        mode["tsInputModePaletteIconFileKey"] = "InputMethodIcon.png"
        mode["tsInputModeAlternateMenuIconFileKey"] = "InputMethodIcon.png"
    new[nk] = mode
cid["tsInputModeListKey"] = new
cid["tsVisibleInputModeOrderedArrayKey"] = list(new)
with open(p, "wb") as fh:
    plistlib.dump(d, fh)
print("exp modes:", list(new), "icon:", "tsInputMethodIconFileKey" in d)
PY
  plutil -lint "$EXP/Contents/Info.plist" >/dev/null
  codesign --force --sign - "$EXP" >/dev/null 2>&1 || true

  date +%s > "$STAMP"

  say "已准备："
  say "  对照 probe: $PROBE  ($PROBE_ID)"
  say "  实验 exp:   $EXP  ($EXP_ID)"
  say "  安装时刻:   $(cat "$STAMP")"
  say ""
  say "下一步：注销并重新登录（或重启），然后执行："
  say "  ./scripts/experiment-user-level.sh verify"
}

verify() {
  local boot stamp probe_rc=1 exp_rc=1 durn_rc=1
  boot="$(boot_epoch)"
  stamp=0
  if [[ -f "$STAMP" ]]; then stamp="$(cat "$STAMP")"; fi
  say "本次开机:  $boot"
  say "实验准备:  $stamp"
  if (( stamp == 0 )); then
    die "找不到 $STAMP，请先执行 prepare"
  fi
  if (( boot < stamp )); then
    say "INCONCLUSIVE: 本次登录早于实验准备，HIToolbox 尚未扫描。请注销重登后重跑 verify。"
    exit 2
  fi

  ensure_tis_tool
  say ""
  "$TIS_TOOL" find "$PROBE_ID" && probe_rc=0 || probe_rc=$?
  "$TIS_TOOL" find "$EXP_ID" && exp_rc=0 || exp_rc=$?
  "$TIS_TOOL" find "$DURN_ID" && durn_rc=0 || durn_rc=$?

  local probe=FAIL exp=FAIL durn=FAIL
  [[ $probe_rc -eq 0 ]] && probe=PASS
  [[ $exp_rc -eq 0 ]] && exp=PASS
  [[ $durn_rc -eq 0 ]] && durn=PASS

  say ""
  say "================ 判定矩阵 ================"
  say "  probe(Squirrel 改写) : $probe"
  say "  exp  (Durn + 基础键) : $exp"
  say "  durn (原安装)        : $durn"
  say "------------------------------------------"
  if [[ $probe == PASS && $exp == PASS ]]; then
    say "结论：用户级目录可扫描，且补键后 Durn 可注册。差异集中在 Durn 原 bundle 的键/资源。"
  elif [[ $probe == PASS && $exp == FAIL ]]; then
    say "结论：用户级目录可扫描，问题在 Durn 的键/资源/代码（补键仍不足，需继续二分）。"
  elif [[ $probe == FAIL ]]; then
    say "结论：连已知可用的 Squirrel 改写副本都不出现 → 本机用户级目录不可用/需系统级安装。"
    say "下一步：执行 K-018 的 /Library/Input Methods 系统级对照（需 sudo）。"
  fi
  say "=========================================="
  [[ $probe == PASS && $exp == PASS && $durn == PASS ]]
}

cleanup() {
  rm -rf "$PROBE" "$EXP" "$STAMP"
  if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -u "$PROBE" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$EXP" >/dev/null 2>&1 || true
  fi
  say "已移除探针与实验组：$PROBE / $EXP"
}

case "${1:-}" in
  prepare) prepare ;;
  verify) verify ;;
  cleanup) cleanup ;;
  *) die "用法：$0 {prepare|verify|cleanup}" ;;
esac
