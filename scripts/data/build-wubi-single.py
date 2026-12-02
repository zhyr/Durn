#!/usr/bin/env python3
"""从 Rime 五笔码表生成「单键简码」资源。

产品只把五笔作为拼音输入的辅助：单字母输入时补一级简码候选。
完整码表（wubi86_jidian.dict.yaml）体积大且多码会与拼音组合串冲突，
因此这里只提取 length(code) == 1 的词条，生成随包资源：

    assets/wubi/wubi86-single.tsv
    assets/wubi/wubi98-single.tsv

列：code <TAB> word <TAB> order（同一 code 内按码表原始顺序，越小越靠前）。

数据源查找顺序：
  1. DURN_WUBI_SOURCE_DIRS（冒号分隔）中文件名含 wubi86 / wubi98 的 *.dict.yaml
  2. vendor/wubi/*.dict.yaml
  3. 找不到对应方案时：86 用内置一级简码兜底；98 用内置 98 表兜底。
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "assets" / "wubi"

# Rime 五笔 86/98 的一级简码（两套方案一级简码一致）。仅在缺少码表时兜底。
LEVEL1 = {
    "g": "一", "f": "地", "d": "在", "s": "要", "a": "工",
    "h": "上", "j": "是", "k": "中", "l": "国", "m": "同",
    "t": "和", "r": "的", "e": "有", "w": "人", "q": "我",
    "y": "主", "u": "产", "i": "不", "o": "为", "p": "这",
    "n": "民", "b": "了", "v": "发", "c": "以", "x": "经",
}


def source_dirs() -> list[Path]:
    dirs: list[Path] = []
    override = os.environ.get("DURN_WUBI_SOURCE_DIRS", "")
    for raw in override.split(":"):
        if raw:
            dirs.append(Path(raw).expanduser())
    dirs.append(ROOT / "vendor" / "wubi")
    return [path for path in dirs if path.exists()]


def find_dict(scheme: str) -> Path | None:
    pattern = re.compile(rf"wubi{scheme}", re.IGNORECASE)
    for directory in source_dirs():
        for path in sorted(directory.rglob("*.dict.yaml")):
            if "build" in path.parts:
                continue
            if pattern.search(path.name):
                return path
    return None


def parse_single_key(path: Path) -> list[tuple[str, str, int]]:
    """返回 (code, word, order)。order 为同 code 内出现顺序。"""
    entries: list[tuple[str, str, int]] = []
    counters: dict[str, int] = {}
    in_body = False
    with path.open(encoding="utf-8", errors="ignore") as handle:
        for raw in handle:
            line = raw.rstrip("\n")
            if not in_body:
                if line.strip() == "...":
                    in_body = True
                continue
            if not line or line.startswith("#"):
                continue
            fields = line.split("\t")
            if len(fields) < 2:
                continue
            word, code = fields[0].strip(), fields[1].strip().lower()
            if len(code) != 1 or not ("a" <= code <= "z") or not word:
                continue
            order = counters.get(code, 0)
            counters[code] = order + 1
            entries.append((code, word, order))
    return entries


def fallback(scheme: str) -> list[tuple[str, str, int]]:
    return [(code, word, 0) for code, word in LEVEL1.items()]


def write_scheme(scheme: str, entries: list[tuple[str, str, int]]) -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    path = OUT_DIR / f"wubi{scheme}-single.tsv"
    with path.open("w", encoding="utf-8") as handle:
        handle.write("# code\tword\torder\n")
        for code, word, order in entries:
            handle.write(f"{code}\t{word}\t{order}\n")
    print(f"[wubi] {path.relative_to(ROOT)}: {len(entries)} entries")


def main() -> int:
    for scheme in ("86", "98"):
        path = find_dict(scheme)
        if path is None:
            print(f"[wubi] 未找到 wubi{scheme} 码表，使用内置一级简码兜底", file=sys.stderr)
            entries = fallback(scheme)
        else:
            print(f"[wubi] wubi{scheme} <- {path}")
            entries = parse_single_key(path)
        write_scheme(scheme, entries)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
