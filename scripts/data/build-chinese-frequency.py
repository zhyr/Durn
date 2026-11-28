#!/usr/bin/env python3
"""生成中文词频加权表：jieba 词频 + THUOCL 分类词频（默认成语）。

用法：
    python3 scripts/data/build-chinese-frequency.py /path/to/jieba-dict.txt [THUOCL_x.txt ...]
输出：assets/chinese-frequency.tsv（词 \\t 权重），同词取最大权重。

词表来源：
  * jieba dict.txt（https://github.com/fxsjy/jieba，MIT），词频来自其内置语料。
  * THUOCL（https://github.com/thunlp/THUOCL，清华大学开放中文词库），
    格式为「词 词频 [词性]」，词频基于新浪新闻语料统计。
该表由 tools/durn-dictc 以 rime-freq 格式消费：只给已有词条加权，
不新增词条（新词需要拼音注音，不属于本表职责），每个 tier 频段内最多 +15%。
"""
import re
import sys
from pathlib import Path

HANZI = re.compile(r"[一-鿿]+")


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    weights: dict[str, int] = {}
    for path in sys.argv[1:]:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                fields = line.strip().split()
                if len(fields) < 2:
                    continue
                word = fields[0]
                # 只保留纯汉字词：英文 / 数字 / 符号词条由各自词库负责。
                if not HANZI.fullmatch(word):
                    continue
                try:
                    weight = int(float(fields[1]))
                except ValueError:
                    continue
                if weight <= 0:
                    continue
                weights[word] = max(weights.get(word, 0), weight)
    target = Path(__file__).resolve().parents[2] / "assets" / "chinese-frequency.tsv"
    with target.open("w", encoding="utf-8") as out:
        for word, weight in sorted(weights.items(), key=lambda item: -item[1]):
            out.write(f"{word}\t{weight}\n")
    print(f"wrote {target} ({len(weights)} words)")


if __name__ == "__main__":
    main()
