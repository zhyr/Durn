#!/usr/bin/env python3
"""Durn 英文词表覆盖率复算（只读 assets，可离线运行）。

用法（仓库根目录）：
    python3 docs/data/english-eval/coverage.py

口径：
- 随包英文词表 = assets/english-frequency.json（Google 10 万）
                 ∪ assets/english-extra.tsv（343 条补充/规范大小写）
                 ∪ assets/english-glossary.json 的 primary 反查键（CC-CEDICT 英文释义）
- 参照表：ngsl-top2212.txt（NGSL 2801 按频次降序的前 2212 行，WebFetch 16KB 截断）
          opensubtitles-top1264.txt（OpenSubtitles 2018 en_50k 前 1264 行，同上）
- 覆盖 = 参照词小写后作为完整 key 存在于随包词表；不做词形还原。
- 排除分词碎片（'s、't、单字母、连字符复合词、don/didn/isn 等缩写残根）。
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
ASSETS = ROOT / "assets"
HERE = Path(__file__).resolve().parent

frequency = json.loads((ASSETS / "english-frequency.json").read_text(encoding="utf-8"))

extra = {}
for line in (ASSETS / "english-extra.tsv").read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    parts = line.split("\t")
    if len(parts) < 2:
        continue
    extra.setdefault(parts[0].strip().lower(), parts[0].strip())

glossary = json.loads((ASSETS / "english-glossary.json").read_text(encoding="utf-8"))
reverse = {}
for value in glossary.values():
    primary = value.get("primary") if isinstance(value, dict) else None
    if primary:
        reverse.setdefault(primary.lower(), primary)

lexicon_keys = set(reverse) | set(extra)
vocabulary = set(frequency) | lexicon_keys

print(f"google_frequency_keys={len(frequency)}")
print(f"extra_keys={len(extra)}")
print(f"glossary_reverse_keys={len(reverse)}")
print(f"lexicon_keys={len(lexicon_keys)}")
print(f"vocabulary_union_keys={len(vocabulary)}")
print(f"multiword_glossary_keys={sum(1 for key in reverse if ' ' in key)}")

top5000 = [word for word, _ in sorted(frequency.items(), key=lambda item: -item[1])[:5000]]
print(f"google_top5000_in_lexicon={sum(1 for word in top5000 if word in lexicon_keys)}/5000")

BROKEN = {"don", "didn", "isn", "wasn", "aren", "couldn", "wouldn", "shouldn",
          "haven", "hasn", "hadn", "won", "ain", "weren"}


def normalize_reference(path):
    words = []
    seen = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        word = line.split()[0].lower().rstrip(".")
        if not re.fullmatch(r"[a-z.'\-]+", word):
            continue
        if word.startswith("'") or word in BROKEN:
            continue
        if len(word) == 1 and word not in {"a", "i"}:
            continue
        if "-" in word or word in seen:
            continue
        seen.add(word)
        words.append(word)
    return words


for name in ("ngsl-top2212.txt", "opensubtitles-top1264.txt"):
    path = HERE / name
    if not path.exists():
        continue
    words = normalize_reference(path)
    missing = [word for word in words if word not in vocabulary]
    print(f"{name}: usable={len(words)} covered={len(words) - len(missing)} "
          f"coverage={100 * (len(words) - len(missing)) / len(words):.2f}%")
    if missing:
        print(f"{name}: missing={missing}")
