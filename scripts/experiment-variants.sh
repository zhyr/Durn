#!/bin/bash
# 变体实验（第五轮）：先复现第三轮被接受的那个包，再只改 ID。
#
# 第四轮全 ABSENT，与第三轮自相矛盾（同形态、不同结果），说明当时的矩阵无法归因。
# 已核实第四轮安装真实落地（bundle/回执/install.log 全部对得上），所以差异只能来自
# 安装流程或环境状态。本轮把第三轮被接受的 DurnHim 原样装回来当阳性对照：
#   DurnHim          com.durn.inputmethod.him  传统 plist   ← 第三轮实测被接受，原样复现
#   DurnProbeLegacy  com.durn.probe.legacy     传统 plist   ← 同一生成器、同一二进制，只换 ID
#   DurnProbeModern  com.durn.probe.modern     现代 plist
#   DurnProbeBinary  com.durn.probe.binary     最小 IMK 二进制（类名同 Durn）
#   （正式）Durn     com.durn.inputmethod      由正式 pkg 安装，postinstall 以登录用户 open 一次
#
# 判读：
#   DurnHim FOUND / ProbeLegacy ABSENT → 与 plist、二进制无关，差异在 ID 字符串本身
#   DurnHim FOUND / ProbeLegacy FOUND  → 第四轮是安装流程/环境造成的，不是系统拒绝
#   两者都 ABSENT                      → 第三轮结果不可复现，转去比较两次安装的环境差异
#
# 用法：
#   ./scripts/experiment-variants.sh --dry-run        # 干跑自测，不需要 sudo
#   ./scripts/experiment-variants.sh --prepare        # 普通用户运行，内部会提示 sudo；结尾要求注销
#   # 注销并重新登录
#   ./scripts/experiment-variants.sh --verify         # 重登后运行，不需要 sudo
#   sudo ./scripts/experiment-variants.sh --cleanup   # 清理变体（保留 Durn.app）
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
IMD="/Library/Input Methods"
WORK="$ROOT_DIR/dist/variants"
PKG="$WORK/Durn-variants.pkg"
APP_SRC="$ROOT_DIR/dist/Durn.app"
STAMP="$IMD/.durn-variants-stamp"
STAMP_START="$IMD/.durn-variants-start"      # 本次安装开始时刻（早于变体 pkg 落盘）
EVIDENCE="$IMD/.durn-postinstall.log"        # 本次 postinstall 的 stdout 取证，由 install_root 写入

# 正式形态：由正式 pkg 安装，脚本只负责安装前清场与安装后取证
PROD_NAME="Durn"
PROD_ID="com.durn.inputmethod"
PROD_APP="$IMD/Durn.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/packaging/Info.plist")
OFFICIAL_PKG="$ROOT_DIR/dist/Durn-$VERSION-unsigned.pkg"

# 第五轮矩阵：DurnHim 是第三轮实测被接受的阳性对照，其余每格只与它差一个变量。
# name | bundle-id | binary(durn|baseline) | plist(durn|legacy) | 安装后动作(open|flag|none)
VARIANTS=(
  "DurnHim|com.durn.inputmethod.him|durn|legacy|none"
  "DurnProbeLegacy|com.durn.probe.legacy|durn|legacy|none"
  "DurnProbeModern|com.durn.probe.modern|durn|durn|none"
  "DurnProbeBinary|com.durn.probe.binary|baseline|legacy|none"
)

# 上一轮装过、本轮不再使用的变体，安装前清掉（app + 回执）
STALE=(
  "DurnTrusted|com.durn.inputmethod.trusted"
  "HimBaseline|com.durn.baseline.him"
  "DurnProbeFlagged|com.durn.probe.flagged"
)

log() { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
field() { printf '%s' "$1" | cut -d'|' -f"$2"; }
console_user() { stat -f%Su /dev/console; }
console_uid() { id -u "$(console_user)"; }

# 对照组的 plist 必须与线上安装的 Durn 完全一致，只改身份字段，
# 否则「变体出现/不出现」就无法归因到 plist 之外的变量。
write_control_plist() { # $1=path $2=name $3=bundle-id $4=source-plist
  local pb=/usr/libexec/PlistBuddy
  cp "$4" "$1"
  "$pb" -c "Set :CFBundleIdentifier $3" "$1"
  "$pb" -c "Set :CFBundleExecutable $2" "$1"
  "$pb" -c "Set :CFBundleName $2" "$1"
  "$pb" -c "Set :CFBundleDisplayName $2" "$1"
  "$pb" -c "Set :InputMethodConnectionName ${2}_Connection" "$1"
  if [ "$3" != "com.durn.inputmethod" ]; then
    # 模式键名必须跟着 bundle id 走（键里的点不能用 plutil 处理，PlistBuddy 用冒号分隔）
    "$pb" -c "Copy :ComponentInputModeDict:tsInputModeListKey:com.durn.inputmethod.zh \
:ComponentInputModeDict:tsInputModeListKey:$3.zh" "$1"
    "$pb" -c "Delete :ComponentInputModeDict:tsInputModeListKey:com.durn.inputmethod.zh" "$1"
    "$pb" -c "Set :ComponentInputModeDict:tsInputModeListKey:$3.zh:TISInputSourceID $3.zh" "$1"
    "$pb" -c "Set :ComponentInputModeDict:tsVisibleInputModeOrderedArrayKey:0 $3.zh" "$1"
  fi
}

write_legacy_plist() { # $1=path $2=name $3=bundle-id $4=controller-class
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>English</string>
    <key>CFBundleExecutable</key><string>$2</string>
    <key>CFBundleIdentifier</key><string>$3</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$2</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleSignature</key><string>????</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleVersion</key><string>1</string>
    <key>InputMethodConnectionName</key><string>${2}_Connection</string>
    <key>InputMethodServerControllerClass</key><string>$4</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSBackgroundOnly</key><false/>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>TICapsLockLanguageSwitchCapable</key><true/>
    <key>TISIntendedLanguage</key><string>zh-Hans</string>
    <key>tsInputMethodCharacterRepertoireKey</key><array><string>Hans</string><string>Latn</string></array>
    <key>tsInputMethodIconFileKey</key><string>him.png</string>
</dict>
</plist>
PLIST
}

# ---------------------------------------------------------------------------
# 构建（当前用户身份，避免 root 拥有的 dist 文件）
# ---------------------------------------------------------------------------
install_tools() {
  mkdir -p "$WORK/.tools"
  swiftc -O -o "$WORK/.tools/variant-probe" "$ROOT_DIR/scripts/variant-probe.swift" \
    || fail "swiftc failed for variant-probe"
  swiftc -O -o "$WORK/.tools/register-input-source" "$ROOT_DIR/scripts/register-input-source.swift" \
    || fail "swiftc failed for register-input-source"
  # 基线二进制故意用 Durn 的控制器类名，这样 DurnProbeBinary 与 DurnProbeLegacy
  # 只剩「实现与链接」这一个差异（Durn 链接 Carbon + Swift 运行时，基线只链接 Cocoa/IMK）。
  clang++ -fobjc-arc -O2 -framework Cocoa -framework InputMethodKit \
    -DHIM_CONTROLLER_CLASS=DurnInputController \
    -o "$WORK/.tools/him-baseline" "$ROOT_DIR/packaging/variants/him-baseline.mm" \
    || fail "clang++ failed for him-baseline"
}

build_variants() {
  [ -d "$APP_SRC" ] || "$ROOT_DIR/scripts/build-app.sh" >/dev/null
  [ -x "$APP_SRC/Contents/MacOS/Durn" ] || fail "missing $APP_SRC/Contents/MacOS/Durn"
  install_tools

  # 正式 pkg（含 postinstall）每次重打，确保 postinstall 的改动进入安装包
  "$ROOT_DIR/scripts/build-pkg.sh" >/dev/null || fail "build-pkg.sh 失败"
  [ -f "$OFFICIAL_PKG" ] || fail "缺少 ${OFFICIAL_PKG}"

  # 图标：sips 从仓库里的 png 生成 icns（本机无 Xcode 的 iconutil 时仍可用）
  local icon="$ROOT_DIR/docs/启椟Durn.png"
  [ -f "$icon" ] || fail "missing $icon"

  rm -rf "$WORK/root" "$WORK/pkgs" "$WORK"/stage-* "$WORK"/comp-*.plist "$WORK/dryrun"
  mkdir -p "$WORK/root" "$WORK/pkgs"

  local entry name bid binary plist app
  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1); bid=$(field "$entry" 2)
    binary=$(field "$entry" 3); plist=$(field "$entry" 4)

    app="$WORK/root/$name.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

    if [ "$binary" = "durn" ]; then
      cp "$APP_SRC/Contents/MacOS/Durn" "$app/Contents/MacOS/$name"
    else
      cp "$WORK/.tools/him-baseline" "$app/Contents/MacOS/$name"
    fi
    if [ "$plist" = "durn" ]; then
      write_control_plist "$app/Contents/Info.plist" "$name" "$bid" "$ROOT_DIR/packaging/Info.plist"
    else
      write_legacy_plist "$app/Contents/Info.plist" "$name" "$bid" "DurnInputController"
      cp "$icon" "$app/Contents/Resources/him.png"
    fi

    plutil -lint "$app/Contents/Info.plist" >/dev/null || fail "bad Info.plist for $name"
    local exe
    exe=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$app/Contents/Info.plist")
    [ -x "$app/Contents/MacOS/$exe" ] || fail "$name.app: CFBundleExecutable=$exe 但可执行文件不存在"
    /usr/bin/codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1 \
      || fail "codesign failed for $name"

    local comp="$WORK/comp-$name.plist"
    cat > "$comp" <<COMP
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><array><dict>
  <key>BundleHasStrictIdentifier</key><true/>
  <key>BundleIsRelocatable</key><false/>
  <key>BundleIsVersionChecked</key><false/>
  <key>BundleOverwriteAction</key><string>upgrade</string>
  <key>RootRelativeBundlePath</key><string>$name.app</string>
</dict></array></plist>
COMP

    local stage="$WORK/stage-$name"
    rm -rf "$stage"; mkdir -p "$stage"
    /usr/bin/ditto "$app" "$stage/$name.app"
    pkgbuild --root "$stage" --identifier "$bid.pkg" --version 0.1.0 \
      --install-location "$IMD" --component-plist "$comp" "$WORK/pkgs/$name.pkg" >/dev/null
    log "built  $name.app  id=$bid"
  done

  {
    cat <<'HEAD'
<?xml version="1.0" encoding="UTF-8"?>
<installer-gui-script minSpecVersion="2" onConclusion="RequireLogout">
    <title>Durn 变体实验</title>
    <options rootVolumeOnly="true" hostArchitectures="x86_64,arm64" customize="never"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <choices-outline>
HEAD
    for entry in "${VARIANTS[@]}"; do echo "        <line choice=\"$(field "$entry" 1)\"/>"; done
    echo '    </choices-outline>'
    for entry in "${VARIANTS[@]}"; do
      echo "    <choice id=\"$(field "$entry" 1)\" title=\"$(field "$entry" 1)\" visible=\"false\"><pkg-ref id=\"$(field "$entry" 2).pkg\"/></choice>"
    done
    for entry in "${VARIANTS[@]}"; do
      echo "    <pkg-ref id=\"$(field "$entry" 2).pkg\">$(field "$entry" 1).pkg</pkg-ref>"
    done
    cat <<'TAIL'
    <installation-check script="system.compareVersions(system.version.ProductVersion,'12.0') &gt;= 0"/>
</installer-gui-script>
TAIL
  } > "$WORK/pkgs/Distribution.xml"

  rm -f "$PKG"
  # Distribution 里的相对路径以它自身所在目录解析，所以放在 pkgs/ 旁边
  productbuild --distribution "$WORK/pkgs/Distribution.xml" --package-path "$WORK/pkgs" "$PKG" >/dev/null
  log "pkg    $PKG"
}

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# 以登录用户身份执行（root 阶段用；LaunchServices / TIS 的用户域操作必须落在 Aqua 会话里）
as_user() { # $1=uid $2=user $3...
  /bin/launchctl asuser "$1" /usr/bin/sudo -u "$2" "${@:3}"
}

