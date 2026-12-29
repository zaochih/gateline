#!/usr/bin/env python3
"""把我们的 fork（见 Data/upstream.json）主分支自上次同步以来的改动三方合并进 Data/。

上游 HaoTian22/tripreader-data 的更新先合进 fork，再由这里取。自己的修改会保留；两边改了同一处时在文件里留下冲突标记。需要 gh 与 git。
用法：python3 tools/sync_upstream.py [--dry-run]
"""
import argparse
import json
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "Data"
MANIFEST = DATA / "upstream.json"


def gh(*args: str) -> bytes:
    return subprocess.run(["gh", "api", *args], check=True, stdout=subprocess.PIPE).stdout


def snapshot(repository: str, commit: str) -> dict[str, bytes]:
    """只在内存里读归档内容，不解压到磁盘。"""
    files = {}
    with tempfile.TemporaryFile() as archive:
        archive.write(gh(f"repos/{repository}/tarball/{commit}"))
        archive.seek(0)
        with tarfile.open(fileobj=archive, mode="r:gz") as tar:
            for member in tar:
                name = member.name.partition("/")[2]
                if member.isfile() and name.endswith((".csv", ".md")) and ".." not in Path(name).parts:
                    files[name] = tar.extractfile(member).read()
    return files


def merge(mine: bytes, base: bytes, theirs: bytes) -> tuple[bytes, bool]:
    with tempfile.TemporaryDirectory() as folder:
        paths = []
        for label, content in (("mine", mine), ("base", base), ("theirs", theirs)):
            path = Path(folder) / label
            path.write_bytes(content)
            paths.append(str(path))
        result = subprocess.run(
            ["git", "merge-file", "-p", "-L", "自己", "-L", "旧 fork", "-L", "新 fork", *paths], stdout=subprocess.PIPE)
        if result.returncode < 0 or result.returncode > 127:
            raise RuntimeError("git merge-file 失败")
        return result.stdout, result.returncode > 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="只列出改动")
    args = parser.parse_args()

    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    repository, old = manifest["repository"], manifest["commit"]
    new = json.loads(gh(f"repos/{repository}/commits/HEAD"))["sha"]
    if new == old:
        print(f"{repository} 没有更新")
        return 0

    before, after = snapshot(repository, old), snapshot(repository, new)
    conflicts = 0
    for name in sorted(before.keys() | after.keys()):
        base, theirs = before.get(name), after.get(name)
        if base == theirs:
            continue
        renamed = manifest["renamed"].get(name)
        path = DATA / renamed if renamed else DATA / "stations" / name
        mine = path.read_bytes() if path.exists() else None
        if theirs is None:
            print(f"fork 已删，未动  {name}")
            continue
        if mine is None:
            if base is not None:
                print(f"自己已删，未动  {name}")
                continue
            merged, conflicted = theirs, False
        else:
            merged, conflicted = merge(mine, base or b"", theirs)
        conflicts += conflicted
        print(f"{'冲突' if conflicted else '合并'}  {name}")
        if not args.dry_run:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(merged)

    print(f"{old[:7]} → {new[:7]}，{conflicts} 处文件冲突")
    if not args.dry_run:
        manifest["commit"] = new
        MANIFEST.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 1 if conflicts else 0


if __name__ == "__main__":
    sys.exit(main())
