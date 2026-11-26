#!/bin/bash
# 组装可运行的 Durn.app（InputMethodKit 输入法），并做 ad-hoc 签名与校验。
# 注意：未签名 / ad-hoc 签名只适合本机开发验证，不满足正式分发要求。
# 正式分发由 scripts/release/release.sh --notarize 完成 Developer ID 签名 + Apple 公证。
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
source "$ROOT_DIR/scripts/release/common.sh"
durn_init

# release.sh 在 app 已完成签名/公证后要让 pkg 与 zip 复用同一个 bundle；
# 重新构建会用 ad-hoc 二进制覆盖公证 ticket，是发布链路上的 P0 陷阱。
if [[ "${DURN_REUSE_APP:-0}" == "1" && -x "$ROOT_DIR/dist/Durn.app/Contents/MacOS/Durn" ]]; then
  log "复用已有 app bundle（release 流程，已完成签名/公证）"
  exit 0
fi

require_toolchain
# Rust 词库编译器先跑：C++ 原生引擎在运行时需要 Resources/durn-base.ddb。
"$ROOT_DIR/scripts/build-dict.sh"
"$ROOT_DIR/scripts/build-dev.sh"

APP="$ROOT_DIR/dist/Durn.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/durn-imk" "$APP/Contents/MacOS/Durn"
cp "$ROOT_DIR/packaging/Info.plist" "$APP/Contents/Info.plist"
# 版本真源注入：市场版本 / 构建号 / git commit / 渠道 / 社区与更新 URL。
# packaging/Info.plist 模板只保留稳定字段，动态值只写进 app 副本。
durn_inject_info_plist "$APP/Contents/Info.plist"
# 自有预编译词库：Durn 不再需要 librime 或任何第三方输入引擎才能输入中文。
cp "$ROOT_DIR/dist/durn-base.ddb" "$APP/Contents/Resources/durn-base.ddb"
# 个性化调频词表随包分发：运行期可被用户本机表覆盖，打开菜单即可编辑。
cp "$ROOT_DIR/assets/personal-frequency.tsv" "$APP/Contents/Resources/personal-frequency.tsv"

# 默认语料合并了 GPL-3.0 覆盖的开源词库，分发时必须随包保留来源、
# 逐源贡献统计与许可证全文（见 reports/LEXICON_SOURCES.md §4）。
cp "$ROOT_DIR/reports/LEXICON_SOURCES.md" "$APP/Contents/Resources/LEXICON-SOURCES.md"
if [[ -f "$ROOT_DIR/dist/durn-base.sources.json" ]]; then
  cp -X "$ROOT_DIR/dist/durn-base.sources.json" "$APP/Contents/Resources/durn-base.sources.json"
fi
# -X：上游 LICENSE 带 quarantine 等扩展属性时，普通 cp 会在 Resources 里
# 生成 `._GPL-3.0.txt` AppleDouble 垃圾文件并被 pkg 一起打进去。
if [[ -f "$ROOT_DIR/vendor/lexicons/rime-ice/LICENSE-GPL-3.0.txt" ]]; then
  cp -X "$ROOT_DIR/vendor/lexicons/rime-ice/LICENSE-GPL-3.0.txt" "$APP/Contents/Resources/GPL-3.0.txt"
fi

# 菜单图标必须是 18×18pt 透明底模板，app 图标必须是 icns。
# 资源由 scripts/make-icons.swift 从 readme 声明的两张原设计图裁切生成，不重新绘制图形：
# 直接把 1536×1536 白底设计图交给 HIToolbox 会按原尺寸绘制，遮住菜单栏与输入源列表。
ICON_DIR="$ROOT_DIR/dist/icons"
mkdir -p "$ICON_DIR"
ICON_TOOL="$BIN_DIR/make-icons"
if [[ ! -x "$ICON_TOOL" || "$ROOT_DIR/scripts/make-icons.swift" -nt "$ICON_TOOL" ]]; then
  swiftc -O "$ROOT_DIR/scripts/make-icons.swift" -o "$ICON_TOOL"
fi
"$ICON_TOOL" "$ICON_DIR" "$ROOT_DIR/docs"
/usr/bin/iconutil -c icns "$ICON_DIR/Durn.iconset" -o "$ICON_DIR/Durn.icns"
cp "$ICON_DIR/DurnMenuIcon.pdf" "$APP/Contents/Resources/DurnMenuIcon.pdf"
cp "$ICON_DIR/Durn.png" "$APP/Contents/Resources/Durn.png"
cp "$ICON_DIR/Durn.icns" "$APP/Contents/Resources/Durn.icns"
chmod +x "$APP/Contents/MacOS/Durn"

plutil -lint "$APP/Contents/Info.plist"
# 开发构建一律 ad-hoc；Developer ID + Hardened Runtime 由 scripts/release/sign.sh 覆盖签名。
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"

log "app bundle ready: $APP (version=$DURN_VERSION build=$DURN_BUILD_NUMBER channel=$DURN_CHANNEL)"