ls_flags() { # $1=lsregister dump 文件 $2=app 路径
  awk -v app="$2" '
    $1 == "path:" && index($0, app " (") > 0 { hit = 1; next }
    hit && $1 == "bundle" && $2 == "flags:" { sub(/^bundle flags: +/, ""); print; exit }
    hit && $1 == "path:" { exit }' "$1"
}

# 清空所有历史：上一轮变体、正式 Durn.app、LaunchServices 用户域记录、HIToolbox 里的
# com.durn.* 残留条目。这是第四轮实验的前提——不能带着 0x86 记录或旧 ID 条目去测别的变量。
purge_previous() { # $1=user $2=uid
  local user="$1" uid="$2" entry name bid app dump

  for entry in "${STALE[@]}"; do
    name=$(field "$entry" 1); bid=$(field "$entry" 2); app="$IMD/$name.app"
    /usr/sbin/pkgutil --forget "${bid}.pkg" >/dev/null 2>&1 || true
    if [ -d "$app" ]; then rm -rf "$app"; log "removed  $app"; fi
  done

  # 正式 Durn 也一并卸掉：第四轮要验证的是「干净重装 + postinstall open」能否被接受
  /usr/sbin/pkgutil --forget "com.durn.inputmethod.pkg" >/dev/null 2>&1 || true
  if [ -d "$PROD_APP" ]; then rm -rf "$PROD_APP"; log "removed  $PROD_APP"; fi

  purge_hitoolbox "$user" "$uid"

  dump="$WORK/.ls-before.txt"
  as_user "$uid" "$user" "$LSREGISTER" -dump > "$dump" 2>/dev/null || true
  # 只注销磁盘上已不存在的路径（真正的陈旧记录）。
  # 第四轮里我们连仍然存在的 /Library/Input Methods/*.app 也一并 -u 掉，
  # 这是本轮唯一无法排除的可疑差异，所以这里收窄到「只清死记录」。
  awk '
    $1 == "path:" {
      line = $0; sub(/^path: +/, "", line); sub(/ \(0x[0-9a-fA-F]+\)$/, "", line)
      if (line ~ /Durn|HimBaseline/) print line
    }' "$dump" | sort -u | while IFS= read -r path; do
      [ -n "$path" ] || continue
      if [ -e "$path" ]; then
        log "keep     ${path}（仍在磁盘上，不动它的登记）"
        continue
      fi
      as_user "$uid" "$user" "$LSREGISTER" -u "$path" >/dev/null 2>&1 || true
      log "ls -u    ${path}（已不存在）"
    done

  as_user "$uid" "$user" "$LSREGISTER" -dump > "$dump" 2>/dev/null || true
  local left
  left=$(awk '
    $1 == "path:" {
      line = $0; sub(/^path: +/, "", line); sub(/ \(0x[0-9a-fA-F]+\)$/, "", line)
      if (line ~ /Durn|HimBaseline/) print line
    }' "$dump" | sort -u | wc -l | tr -d ' ')
  log "purge    LaunchServices 里 Durn* 记录剩余：${left}（期望 0）"
}

# 从 com.apple.HIToolbox 的各个输入源数组里删掉引用 com.durn 的条目。
# 这不是推断：HIToolbox 会把这些数组当「用户已启用/已选过」的权威记录，
# 旧 ID 的残留条目会让同 ID 的新 bundle 沿用旧状态，所以实验前必须清干净。
purge_hitoolbox() { # $1=user $2=uid
  local user="$1" uid="$2" out backup script
  local target="/Users/$user/Library/Preferences/com.apple.HIToolbox.plist"
  [ -f "$target" ] || {
    log "purge    HIToolbox 偏好不存在，跳过"
    return 0
  }
  # 这个函数在 root 阶段被调用，但偏好文件必须保持登录用户属主，
  # 所以复制与改写一律用 as_user 以该用户身份执行。
  backup="/tmp/durn-hitoolbox-$user-$(date +%s).plist"
  as_user "$uid" "$user" /bin/cp "$target" "$backup" || true
  script="$WORK/.purge-hitoolbox.py"
  cat > "$script" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, 'rb') as f:
    data = plistlib.load(f)
def hit(v):
    if isinstance(v, str):
        return 'com.durn' in v
    if isinstance(v, dict):
        return any(hit(x) for x in v.values())
    if isinstance(v, list):
        return any(hit(x) for x in v)
    return False
removed = 0
for key, val in list(data.items()):
    if isinstance(val, list):
        kept = [x for x in val if not hit(x)]
        removed += len(val) - len(kept)
        data[key] = kept
    elif hit(val):
        del data[key]
        removed += 1
with open(path, 'wb') as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
print(removed)
PY
  chmod 644 "$script"
  out=$(as_user "$uid" "$user" /usr/bin/python3 "$script" "$target") || { log "purge    HIToolbox 清理失败（备份 ${backup}）"; return 0; }
  as_user "$uid" "$user" /usr/bin/killall -HUP cfprefsd >/dev/null 2>&1 || true
  log "purge    HIToolbox 里 com.durn.* 条目删除 ${out} 条（备份 ${backup}）"
}

