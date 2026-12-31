#!/bin/bash
# 从私有主仓过滤后，同步到公开仓 https://github.com/haxitag/durn
# 禁止对公开仓直接 git push 主仓内容。
# 公开历史按主仓文件创建时间分组提交，GitHub 文件列表据此显示日期。
set -euo pipefail
export GIT_PAGER=cat

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PUBLIC_REPO="${DURN_PUBLIC_REPO:-git@github.com:haxitag/durn.git}"
PUBLIC_BRANCH="${DURN_PUBLIC_BRANCH:-main}"
TEMP_DIR="${DURN_PUBLIC_SYNC_DIR:-/tmp/durn-public-sync}"
FILTERED_DIR="${DURN_PUBLIC_FILTERED_DIR:-/tmp/durn-public-filtered}"
PUBLIC_CLONE="${DURN_PUBLIC_CLONE_DIR:-/tmp/durn-public-clone}"
OVERLAY_DIR="$ROOT_DIR/packaging/public"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

restore_times() {
  local dest_root="$1"
  python3 - "$ROOT_DIR" "$OVERLAY_DIR" "$dest_root" <<'PY'
import ctypes, os, sys

root, overlay, dest_root = sys.argv[1], sys.argv[2], sys.argv[3]
libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
ATTR_BIT_MAP_COUNT = 5
ATTR_CMN_CRTIME = 0x00000200

class attrlist(ctypes.Structure):
    _fields_ = [
        ("bitmapcount", ctypes.c_ushort),
        ("reserved", ctypes.c_uint16),
        ("commonattr", ctypes.c_uint32),
        ("volattr", ctypes.c_uint32),
        ("dirattr", ctypes.c_uint32),
        ("fileattr", ctypes.c_uint32),
        ("forkattr", ctypes.c_uint32),
    ]

class timespec(ctypes.Structure):
    _fields_ = [("tv_sec", ctypes.c_long), ("tv_nsec", ctypes.c_long)]

def set_birthtime(path, birth):
    attrs = attrlist(ATTR_BIT_MAP_COUNT, 0, ATTR_CMN_CRTIME, 0, 0, 0, 0)
    spec = timespec(int(birth), int((birth - int(birth)) * 1_000_000_000))
    libc.setattrlist(path.encode(), ctypes.byref(attrs), ctypes.byref(spec), ctypes.sizeof(spec), 0)

def source_for(rel):
    if rel in ("README.md", "CONTRIBUTING.md", ".gitignore"):
        candidate = os.path.join(overlay, rel)
        if os.path.exists(candidate):
            return candidate
    if rel in (
        "docs/Durn-个人配置与个人数据手册.md",
        "docs/AI候选语料优化隐私说明.md",
    ):
        candidate = os.path.join(root, rel)
        if os.path.exists(candidate):
            return candidate
    if rel == "docs" or rel.startswith("docs/"):
        overlay_doc = os.path.join(overlay, rel)
        if os.path.exists(overlay_doc):
            return overlay_doc
    candidate = os.path.join(root, rel)
    if os.path.exists(candidate):
        return candidate
    return None

def apply(dest, src):
    st = os.stat(src)
    birth = getattr(st, "st_birthtime", st.st_mtime)
    os.utime(dest, (st.st_atime, st.st_mtime), follow_symlinks=False)
    set_birthtime(dest, birth)

apply(dest_root, root)
for dirpath, dirnames, filenames in os.walk(dest_root):
    rel_dir = os.path.relpath(dirpath, dest_root)
    for name in list(dirnames) + list(filenames):
        dest = os.path.join(dirpath, name)
        rel = name if rel_dir == "." else os.path.join(rel_dir, name)
        src = source_for(rel)
        if src is None:
            continue
        apply(dest, src)
PY
}

