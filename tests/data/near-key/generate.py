#!/usr/bin/env python3
"""生成 Durn 近键误击确定性语料（固定集 + 独立留出集）。

只用仓库内已有的冻结数据，不访问网络、不调用引擎：
  - 固定集来源：tests/data/ranking-quality.tsv（809 条）
  - 留出集来源：tests/replay/cases/*.json 中的 composition_after + expected_candidates

邻接口径与 Sources/DurnCore/PinyinHabitCorrector.swift 的 nearKeyVariants 一致：
QWERTY 同排左右邻键、从串尾往前、每个位置先左后右。
本脚本不判断拼音合法性；合法性由测试里的 PinyinSyllables.segmentation 用真实引擎口径计算。

用法：
  python3 tests/data/near-key/generate.py
  python3 tests/data/near-key/generate.py --check
"""

from __future__ import annotations

import argparse
import collections
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
DATA = ROOT / "tests/data/near-key"
RANKING = ROOT / "tests/data/ranking-quality.tsv"
REPLAY = ROOT / "tests/replay/cases"

ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]


def neighbors() -> dict[str, list[str]]:
    table: dict[str, list[str]] = {}
    for row in ROWS:
        for index, char in enumerate(row):
            values: list[str] = []
            if index > 0:
                values.append(row[index - 1])
            if index + 1 < len(row):
                values.append(row[index + 1])
            table[char] = values
    return table


def load_ranking() -> list[tuple[str, str, str]]:
    rows: list[tuple[str, str, str]] = []
    for line in RANKING.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 3:
            rows.append((parts[0], parts[1], parts[2]))
    return sorted(set(rows))


def load_replay_pairs() -> list[tuple[str, str]]:
    pairs: set[tuple[str, str]] = set()
    for path in REPLAY.glob("*.json"):
        payload = json.loads(path.read_text(encoding="utf-8"))
        for event in payload.get("events", []):
            comp = event.get("composition_after", "")
            candidates = event.get("expected_candidates") or []
            if comp and candidates and re.fullmatch(r"[a-z]+", comp):
                pairs.add((comp, candidates[0]))
    return sorted(pairs)


def typo_rows(sources: list[tuple[str, str, str]]) -> list[dict[str, str]]:
    table = neighbors()
    rows: list[dict[str, str]] = []
    for source, expected, category in sources:
        if len(source) < 3:
            continue
        chars = list(source)
        for index, char in enumerate(chars):
            for replacement in table[char]:
                variant = chars.copy()
                variant[index] = replacement
                typo = "".join(variant)
                if typo == source:
                    continue
                rows.append({
                    "typo": typo,
                    "source": source,
                    "expected": expected,
                    "category": category,
                    "position": str(index),
                    "from_end": str(len(chars) - 1 - index),
                    "replaced": char,
                    "replacement": replacement,
                })
    # 同一 (typo, source, expected, position) 只保留一行。
    unique: dict[tuple[str, str, str, str], dict[str, str]] = {}
    for row in rows:
        unique[(row["typo"], row["source"], row["expected"], row["position"])] = row
    rows = sorted(unique.values(), key=lambda r: (r["typo"], r["source"], r["expected"], int(r["position"])))
    targets: dict[str, set[str]] = collections.defaultdict(set)
    for row in rows:
        targets[row["typo"]].add(row["expected"])
    for row in rows:
        values = targets[row["typo"]]
        row["conflict"] = "1" if len(values) > 1 else "0"
        row["conflict_targets"] = "|".join(sorted(values)) if len(values) > 1 else ""
    return rows


def holdout_rows(fixed: list[dict[str, str]]) -> list[dict[str, str]]:
    ranking = load_ranking()
    words = {word for _, word, _ in ranking}
    pinyins = {source for source, _, _ in ranking}
    # 回放里还有缩写码 / 英文词 / 已损坏的组成串；留出集只保留完整拼音源，
    # 避免把「显式快捷码保护」与「近键纠错」混在一起评估。
    excluded = {"aif", "jvece", "huicche", "shurufs", "zhongg", "make", "data"}
    pairs = [
        (source, expected)
        for source, expected in load_replay_pairs()
        if source not in pinyins
        and source not in excluded
        and expected not in words
        and len(source) >= 3
        and all("\u4e00" <= char <= "\u9fff" for char in expected)
    ]
    fixed_pairs = {(row["typo"], row["expected"]) for row in fixed}
    rows = typo_rows([(source, expected, "holdout-replay") for source, expected in pairs])
    rows = [row for row in rows if (row["typo"], row["expected"]) not in fixed_pairs]
    return rows


HEADER = (
    "# Durn 近键误击确定性语料；由 tests/data/near-key/generate.py 生成，勿手改。\n"
    "# 邻接口径：QWERTY 同排左右邻键，逐字符替换，源串长度 >= 3；\n"
    "# 同一 (typo, source, expected, position) 已去重；conflict=1 表示同一 typo 对应多个合理目标。\n"
    "# 拼音合法性 / Top1 / 空格上屏由 tests/Unit/NearKeyCorpusTests.swift 用真实引擎计算。\n"
)
COLUMNS = [
    "typo", "source", "expected", "category", "position", "from_end",
    "replaced", "replacement", "conflict", "conflict_targets",
]


def render(rows: list[dict[str, str]]) -> str:
    lines = [HEADER.rstrip("\n"), "\t".join(COLUMNS)]
    for row in rows:
        lines.append("\t".join(row[column] for column in COLUMNS))
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="只校验已有文件，不写入")
    args = parser.parse_args()

    fixed = typo_rows(load_ranking())
    holdout = holdout_rows(fixed)
    outputs = {
        DATA / "typos.tsv": render(fixed),
        DATA / "holdout.tsv": render(holdout),
    }
    for path, text in outputs.items():
        if args.check:
            current = path.read_text(encoding="utf-8") if path.exists() else ""
            if current != text:
                print(f"DIFF {path.relative_to(ROOT)}")
                return 1
            print(f"OK   {path.relative_to(ROOT)} ({len(text.splitlines()) - 5} rows)")
        else:
            path.write_text(text, encoding="utf-8")
            print(f"WROTE {path.relative_to(ROOT)} ({len(text.splitlines()) - 5} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