# ---------------------------------------------------------------------------
# 安装（root）
# 安装完成后的收尾文案。变量名后面紧跟中文标点时必须用 ${VAR}，
# 否则 bash 会把标点的首个字节当成变量名的一部分（实测 "$IMD：" 会报 IMD<乱码>: unbound variable）。
announce_install() { # $1=安装目录
  local target="$1" entry
  log ""
  log "安装完成，已装入 ${target}："
  log "  Durn.app                ${PROD_ID}（正式 pkg 安装，postinstall 负责 open 一次）"
  for entry in "${VARIANTS[@]}"; do log "  $(field "$entry" 1).app   $(field "$entry" 2)"; done
  log ""
  log "下一步（必须）：注销并重新登录，然后运行："
  log "  cd ${ROOT_DIR} && ./scripts/experiment-variants.sh --verify"
}

# ---------------------------------------------------------------------------
install_root() {
  [ "$(id -u)" -eq 0 ] || fail "--install-root 需要 root"
  [ -f "$PKG" ] || fail "缺少 ${PKG}（先用普通用户跑 --prepare）"

  local user uid entry name action app
  user=$(console_user); uid=$(console_uid)
  [ "$user" != "root" ] && [ "$user" != "loginwindow" ] || fail "当前没有可用的登录用户"

  # 记下安装开始时刻：变体先装、正式 pkg 后装，只有用「开始时刻」才能同时覆盖两批文件；
  # 若用结束时刻（$STAMP），变体的 mtime 天然早于它，会把正常安装误判成「未落地」。
  date +%s > "$STAMP_START"; chmod 644 "$STAMP_START"

  purge_previous "$user" "$uid"

  /usr/sbin/installer -pkg "$PKG" -target / >/dev/null || fail "变体 pkg 安装失败"

  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1); action=$(field "$entry" 5)
    app="$IMD/$name.app"
    as_user "$uid" "$user" "$WORK/.tools/register-input-source" register "$app" >/dev/null 2>&1 || true
    case "$action" in
      flag)
        # 人为给一个全新 bundle id 造出 launch-disabled，用来单独检验该标志是否致命
        as_user "$uid" "$user" "$LSREGISTER" -f "$app" >/dev/null 2>&1 || true
        log "flagged  ${app}（lsregister -f）"
        ;;
    esac
  done

  # 正式 Durn 最后装：它的 postinstall 会以登录用户身份 register + open 一次 + enable/select，
  # 这一段是本轮要验证的「正式安装形态」。postinstall 的 stdout 落在 /var/log/install.log。
  log ""
  log "安装正式 pkg：${OFFICIAL_PKG}"
  /usr/sbin/installer -pkg "$OFFICIAL_PKG" -target / >/dev/null || fail "正式 pkg 安装失败"
  # 取证落盘：--verify 在另一个进程里运行，必须能确认「这次」的 postinstall 跑过，
  # 而不是读到上一轮遗留的日志行。
  /usr/bin/grep -a 'postinstall:' /var/log/install.log | tail -40 > "$EVIDENCE" || true
  chmod 644 "$EVIDENCE"
  log "postinstall 取证（${EVIDENCE}）："
  tail -6 "$EVIDENCE" | sed 's/^/  /' || true

  /usr/bin/killall -HUP cfprefsd >/dev/null 2>&1 || true
  /usr/bin/killall imklaunchagent >/dev/null 2>&1 || true
  date +%s > "$STAMP"; chmod 644 "$STAMP"

  local dump="$WORK/.ls-after.txt"
  as_user "$uid" "$user" "$LSREGISTER" -dump > "$dump" 2>/dev/null || true
  log ""
  log "安装后（用户域）LaunchServices 状态："
  printf '  %-20s %s\n' "$PROD_NAME" "$(ls_flags "$dump" "$PROD_APP")"
  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1)
    printf '  %-20s %s\n' "$name" "$(ls_flags "$dump" "$IMD/$name.app")"
  done

  log ""
  announce_install "$IMD"
}

