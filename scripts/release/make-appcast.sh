#!/bin/bash
# 生成 dist/appcast.json（客户端「检查更新」读取的唯一数据源）与统一校验和文件。
# 数据流：scripts/VERSION → build/notarize 产物 → sha256 → appcast.json → 上传 DURN_UPDATE_FEED_URL。
# 客户端只发一个 HTTPS GET，不上传任何本机数据；安装包仍需用户手动安装。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
durn_init

# zip 名带产物实际架构标签（universal / arm64 / x86_64），不再用构建机的 uname -m。
ZIP="$(durn_release_zip)" || durn_die "缺少 zip 产物（先运行 scripts/package.sh）"
[[ -f "$ZIP.sha256" ]] || durn_die "缺少校验和: $ZIP.sha256"

PKG=""
for candidate in \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-notarized.pkg" \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-signed.pkg" \
  "$DURN_DIST_DIR/Durn-$DURN_VERSION-unsigned.pkg"; do
  if [[ -f "$candidate" ]]; then PKG="$candidate"; break; fi
done
[[ -n "$PKG" ]] || durn_die "缺少 pkg 产物（先运行 scripts/build-pkg.sh）"

export DURN_APPCAST_PKG="$PKG" DURN_APPCAST_ZIP="$ZIP" DURN_APPCAST_OUT="$DURN_DIST_DIR/appcast.json"
python3 - <<'PY'
import hashlib, json, os, datetime

version = os.environ["DURN_VERSION"]
build = os.environ["DURN_BUILD_NUMBER"]
channel = os.environ["DURN_CHANNEL"]
base = os.environ.get("DURN_DOWNLOAD_BASE_URL", "").rstrip("/")
# 精确地址优先（例如网盘分享页）：原样使用，不拼包名。
exact = os.environ.get("DURN_DOWNLOAD_URL", "").strip()
notes = os.environ.get("DURN_RELEASE_NOTES_URL", "")
pkg = os.environ["DURN_APPCAST_PKG"]
zip_path = os.environ["DURN_APPCAST_ZIP"]
out = os.environ["DURN_APPCAST_OUT"]

def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest(), os.path.getsize(path)

def url_for(path):
    if exact:
        return exact
    return (base + "/" + os.path.basename(path)) if base else ""

downloads = []
for path, kind in ((pkg, "pkg"), (zip_path, "zip")):
    sha, size = digest(path)
    downloads.append({"kind": kind, "url": url_for(path), "sha256": sha, "size": size})

now = datetime.datetime.now().astimezone().replace(microsecond=0).isoformat()
feed = {
    "schemaVersion": 1,
    "channel": channel,
    "generatedAt": now,
    "releases": [{
        "version": version,
        "buildNumber": build,
        "channel": channel,
        "minimumSystemVersion": "12.0",
        "publishedAt": now,
        "releaseNotesURL": notes,
        "downloads": downloads,
    }],
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(feed, f, ensure_ascii=False, indent=2)
    f.write("\n")

sums = os.path.join(os.path.dirname(out), f"SHA256SUMS-{version}.txt")
with open(sums, "w", encoding="utf-8") as f:
    for d in downloads:
        f.write(f'{d["sha256"]}  {os.path.basename(pkg if d["kind"] == "pkg" else zip_path)}\n')
print(f"[appcast] {version} build={build} channel={channel} -> {out}")
for d in downloads:
    print(f'  {d["kind"]:<4} sha256={d["sha256"][:16]}… size={d["size"]} url={d["url"] or "<未配置 DURN_DOWNLOAD_BASE_URL>"}')

# 回读自校验：保证客户端解析到的版本与真源一致、每个产物都有正确哈希。
with open(out, encoding="utf-8") as f:
    check = json.load(f)
assert check["schemaVersion"] == 1
assert len(check["releases"]) == 1
release = check["releases"][0]
assert release["version"] == version and release["buildNumber"] == build
assert release["channel"] == channel
assert {d["kind"] for d in release["downloads"]} == {"pkg", "zip"}
for d in release["downloads"]:
    path = pkg if d["kind"] == "pkg" else zip_path
    sha, size = digest(path)
    assert d["sha256"] == sha and d["size"] == size
print("[appcast] 回读校验 OK：版本、渠道、pkg/zip 哈希与体积一致")
if exact:
    print("  !! 下载地址是精确页面（可能是网盘分享页）：点击后跳转网页手动下载，客户端不会静默更新")
if not exact and not base:
    print("  !! 下载 URL 为空：请在 scripts/release/.env 填 DURN_DOWNLOAD_URL 或 DURN_DOWNLOAD_BASE_URL 后重跑")
if not os.environ.get("DURN_UPDATE_FEED_URL"):
    print("  !! 更新源未配置：请在 .env 填 DURN_UPDATE_FEED_URL，并把 appcast.json 上传到该地址")
PY

durn_log "appcast 已生成: $DURN_DIST_DIR/appcast.json"
