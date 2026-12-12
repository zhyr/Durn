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
# 插件隔离 helper：截图/OCR/录屏/本地 ASR 在独立进程执行，崩溃不带走输入法主进程。
# helper 与 app 一起签名，TCC（屏幕录制 / 麦克风）才会记在 Durn 这个责任进程上；
# 缺失 helper 时必须让打包失败，不能产出「功能静默消失」的 app。
HELPER="$APP/Contents/MacOS/durn-plugin-worker"
if [[ ! -x "$BIN_DIR/durn-plugin-worker" ]]; then
  echo "错误：缺少 $BIN_DIR/durn-plugin-worker，无法生成插件隔离能力" >&2
  exit 1
fi
cp "$BIN_DIR/durn-plugin-worker" "$HELPER"
chmod +x "$HELPER"
# 交付新鲜度 stamp：签名会改写二进制末尾的 CodeDirectory，导致 app 内 Durn
# 与 durn-imk 的 hash 永远不同；因此签名前记录「源二进制 hash」到 bundle 内，
# 由 verify-app-freshness.sh 比对 stamp 与当前 durn-imk，判断 app 是否过期。
shasum -a 256 "$BIN_DIR/durn-imk" | awk '{print $1}' > "$APP/Contents/Resources/.durn-source-hash"
cp "$ROOT_DIR/packaging/Info.plist" "$APP/Contents/Info.plist"
# 版本真源注入：市场版本 / 构建号 / git commit / 渠道 / 社区与更新 URL。
# packaging/Info.plist 模板只保留稳定字段，动态值只写进 app 副本。
durn_inject_info_plist "$APP/Contents/Info.plist"
# 自有预编译词库：Durn 不再需要 librime 或任何第三方输入引擎才能输入中文。
cp "$ROOT_DIR/dist/durn-base.ddb" "$APP/Contents/Resources/durn-base.ddb"
# 个性化调频词表随包分发：运行期可被用户本机表覆盖，打开菜单即可编辑。
cp "$ROOT_DIR/assets/personal-frequency.tsv" "$APP/Contents/Resources/personal-frequency.tsv"
# 中英释义词表：由 scripts/data/build-english-glossary.py 从 hallelujahIM 分发的
# CC-CEDICT 数据生成。右侧详情区的英文单词 + 释义直接读这份随包 JSON。
cp "$ROOT_DIR/assets/english-glossary.json" "$APP/Contents/Resources/english-glossary.json"
# Google 词频表（前 10 万高频词）：英文候选排序与拼写纠错的优先级依据。
# 由 scripts/data/build-english-frequency.py 生成。
cp "$ROOT_DIR/assets/english-frequency.json" "$APP/Contents/Resources/english-frequency.json"
# 人工补充的英文缩写 / 专有名词 / 技术词表：Google 词频只含纯小写字母词，
# 撇号缩写（don't / I've）与大小写专名（OpenAI / NASA）由这份 TSV 补齐。
cp -X "$ROOT_DIR/assets/english-extra.tsv" "$APP/Contents/Resources/english-extra.tsv"
cp -X "$ROOT_DIR/assets/third-party/cc-cedict-ATTRIBUTION.txt" "$APP/Contents/Resources/CC-CEDICT-ATTRIBUTION.txt"
cp -X "$ROOT_DIR/assets/third-party/chinese-literary-ATTRIBUTION.txt" "$APP/Contents/Resources/CHINESE-LITERARY-ATTRIBUTION.txt"
# 五笔单键简码：从 Rime wubi86 码表提取单字母编码（Apache-2.0，见随包说明）。
cp "$ROOT_DIR/assets/wubi/wubi86-single.tsv" "$APP/Contents/Resources/wubi86-single.tsv"
cp "$ROOT_DIR/assets/wubi/wubi98-single.tsv" "$APP/Contents/Resources/wubi98-single.tsv"
cp -X "$ROOT_DIR/assets/third-party/wubi86-ATTRIBUTION.txt" "$APP/Contents/Resources/WUBI-ATTRIBUTION.txt"
cp -X "$ROOT_DIR/assets/third-party/wubi86-APACHE-2.0.txt" "$APP/Contents/Resources/WUBI-APACHE-2.0.txt"
# K-030：本地 ASR 兜底是「可插拔、不随包模型」，只随包一份真实可执行的安装脚本；
# composer 的「安装本地兜底」按钮会把这个路径复制给用户去终端执行。
cp -X "$ROOT_DIR/scripts/install-local-asr.sh" "$APP/Contents/Resources/install-local-asr.sh"
chmod +x "$APP/Contents/Resources/install-local-asr.sh"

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

# K-034：截图 / 标注 / 录屏的算法语义移植自 socorin（Apache-2.0）。
# 随包保留许可证全文与 NOTICE；源码真源在 vendor/socorin（不随包分发），
# 入库副本在 assets/third-party，保证打包机没有 vendor 时合规文件也不缺。
# 不随包嵌入 Tauri / Rust / WebView helper，也不移植 share.rs / update.rs / 在线域名。
cp -X "$ROOT_DIR/assets/third-party/socorin-APACHE-2.0.txt" "$APP/Contents/Resources/SOCORIN-LICENSE.txt"
cp -X "$ROOT_DIR/assets/third-party/socorin-NOTICE.txt" "$APP/Contents/Resources/SOCORIN-NOTICE.txt"

