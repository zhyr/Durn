#!/bin/bash
# 变体实验：一次安装、一次重登、一次验证，隔离「Durn 不出现」的候选原因。
#
# 四个变体（每个唯一 bundle id，同一次 pkg 安装到 /Library/Input Methods）：
#   Durn         com.durn.inputmethod           Durn 二进制 + Durn plist（对照组，当前形态）
#   DurnTrusted  com.durn.inputmethod.trusted   Durn 二进制 + Durn plist，安装后 open 过一次
#                                               （验证 LaunchServices 的 launch-disabled 是否为原因）
#   DurnHim      com.durn.inputmethod.him       Durn 二进制 + Hallelujah 式传统 plist（单模式 + 签名键 + 图标）
#   HimBaseline  com.durn.baseline.him          最小 IMK 基线（本机 clang 编译）+ Hallelujah 式 plist
#
# 用法：
#   ./scripts/experiment-variants.sh --prepare        # 普通用户运行，内部会提示 sudo
#   # 注销并重新登录
#   ./scripts/experiment-variants.sh --dry-run        # 干跑自测，不需要 sudo
#   ./scripts/experiment-variants.sh --verify         # 重登后运行，不需要 sudo
#   sudo ./scripts/experiment-variants.sh --cleanup   # 清理变体（保留 Durn.app）
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
IMD="/Library/Input Methods"
WORK="$ROOT_DIR/dist/variants"
PKG="$WORK/Durn-variants.pkg"
APP_SRC="$ROOT_DIR/dist/Durn.app"
STAMP="$IMD/.durn-variants-stamp"

# name | bundle-id | binary(durn|baseline) | plist(durn|legacy) | open-after-install(0|1)
VARIANTS=(
  "Durn|com.durn.inputmethod|durn|durn|0"
  "DurnTrusted|com.durn.inputmethod.trusted|durn|durn|1"
  "DurnHim|com.durn.inputmethod.him|durn|legacy|0"
  "HimBaseline|com.durn.baseline.him|baseline|legacy|0"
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
  if [ "$2" != "Durn" ]; then
    "$pb" -c "Set :CFBundleExecutable $2" "$1"
    "$pb" -c "Set :CFBundleName $2" "$1"
    "$pb" -c "Set :CFBundleDisplayName $2" "$1"
    "$pb" -c "Set :InputMethodConnectionName ${2}_Connection" "$1"
  fi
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
build_variants() {
  [ -d "$APP_SRC" ] || "$ROOT_DIR/scripts/build-app.sh" >/dev/null
  [ -x "$APP_SRC/Contents/MacOS/Durn" ] || fail "missing $APP_SRC/Contents/MacOS/Durn"

  mkdir -p "$WORK/.tools"
  swiftc -O -o "$WORK/.tools/variant-probe" "$ROOT_DIR/scripts/variant-probe.swift" \
    || fail "swiftc failed for variant-probe"
  swiftc -O -o "$WORK/.tools/register-input-source" "$ROOT_DIR/scripts/register-input-source.swift" \
    || fail "swiftc failed for register-input-source"
  clang++ -fobjc-arc -O2 -framework Cocoa -framework InputMethodKit \
    -o "$WORK/.tools/HimBaseline" "$ROOT_DIR/packaging/variants/him-baseline.mm" \
    || fail "clang++ failed for him-baseline"

  # 图标：sips 从仓库里的 png 生成 icns（本机无 Xcode 的 iconutil 时仍可用）
  local icon="$ROOT_DIR/docs/启椟Durn.png"
  [ -f "$icon" ] || fail "missing $icon"

  rm -rf "$WORK/root" "$WORK/pkgs"
  mkdir -p "$WORK/root" "$WORK/pkgs"

  local entry name bid binary plist opened app
  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1); bid=$(field "$entry" 2)
    binary=$(field "$entry" 3); plist=$(field "$entry" 4)

    app="$WORK/root/$name.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

    if [ "$binary" = "durn" ]; then
      cp "$APP_SRC/Contents/MacOS/Durn" "$app/Contents/MacOS/$name"
    else
      cp "$WORK/.tools/HimBaseline" "$app/Contents/MacOS/$name"
    fi
    if [ "$plist" = "durn" ]; then
      write_control_plist "$app/Contents/Info.plist" "$name" "$bid" "$ROOT_DIR/packaging/Info.plist"
    else
      local controller="HimBaselineController"
      [ "$binary" = "durn" ] && controller="DurnInputController"
      write_legacy_plist "$app/Contents/Info.plist" "$name" "$bid" "$controller"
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

# ---------------------------------------------------------------------------
# 安装（root）
# 安装完成后的收尾文案。变量名后面紧跟中文标点时必须用 ${VAR}，
# 否则 bash 会把标点的首个字节当成变量名的一部分（实测 "$IMD：" 会报 IMD<乱码>: unbound variable）。
announce_install() { # $1=安装目录
  local target="$1" entry
  log ""
  log "安装完成，已装入 ${target}："
  for entry in "${VARIANTS[@]}"; do log "  $(field "$entry" 1).app   $(field "$entry" 2)"; done
  log ""
  log "下一步（必须）：注销并重新登录，然后运行："
  log "  cd ${ROOT_DIR} && ./scripts/experiment-variants.sh --verify"
}

# ---------------------------------------------------------------------------
install_root() {
  [ "$(id -u)" -eq 0 ] || fail "--install-root 需要 root"
  [ -f "$PKG" ] || fail "缺少 ${PKG}（先用普通用户跑 --prepare）"

  local user uid entry name opened app
  user=$(console_user); uid=$(console_uid)
  [ "$user" != "root" ] && [ "$user" != "loginwindow" ] || fail "当前没有可用的登录用户"

  /usr/sbin/installer -pkg "$PKG" -target / >/dev/null || fail "installer 失败"

  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1); opened=$(field "$entry" 5)
    app="$IMD/$name.app"
    /bin/launchctl asuser "$uid" /usr/bin/sudo -u "$user" \
      "$WORK/.tools/register-input-source" register "$app" >/dev/null 2>&1 || true
    if [ "$opened" = "1" ]; then
      # 已验证：成功 open 一次会让 LaunchServices 清掉 launch-disabled
      /bin/launchctl asuser "$uid" /usr/bin/sudo -u "$user" /usr/bin/open -g "$app" >/dev/null 2>&1 || true
      sleep 2
      /usr/bin/killall "$name" >/dev/null 2>&1 || true
    fi
  done

  /usr/bin/killall -HUP cfprefsd >/dev/null 2>&1 || true
  /usr/bin/killall imklaunchagent >/dev/null 2>&1 || true
  date +%s > "$STAMP"; chmod 644 "$STAMP"

  log ""
  announce_install "$IMD"
}

