#!/usr/bin/env python3
"""汇总 Durn 英文实测输出（JSONL）为报告数字。

前置（仓库根目录）：
    python3 docs/data/english-eval/coverage.py
    /tmp/durn-en-probe/probe session docs/data/english-eval/ngsl-top2212.txt > /tmp/durn-en-probe/ngsl-session.jsonl
    /tmp/durn-en-probe/probe eng     docs/data/english-eval/ngsl-top2212.txt > /tmp/durn-en-probe/ngsl-eng.jsonl
    cut -d'|' -f1 docs/data/english-eval/proper.tsv > /tmp/proper-input.txt
    /tmp/durn-en-probe/probe session /tmp/proper-input.txt > /tmp/durn-en-probe/proper-session.jsonl
    ...（完整命令见报告 1.4）
    python3 docs/data/english-eval/summarize.py /tmp/durn-en-probe
"""
import json
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/durn-en-probe")


def load(name):
    path = OUT / name
    if not path.exists():
        return None
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def pct(a, b):
    return 100 * a / b if b else 0


def build_lexicon_keys():
    extra = set()
    for line in (ROOT / "assets/english-extra.tsv").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            parts = line.split("\t")
            if len(parts) >= 2:
                extra.add(parts[0].strip().lower())
    glossary = json.loads((ROOT / "assets/english-glossary.json").read_text(encoding="utf-8"))
    reverse = {v["primary"].lower() for v in glossary.values() if isinstance(v, dict) and v.get("primary")}
    return reverse | extra


ngsl = load("ngsl-session.jsonl")
ngsl_eng = load("ngsl-eng.jsonl")
if ngsl:
    n = len(ngsl)
    print(f"[NGSL] n={n}")
    print(f"  top1_exact={sum(r.get('top1') == r['word'] for r in ngsl)} ({pct(sum(r.get('top1') == r['word'] for r in ngsl), n):.2f}%)")
    print(f"  commit_hit={sum(r['committed'] == r['word'] + ' ' for r in ngsl)} ({pct(sum(r['committed'] == r['word'] + ' ' for r in ngsl), n):.2f}%)")
    for k in (1, 2, 3, 5, 9):
        hit = sum(r["word"] in [c.lower() for c in r["candidates"][:k]] for r in ngsl)
        print(f"  top{k}_contains={hit} ({pct(hit, n):.2f}%)")
    ranks = Counter()
    for r in ngsl:
        if r["committed"] == r["word"] + " ":
            continue
        lower = [c.lower() for c in r["candidates"]]
        ranks[lower.index(r["word"]) + 1 if r["word"] in lower else 0] += 1
    print(f"  failure_rank_distribution={dict(sorted(ranks.items()))}")
    lexicon = build_lexicon_keys()
    path = OUT / "ngsl-lex.txt"
    if path.exists():
        lexicon = {line.split("\t")[0] for line in path.read_text(encoding="utf-8").splitlines()
                   if line.endswith("\t1")}
    for label, subset in (("lexicon", [r for r in ngsl if r["word"] in lexicon]),
                          ("frequency-only", [r for r in ngsl if r["word"] not in lexicon])):
        hit = sum(r["committed"] == r["word"] + " " for r in subset)
        print(f"  {label}: n={len(subset)} commit={hit} ({pct(hit, len(subset)):.1f}%)")
    if ngsl_eng:
        raw = sum(r.get("top1") == r["word"] for r in ngsl_eng)
        session = sum(r.get("top1") == r["word"] for r in ngsl)
        flips = sum(1 for r in ngsl_eng if r.get("top1") == r["word"]
                    and next(x for x in ngsl if x["word"] == r["word"]).get("top1") != r["word"])
        print(f"  raw_engine_top1={raw} ({pct(raw, n):.2f}%) session_top1={session} ({pct(session, n):.2f}%) flips={flips}")

exact = load("ngsl-exact.jsonl")
if exact:
    n = len(exact)
    hit = sum(r["committed"] == r["word"] + " " for r in exact)
    print(f"[NGSL/simulated-exact-fix] n={n} commit_hit={hit} ({pct(hit, n):.2f}%)")
    for r in exact:
        if r["committed"] != r["word"] + " ":
            print(f"  still_fail={r['word']} top1={r.get('top1')} commit={r.get('committed')!r}")

proper = load("proper-session.jsonl")
if proper:
    expected = {}
    for line in (HERE / "proper.tsv").read_text(encoding="utf-8").splitlines():
        if line.strip():
            parts = line.split("|")
            if len(parts) == 2 and " " not in parts[0] and "-" not in parts[0]:
                expected[parts[0]] = parts[1]
    case_ok = lower_only = wrong = 0
    for r in proper:
        exp = expected.get(r["word"])
        if exp is None:
            continue
        got = (r.get("committed") or "").rstrip(" ")
        if got == exp:
            case_ok += 1
        elif got.lower() == exp.lower():
            lower_only += 1
        else:
            wrong += 1
    total = case_ok + lower_only + wrong
    print(f"[proper] n={total} case_ok={case_ok} ({pct(case_ok, total):.1f}%) "
          f"lower_only={lower_only} ({pct(lower_only, total):.1f}%) wrong={wrong} ({pct(wrong, total):.1f}%)")

con = load("con-session.jsonl")
if con:
    expected = {}
    for line in (HERE / "contractions.tsv").read_text(encoding="utf-8").splitlines():
        if line.strip():
            parts = line.split("|")
            if len(parts) == 2:
                expected[parts[0].lstrip("-")] = parts[1]
    bad = [(r["word"], expected.get(r["word"]), (r.get("committed") or "").rstrip(" "))
           for r in con if r["word"] in expected and (r.get("committed") or "").rstrip(" ") != expected[r["word"]]]
    total = sum(1 for r in con if r["word"] in expected)
    print(f"[contractions] n={total} bad={len(bad)}")
    for item in bad:
        print("  ", item)

modern = load("modern-session.jsonl")
if modern:
    frequency = json.loads((ROOT / "assets/english-frequency.json").read_text(encoding="utf-8"))
    vocabulary = set(frequency) | build_lexicon_keys()
    no_candidate = [r["word"] for r in modern if not r["candidates"]]
    absent = [r["word"] for r in modern if r["word"] not in vocabulary]
    ok = [r["word"] for r in modern if r["candidates"]
          and (r.get("committed") or "").rstrip(" ").lower() == r["word"]]
    wrong = [r["word"] for r in modern if r["candidates"]
             and (r.get("committed") or "").rstrip(" ").lower() != r["word"]]
    total = len(modern)
    print(f"[modern] n={total} ok={len(ok)} ({pct(len(ok), total):.1f}%) "
          f"wrong={len(wrong)} ({pct(len(wrong), total):.1f}%) no_candidate={len(no_candidate)} ({pct(len(no_candidate), total):.1f}%)")
    print(f"  absent_from_vocab={absent}")
    print(f"  no_candidate={no_candidate}")

first = load("first-token-eng.jsonl")
if first:
    phrases = [line.strip() for line in (HERE / "phrases.txt").read_text(encoding="utf-8").splitlines() if line.strip()]
    by_word = {r["word"]: r["candidates"] for r in first}
    visible = []
    for phrase in phrases:
        candidates = by_word.get(phrase.split()[0], [])[:9]
        if any(" " in c and c.lower().startswith(phrase.lower()) for c in candidates):
            visible.append(phrase)
    print(f"[phrases] n={len(phrases)} visible_in_first_token_top9={len(visible)} {visible}")
