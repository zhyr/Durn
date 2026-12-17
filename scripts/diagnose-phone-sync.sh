#!/bin/bash
# 剪贴板同步「手机 → 桌面」链路的可复跑诊断。
#
# 目标：把「送不到」拆成三段，分别取证，避免只凭桌面端一句
# 「已发现 N 台设备，但不是 xxx」就下结论：
#   1) 手机进程内：同步协调器是否在跑（TCP 监听端口，线程名只作参考）
#   2) 局域网广播：Bonjour 上是否有 Durn-<deviceID> 的 SRV / TXT / PTR
#   3) 连通性  ：桌面端能否直接连上手机公布的那个 IP:端口
#
# 用法：
#   scripts/diagnose-phone-sync.sh                # 自动用唯一的 adb 设备
#   scripts/diagnose-phone-sync.sh 192.168.1.25:5555
#
# 退出码：0 全部通过；1 有任一环节失败。
set -uo pipefail

SERIAL="${1:-}"
ADB=(adb)
if [ -n "${SERIAL}" ]; then ADB=(adb -s "${SERIAL}"); fi

PASS=0
FAIL=0
ok()   { echo "  PASS  $*"; PASS=$((PASS + 1)); }
bad()  { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
note() { echo "        $*"; }

echo "== 0. adb 设备 =="
DEVICES="$("${ADB[@]}" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')"
if [ -z "${DEVICES}" ]; then
  bad "没有已授权的 adb 设备（先用 adb connect <ip>:5555 连接）"
  echo; echo "结论：无法取证（手机侧不可达）"; exit 1
fi
if [ -n "${SERIAL}" ] && ! grep -qx "${SERIAL}" <<<"${DEVICES}"; then
  bad "指定的设备 ${SERIAL} 未连接"
  echo; echo "结论：无法取证（手机侧不可达）"; exit 1
fi
TARGET="${SERIAL:-$(head -1 <<<"${DEVICES}")}"
ADB=(adb -s "${TARGET}")
note "设备：${TARGET}"
note "型号：$("${ADB[@]}" shell getprop ro.product.model 2>/dev/null | tr -d '\r') / Android $("${ADB[@]}" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')"
note "版本：$("${ADB[@]}" shell dumpsys package com.durn.mobile 2>/dev/null | grep -m1 versionName | tr -d '\r ')"

echo
echo "== 1. 手机进程内：同步协调器是否在跑 =="
PID="$("${ADB[@]}" shell pidof com.durn.mobile 2>/dev/null | tr -d '\r')"
PORT=""
if [ -z "${PID}" ]; then
  bad "com.durn.mobile 进程不存在（App 与输入法都没在跑）"
else
  note "pid=${PID}"
  THREADS="$("${ADB[@]}" shell "ps -T -p ${PID} -o TID,CMD" 2>/dev/null | grep -c 'durn-sync')"
  note "durn-sync 线程数 ${THREADS}（线程名会被复用，只作参考，判定以监听端口为准）"

  UID_USER="$("${ADB[@]}" shell "ps -A -o USER,PID,NAME" 2>/dev/null \
    | awk '$3=="com.durn.mobile"{print $1}' | head -1 | tr -d '\r')"
  # u0_a324 → 10324（Android 应用 uid 映射：10000 + 324）
  UID_NUM="$(sed -nE 's/^u0_a([0-9]+)$/\1/p' <<<"${UID_USER}")"
  if [ -n "${UID_NUM}" ]; then UID_NUM=$((10000 + UID_NUM)); fi
  note "uid=${UID_NUM:-未知} 用户 ${UID_USER}"

  if [ -n "${UID_NUM}" ]; then
    # /proc/net/tcp 第 2 列是 local_address(hex:port)，第 4 列 0A = LISTEN，第 8 列 uid
    PORT="$("${ADB[@]}" shell "cat /proc/net/tcp /proc/net/tcp6" 2>/dev/null \
      | awk -v u="${UID_NUM}" '$4=="0A" && $8==u {split($2,a,":"); print a[2]}' \
      | python3 -c 'import sys
ports=[int(l.strip(),16) for l in sys.stdin if l.strip()]
print("\n".join(str(p) for p in sorted(ports)))' | tail -1)"
  fi
  if [ -n "${PORT}" ]; then
    ok "App 在监听 TCP 端口 ${PORT} （TcpSyncServer 已启动）"
  else
    bad "App 没有 LISTEN 的 TCP 端口，TcpSyncServer 未启动，桌面端必然连不上"
    note "常见原因：页面卸载时调了 DurnSync.stop()（见 mobile/App.tsx 生命周期）"
  fi
fi

echo
echo "== 2. 局域网广播：Bonjour =="
PTR_OUT="$(timeout 8 dns-sd -Q "_durn-sync._tcp.local" PTR 2>&1)"
INSTANCES="$(grep -oE 'Durn-[0-9a-f]{8}\._durn-sync\._tcp\.local' <<<"${PTR_OUT}" | sort -u)"
if [ -z "${INSTANCES}" ]; then
  bad "没有任何 Durn-* 实例的 PTR 记录（广播不存在）"
else
  note "PTR 实例：$(tr '\n' ' ' <<<"${INSTANCES}")"
fi

PHONE_HOST=""
PHONE_PORT=""
while read -r INST; do
  [ -z "${INST}" ] && continue
  SHORT="${INST%%.*}"
  RESOLVED="$(timeout 6 dns-sd -L "${SHORT}" _durn-sync._tcp local 2>&1 \
    | grep -oE 'at [^ ]+:[0-9]+' | head -1 | sed 's/^at //')"
  RAW_TXT="$(timeout 5 dns-sd -Q "${INST}" TXT 2>&1 | grep -oE 'bytes: .*' | head -1 | sed 's/^bytes: //')"
  TXT="$(python3 - "${RAW_TXT}" <<'PY'
import sys
raw = sys.argv[1].split() if len(sys.argv) > 1 else []
data = bytes(int(x, 16) for x in raw)
out, i = [], 0
while i < len(data):
    n = data[i]
    i += 1
    out.append(data[i:i + n].decode("utf-8", "replace"))
    i += n
print(" ".join(out))
PY
)"
  if [ -n "${RESOLVED}" ]; then
    ok "${SHORT} 可解析：${RESOLVED}"
    note "TXT：${TXT}"
    if grep -q 'm=SM-F926U1\|n=samsung SM-F926U1' <<<"${TXT}"; then
      PHONE_HOST="${RESOLVED%:*}"
      PHONE_PORT="${RESOLVED##*:}"
    fi
  else
    bad "${SHORT} 有 PTR 但 SRV 解析不出来"
  fi
