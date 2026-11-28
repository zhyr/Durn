#!/bin/bash
# 构建期默认语料编译：按 assets/lexicon-sources.tsv 把 Durn 自建词库与
# squirrel / hallelujahIM / rime-ice 的公开基础词库合并转换成 DDB v1。
#
# 运行期 C++ 引擎 mmap 加载 dist/durn-base.ddb，不解析文本、不依赖 librime。
# 来源与许可证见 reports/LEXICON_SOURCES.md。
#
# 环境变量：
#   DURN_LEXICON_TIER=0..3   语料层级上限（默认 2；0=仅 Durn 自有 574 条）
#   DURN_LEXICON_MANIFEST    自定义语料清单（开放语料生态）
#   DURN_EXTRA_LEXICON       追加单个用户自有词库文件
#   DURN_EXTRA_FORMAT        tsv|rime|rime-en|rime-phrase|rime-cnen|rime-freq|rime-auto|rime-auto-literary
#   DURN_FORCE_DICT=1        忽略缓存，强制重编译
#   DURN_SKIP_FETCH=1        不重新定位上游源（已手工放好 vendor/lexicons 时用）
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT_DIR/tools/durn-dictc"
TOOL="$CRATE/target/release/durn-dictc"
OUTPUT="$ROOT_DIR/dist/durn-base.ddb"
STATS="$ROOT_DIR/dist/durn-base.sources.json"
MANIFEST="${DURN_LEXICON_MANIFEST:-$ROOT_DIR/assets/lexicon-sources.tsv}"
TIER="${DURN_LEXICON_TIER:-2}"

mkdir -p "$ROOT_DIR/dist"

if [[ "${DURN_SKIP_FETCH:-0}" != "1" && -f "$MANIFEST" ]]; then
  "$ROOT_DIR/scripts/fetch-lexicons.sh" >/dev/null 2>&1 || {
    echo "[durn-dictc] 上游源定位有告警；若 vendor/lexicons 已手工备齐可设 DURN_SKIP_FETCH=1" >&2
  }
fi

if [[ ! -x "$TOOL" || "$CRATE/src/main.rs" -nt "$TOOL" || "$CRATE/Cargo.toml" -nt "$TOOL" ]]; then
  if ! command -v cargo >/dev/null 2>&1; then
    [[ -f "$OUTPUT" ]] || { echo "缺少 Rust 工具链且无预编译词库 $OUTPUT" >&2; exit 1; }
    echo "[durn-dictc] 无 cargo，复用已有预编译词库"
    exit 0
  fi
  echo "[durn-dictc] 编译 Rust 词库编译器（纯 std，无第三方 crate）"
  cargo build --release --manifest-path "$CRATE/Cargo.toml" >/dev/null
fi

# 单文件用户导入通道（开放语料生态），也兼容旧版 DURN_EXTRA_LEXICON 用法。
EXTRA_ARGS=()
if [[ -n "${DURN_EXTRA_LEXICON:-}" ]]; then
  [[ -f "$DURN_EXTRA_LEXICON" ]] || { echo "DURN_EXTRA_LEXICON 指向的文件不存在: $DURN_EXTRA_LEXICON" >&2; exit 1; }
  EXTRA_ARGS+=(--source "$DURN_EXTRA_LEXICON" --source-format "${DURN_EXTRA_FORMAT:-tsv}" --source-tier "${DURN_EXTRA_TIER:-0}")
fi

STAMP_FILE="$ROOT_DIR/dist/.durn-dict-stamp"
compute_stamp() {
  {
    echo "tier=$TIER manifest=$MANIFEST"
    shasum -a 256 "$MANIFEST" "$ROOT_DIR/assets/durn-base.tsv" \
      "$ROOT_DIR/assets/personal-frequency.tsv" "$ROOT_DIR/assets/chinese-frequency.tsv" \
      "$ROOT_DIR/assets/chinese-xiehouyu.tsv" "$ROOT_DIR/assets/chinese-quotes.tsv" 2>/dev/null || true
    shasum -a 256 "$ROOT_DIR/vendor/lexicons/MANIFEST.txt" 2>/dev/null || true
    shasum -a 256 "$TOOL" 2>/dev/null || true
    echo "extra=${DURN_EXTRA_LEXICON:-}:${DURN_EXTRA_FORMAT:-}:${DURN_EXTRA_TIER:-}"
  } | shasum -a 256 | cut -d' ' -f1
}
STAMP="$(compute_stamp)"
if [[ "${DURN_FORCE_DICT:-0}" != "1" && -f "$OUTPUT" && -f "$STATS" && -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$STAMP" ]]; then
  echo "[durn-dictc] 语料未变化，复用 $OUTPUT"
  exit 0
fi

echo "[durn-dictc] 合并编译默认语料（tier <= ${TIER}）"
"$TOOL" \
  --manifest "$MANIFEST" \
  --root "$ROOT_DIR" \
  --max-tier "$TIER" \
  "${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}" \
  --output "$OUTPUT" \
  --stats-json "$STATS" \
  --verify
printf '%s' "$STAMP" > "$STAMP_FILE"
