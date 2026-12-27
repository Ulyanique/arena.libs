#!/usr/bin/env python3
"""Fetch .crate archives from the arena.crates GitHub repository.

The arena.ai VM can reach api.github.com and codeload.github.com but **not**
raw.githubusercontent.com (measured), and it cannot reach crates.io at all. This
helper knows every route and picks what works:

    api      api.github.com contents/git-blobs API (always allowed on the VM)
    raw      raw.githubusercontent.com (fastest, works on a normal machine)
    codeload full repository tarball (one request, ~280 MB, good for bulk)
    local    a directory of .crate files already on disk

    # download exactly the crates a Cargo.lock needs
    python3 tools/arena_crates.py --lock /path/Cargo.lock --out vendor/crates

    # download specific versions
    python3 tools/arena_crates.py --crate crc32fast@1.5.0 --crate cfg-if@1.0.4

    # everything (bulk, uses codeload)
    python3 tools/arena_crates.py --all --out vendor/crates

Crates are verified against the Cargo.lock checksum when one is available.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import re
import sys
import tarfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO = "Ulyanique/arena.crates"
BRANCH = "main"
UA = "arena-libs-arena-crates/1.0"
API = "https://api.github.com"


class C:
    on = sys.stdout.isatty()
    _c = staticmethod(lambda code, text: f"\033[{code}m{text}\033[0m" if C.on else text)
    info = staticmethod(lambda t: print(C._c("34", f"==> {t}")))
    ok = staticmethod(lambda t: print(C._c("32", f" ok  {t}")))
    warn = staticmethod(lambda t: print(C._c("33", f"warn {t}")))
    err = staticmethod(lambda t: print(C._c("31", f"fail {t}"), file=sys.stderr))


def http(url: str, *, headers: dict | None = None, timeout: int = 120) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


# ---------------------------------------------------------------------------
# routes
# ---------------------------------------------------------------------------
def fetch_api(name: str, version: str, token: str | None = None) -> bytes:
    """api.github.com - the only route guaranteed to work on the arena.ai VM."""
    headers = {"Accept": "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    path = f"crates/{name}/{version}.crate"
    meta = json.loads(http(f"{API}/repos/{REPO}/contents/{urllib.parse.quote(path)}",
                           headers=headers))
    if meta.get("content"):
        return base64.b64decode(meta["content"])
    # files above ~1 MB are not inlined; go through the git blob API
    blob = json.loads(http(f"{API}/repos/{REPO}/git/blobs/{meta['sha']}", headers=headers))
    return base64.b64decode(blob["content"])


def fetch_raw(name: str, version: str, token: str | None = None) -> bytes:
    url = f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/crates/{name}/{version}.crate"
    return http(url)


def fetch_local(name: str, version: str, source_dir: Path) -> bytes:
    path = source_dir / f"{name}-{version}.crate"
    if not path.exists():
        raise FileNotFoundError(path)
    return path.read_bytes()


def fetch_all_codeload(out_dir: Path) -> int:
    C.info(f"downloading the whole {REPO} tarball (codeload.github.com)")
    data = http(f"https://codeload.github.com/{REPO}/tar.gz/refs/heads/{BRANCH}", timeout=900)
    count = 0
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for member in tar.getmembers():
            if not member.isfile() or not member.name.endswith(".crate"):
                continue
            parts = member.name.split("/")
            if len(parts) < 4 or parts[1] != "crates":
                continue
            name, filename = parts[2], parts[3]
            out_dir.mkdir(parents=True, exist_ok=True)
            handle = tar.extractfile(member)
            if handle is None:
                continue
            payload = handle.read()
            (out_dir / filename).write_bytes(payload)
            count += 1
    return count


# ---------------------------------------------------------------------------
# Cargo.lock
# ---------------------------------------------------------------------------
def parse_lock(path: Path) -> list[dict]:
    text = path.read_text(encoding="utf-8", errors="replace")
    packages = []
    for block in re.split(r"^\[\[package\]\]$", text, flags=re.MULTILINE)[1:]:
        entry = {}
        for line in block.splitlines():
            key, sep, value = line.strip().partition("=")
            if sep and key:
                entry[key.strip()] = value.strip().strip('"')
        if "name" in entry and "version" in entry:
            packages.append(entry)
    return packages


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--lock", help="Cargo.lock: fetch exactly what it needs")
    parser.add_argument("--crate", action="append", default=[],
                        help="name@version (repeatable)")
    parser.add_argument("--all", action="store_true", help="whole repository (codeload)")
    parser.add_argument("--out", default="vendor/crates")
    parser.add_argument("--route", choices=["auto", "api", "raw", "local"], default="auto")
    parser.add_argument("--local-dir", default="", help="with --route local")
    parser.add_argument("--token", default="", help="GitHub token for higher rate limits")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    out_dir = Path(args.out)
    if args.all:
        if args.dry_run:
            C.info("would download the whole repository via codeload")
            return 0
        count = fetch_all_codeload(out_dir)
        C.ok(f"{count} .crate files -> {out_dir}")
        return 0

    wanted: list[tuple[str, str, str]] = []          # (name, version, expected sha)
    if args.lock:
        for pkg in parse_lock(Path(args.lock)):
            if not pkg.get("source", "").startswith("registry+"):
                continue
            wanted.append((pkg["name"], pkg["version"], pkg.get("checksum", "")))
        C.info(f"{args.lock}: {len(wanted)} crates.io package(s)")
    for spec in args.crate:
        if "@" not in spec:
            C.err(f"expected name@version, got {spec}")
            return 2
        name, version = spec.split("@", 1)
        wanted.append((name, version, ""))

    if not wanted:
        C.err("nothing to do: pass --lock, --crate name@version, or --all")
        return 2

    if args.dry_run:
        for name, version, _ in wanted:
            print(f"  {name} {version}")
        return 0

    out_dir.mkdir(parents=True, exist_ok=True)
    routes = {
        "api": lambda n, v: fetch_api(n, v, args.token or None),
        "raw": lambda n, v: fetch_raw(n, v, args.token or None),
        "local": lambda n, v: fetch_local(n, v, Path(args.local_dir or out_dir)),
    }
    order = ["api", "raw"] if args.route == "auto" else [args.route]

    ok_count = failed = skipped = 0
    for name, version, expected in wanted:
        dest = out_dir / f"{name}-{version}.crate"
        if dest.exists():
            got = sha256(dest.read_bytes())
            if not expected or got == expected:
                C.ok(f"{dest.name} (already present)")
                skipped += 1
                continue
            C.warn(f"{dest.name} has a wrong checksum, re-downloading")

        last_error = None
        payload = None
        for route in order:
            try:
                payload = routes[route](name, version)
                C.info(f"{name} {version} via {route} ({len(payload) / 1024:.0f} KiB)")
                break
            except (urllib.error.URLError, urllib.error.HTTPError, RuntimeError,
                    FileNotFoundError, json.JSONDecodeError, KeyError) as exc:
                last_error = exc
        if payload is None:
            C.err(f"{name} {version}: {last_error}")
            failed += 1
            continue

        digest = sha256(payload)
        if expected and digest != expected:
            C.err(f"{name} {version}: checksum mismatch "
                  f"(Cargo.lock {expected[:12]}..., archive {digest[:12]}...)")
            failed += 1
            continue
        dest.write_bytes(payload)
        ok_count += 1

    print()
    print(f"  downloaded/updated : {ok_count}")
    print(f"  already present    : {skipped}")
    print(f"  failed             : {failed}")
    print(f"  directory          : {out_dir}")
    if failed:
        C.warn("some crates are not in arena.crates; fetch them on a machine with "
               "crates.io access (tools/fetch/fetch_deps.py crates --lock ...)")
        return 1
    C.ok("done")
    return 0


if __name__ == "__main__":
    sys.exit(main())