# ---------------------------------------------------------------------------
# 验证（普通用户）
# ---------------------------------------------------------------------------
# 安装落地断言：任何一项不成立，都说明「没装上」（或装的是旧 pkg），
# 此时不能再把结果读成「系统拒绝」。
preflight() { # 返回 1 表示安装未落地
  local entry name bid app exe ver itime mtime start inst_id rc=0
  start=$(cat "$STAMP_START" 2>/dev/null || echo 0)

  log "安装落地断言："
  local -a pairs=("$PROD_NAME|$PROD_ID|$PROD_APP")
  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1); bid=$(field "$entry" 2)
    pairs+=("$name|$bid|$IMD/$name.app")
  done

  local pair
  for pair in "${pairs[@]}"; do
    name=${pair%%|*}; pair=${pair#*|}; bid=${pair%%|*}; app=${pair#*|}
    if [ ! -d "$app" ]; then
      printf '  %-18s 缺失 %s\n' "$name" "$app"; rc=1; continue
    fi
    inst_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
    if [ "$inst_id" != "$bid" ]; then
      printf '  %-18s bundle id 不符（装的是 %s，期望 %s）\n' "$name" "${inst_id:-<无>}" "$bid"; rc=1; continue
    fi
    exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist" 2>/dev/null || true)
    if [ -z "$exe" ] || [ ! -x "$app/Contents/MacOS/$exe" ]; then
      printf '  %-18s 可执行文件缺失（CFBundleExecutable=%s）\n' "$name" "${exe:-?}"; rc=1; continue
    fi
    if ! /usr/bin/codesign --verify --strict "$app" >/dev/null 2>&1; then
      printf '  %-18s 签名校验失败\n' "$name"; rc=1; continue
    fi
    ver=$(/usr/sbin/pkgutil --pkg-info "${bid}.pkg" 2>/dev/null | sed -n 's/^version: //p')
    itime=$(/usr/sbin/pkgutil --pkg-info "${bid}.pkg" 2>/dev/null | sed -n 's/^install-time: //p')
    if [ -z "$ver" ] || [ -z "$itime" ]; then
      printf '  %-18s 缺少安装回执 %s.pkg\n' "$name" "$bid"; rc=1; continue
    fi
    # 回执必须来自本次安装：上一轮的回执同样是 version=0.1.0，只有 install-time 能区分
    if [ "$start" -gt 0 ] && [ "$itime" -lt $((start - 2)) ]; then
      printf '  %-18s 回执不是本次安装（install-time=%s，本次开始=%s）\n' \
        "$name" "$(date -r "$itime" '+%F %T')" "$(date -r "$start" '+%F %T')"; rc=1; continue
    fi
    mtime=$(stat -f %m "$app/Contents/Info.plist" 2>/dev/null || echo 0)
    if [ "$start" -gt 0 ] && [ "$mtime" -lt $((start - 5)) ]; then
      printf '  %-18s Info.plist 早于本次安装（mtime=%s start=%s）\n' "$name" "$mtime" "$start"; rc=1; continue
    fi
    printf '  %-18s ok  id=%s  pkg=%s  install-time=%s  签名严格校验通过\n' \
      "$name" "$bid" "$ver" "$(date -r "$itime" '+%F %T')"
  done

  log ""
  log "postinstall 执行证据（${EVIDENCE} 最后 6 条）："
  if [ ! -s "$EVIDENCE" ]; then
    printf '  %-18s 缺失 %s\n' "postinstall" "$EVIDENCE"; rc=1
  else
    tail -6 "$EVIDENCE" | sed 's/^/  /'
    # 本轮 postinstall 必打印 open 的退出码；缺这一行说明装的是旧 pkg，或 postinstall 没执行
    if ! /usr/bin/grep -q 'postinstall: open exit=' "$EVIDENCE" 2>/dev/null; then
      printf '  %-18s 缺少 "open exit=" 取证行（pkg 非本次构建，或 postinstall 未执行）\n' "postinstall"; rc=1
    fi
  fi
  log ""
  return "$rc"
}

