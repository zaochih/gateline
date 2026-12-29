#!/usr/bin/env python3
"""编译数据并发布到 R2，App 从 https://data.gateline.zaochih.com 更新。

用法：python3 tools/publish_data.py [--dry-run]

先传数据文件，从公开地址取回核对无误，最后才换清单，所以中途失败不影响 App。
需要登录过 wrangler。
"""
import argparse
import gzip
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

from build_db import FORMAT, ROOT, TARGET, read_meta

BUCKET = "gateline-data"
ACCOUNT = "a71a4d5d80e33a5b7369376772245dae"
BASE = "https://data.gateline.zaochih.com/"
# 格式不兼容时换目录，旧版 App 继续读旧的
FOLDER = f"v{FORMAT}/"


def fetch(key: str) -> bytes | None:
    request = urllib.request.Request(BASE + key, headers={"User-Agent": "gateline-publish", "Accept-Encoding": "gzip", "Cache-Control": "no-cache"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            body = response.read()
            return gzip.decompress(body) if response.headers.get("Content-Encoding") == "gzip" else body
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def put(key: str, body: bytes, content_type: str, cache: str, encoding: str | None = None) -> None:
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder, "body")
        path.write_bytes(body)
        command = ["wrangler", "r2", "object", "put", f"{BUCKET}/{key}", "--remote", "--file", str(path),
                   "--content-type", content_type, "--cache-control", cache]
        if encoding:
            command += ["--content-encoding", encoding]
        subprocess.run(command, check=True, cwd=folder, env={**os.environ, "CLOUDFLARE_ACCOUNT_ID": ACCOUNT}, stdout=subprocess.DEVNULL)
    print("已上传", key)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true", help="只编译并显示要发布什么")
    args = parser.parse_args()

    if subprocess.run([sys.executable, str(ROOT / "tools/build_db.py")]).returncode:
        return 1
    data = TARGET.read_bytes()
    version = int(read_meta(TARGET)["version"])
    manifest = {"format": FORMAT, "version": version, "file": f"stations-{version}.sqlite",
                "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
    print(json.dumps(manifest, indent=2))
    if args.dry_run:
        return 0

    online = json.loads(fetch(FOLDER + "manifest.json") or b"null")
    if online and online["version"] >= version:
        print(f"线上已是 {online['version']}，不用发布")
        return 0

    put("NOTICE.txt", (ROOT / "Data/NOTICE.txt").read_bytes(), "text/plain; charset=utf-8", "public, max-age=3600")
    put("Licenses.txt", (ROOT / "App/Licenses.txt").read_bytes(), "text/plain; charset=utf-8", "public, max-age=3600")
    key = FOLDER + manifest["file"]
    put(key, gzip.compress(data, 9, mtime=0), "application/vnd.sqlite3", "public, max-age=31536000, immutable", "gzip")
    if fetch(key) != data:
        print("取回的数据与本地不同，没有换清单", file=sys.stderr)
        return 1
    put(FOLDER + "manifest.json", json.dumps(manifest).encode(), "application/json", "no-cache")
    if json.loads(fetch(FOLDER + "manifest.json") or b"null") != manifest:
        print("清单还没生效，稍后再查", file=sys.stderr)
        return 1
    print("已发布", version)
    return 0


if __name__ == "__main__":
    sys.exit(main())
