#!/bin/bash
# 积累 Phase 5 真实上屏时序。只有 start 创建本机授权标记后，新构建的 Durn 才记录。
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_ROOT="${DURN_CONTEXT_TIMELINE_ROOT:-$HOME/Library/Application Support/Durn}"
ENABLED="$DATA_ROOT/context-timeline.enabled"
DATA="$DATA_ROOT/context-timeline.jsonl"
BACKUP="$DATA_ROOT/context-timeline.jsonl.1"
LOCK="$DATA_ROOT/context-timeline.lock"
DEFAULT_OUTPUT="$ROOT_DIR/dist/context-timeline.json"
COMMAND="${1:-status}"
if [[ $# -gt 0 ]]; then shift; fi

usage() {
  cat <<'EOF'
用法：
  ./scripts/collect-context-timeline.sh start
  ./scripts/collect-context-timeline.sh status
  ./scripts/collect-context-timeline.sh export [--output <path>] [--limit <n>]
  ./scripts/collect-context-timeline.sh stop
  ./scripts/collect-context-timeline.sh clear --yes

start 不会清空历史；stop 保留数据；export --limit 取最新 N 条，不去重重复表达。
原始文件和导出文件均为本机 0600，不上传。敏感输入前请先 stop。
EOF
}

case "$COMMAND" in
  start)
    mkdir -p "$DATA_ROOT"
    chmod 700 "$DATA_ROOT"
    : > "$ENABLED"
    chmod 600 "$ENABLED"
    echo "已创建采集授权标记，原始记录：$DATA"
    echo "请运行包含 ContextTimelineStore 的新 Durn 构建，并正常输入；不会补写历史或合成数据。"
    ;;
  stop)
    rm -f "$ENABLED"
    echo "已停止采集，已有数据保留：$DATA"
    ;;
  status)
    python3 - "$DATA_ROOT" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
enabled = (root / "context-timeline.enabled").exists()
count = 0
for name in ("context-timeline.jsonl.1", "context-timeline.jsonl"):
    path = root / name
    if not path.exists():
        continue
    with path.open("r", encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, 1):
            if not line.strip():
                continue
            try:
                item = json.loads(line)
                assert item["schema"] == "durn.context-timeline.v1"
                assert item["word"] and item["reading"]
                float(item["timestamp"])
            except (ValueError, KeyError, AssertionError, json.JSONDecodeError) as error:
                raise SystemExit(f"记录损坏：{path}:{line_number}: {error}")
            count += 1
print(f"enabled={str(enabled).lower()} commits={count}")
print(f"data={root / 'context-timeline.jsonl'}")
PY
    ;;
  export)
    python3 - "$DATA_ROOT" "$DEFAULT_OUTPUT" "$@" <<'PY'
import argparse
import datetime
import json
import os
import pathlib
import re
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--output", default=sys.argv[2])
parser.add_argument("--limit", type=int)
args = parser.parse_args(sys.argv[3:])
if args.limit is not None and args.limit <= 0:
    parser.error("--limit 必须是正整数")
root = pathlib.Path(sys.argv[1])
records = []
for name in ("context-timeline.jsonl.1", "context-timeline.jsonl"):
    path = root / name
    if not path.exists():
        continue
    with path.open("r", encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, 1):
            if not line.strip():
                continue
            try:
                item = json.loads(line)
                if item.get("schema") != "durn.context-timeline.v1":
                    raise ValueError("schema 不匹配")
                word = str(item["word"]).strip()
                reading = str(item["reading"])
                timestamp = float(item["timestamp"])
                if not word or not re.fullmatch(r"[a-z]{1,128}", reading):
                    raise ValueError("word/reading 不符合有效中文提交约束")
                records.append({
                    "word": word,
                    "reading": reading,
                    "timestamp": timestamp,
                    "session_id": str(item.get("session_id", "")),
                })
            except (ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
                raise SystemExit(f"拒绝导出损坏记录：{path}:{line_number}: {error}")

# Python 排序稳定：同一时间戳保持原始文件及文件内先后顺序；重复上屏必须保留。
records.sort(key=lambda item: item["timestamp"])
if args.limit is not None:
    records = records[-args.limit:]
if len(records) < 3:
    raise SystemExit(f"有效时序只有 {len(records)} 条，至少需要 3 条；请继续正常输入后再导出")
payload = {
    "schema_version": "durn.context-timeline-export-v1",
    "source": "real_commits",
    "has_temporal_order": True,
    "exported_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "commit_count": len(records),
    "commits": records,
}
output = pathlib.Path(args.output).expanduser()
output.parent.mkdir(parents=True, exist_ok=True)
temporary = output.with_name(output.name + ".tmp")
with temporary.open("w", encoding="utf-8") as handle:
    json.dump(payload, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
os.chmod(temporary, 0o600)
os.replace(temporary, output)
print(f"已导出 {len(records)} 条真实时序：{output}")
if len(records) < 100:
    print("提示：Phase 5 需要至少 30 个时序测试样本；100 条提交约产生 30 个，请继续积累。")
print("下一步：swift run durn-replay --context-eval --timeline " + str(output))
PY
    ;;
  clear)
    if [[ "${1:-}" != "--yes" ]]; then
      echo "clear 会删除原始时序并停止采集；确认请执行：$0 clear --yes" >&2
      exit 2
    fi
    rm -f "$ENABLED" "$DATA" "$BACKUP" "$LOCK"
    echo "已删除原始时序并停止采集；已有导出文件未删除。"
    ;;
  help|--help|-h)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