# 菜单图标必须是 18×18pt 透明底模板，app 图标必须是 icns。
# K-040：资源由 scripts/make-icons.swift 从用户指定的 docs/黑色图标.png（浅色）
# 与 docs/白色图标.png（深色）裁切生成，不重新绘制图形；两套品牌 PNG 随包，
# 供 Durn 窗口按 AppearanceManager 真实切换主题图标。
ICON_DIR="$ROOT_DIR/dist/icons"
mkdir -p "$ICON_DIR"
ICON_TOOL="$BIN_DIR/make-icons"
if [[ ! -x "$ICON_TOOL" || "$ROOT_DIR/scripts/make-icons.swift" -nt "$ICON_TOOL" ]]; then
  swiftc -O "$ROOT_DIR/scripts/make-icons.swift" -o "$ICON_TOOL"
fi
# 图标增量缓存：make-icons 只依赖 docs/黑色图标.png / 白色图标.png 与
# make-icons.swift。若全部产物已存在且新于所有输入，则跳过重跑——既加速构建，
# 又规避 ImageIO 在某些进程环境下完整解码源 PNG 时崩溃（SIGBUS）拖垮整条链路。
icons_fresh=1
for out in DurnMenuIcon.pdf DurnMenuIconDark.pdf Durn-Brand-Light.png \
           Durn-Brand-Dark.png Durn.png Durn.icns Durn.iconset; do
  if [[ ! -e "$ICON_DIR/$out" ]]; then icons_fresh=0; break; fi
  for inp in "$ROOT_DIR/docs/黑色图标.png" "$ROOT_DIR/docs/白色图标.png" \
             "$ROOT_DIR/scripts/make-icons.swift"; do
    if [[ "$inp" -nt "$ICON_DIR/$out" ]]; then icons_fresh=0; break 2; fi
  done
done
if (( icons_fresh )); then
  log "图标产物已是最新，跳过 make-icons（输出新于源图与脚本）"
else
  "$ICON_TOOL" "$ICON_DIR" "$ROOT_DIR/docs"
  /usr/bin/iconutil -c icns "$ICON_DIR/Durn.iconset" -o "$ICON_DIR/Durn.icns"
fi
cp "$ICON_DIR/DurnMenuIcon.pdf" "$APP/Contents/Resources/DurnMenuIcon.pdf"
cp "$ICON_DIR/DurnMenuIconDark.pdf" "$APP/Contents/Resources/DurnMenuIconDark.pdf"
cp "$ICON_DIR/Durn-Brand-Light.png" "$APP/Contents/Resources/Durn-Brand-Light.png"
cp "$ICON_DIR/Durn-Brand-Dark.png" "$APP/Contents/Resources/Durn-Brand-Dark.png"
cp "$ICON_DIR/Durn.png" "$APP/Contents/Resources/Durn.png"
cp "$ICON_DIR/Durn.icns" "$APP/Contents/Resources/Durn.icns"
chmod +x "$APP/Contents/MacOS/Durn"

# 架构门禁（K-025）：主程序必须是 universal，否则 Apple Silicon 上会走 Rosetta
# 并弹「需要更新 App / macOS 28 无法打开」。放在 ad-hoc 签名之前，
# 避免把缺 arm64 slice 的包签成「已验证」从而骗过下游所有校验。
"$ROOT_DIR/scripts/verify-universal.sh" "$APP/Contents/MacOS/Durn"

plutil -lint "$APP/Contents/Info.plist"
# 签名策略：优先 Developer ID + Hardened Runtime，其次 ad-hoc。
# 重要：TCC（屏幕录制 / 辅助功能等）按 code signature 的 designated requirement 绑定授权，
# ad-hoc 签名每次重建都会改变 cdhash，导致系统设置里「已打开」的权限对新二进制失效。
# 因此只要配置了 DURN_SIGN_IDENTITY 且钥匙串里有该身份，就直接用 Developer ID 签名，
# 保持 designated requirement 稳定（identifier + team YHR6R2GD5V），授权跨重建继续有效。
ENTITLEMENTS="$ROOT_DIR/packaging/entitlements.plist"
if [[ -n "${DURN_SIGN_IDENTITY:-}" && -f "$ENTITLEMENTS" ]] && \
   security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$DURN_SIGN_IDENTITY"; then
  RESOLVED_SIGN_ID="$(durn_codesign_identity "$DURN_SIGN_IDENTITY")"
  log "使用 Developer ID 签名: $DURN_SIGN_IDENTITY ($RESOLVED_SIGN_ID)"
  # 嵌套 helper 必须先单独签名：app bundle 的签名只会封装资源，不会替
  # Contents/MacOS 下的辅助可执行文件生成签名。未签名的 helper 会让
  # codesign --verify 失败，也会让 TCC 把屏幕录制权限记到一个临时身份上。
  codesign --force --sign "$RESOLVED_SIGN_ID" \
    --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    "$HELPER"
  codesign --force --sign "$RESOLVED_SIGN_ID" \
    --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    "$APP"
else
  log "未配置 Developer ID 身份，使用 ad-hoc 签名（仅本机验证）"
  codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$HELPER"
  codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"
fi
codesign --verify --strict --verbose=2 "$HELPER"
codesign --verify --strict --verbose=2 "$APP"

log "app bundle ready: $APP (version=$DURN_VERSION build=$DURN_BUILD_NUMBER channel=$DURN_CHANNEL)"
