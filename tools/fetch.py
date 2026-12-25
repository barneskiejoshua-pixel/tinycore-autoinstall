#!/usr/bin/env python3
"""Downloads for build.sh, each checked against the md5 the Tiny Core mirror publishes next to it.

usage: fetch.py file URL OUT_DIR          URL and URL.md5.txt; keeps a cached copy whose md5 still matches
       fetch.py tcz REPO_URL NAME.tcz OUT_DIR [KERNEL_VERSION]
                                          an extension and every dependency it needs (NAME.tcz.dep, recursive),
                                          each with its .md5.txt; prints the load order, dependencies first.
                                          KERNEL_VERSION (e.g. 6.18.2-tinycore64) stands in for KERNEL in
                                          dependency names, as tce-load does with `uname -r` at load time

Every request has a 30 s timeout and up to 5 attempts with exponential backoff and jitter (GETs only, so a
retry cannot repeat a write). Exit 2 on an md5 mismatch, 3 on a dependency that names KERNEL when no
KERNEL_VERSION was given.
"""
import hashlib
import random
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

UA = {"User-Agent": "tinycore-autoinstall-build"}


def get(url: str, missing_ok: bool = False) -> bytes | None:
    for attempt in range(5):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=30) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404 and missing_ok:
                return None
            if e.code < 500 or attempt == 4:
                raise SystemExit(f"{url}: HTTP {e.code}")
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            if attempt == 4:
                raise SystemExit(f"{url}: {e}")
        time.sleep(2 ** attempt + random.uniform(0, 1))
    return None


def md5(data: bytes) -> str:
    return hashlib.md5(data).hexdigest()


def fetch_checked(url: str, out: Path) -> Path:
    """Download url into out/ with its .md5.txt; reuse a cached copy if it still matches."""
    name = url.rsplit("/", 1)[1]
    out.mkdir(parents=True, exist_ok=True)
    want = get(url + ".md5.txt")
    (out / f"{name}.md5.txt").write_bytes(want)
    want_md5 = want.decode().split()[0].lower()
    dest = out / name
    if dest.exists() and md5(dest.read_bytes()) == want_md5:
        print(f"cached   {name:32} md5 {want_md5}", flush=True)
        return dest
    body = get(url)
    got = md5(body)
    if got != want_md5:
        print(f"MISMATCH {name}: got md5 {got}, {name}.md5.txt says {want_md5}", flush=True)
        sys.exit(2)
    dest.write_bytes(body)
    print(f"ok       {name:32} {len(body):>9} bytes  md5 {got}", flush=True)
    return dest


def fetch_tcz(repo: str, root: str, out: Path, kver: str = "") -> None:
    repo = repo.rstrip("/")
    deps: dict[str, list[str]] = {}
    queue = [root]
    while queue:
        name = queue.pop(0)
        if name in deps:
            continue
        if "KERNEL" in name:
            print(f"STOP: dependency {name!r} contains KERNEL; needed by {[k for k, v in deps.items() if name in v]}")
            sys.exit(3)
        raw = get(f"{repo}/{name}.dep", missing_ok=True)
        names = [l.strip() for l in raw.decode().splitlines() if l.strip()] if raw else []
        names = [n.replace("KERNEL", kver) if kver else n for n in names]   # the .dep file itself keeps KERNEL
        deps[name] = [d if d.endswith(".tcz") else d + ".tcz" for d in names]
        if raw is not None:
            out.mkdir(parents=True, exist_ok=True)
            (out / f"{name}.dep").write_bytes(raw)
        queue.extend(deps[name])
        fetch_checked(f"{repo}/{name}", out)

    order: list[str] = []

    def visit(name: str, path: tuple = ()) -> None:
        if name in order or name in path:
            return
        for d in deps[name]:
            visit(d, path + (name,))
        order.append(name)

    visit(root)
    print(f"{root}: {len(deps)} extensions, load order: {' '.join(order)}", flush=True)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "file":
        fetch_checked(sys.argv[2], Path(sys.argv[3]))
    elif len(sys.argv) in (5, 6) and sys.argv[1] == "tcz":
        fetch_tcz(sys.argv[2], sys.argv[3], Path(sys.argv[4]), sys.argv[5] if len(sys.argv) == 6 else "")
    else:
        print(__doc__)
        sys.exit(64)
