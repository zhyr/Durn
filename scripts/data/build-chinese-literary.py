#!/usr/bin/env python3
"""生成歇后语 / 名人名言的低频整句召回词表。

用法：
    python3 scripts/data/build-chinese-literary.py xiehouyu.json quotes-d.json quotes-h.json

输入：
  * pwxcoo/chinese-xinhua 的 data/xiehouyu.json（MIT）。
  * askl2025/quote-finder 的 data/hitokoto/d.json、h.json（MIT，文学 / 哲理）。

输出：
  * assets/chinese-xiehouyu.tsv
  * assets/chinese-quotes.tsv

只保留 8～22 个汉字、总长度不超过 24 字的完整条目，统一权重为 1。
编译器以 rime-auto-literary 读取：自动注音、整串全拼精确命中才召回，
不参与短前缀、简拼、模糊音或组词，避免长句污染日常候选。
"""
import json
import re
import sys
from pathlib import Path

HANZI = re.compile(r"[㐀-鿿]")
ALLOWED = re.compile(r"[㐀-鿿、，。！？；：、“”‘’—…·（）《》〈〉]+")
PUNCTUATION = str.maketrans({
    ",": "，", ".": "。", "!": "！", "?": "？",
    ";": "；", ":": "：", "[": "【", "]": "】",
})


def normalize(text: object) -> str | None:
    if not isinstance(text, str):
        return None
    value = re.sub(r"\s+", "", text).translate(PUNCTUATION).strip("。")
    if not value or not ALLOWED.fullmatch(value):
        return None
    return value


def clean(text: object) -> str | None:
    value = normalize(text)
    if value is None:
        return None
    hanzi_count = len(HANZI.findall(value))
    if not 8 <= hanzi_count <= 22 or len(value) > 24:
        return None
    return value


def write_tsv(name: str, words: set[str]) -> None:
    target = Path(__file__).resolve().parents[2] / "assets" / name
    with target.open("w", encoding="utf-8") as out:
        for word in sorted(words, key=lambda item: (len(item), item)):
            out.write(f"{word}\t1\n")
    print(f"wrote {target} ({len(words)} entries)")


def main() -> None:
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as handle:
        xiehouyu = json.load(handle)
    riddles: set[str] = set()
    for row in xiehouyu:
        riddle = normalize(row.get("riddle"))
        answers = re.split(r"[；;]", row.get("answer", ""))
        for raw_answer in answers:
            answer = normalize(raw_answer)
            if not riddle or not answer:
                continue
            combined = clean(f"{riddle}——{answer}")
            if combined:
                riddles.add(combined)

    quotes: set[str] = set()
    for path in sys.argv[2:]:
        with open(path, encoding="utf-8") as handle:
            rows = json.load(handle)
        for row in rows:
            # 只纳入带人物 / 角色署名的文学与哲理句，过滤普通匿名短句。
            if not row.get("from_who"):
                continue
            quote = clean(row.get("hitokoto"))
            if quote:
                quotes.add(quote)

    write_tsv("chinese-xiehouyu.tsv", riddles)
    write_tsv("chinese-quotes.tsv", quotes - riddles)


if __name__ == "__main__":
    main()
