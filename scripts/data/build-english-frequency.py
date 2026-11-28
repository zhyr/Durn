#!/usr/bin/env python3
"""从 Google 词频表生成随包英文词频资源。

用法：python3 scripts/data/build-english-frequency.py /path/to/count_1w.txt
输出：assets/english-frequency.json（前 10 万高频纯字母词，word → count）。
词频表来源：http://norvig.com/ngrams/count_1w.txt（Google Trillion Word Corpus）。
英文候选按该表降序排序；表只含词与频次，不含任何用户数据。
"""
import json
import re
import sys
from pathlib import Path

LIMIT = 100_000


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    rows = []
    with open(sys.argv[1], encoding="utf-8") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 2:
                continue
            word, count = parts
            if not re.fullmatch(r"[a-z]+", word):
                continue
            rows.append((word, int(count)))
    rows.sort(key=lambda item: -item[1])
    table = dict(rows[:LIMIT])
    target = Path(__file__).resolve().parents[2] / "assets" / "english-frequency.json"
    target.write_text(json.dumps(table, separators=(",", ":")), encoding="utf-8")
    print(f"wrote {target} ({len(table)} words)")


if __name__ == "__main__":
    main()