# ---------------------------------------------------------------------------
# 验证（普通用户）
# ---------------------------------------------------------------------------
verify() {
  local probe="$WORK/.tools/variant-probe"
  [ -x "$probe" ] || fail "缺少探针，请先跑 --prepare"

  local ids=() entry
  for entry in "${VARIANTS[@]}"; do ids+=("$(field "$entry" 2)"); done

  local boot stamp
  boot=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+).*/\1/')
  stamp=$(cat "$STAMP" 2>/dev/null || echo "")
  if [ -n "$stamp" ]; then stamp=$(date -r "$stamp" '+%F %T'); else stamp=none; fi
  log "boot=$(date -r "$boot" '+%F %T' 2>/dev/null || echo "$boot")  install=$stamp"
  log ""
  "$probe" "${ids[@]}"
  log ""

  local dump="/tmp/durn-lsdump-$$.txt"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump > "$dump" 2>/dev/null || true
  log "launchservices flags:"
  for entry in "${VARIANTS[@]}"; do
    local name app flags
    name=$(field "$entry" 1); app="$IMD/$name.app"
    flags=$(awk -v app="$app" '
      $1 == "path:" && index($0, app " (") > 0 { hit = 1; next }
      hit && $1 == "bundle" && $2 == "flags:" { sub(/^bundle flags: +/, ""); print; exit }
      hit && $1 == "path:" { exit }' "$dump")
    printf '  %-14s %s\n' "$name" "${flags:-<no record>}"
  done
  rm -f "$dump"
  log ""
  log "任一变体 FOUND 即表示该形态可被本机接受；全部 ABSENT 表示问题在安装/环境层。请把整段输出反馈。"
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

  announce_install "$root/Library/Input Methods"
  log ""
  log "dry-run ok：pkg 可展开、4 个 payload 落位正确、签名与可执行文件匹配、收尾文案无未定义变量"
  log "（本次没有写入 /Library/Input Methods，也没有调用 installer/launchctl）"
}

cleanup() {
  local entry name app
  for entry in "${VARIANTS[@]}"; do
    name=$(field "$entry" 1)
    [ "$name" = "Durn" ] && continue
    app="$IMD/$name.app"
    [ -d "$app" ] || continue
    [ "$(id -u)" -eq 0 ] || fail "cleanup 需要 sudo（删除 ${app}）"
    pkgutil --forget "$(field "$entry" 2).pkg" >/dev/null 2>&1 || true
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" >/dev/null 2>&1 || true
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
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
