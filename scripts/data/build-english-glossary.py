#!/usr/bin/env python3
"""从开源 CC-CEDICT 数据源生成中英释义词表。

数据源优先使用 hallelujahIM 随仓库分发的 dictionary/cedict.json
（https://github.com/dongyuwei/hallelujahIM），格式为「拼音 → 扁平数组」，
数组里每个中文词条后紧跟若干条英文释义。本脚本只搬运上游真实释义，
不生成任何占位句、不编造释义。

用法：
    python3 scripts/data/build-english-glossary.py \
        [--source vendor/lexicons/hallelujahIM/cedict.json] \
        [--output assets/english-glossary.json]

如果本地没有 cedict.json，脚本会尝试从上游 raw.githubusercontent.com 下载。
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SOURCE = ROOT / "vendor/lexicons/hallelujahIM/cedict.json"
DEFAULT_OUTPUT = ROOT / "assets/english-glossary.json"
UPSTREAM = (
    "https://raw.githubusercontent.com/dongyuwei/hallelujahIM/"
    "master/dictionary/cedict.json"
)

# 这些释义只是交叉引用或变体说明，单独出现时信息量低，排序时压后。
WEAK_PREFIXES = (
    "surname ",
    "variant of ",
    "old variant of ",
    "archaic variant of ",
    "see ",
    "used in ",
    "abbr. for ",
    "CL:",
)

MAX_HEAD_LENGTH = 8
MAX_DEFS = 3
MAX_MEANING_CHARS = 140


def is_cjk(ch: str) -> bool:
    code = ord(ch)
    return (
        0x3400 <= code <= 0x4DBF
        or 0x4E00 <= code <= 0x9FFF
        or 0xF900 <= code <= 0xFAFF
    )


def is_headword(text: str) -> bool:
    """词条以汉字开头；英文释义即使引用汉字（see 琵琶…）也不会被误判。"""
    return bool(text) and is_cjk(text[0])


def is_weak(definition: str) -> bool:
    lowered = definition.lower()
    return any(lowered.startswith(prefix.lower()) for prefix in WEAK_PREFIXES)


def balance_parens(text: str) -> str:
    """上游 cedict.json 有 219 条释义在遇到中文词条时把右括号截断了
    （如「you (informal, as opposed to courteous 您」），这里只补齐括号，
    不改动任何释义文字。"""
    opens = text.count("(") - text.count("（")
    closes = text.count(")") - text.count("）")
    if opens > closes:
        return text + ")" * (opens - closes)
    if closes > opens and opens > 0 and text.endswith(")"):
        return text[:-1]
    return text


def load_source(path: Path) -> dict:
    if not path.exists():
        print(f"[glossary] 本地缺少 {path}，尝试下载上游 …", file=sys.stderr)
        path.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(UPSTREAM, timeout=240) as response:
            payload = response.read()
        path.write_bytes(payload)
        print(f"[glossary] 已下载 {path} ({len(payload) // 1024} KB)", file=sys.stderr)
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def build(data: dict) -> dict:
    entries: dict[str, dict] = {}
    for items in data.values():
        head = None
        definitions: list[str] = []

        def flush() -> None:
            nonlocal head, definitions
            if head is None:
                return
            word = head.strip()
            if word and len(word) <= MAX_HEAD_LENGTH and word not in entries:
                cleaned = []
                for definition in definitions:
                    text = balance_parens(definition.strip())
                    if text and text not in cleaned:
                        cleaned.append(text)
                if cleaned:
                    # 量词（CL:）与变体说明只是词条附注，不作为主释义或补充释义。
                    strong = [item for item in cleaned if not is_weak(item)]
                    pool = strong or cleaned
                    primary = pool[0]
                    rest = pool[1:MAX_DEFS]
                    # 补充释义只接受完整条目：上游有超长释义，硬截断会留下半个括号。
                    meaning_parts: list[str] = []
                    for item in rest:
                        if len(item) > MAX_MEANING_CHARS:
                            continue
                        candidate = "; ".join(meaning_parts + [item])
                        if len(candidate) > MAX_MEANING_CHARS:
                            break
                        meaning_parts.append(item)
                    meaning = "; ".join(meaning_parts)
                    entry = {
                        "primary": primary,
                        "examples": [],
                        "extensions": [],
                    }
                    if meaning:
                        entry["meaning"] = meaning
                    entries[word] = entry
            head = None
            definitions = []

        for raw in items:
            if not isinstance(raw, str):
                continue
            if is_headword(raw):
                flush()
                head = raw
            elif head is not None:
                definitions.append(raw)
        flush()
    return entries


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    data = load_source(args.source)
    entries = build(data)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as handle:
        json.dump(entries, handle, ensure_ascii=False, separators=(",", ":"), sort_keys=True)

    size = args.output.stat().st_size
    print(
        f"[glossary] 生成 {len(entries)} 条中英释义 → {args.output} "
        f"({size // 1024} KB)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