build_creation_history() {
  local filtered="$1"
  local repo="$2"
  local author_name="$3"
  local author_email="$4"
  python3 - "$filtered" "$repo" "$author_name" "$author_email" <<'PY'
import datetime, os, shutil, subprocess, sys

filtered, repo, author_name, author_email = sys.argv[1:5]

def run(args, env=None, cwd=repo):
    subprocess.check_call(args, cwd=cwd, env=env)

files = []
for dirpath, dirnames, filenames in os.walk(filtered):
    dirnames[:] = [d for d in dirnames if d != ".git"]
    for name in filenames:
        path = os.path.join(dirpath, name)
        rel = os.path.relpath(path, filtered)
        st = os.stat(path)
        birth = getattr(st, "st_birthtime", st.st_mtime)
        files.append((birth, rel, path))

if not files:
    raise SystemExit("过滤树没有可提交文件")

groups = {}
for birth, rel, path in files:
    key = int(birth)
    groups.setdefault(key, []).append((rel, path, birth))

# Recreate public history from an empty tree so GitHub dates follow file creation time.
git_dir = os.path.join(repo, ".git")
for name in os.listdir(repo):
    if name == ".git":
        continue
    path = os.path.join(repo, name)
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path)
    else:
        os.remove(path)

run(["git", "checkout", "--orphan", "public-history"])
subprocess.call(["git", "rm", "-rf", "--cached", "."], cwd=repo,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

for key in sorted(groups):
    stamp = datetime.datetime.fromtimestamp(key).astimezone().isoformat()
    for rel, src, birth in sorted(groups[key], key=lambda item: item[0]):
        dest = os.path.join(repo, rel)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copy2(src, dest, follow_symlinks=False)
        run(["git", "add", "--", rel])
    env = os.environ.copy()
    env.update({
        "GIT_AUTHOR_NAME": author_name,
        "GIT_AUTHOR_EMAIL": author_email,
        "GIT_AUTHOR_DATE": stamp,
        "GIT_COMMITTER_NAME": author_name,
        "GIT_COMMITTER_EMAIL": author_email,
        "GIT_COMMITTER_DATE": stamp,
        "GIT_PAGER": "cat",
    })
    message = f"chore: add files created {stamp}"
    run(["git", "commit", "-m", message], env=env)

print(f"{len(groups)} creation-time commits, {len(files)} files")
PY
}

scan_secrets() {
  local tree="$1"
  local hits
  hits="$(find "$tree" \( \
      -name '*.p12' -o -name '*.p8' -o -name '*.cer' -o -name '*.csr' -o \
      -name '*.keystore' -o -name '.env' -o -name '.feishu.env' -o \
      -name '.notarize.env' -o -name 'debug.keystore' -o \
      -name 'settings-backup-before-e2e.json' -o -name '电力交易数据20261207.md' \
    \) -print)"
  if [[ -n "$hits" ]]; then
    printf '%s\n' "$hits" >&2
    die "公开树仍含密钥、证书或私人数据"
  fi
  if find "$tree" \( -path '*/.workbuddy/*' -o -path '*/.trae/*' -o -path '*/scripts/Certificates/*' \) | grep -q .; then
    die "公开树仍含调试目录或证书目录"
  fi
}

log "从主仓复制已跟踪文件与未忽略的工作区文件"
rm -rf "$TEMP_DIR" "$FILTERED_DIR"
mkdir -p "$TEMP_DIR" "$FILTERED_DIR"
python3 - "$ROOT_DIR" "$TEMP_DIR" <<'PY'
import os, shutil, subprocess, sys
root, dest = sys.argv[1], sys.argv[2]
listed = subprocess.check_output(["git", "-C", root, "ls-files", "-z"])
untracked = subprocess.check_output(["git", "-C", root, "ls-files", "-o", "--exclude-standard", "-z"])
paths = [p.decode() for p in (listed + untracked).split(b"\0") if p]
for rel in paths:
    src = os.path.join(root, rel)
    if not os.path.lexists(src):
        continue
    target = os.path.join(dest, rel)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.isdir(src) and not os.path.islink(src):
        # gitlink / submodule checkout: copy working tree later if present
        if os.path.isdir(src):
            shutil.copytree(src, target, symlinks=True, dirs_exist_ok=True,
                            ignore=shutil.ignore_patterns(".git"))
        continue
    shutil.copy2(src, target, follow_symlinks=False)
