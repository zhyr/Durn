#!/usr/bin/env python3
"""Durn 词库按读音覆盖率与简繁转换风险巡检（可定期运行）。

检查三类问题：
1. 关键「读音 → 词」目标是否存在（防止多音字某个读音、常用词整条丢失）；
2. 常用多音字的规范读音是否齐全（防止某一读音被上游词库裁剪）；
3. ICU Traditional-Simplified 的已知逐字失真风险：统计词典里包含这些字、
   且简化后同读音词条不存在的词，按字汇总并标出是否已被
   Sources/DurnCore/InputBehavior.swift 的保护策略覆盖。

用法：
    scripts/check-lexicon-coverage.py [--db dist/durn-base.ddb]

退出码：0=通过；1=关键目标缺失；2=文件或格式错误。
"""

from __future__ import annotations

import argparse
import json
import shutil
import struct
import subprocess
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

MAGIC = b"DURNDB01"
HEADER_SIZE = 24
ENTRY_SIZE = 32

# 关键目标：这些读音必须能召回这些词。新增多音字/高价值词时在这里登记。
# (读音, 词, 说明)
GOLDEN_TARGETS = [
    ("zhu", "著", "用户主用读音；曾被简繁转换吃掉"),
    ("xianzhu", "显著", "含「著」的常用词"),
    ("bianzhu", "编著", "含「著」的常用词"),
    ("julebu", "俱乐部", "俱 被 ICU 错简化为 具"),
    ("qiankun", "乾坤", "乾 qian 被 ICU 错简化为 干"),
    ("qianlong", "乾隆", "乾 qian 被 ICU 错简化为 干"),
    ("weijie", "慰藉", "藉 被 ICU 错简化为 借"),
    ("langji", "狼藉", "藉 被 ICU 错简化为 借"),
    ("liaowang", "瞭望", "瞭 被 ICU 错简化为 了"),
    ("zimei", "姊妹", "姊 被 ICU 错简化为 姐"),
    ("nezha", "哪吒", "吒 被 ICU 错简化为 咤"),
    ("daban", "大阪", "阪 被 ICU 错简化为 坂"),
    ("shuaijiao", "摔跤", "跤 被 ICU 错简化为 交"),
    ("zhuma", "苎麻", "苎 被 ICU 错简化为 苧"),
    ("gongshangjiaozhiyu", "宫商角徵羽", "徵 zhi 被 ICU 错简化为 征"),
    ("fanwuqi", "樊於期", "於 wu 是姓氏读音，不能简化成 于"),
    ("yaomo", "幺麽", "麽 mo 不能简化成 么"),
]

# 常用多音字：至少应覆盖这些读音（上游词库版本升级时防止读音被裁掉）。
POLYPHONIC_READINGS = {
    "著": {"zhu", "zhe", "zhuo"},
    "行": {"xing", "hang"},
    "重": {"zhong", "chong"},
    "长": {"chang", "zhang"},
    "乐": {"le", "yue"},
    "了": {"le", "liao"},
    "得": {"de", "dei"},
    "地": {"di", "de"},
    "的": {"de", "di"},
    "传": {"chuan", "zhuan"},
    "还": {"hai", "huan"},
    "乾": {"qian", "gan"},
    "徵": {"zhi", "zheng"},
    "於": {"wu", "yu"},
    "麽": {"mo", "me"},
    "觉": {"jue", "jiao"},
    "调": {"diao", "tiao"},
    "都": {"dou", "du"},
    "便": {"bian", "pian"},
    "藏": {"cang", "zang"},
}

# ICU 的逐字失真表：字 -> (ICU 简化结果, 需保留的读音集合)。
# 与 Sources/DurnCore/InputBehavior.swift 的
# simplifiedPreservedCharacters / simplifiedPreservedReadings 保持一致。
# None 表示该字在简体下任何读音都应保留。
LOSSY_CHARACTERS = {
    "俱": ("具", None),
    "姊": ("姐", None),
    "跤": ("交", None),
    "阪": ("坂", None),
    "吒": ("咤", None),
    "苎": ("苧", None),
    "藉": ("借", None),
    "瞭": ("了", None),
    "垵": ("埯", None),
    "氹": ("凼", None),
    "氾": ("泛", None),
    "薳": ("䓕", None),
    "著": ("着", {"zhu"}),
    "乾": ("干", {"qian"}),
    "徵": ("征", {"zhi"}),
    "於": ("于", {"wu"}),
    "麽": ("么", {"mo"}),
}


def read_ddb(path: str):
    with open(path, "rb") as handle:
        data = handle.read()
    if len(data) < HEADER_SIZE or data[:8] != MAGIC:
        raise ValueError(f"{path}: 不是 DDB v1 词库")
    count = struct.unpack_from("<I", data, 12)[0]
    pool_size = struct.unpack_from("<I", data, 16)[0]
    pool_start = HEADER_SIZE + count * ENTRY_SIZE
    pool = data[pool_start : pool_start + pool_size]
    if len(pool) != pool_size:
        raise ValueError(f"{path}: 字符串池被截断")

    def text(offset: int, length: int) -> str:
        return pool[offset : offset + length].decode("utf-8", "replace")

    rows = []
    for index in range(count):
        base = HEADER_SIZE + index * ENTRY_SIZE
        word_off, word_len = struct.unpack_from("<IH", data, base)
        reading_off, reading_len = struct.unpack_from("<IH", data, base + 8)
        freq = struct.unpack_from("<I", data, base + 24)[0]
        tier = data[base + 29] & 0x03
        rows.append((text(word_off, word_len), text(reading_off, reading_len), freq, tier))
    return rows