# 本次登录时间（who 的 console 行；注销重登会更新，比 kern.boottime 更贴近判据）
login_epoch() {
  local s
  s=$(/usr/bin/who 2>/dev/null | awk '$2 == "console" { print $3, $4, $5; exit }')
  [ -n "$s" ] || return 1
  # who 的月份缩写恒为英文；在 zh_CN 等 locale 下 %b 解析会失败，必须钉住 C locale
  LC_ALL=C /bin/date -j -f "%b %d %H:%M" "$s" +%s 2>/dev/null
}

verify() {
  local probe="$WORK/.tools/variant-probe"
  [ -x "$probe" ] || fail "缺少探针，请先跑 --prepare"

  local ids=("$PROD_ID") entry
  for entry in "${VARIANTS[@]}"; do ids+=("$(field "$entry" 2)"); done

  local stamp_epoch stamp_text login
  stamp_epoch=$(cat "$STAMP" 2>/dev/null || echo 0)
  if [ "$stamp_epoch" -gt 0 ]; then stamp_text=$(date -r "$stamp_epoch" '+%F %T'); else stamp_text=none; fi
  login=$(login_epoch || true)
  log "本次登录=$( [ -n "$login" ] && date -r "$login" '+%F %T' || echo 未知)  install=$stamp_text"
  log ""

  if ! preflight; then
    log "结论：安装未落地，或装的是旧构建（上面的断言有失败项）。变体是否被系统接受，本轮不下判断。"
    exit 2
  fi

  if [ "$stamp_epoch" -gt 0 ] && [ -n "$login" ] && [ "$login" -le "$stamp_epoch" ]; then
    log "INCONCLUSIVE：本次登录早于安装，HIToolbox 尚未扫描过这批 bundle。"
    log "请注销并重新登录后再运行：./scripts/experiment-variants.sh --verify"
    exit 3
  fi

  "$probe" "${ids[@]}"
  log ""

  local dump="/tmp/durn-lsdump-$$.txt"
  "$LSREGISTER" -dump > "$dump" 2>/dev/null || true
  log "launchservices flags:"
  local flags
  printf '  %-18s %s\n' "$PROD_NAME" "$(ls_flags "$dump" "$PROD_APP")"
  for entry in "${VARIANTS[@]}"; do
    local name app
    name=$(field "$entry" 1); app="$IMD/$name.app"
    flags=$(ls_flags "$dump" "$app")
    printf '  %-18s %s\n' "$name" "${flags:-<no record>}"
  done
  rm -f "$dump"
  log ""
  log "判定（只有 exact-id=yes 才算被系统接受；bundle-hits 只表示挂了来源，不算命中）："
  log "  DurnHim FOUND / ProbeLegacy ABSENT  → 与 plist、二进制无关，差异在 ID 字符串本身"
  log "  DurnHim FOUND / ProbeLegacy FOUND   → 第四轮 ABSENT 是安装流程/环境造成的，不是系统拒绝"
  log "  DurnHim ABSENT                      → 第三轮结果不可复现，问题在环境，不在 bundle 内容"
  log "  Durn FOUND                          → 正式安装形态可行，K-001 可关"
  log "请把整段输出反馈。"
}