# vendor/socorin is a gitlink in the private repo; copy the local checkout for Apache attribution.
socorin_src = os.path.join(root, "vendor/socorin")
socorin_dst = os.path.join(dest, "vendor/socorin")
if os.path.isdir(socorin_src):
    if os.path.exists(socorin_dst):
        shutil.rmtree(socorin_dst)
    shutil.copytree(socorin_src, socorin_dst, symlinks=True,
                    ignore=shutil.ignore_patterns(".git"))
PY

log "剔除不公开内容"
rm -rf \
  "$TEMP_DIR/.trae" \
  "$TEMP_DIR/.workbuddy" \
  "$TEMP_DIR/.screenshots" \
  "$TEMP_DIR/Artifacts" \
  "$TEMP_DIR/docs" \
  "$TEMP_DIR/reports" \
  "$TEMP_DIR/scripts/Certificates" \
  "$TEMP_DIR/scripts/release" \
  "$TEMP_DIR/tools/durn-dictc/target" \
  "$TEMP_DIR/vendor/lexicons" \
  "$TEMP_DIR/vendor/socorin/.git" \
  "$TEMP_DIR/packaging/public" \
  "$TEMP_DIR/tests/.tmp"

# 构建仍依赖发布公共层与版本注入；官方签名、公证、飞书脚本留在主仓。
mkdir -p "$TEMP_DIR/scripts/release" "$TEMP_DIR/docs" "$TEMP_DIR/reports"
cp "$ROOT_DIR/scripts/release/common.sh" "$TEMP_DIR/scripts/release/common.sh"
cp "$ROOT_DIR/scripts/release/env.example" "$TEMP_DIR/scripts/release/env.example"
cp "$ROOT_DIR/reports/LEXICON_SOURCES.md" "$TEMP_DIR/reports/LEXICON_SOURCES.md"
for icon in "黑色图标.png" "白色图标.png" "启椟Durn.png" "启椟Durn icon.png"; do
  if [[ -f "$ROOT_DIR/docs/$icon" ]]; then
    cp "$ROOT_DIR/docs/$icon" "$TEMP_DIR/docs/$icon"
  fi
done

rm -f \
  "$TEMP_DIR/scripts/sync-to-public.sh" \
  "$TEMP_DIR/mobile/android/app/debug.keystore" \
  "$TEMP_DIR/苹果应用市场不能发行的原因.md"
find "$TEMP_DIR" \( -name '*.p12' -o -name '*.p8' -o -name '*.cer' -o -name '*.csr' -o -name '*.keystore' -o -name '.env' -o -name '.feishu.env' -o -name '.notarize.env' -o -name '.DS_Store' \) -delete

log "覆盖公开 README、贡献说明与使用文档"
[[ -f "$OVERLAY_DIR/README.md" ]] || die "缺少 $OVERLAY_DIR/README.md"
cp "$OVERLAY_DIR/README.md" "$TEMP_DIR/README.md"
cp "$OVERLAY_DIR/CONTRIBUTING.md" "$TEMP_DIR/CONTRIBUTING.md"
cp "$OVERLAY_DIR/.gitignore" "$TEMP_DIR/.gitignore"
cp -R "$OVERLAY_DIR/docs/." "$TEMP_DIR/docs/"
# 覆盖层在清理之后才复制：Finder 万一在 overlay 里留下 .DS_Store，这里必须再清一次，
# 否则 git add 会因忽略规则直接失败（公开仓同步整段中断）。
find "$TEMP_DIR" -name '.DS_Store' -delete

[[ -f "$TEMP_DIR/README.md" ]] || die "公开 README.md 不存在"
[[ -f "$TEMP_DIR/LICENSE" ]] || die "公开 LICENSE 不存在"
[[ -f "$TEMP_DIR/docs/黑色图标.png" && -f "$TEMP_DIR/docs/白色图标.png" ]] || die "缺少构建图标"
scan_secrets "$TEMP_DIR"

