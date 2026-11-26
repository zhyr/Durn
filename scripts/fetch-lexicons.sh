#!/bin/bash
# 启椟 Durn 开放语料源定位器
#
# 把本机已安装的 Rime / Squirrel 开源词库复制到 vendor/lexicons/，
# 供 tools/durn-dictc 按 assets/lexicon-sources.tsv 编译成默认 DDB。
# 原始词库不进 git（.gitignore），只提交清单与转换脚本，保证换机器可复现。
#
# 可用环境变量：
#   DURN_LEXICON_DIR      rime-ice 配置目录，默认 ~/Library/Rime
#   DURN_SQUIRREL_DIR     Squirrel SharedSupport，默认 /Library/Input Methods/Squirrel.app/Contents/SharedSupport
#   DURN_LEXICON_MANIFEST 自定义清单（用户追加自己拥有的词库源）
#   DURN_FETCH_HALLELUJAH=1 额外尝试下载 hallelujahIM 的 cedict.json（中英释义，可选）
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT_DIR/vendor/lexicons"
RIME_DIR="${DURN_LEXICON_DIR:-$HOME/Library/Rime}"
SQUIRREL_DIR="${DURN_SQUIRREL_DIR:-/Library/Input Methods/Squirrel.app/Contents/SharedSupport}"

mkdir -p "$DEST/squirrel" "$DEST/rime-ice/cn_dicts" "$DEST/rime-ice/en_dicts" "$DEST/hallelujahIM"

copied=0
skipped=0
fetch_one() {
  local src="$1" rel="$2"
  local out="$DEST/$rel"
  if [[ ! -f "$src" ]]; then
    echo "[fetch-lexicons] 缺少源: $src" >&2
    return 1
  fi
  if [[ -f "$out" ]] && cmp -s "$src" "$out"; then
    skipped=$((skipped + 1))
    return 0
  fi
  cp "$src" "$out"
  copied=$((copied + 1))
  printf '  %-52s %8d KB\n' "$rel" "$(($(stat -f%z "$out") / 1024))"
}

echo "[fetch-lexicons] rime-ice 源: $RIME_DIR"
echo "[fetch-lexicons] squirrel 源: $SQUIRREL_DIR"

# --- Squirrel / rime-prelude / rime-luna-pinyin / rime-essay ---
fetch_one "$SQUIRREL_DIR/luna_pinyin.dict.yaml" squirrel/luna_pinyin.dict.yaml
fetch_one "$SQUIRREL_DIR/essay.txt"            squirrel/essay.txt
fetch_one "$SQUIRREL_DIR/terra_pinyin.dict.yaml" squirrel/terra_pinyin.dict.yaml
fetch_one "$RIME_DIR/custom_phrase.txt"        squirrel/custom_phrase.txt

# --- rime-ice（iDvel/rime-ice，GPL-3.0）---
for name in 8105 base ext others tencent 41448; do
  fetch_one "$RIME_DIR/cn_dicts/$name.dict.yaml" "rime-ice/cn_dicts/$name.dict.yaml"
done
for name in en en_ext; do
  fetch_one "$RIME_DIR/en_dicts/$name.dict.yaml" "rime-ice/en_dicts/$name.dict.yaml"
done
fetch_one "$RIME_DIR/en_dicts/cn_en.txt" "rime-ice/en_dicts/cn_en.txt"

# 随包附上上游许可证全文，便于分发合规核对。
if [[ -f "$RIME_DIR/LICENSE" ]]; then
  fetch_one "$RIME_DIR/LICENSE" "rime-ice/LICENSE-GPL-3.0.txt" || true
fi
if [[ -f "$SQUIRREL_DIR/../Resources/LICENSE.txt" ]]; then
  fetch_one "$SQUIRREL_DIR/../Resources/LICENSE.txt" "squirrel/LICENSE.txt" || true
fi

# --- hallelujahIM（可选中英释义源）---
if [[ "${DURN_FETCH_HALLELUJAH:-0}" == "1" && ! -f "$DEST/hallelujahIM/cedict.json" ]]; then
  echo "[fetch-lexicons] 尝试获取 hallelujahIM/dictionary/cedict.json …"
  if curl -fsSL --max-time 90 \
      "https://raw.githubusercontent.com/dongyuwei/hallelujahIM/master/dictionary/cedict.json" \
      -o "$DEST/hallelujahIM/cedict.json" && [[ -s "$DEST/hallelujahIM/cedict.json" ]]; then
    echo "  cedict.json $(($(stat -f%z "$DEST/hallelujahIM/cedict.json") / 1024)) KB"
  else
    rm -f "$DEST/hallelujahIM/cedict.json"
    echo "[fetch-lexicons] 警告：cedict.json 获取失败（不影响默认语料编译）" >&2
  fi
fi

# --- 可追溯清单：实际落盘文件 + SHA256 ---
MANIFEST="$DEST/MANIFEST.txt"
: > "$MANIFEST"
find "$DEST" -type f ! -name MANIFEST.txt | sort | while read -r file; do
  printf '%s  %s\n' "$(shasum -a 256 "$file" | cut -d' ' -f1)" "${file#$DEST/}" >> "$MANIFEST"
done

echo "[fetch-lexicons] 完成：新增/更新 $copied 个，未变化 $skipped 个"
echo "[fetch-lexicons] 校验清单: vendor/lexicons/MANIFEST.txt"