def is_hanzi(character: str) -> bool:
    return "\u3400" <= character <= "\u9fff"


_SWIFT_T2S = r"""
import Foundation
// `swift script.swift a b` 在 Swift 6 会把编译参数也放进 CommandLine.arguments，
// 用户参数固定在末尾，因此取最后两个。
let arguments = CommandLine.arguments
let input = arguments[arguments.count - 2]
let output = arguments[arguments.count - 1]
let data = try! Data(contentsOf: URL(fileURLWithPath: input))
let words = try! JSONSerialization.jsonObject(with: data) as! [String]
let converted = words.map { word -> String in
    (word as NSString).applyingTransform(
        StringTransform(rawValue: "Traditional-Simplified"), reverse: false
    ) as String? ?? word
}
let encoded = try! JSONSerialization.data(withJSONObject: converted)
try! encoded.write(to: URL(fileURLWithPath: output))
"""


def icu_simplify(words: list[str]) -> dict[str, str] | None:
    """用系统 ICU 把整词转成简体；没有 swift 时返回 None。

    必须整词转换，不能逐字 replace：像「餅乾 → 饼干」「叱吒風雲 → 叱咤风云」
    需要同时简化多个字，逐字替换会产生大量误报。
    """
    swift = shutil.which("swift")
    if swift is None:
        return None
    with tempfile.TemporaryDirectory(prefix="durn-lexicon-check-") as directory:
        root = Path(directory)
        source = root / "t2s.swift"
        input_path = root / "words.json"
        output_path = root / "converted.json"
        source.write_text(_SWIFT_T2S, encoding="utf-8")
        input_path.write_text(json.dumps(words, ensure_ascii=False), encoding="utf-8")
        result = subprocess.run(
            [swift, str(source), str(input_path), str(output_path)],
            capture_output=True, text=True)
        if result.returncode != 0:
            print(f"[lexicon-check] ICU 转换失败：{result.stderr.strip()}", file=sys.stderr)
            return None
        converted = json.loads(output_path.read_text(encoding="utf-8"))
    return dict(zip(words, converted))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="dist/durn-base.ddb")
    args = parser.parse_args()

    try:
        rows = read_ddb(args.db)
    except (OSError, ValueError) as error:
        print(f"[lexicon-check] {error}", file=sys.stderr)
        return 2

    reading_words = defaultdict(set)
    word_readings = defaultdict(set)
    single_readings = defaultdict(set)
    for word, reading, _freq, _tier in rows:
        reading_words[reading].add(word)
        word_readings[word].add(reading)
        if len(word) == 1 and is_hanzi(word):
            single_readings[word].add(reading)

    failures: list[str] = []

    for reading, word, note in GOLDEN_TARGETS:
        if word not in reading_words.get(reading, set()):
            failures.append(f"缺少目标词：{reading} → {word}（{note}）")
        missing_chars = [
            character
            for character in word
            if is_hanzi(character) and character not in single_readings
        ]
        if missing_chars:
            failures.append(
                f"有词无字：{word} 的单字条目缺失 {''.join(missing_chars)}"
            )

    for character, expected in POLYPHONIC_READINGS.items():
        missing = expected - single_readings.get(character, set())
        if missing:
            failures.append(
                f"多音字 {character} 缺少读音 {sorted(missing)}，"
                f"实际 {sorted(single_readings.get(character, set()))}"
            )

    print(f"[lexicon-check] 词条 {len(rows)} · 读音 {len(reading_words)} · 单字 {len(single_readings)}")

    print("[lexicon-check] 简繁转换失真风险（按字汇总）：")
    risky_words = [word for word in word_readings
                   if any(character in word for character in LOSSY_CHARACTERS)]
    converted_words = icu_simplify(risky_words)
    if converted_words is None:
        print("  （未找到 swift，跳过 ICU 转换审计）")
    else:
        risks = defaultdict(list)
        for word in risky_words:
            converted = converted_words.get(word, word)
            if converted == word:
                continue
            # 只有「整词 ICU 简化后、同读音词条不存在」才是真失真；
            # 藉口→借口、乾淨→干净、餅乾→饼干这类能落到真实简体词条的转换不计入。
            if any(converted in reading_words.get(reading, set())
                   for reading in word_readings[word]):
                continue
            for character, (simplified, _readings) in LOSSY_CHARACTERS.items():
                if character in word and simplified in converted:
                    risks[character].append((word, converted))
        for character, (simplified, _readings) in LOSSY_CHARACTERS.items():
            items = risks.get(character, [])
            if not items:
                continue
            examples = "、".join(f"{word}→{converted}" for word, converted in items[:4])
            print(f"  {character}→{simplified}: {len(items)} 条；例 {examples}")

    if failures:
        print("[lexicon-check] FAILED:", file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print("[lexicon-check] PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
