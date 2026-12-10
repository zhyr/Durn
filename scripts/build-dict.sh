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
#   DURN_DICT_OUTPUT         覆盖输出 DDB（移动端打包等独立产物）
#   DURN_DICT_STATS          覆盖来源统计 JSON
#   DURN_DICT_STAMP          覆盖 stamp 文件（不同输出各自一份缓存）
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT_DIR/tools/durn-dictc"
TOOL="$CRATE/target/release/durn-dictc"
OUTPUT="${DURN_DICT_OUTPUT:-$ROOT_DIR/dist/durn-base.ddb}"
STATS="${DURN_DICT_STATS:-$ROOT_DIR/dist/durn-base.sources.json}"
STAMP_FILE="${DURN_DICT_STAMP:-$ROOT_DIR/dist/.durn-dict-stamp}"
MANIFEST="${DURN_LEXICON_MANIFEST:-$ROOT_DIR/assets/lexicon-sources.tsv}"
TIER="${DURN_LEXICON_TIER:-2}"

mkdir -p "$(dirname "$OUTPUT")" "$(dirname "$STATS")" "$(dirname "$STAMP_FILE")"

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

compute_stamp() {
  {
    echo "tier=$TIER manifest=$MANIFEST"
    shasum -a 256 "$MANIFEST" "$ROOT_DIR/assets/durn-base.tsv" \
      "$ROOT_DIR/assets/han-script-map.tsv" \
      "$ROOT_DIR/assets/personal-frequency.tsv" "$ROOT_DIR/assets/chinese-frequency.tsv" \
      "$ROOT_DIR/assets/chinese-xiehouyu.tsv" "$ROOT_DIR/assets/chinese-quotes.tsv" \
      "$ROOT_DIR/assets/office-domain.tsv" "$ROOT_DIR"/assets/domains/*.tsv 2>/dev/null || true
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

# 防回归门禁：0.1.13 曾因构建机没装 Rime/Squirrel、vendor/lexicons 为空，
# 静默编出只有 583 条的“空词库”并打进生产包，导致整版无法召回。
# 非刻意最小化（TIER=0 是纯自有词库的合规兜底）时，词条数低于阈值直接失败，
# 避免空词库再次流入 dist/Durn.app。阈值可用 DURN_DICT_MIN_ENTRIES 覆盖。
MIN_ENTRIES="${DURN_DICT_MIN_ENTRIES:-50000}"
if [[ "${TIER}" != "0" ]]; then
  COMPILED="$(python3 - "$STATS" <<'PY'
import json, sys
try:
    print(int(json.load(open(sys.argv[1])).get("totalEntries", 0)))
except Exception:
    print(0)
PY
)"
  if [[ "${COMPILED}" -lt "${MIN_ENTRIES}" ]]; then
    echo "[durn-dictc] FATAL: 编译仅得到 ${COMPILED} 条，低于阈值 ${MIN_ENTRIES}" >&2
    echo "[durn-dictc] 可能 vendor/lexicons 为空（未装 Rime/Squirrel 或未取上游词库）。" >&2
    echo "[durn-dictc] 请先跑 scripts/fetch-lexicons.sh 或检查 assets/lexicon-sources.tsv。" >&2
    echo "[durn-dictc] 纯自有词库兜底请显式设 DURN_LEXICON_TIER=0。" >&2
    rm -f "$OUTPUT" "$STAMP_FILE"
    exit 1
  fi
  echo "[durn-dictc] 词条数门禁通过：${COMPILED} 条（阈值 ${MIN_ENTRIES}）"
fi

printf '%s' "$STAMP" > "$STAMP_FILE"