done <<<"${INSTANCES}"

echo
echo "== 3. 连通性：桌面端直连手机公布的 IP:端口 =="
if [ -n "${PHONE_HOST}" ] && [ -n "${PHONE_PORT}" ]; then
  if nc -z -w 3 "${PHONE_HOST}" "${PHONE_PORT}" >/dev/null 2>&1; then
    ok "TCP ${PHONE_HOST}:${PHONE_PORT} 可连（发现得了、连得上）"
  else
    bad "TCP ${PHONE_HOST}:${PHONE_PORT} 连不上（发现得了、连不上：检查 AP 隔离 / 防火墙 / 端口不一致）"
  fi
else
  bad "没能在广播里找到手机（SM-F926U1），无法做连通性验证"
  note "对照：手机当前监听端口=${PORT:-未启动}"
fi

echo
echo "== 结论 =="
echo "  PASS=${PASS} FAIL=${FAIL}"
if [ "${FAIL}" -eq 0 ]; then
  echo "  手机侧同步在跑、广播可发现、端口可连：桌面端若仍报未送达，问题在桌面侧通道/回执。"
  exit 0
else
  echo "  标 FAIL 的环节就是断点："
  echo "  - 进程内无监听端口：手机没在广播（App 生命周期 / stop() 把协调器拆了）"
  echo "  - 有监听端口但无 PTR：NsdAdvertiser 注册失败，看 adb logcat -s DurnSync"
  echo "  - 有广播但连不上：网络隔离（AP 隔离 / VLAN）或端口不一致"
  exit 1
fi
