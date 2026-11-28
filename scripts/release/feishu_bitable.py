#!/usr/bin/env python3
"""飞书多维表格版本表的最小客户端（仅标准库，供 scripts/release/feishu.sh 调用）。

子命令：
  check          验证 app 凭据与表访问，打印字段/记录数量
  ensure-schema  幂等创建 版本号/下载地址/更新说明/status/versionhashcode，并清理默认列与空行
  delete-empty   删除所有字段为空的记录
  publish        按 scripts/VERSION 写入或更新一条版本记录
  list           打印已有版本记录

凭据只从环境变量读取，任何输出都不包含 app_secret / tenant_access_token。
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://open.feishu.cn/open-apis"
FIELD_VERSION = "版本号"
FIELD_URL = "下载地址"
FIELD_NOTES = "更新说明"
FIELD_STATUS = "status"
FIELD_HASH = "versionhashcode"
WANTED_FIELDS = [FIELD_VERSION, FIELD_URL, FIELD_NOTES, FIELD_STATUS, FIELD_HASH]
# 表刚创建时的默认列；只清理这些，不碰用户自建的其它列。
DEFAULT_FIELD_NAMES = {"文本", "标题", "Title", "Table"}


def die(message):
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def log(message):
    print(f"[feishu] {message}")


def env(name, default=""):
    return (os.environ.get(name) or default).strip()


def config():
    cfg = {
        "app_id": env("FEISHU_APP_ID"),
        "app_secret": env("FEISHU_APP_SECRET"),
        "bitable": env("FEISHU_BITABLE_TOKEN"),
        "table": env("FEISHU_VERSION_TABLE_ID"),
    }
    missing = [k for k, v in cfg.items() if not v]
    if missing:
        die(f"缺少飞书配置: {', '.join(missing)}（见 scripts/release/.feishu.env）")
    return cfg


def request(method, url, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json; charset=utf-8")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            body = resp.read().decode("utf-8")
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", "replace")
        try:
            parsed = json.loads(raw)
            msg = parsed.get("msg") or raw[:200]
            code = parsed.get("code")
        except Exception:
            msg, code = raw[:200], err.code
        raise RuntimeError(f"HTTP {err.code} code={code} msg={msg}")
    except urllib.error.URLError as err:
        raise RuntimeError(f"网络错误: {err.reason}")
    try:
        doc = json.loads(body)
    except json.JSONDecodeError:
        raise RuntimeError(f"响应不是 JSON: {body[:120]}")
    if doc.get("code") != 0:
        raise RuntimeError(f"飞书 API 失败 code={doc.get('code')} msg={doc.get('msg')}")
    return doc


def tenant_token(cfg):
    doc = request(
        "POST",
        f"{API}/auth/v3/tenant_access_token/internal",
        payload={"app_id": cfg["app_id"], "app_secret": cfg["app_secret"]},
    )
    token = doc.get("tenant_access_token")
    if not token:
        raise RuntimeError("飞书未返回 tenant_access_token")
    return token


def base_url(cfg):
    return f"{API}/bitable/v1/apps/{cfg['bitable']}/tables/{cfg['table']}"


def text_of(value):
    """飞书单元格可能是字符串/数字/富文本数组/超链接对象，统一取可读文本。"""
    if value is None:
        return ""
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, list):
        return "".join(text_of(item) for item in value).strip()
    if isinstance(value, dict):
        for key in ("link", "url", "href"):
            if text_of(value.get(key)):
                return text_of(value.get(key))
        for key in ("text", "name", "value", "en_name"):
            if text_of(value.get(key)):
                return text_of(value.get(key))
        return ""
    return str(value).strip()


def list_fields(cfg, token):
    doc = request("GET", f"{base_url(cfg)}/fields?page_size=100", token)
    return (doc.get("data") or {}).get("items", [])


def create_field(cfg, token, name):
    request("POST", f"{base_url(cfg)}/fields", token, {"field_name": name, "type": 1})


def rename_field(cfg, token, field_id, name):
    request("PUT", f"{base_url(cfg)}/fields/{field_id}", token, {"field_name": name, "type": 1})


def delete_field(cfg, token, field_id):
    request("DELETE", f"{base_url(cfg)}/fields/{field_id}", token)


def list_records(cfg, token):
    records = []
    page_token = None
    while True:
        query = {"page_size": "100"}
        if page_token:
            query["page_token"] = page_token
        url = f"{base_url(cfg)}/records?{urllib.parse.urlencode(query)}"
        doc = request("GET", url, token)
        data = doc.get("data") or {}
        records.extend(data.get("items") or [])
        page_token = data.get("page_token")
        if not data.get("has_more") or not page_token:
            break
    return records


def is_blank(fields):
    return all(not text_of(value) for value in (fields or {}).values())


def ensure_schema(cfg, token):
    fields = list_fields(cfg, token)
    primary = next(
        (item for item in fields if item.get("is_primary")),
        fields[0] if fields else None,
    )
    by_name = {item.get("field_name"): item for item in fields}

    # 主字段不能删除，只能改名。表刚建时主字段通常叫「文本」，直接改名为「版本号」。
    if primary and primary.get("field_name") in DEFAULT_FIELD_NAMES:
        conflict = by_name.get(FIELD_VERSION)
        if conflict and conflict.get("field_id") != primary.get("field_id"):
            # 上一次失败运行可能已经建过同名字段，先删掉非主字段的同名冲突。
            delete_field(cfg, token, conflict["field_id"])
            by_name.pop(FIELD_VERSION, None)
            log(f"已删除重复字段: {FIELD_VERSION}")
        rename_field(cfg, token, primary["field_id"], FIELD_VERSION)
        by_name[FIELD_VERSION] = primary
        log(f"已将主字段「{primary.get('field_name')}」改名为「{FIELD_VERSION}」")

    created = []
    for name in WANTED_FIELDS:
        if name not in by_name:
            create_field(cfg, token, name)
            created.append(name)
    if created:
        log(f"已创建字段: {', '.join(created)}")
    else:
        log("字段齐全，无需创建")

    for name, item in by_name.items():
        field_id = item.get("field_id")
        if name in WANTED_FIELDS or not field_id or item.get("is_primary"):
            continue
        if name in DEFAULT_FIELD_NAMES:
            delete_field(cfg, token, field_id)
            log(f"已删除默认列: {name}")

    removed = delete_empty(cfg, token)
    return removed


def delete_empty(cfg, token):
    empty_ids = [
        item.get("record_id")
        for item in list_records(cfg, token)
        if item.get("record_id") and is_blank(item.get("fields"))
    ]
    if not empty_ids:
        log("没有空记录")
        return 0
    request(
        "POST",
        f"{base_url(cfg)}/records/batch_delete",
        token,
        {"records": empty_ids},
    )
    log(f"已删除空记录 {len(empty_ids)} 条")
    return len(empty_ids)


def normalize_hash(raw):
    cleaned = "".join(ch for ch in raw.lower() if ch.isalnum())
    return cleaned[:8]


def publish(cfg, token, allow_empty_url=False, dry_run=False):
    version = env("DURN_VERSION")
    if not version:
        die("缺少 DURN_VERSION（应由 scripts/release/feishu.sh 注入）")
    download_url = env("DURN_FEISHU_DOWNLOAD_URL")
    notes = env("DURN_FEISHU_NOTES")
    status = env("DURN_FEISHU_STATUS") or env("DURN_CHANNEL") or "stable"
    version_hash = normalize_hash(env("DURN_VERSION_HASH") or env("DURN_GIT_COMMIT"))

    if not download_url and not allow_empty_url:
        die("下载地址为空：先配置 DURN_DOWNLOAD_BASE_URL 并产出 pkg，或显式传 --allow-empty-url")

    fields = {
        FIELD_VERSION: version,
        FIELD_URL: download_url,
        FIELD_NOTES: notes,
        FIELD_STATUS: status,
        FIELD_HASH: version_hash,
    }
    log(f"写入版本 {version} hash={version_hash or '<空>'} status={status} url={download_url or '<空>'}")
    if dry_run:
        log("dry-run：未写入，payload=" + json.dumps(fields, ensure_ascii=False))
        return

    records = list_records(cfg, token)
    same = [
        item
        for item in records
        if text_of((item.get("fields") or {}).get(FIELD_VERSION)) == version
    ]
    if same:
        record_id = same[0].get("record_id")
        # 本地没有真实下载地址时，不覆盖表格里手填的地址（例如网盘链接）。
        existing_url = text_of((same[0].get("fields") or {}).get(FIELD_URL))
        if env("DURN_FEISHU_URL_FALLBACK") == "1" and existing_url:
            fields[FIELD_URL] = existing_url
        request("PUT", f"{base_url(cfg)}/records/{record_id}", token, {"fields": fields})
        log(f"已更新记录 {record_id}")
        # 同版本的重复行清掉，保证客户端只读到一条。
        extra = [item.get("record_id") for item in same[1:] if item.get("record_id")]
        if extra:
            request("POST", f"{base_url(cfg)}/records/batch_delete", token, {"records": extra})
            log(f"已清理同版本重复记录 {len(extra)} 条")
    else:
        doc = request("POST", f"{base_url(cfg)}/records", token, {"fields": fields})
        record_id = ((doc.get("data") or {}).get("record") or {}).get("record_id", "")
        log(f"已新增记录 {record_id}")


def check(cfg):
    token = tenant_token(cfg)
    fields = list_fields(cfg, token)
    records = list_records(cfg, token)
    log(f"凭据与表访问正常：字段 {len(fields)} 个，记录 {len(records)} 条")
    names = [item.get("field_name") for item in fields]
    log("字段: " + (", ".join(names) if names else "<无>"))
    missing = [name for name in WANTED_FIELDS if name not in names]
    if missing:
        log("缺少字段: " + ", ".join(missing) + "（运行 ensure-schema）")


def print_records(cfg, token):
    records = list_records(cfg, token)
    if not records:
        log("版本表为空")
        return
    for item in records:
        fields = item.get("fields") or {}
        log(
            "{version}  hash={hash}  status={status}  url={url}  notes={notes}".format(
                version=text_of(fields.get(FIELD_VERSION)) or "<空>",
                hash=text_of(fields.get(FIELD_HASH)) or "-",
                status=text_of(fields.get(FIELD_STATUS)) or "-",
                url=text_of(fields.get(FIELD_URL)) or "<未配置>",
                notes=(text_of(fields.get(FIELD_NOTES)) or "")[:40].replace("\n", " "),
            )
        )


def main(argv):
    command = argv[1] if len(argv) > 1 else "check"
    flags = set(argv[2:])
    cfg = config()
    try:
        if command == "check":
            check(cfg)
        elif command == "ensure-schema":
            ensure_schema(cfg, tenant_token(cfg))
        elif command == "delete-empty":
            delete_empty(cfg, tenant_token(cfg))
        elif command == "publish":
            publish(
                cfg,
                tenant_token(cfg),
                allow_empty_url="--allow-empty-url" in flags,
                dry_run="--dry-run" in flags,
            )
        elif command == "list":
            print_records(cfg, tenant_token(cfg))
        else:
            die(f"未知子命令: {command}")
    except RuntimeError as err:
        die(str(err))


if __name__ == "__main__":
    main(sys.argv)