# 干跑自测：不需要 sudo、不写系统目录，只验证 pkg 可展开、payload 落位、
# 签名/可执行文件匹配，以及安装收尾文案的变量全部可求值。
dry_run() {
  [ "$(id -u)" -ne 0 ] || fail "--dry-run 请以普通用户运行"
  build_variants

  local root="$WORK/dryrun" entry name app exe
  rm -rf "$root"
  mkdir -p "$root/Library/Input Methods"
  pkgutil --expand-full "$PKG" "$root/unpacked" >/dev/null || fail "pkg 展开失败"

  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1)
    app="$root/Library/Input Methods/$name.app"
    /usr/bin/ditto "$root/unpacked/$name.pkg/Payload/$name.app" "$app" \
      || fail "payload 缺少 $name.app"
    /usr/bin/codesign --verify --strict "$app" >/dev/null 2>&1 \
      || fail "$name.app 签名校验失败"
    exe=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$app/Contents/Info.plist")
    [ -x "$app/Contents/MacOS/${exe}" ] || fail "$name.app 可执行文件缺失"
  done

  # 正式 pkg 里必须有 Durn.app 与 postinstall（本轮的关键改动就在 postinstall 的 open 上）
  pkgutil --expand-full "$OFFICIAL_PKG" "$root/official" >/dev/null || fail "正式 pkg 展开失败"
  local oapp="$root/official/Durn-component.pkg/Payload/Durn.app"
  [ -d "$oapp" ] || fail "正式 pkg 缺少 Durn.app"
  /usr/bin/codesign --verify --strict "$oapp" >/dev/null 2>&1 || fail "正式 pkg 内 Durn.app 签名校验失败"
  local oscript
  oscript=$(find "$root/official" -name postinstall -type f | head -1)
  [ -n "$oscript" ] || fail "正式 pkg 缺少 postinstall"
  /usr/bin/grep -q 'launchctl asuser' "$oscript" || fail "postinstall 未以登录用户身份执行（缺 launchctl asuser）"
  /usr/bin/grep -q 'open -g' "$oscript" || fail "postinstall 未包含 open 一次"

  announce_install "$root/Library/Input Methods"
  log ""
  log "dry-run ok：两个 pkg 可展开、${#VARIANTS[@]} 个变体 payload 落位正确、签名与可执行文件匹配、"
  log "           正式 pkg 含 Durn.app + postinstall（asuser + open），收尾文案无未定义变量"
  log "（本次没有写入 /Library/Input Methods，也没有调用 installer/launchctl）"
}

cleanup() {
  local entry name app
  for entry in "${VARIANTS[@]}" "${STALE[@]}"; do
    name=$(field "$entry" 1)
    [ "$name" = "Durn" ] && continue
    app="$IMD/$name.app"
    [ -d "$app" ] || continue
    [ "$(id -u)" -eq 0 ] || fail "cleanup 需要 sudo（删除 ${app}）"
    pkgutil --forget "$(field "$entry" 2).pkg" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
    rm -rf "$app"
    log "removed $app"
  done
  log "done（Durn.app 保留；注销后系统会清掉指向已删除 bundle 的启用项）"
}

case "${1:-}" in
  --prepare)
    [ "$(id -u)" -ne 0 ] || fail "--prepare 请以普通用户运行，脚本内部会提示 sudo"
    build_variants
    log ""
    log "构建完成，开始安装（需要 sudo，会提示输入密码）"
    exec sudo "$0" --install-root
    ;;
  --install-root) install_root ;;
  --build-only) build_variants ;;
  --dry-run) dry_run ;;
  --verify) verify ;;
  --cleanup) cleanup ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