log "按主仓时间恢复文件创建时间与修改时间"
restore_times "$TEMP_DIR"

rsync -a "$TEMP_DIR"/ "$FILTERED_DIR"/
restore_times "$FILTERED_DIR"

VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/scripts/VERSION")"
AUTHOR_NAME="$(git -C "$ROOT_DIR" config user.name || true)"
AUTHOR_EMAIL="$(git -C "$ROOT_DIR" config user.email || true)"
[[ -n "$AUTHOR_NAME" && -n "$AUTHOR_EMAIL" ]] || die "主仓未配置 git user.name / user.email，无法写入公开提交"

if [[ "${DURN_PUBLIC_DRY_RUN:-0}" == "1" ]]; then
  log "dry-run：过滤树位于 $FILTERED_DIR"
  scan_secrets "$FILTERED_DIR"
  python3 - "$FILTERED_DIR" <<'PY'
import collections, datetime, os, sys
root = sys.argv[1]
groups = collections.Counter()
files = 0
for dirpath, dirnames, filenames in os.walk(root):
    for name in filenames:
        path = os.path.join(dirpath, name)
        st = os.stat(path)
        groups[int(getattr(st, "st_birthtime", st.st_mtime))] += 1
        files += 1
print(f"将生成 {len(groups)} 个按创建时间分组的公开提交，共 {files} 个文件")
for ts, count in sorted(groups.items())[:5]:
    print(f"  {datetime.datetime.fromtimestamp(ts).astimezone().isoformat()}  {count} files")
if groups:
    last = max(groups)
    print(f"  ... 最后一组 {datetime.datetime.fromtimestamp(last).astimezone().isoformat()}  {groups[last]} files")
PY
  exit 0
fi

log "准备公开仓 $PUBLIC_REPO"
if ! git ls-remote "$PUBLIC_REPO" >/dev/null 2>&1; then
  command -v gh >/dev/null 2>&1 || die "公开仓不存在，且本机没有 gh，无法创建 haxitag/durn"
  gh repo create haxitag/durn --public --description "启椟 Durn 开源中文输入法" --disable-wiki
fi
if [[ ! -d "$PUBLIC_CLONE/.git" ]]; then
  rm -rf "$PUBLIC_CLONE"
  git clone "$PUBLIC_REPO" "$PUBLIC_CLONE"
fi

if git -C "$PUBLIC_CLONE" rev-parse --verify "origin/$PUBLIC_BRANCH" >/dev/null 2>&1; then
  git -C "$PUBLIC_CLONE" fetch origin "$PUBLIC_BRANCH"
  git -C "$PUBLIC_CLONE" checkout -B "$PUBLIC_BRANCH" "origin/$PUBLIC_BRANCH"
elif git -C "$PUBLIC_CLONE" rev-parse --verify HEAD >/dev/null 2>&1; then
  git -C "$PUBLIC_CLONE" checkout -B "$PUBLIC_BRANCH"
else
  git -C "$PUBLIC_CLONE" checkout -B "$PUBLIC_BRANCH"
fi
git -C "$PUBLIC_CLONE" branch -D public-history >/dev/null 2>&1 || true

log "按主仓文件创建时间重建公开提交"
build_creation_history "$FILTERED_DIR" "$PUBLIC_CLONE" "$AUTHOR_NAME" "$AUTHOR_EMAIL"
restore_times "$PUBLIC_CLONE"
scan_secrets "$PUBLIC_CLONE"

# 公开仓当前只有维护者同步快照；按创建时间重写历史后需要带 lease 覆盖 main。
log "覆盖推送到 ${PUBLIC_REPO} ${PUBLIC_BRANCH}"
git -C "$PUBLIC_CLONE" push --force-with-lease -u origin "HEAD:$PUBLIC_BRANCH"
git -C "$PUBLIC_CLONE" branch -M "$PUBLIC_BRANCH"
restore_times "$PUBLIC_CLONE"
log "同步完成：公开提交按文件创建时间分组，版本 ${VERSION}"
