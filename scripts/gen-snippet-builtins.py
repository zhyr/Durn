#!/usr/bin/env python3
"""从 assets/durn-base.tsv 生成 DurnSnippetBuiltins.swift。

内置提示词 / 常用语的唯一真源是 TSV 里的 type=prompt|phrase|sentence 行：
DDB 由同一份 TSV 编译，管理窗口的内置清单也必须由它生成，不能手写第二份。

用法：
  python3 scripts/gen-snippet-builtins.py            # 写回 Sources/DurnInputService/DurnSnippetBuiltins.swift
  python3 scripts/gen-snippet-builtins.py --check   # 只校验，不一致退出 1（给门禁用）
"""
from __future__ import annotations

import argparse
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TSV = ROOT / "assets" / "durn-base.tsv"
OUT = ROOT / "Sources" / "DurnInputService" / "DurnSnippetBuiltins.swift"

# 短名称只用于管理窗口的「名称」列；正文全文仍以 TSV 的 word 为准。
# 缺省时用正文前 8 个字符派生，绝不编造语义。
TITLES = {
    "aif": "人工智能转型",
    "jgf": "技术架构方案",
    "qai": "企业 AI 转型",
    "fy": "翻译成英文",
    "code": "代码审查",
    "sj": "结构化要点",
    "local": "本地优先介绍",
    "eg": "概念解释",
    "rewrite": "简洁改写",
    "sum": "总结要点",
    "ctx": "上下文补全",
    "durn": "启椟 Durn",
    "localfirst": "Local-first",
}

SNIPPET_TYPES = {"prompt", "phrase", "sentence"}


def swift_string(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def parse_rows() -> list[dict[str, str]]:
    rows: list[dict[str, str]] = []
    with TSV.open(encoding="utf-8-sig") as handle:
        for lineno, raw in enumerate(handle, start=1):
            line = raw.rstrip("\r\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 4:
                continue
            word, reading, _freq, kind = parts[0], parts[1], parts[2], parts[3]
            abbrev = parts[4].strip() if len(parts) > 4 else ""
            if kind not in SNIPPET_TYPES:
                continue
            # 没有缩写码的 phrase 行是普通词库词条，不是「快捷指令」，
            # 不进管理窗口；只有带第 5 列 abbrev 的行才是内置指令。
            if not word.strip() or not abbrev:
                continue
            rows.append({
                "content": word.strip(),
                "reading": reading.strip(),
                "kind": "prompt" if kind in {"prompt", "sentence"} else "phrase",
                "code": abbrev,
                "title": TITLES.get(abbrev, word.strip()[:8]),
            })
    return rows


def render(rows: list[dict[str, str]]) -> str:
    lines = [
        "// 自动生成，请勿手工修改。",
        "// 唯一真源：assets/durn-base.tsv 中 type=prompt|phrase|sentence 的行。",
        "// 重新生成：python3 scripts/gen-snippet-builtins.py",
        "// 一致性门禁：python3 scripts/gen-snippet-builtins.py --check",
        "",
        "import Foundation",
        "",
        "/// 随包内置的提示词 / 常用语条目。DDB 负责按拼音 / 缩写召回，",
        "/// 管理窗口把同一批条目播种进 SQLite，补齐「输入标题」召回与可编辑副本。",
        "public struct DurnSnippetBuiltin: Codable, Equatable, Identifiable {",
        "    public let code: String",
        "    public let title: String",
        "    public let content: String",
        "    public let kind: DurnSnippetKind",
        "",
        "    public var id: String { code }",
        "",
        "    public init(code: String, title: String, content: String, kind: DurnSnippetKind) {",
        "        self.code = code",
        "        self.title = title",
        "        self.content = content",
        "        self.kind = kind",
        "    }",
        "}",
        "",
        "public enum DurnSnippetBuiltins {",
        f"    public static let sourceFile = {swift_string('assets/durn-base.tsv')}",
        "    public static let all: [DurnSnippetBuiltin] = [",
    ]
    for row in rows:
        lines.append(
            "        DurnSnippetBuiltin("
            f"code: {swift_string(row['code'])}, "
            f"title: {swift_string(row['title'])}, "
            f"content: {swift_string(row['content'])}, "
            f"kind: .{row['kind']}),"
        )
    lines += [
        "    ]",
        "}",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="只校验生成结果是否与仓库一致")
    args = parser.parse_args()

    if not TSV.exists():
        print(f"missing source: {TSV}", file=sys.stderr)
        return 2

    rows = parse_rows()
    codes = [row["code"] for row in rows]
    if len(set(codes)) != len(codes):
        print("duplicate builtin code in durn-base.tsv", file=sys.stderr)
        return 2
    expected = render(rows)

    if args.check:
        if not OUT.exists():
            print(f"missing generated file: {OUT}", file=sys.stderr)
            return 1
        actual = OUT.read_text(encoding="utf-8")
        if actual != expected:
            print("DurnSnippetBuiltins.swift is stale; run python3 scripts/gen-snippet-builtins.py", file=sys.stderr)
            return 1
        print(f"PASS: {len(rows)} builtin snippets match {TSV.relative_to(ROOT)}")
        return 0

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(expected, encoding="utf-8")
    print(f"generated {OUT.relative_to(ROOT)} with {len(rows)} builtin snippets")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
