#!/usr/bin/env python3
"""Merge provenance for every vendored file into manifest/sources.json.

`fetch_deps.py` records a URL and hash for everything *it* downloads. Files that
arrived some other way (a hand-carried `.deb`, an older commit) would otherwise
have no recorded origin, and `fetch_deps.py verify` could not check them.

This script fills the gaps using facts already in the files themselves:

  .deb        -> Debian pool URL rebuilt from the package's `Filename:` field
  *.crate     -> crates.io download URL (https://static.crates.io/crates/<n>/<n>-<v>.crate)
  toolchains  -> left alone; they need an explicit origin (see TOOLCHAIN_URLS)

Existing entries are never overwritten: whatever the fetcher recorded wins.

    python3 tools/vendor_sources.py            # update manifest/sources.json
    python3 tools/vendor_sources.py --check    # exit 1 if something has no entry
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
VENDOR = REPO_ROOT / "vendor"
DEB_DIR = VENDOR / "deb" / "bookworm" / "amd64"
TOOLCHAIN_DIR = VENDOR / "toolchains"
CRATE_DIR = VENDOR / "crates"
STACK_DIR = VENDOR / "stacks"
SOURCES_JSON = REPO_ROOT / "manifest" / "sources.json"

DEBIAN_POOL = "https://deb.debian.org/debian"

# Archives whose origin cannot be guessed from the file itself.
TOOLCHAIN_URLS = {
    "cmake-": "https://github.com/Kitware/CMake/releases/download/v{version}/cmake-{version}-linux-x86_64.tar.gz",
    "pdfium-": "https://storage.googleapis.com/chrome-for-testing-public/{version}/linux64/pdfium-linux64.zip",
    "xvfb-static-glx-llvmpipe-linux-x86_64.tar.gz": "https://github.com/shkolnik/xvfb-static/releases/download/v21.1.24-r3/xvfb-static-glx-llvmpipe-linux-x86_64.tar.gz",
    "xvfb-static-no-glx-linux-x86_64.tar.gz": "https://github.com/shkolnik/xvfb-static/releases/download/v21.1.24-r3/xvfb-static-no-glx-linux-x86_64.tar.gz",
    "arena_rust_toolchain": "https://pypi.org/project/arena-rust-toolchain/{version}/",
    "ghidra_": "https://github.com/NationalSecurityAgency/ghidra/releases/tag/Ghidra_12.2_build",
    "jdk-21": "https://github.com/adoptium/temurin21-binaries/releases",
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def deb_field(path: Path, field: str) -> str:
    try:
        out = subprocess.run(["dpkg-deb", "-f", str(path), field],
                             capture_output=True, text=True, check=False)
        return out.stdout.strip()
    except FileNotFoundError:
        return ""


def deb_entry(path: Path) -> dict:
    filename = deb_field(path, "Filename")
    url = f"{DEBIAN_POOL}/{filename}" if filename else ""
    return {
        "url": url,
        "sha256": sha256_file(path),
        "size": path.stat().st_size,
        "kind": "deb",
        "package": deb_field(path, "Package"),
        "version": deb_field(path, "Version"),
        "recorded_by": "tools/vendor_sources.py",
    }


CRATE_RE = re.compile(r"^(?P<name>.+)-(?P<version>\d[^-]*(-\d+)?)\.crate$")


def crate_entry(path: Path) -> dict:
    match = CRATE_RE.match(path.name)
    name = match.group("name") if match else path.stem
    version = match.group("version") if match else "unknown"
    return {
        "url": f"https://static.crates.io/crates/{name}/{name}-{version}.crate",
        "sha256": sha256_file(path),
        "size": path.stat().st_size,
        "kind": "crate",
        "name": name,
        "version": version,
        "recorded_by": "tools/vendor_sources.py",
    }


def toolchain_entry(path: Path) -> dict | None:
    for prefix, template in TOOLCHAIN_URLS.items():
        if not path.name.startswith(prefix):
            continue
        if "{version}" in template:
            # <name>-<version>-<platform>.<ext>  ->  version is the middle field
            stem = path.name
            for ext in (".tar.gz", ".tar.xz", ".tgz", ".zip"):
                if stem.endswith(ext):
                    stem = stem[: -len(ext)]
                    break
            parts = stem.split("-")
            version = next((p for p in parts[1:] if p[:1].isdigit()), "unknown")
            url = template.format(version=version)
        else:
            url = template
        return {
            "url": url,
            "sha256": sha256_file(path),
            "size": path.stat().st_size,
            "kind": "toolchain",
            "recorded_by": "tools/vendor_sources.py",
        }
    return None


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true",
                        help="report files without provenance, change nothing")
    parser.add_argument("--strict-urls", action="store_true",
                        help="exit 1 if any provenance entry has an empty url")
    parser.add_argument("--prune", action="store_true",
                        help="drop entries whose files are no longer in vendor/")
    args = parser.parse_args(argv)

    data: dict[str, dict] = {}
    if SOURCES_JSON.exists():
        try:
            data = json.loads(SOURCES_JSON.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            data = {}

    scan_dirs = [
        (DEB_DIR, deb_entry),
        (CRATE_DIR, crate_entry),
        (TOOLCHAIN_DIR, toolchain_entry),
        (TOOLCHAIN_DIR / "rust-pypi", toolchain_entry),
    ]
    if STACK_DIR.is_dir():
        for sub in sorted(STACK_DIR.iterdir()):
            if sub.is_dir():
                scan_dirs.append((sub, toolchain_entry))

    present: set[str] = set()
    added, missing = [], []
    for directory, builder in scan_dirs:
        if not directory.is_dir():
            continue
        for path in sorted(directory.iterdir()):
            if not path.is_file() or path.name.endswith((".sha256", ".txt", ".md")):
                continue
            present.add(path.name)
            if path.name in data:
                continue
            entry = builder(path)
            if entry is None:
                missing.append(str(path.relative_to(REPO_ROOT)))
                continue
            data[path.name] = entry
            added.append(path.name)

    pruned = 0
    if args.prune:
        stale = [name for name in data if name not in present]
        for name in stale:
            del data[name]
        pruned = len(stale)

    if missing:
        print("no known origin (add one to TOOLCHAIN_URLS):", file=sys.stderr)
        for name in missing:
            print(f"  - {name}", file=sys.stderr)

    empty_urls = [k for k, v in data.items() if not v.get("url")]

    if args.check:
        if added or missing:
            print(f"{len(added)} file(s) without provenance, {len(missing)} unknown",
                  file=sys.stderr)
            return 1
        if empty_urls and args.strict_urls:
            print(f"{len(empty_urls)} entr{'y has' if len(empty_urls) == 1 else 'ies have'} empty url "
                  f"(refresh on Windows: py -3 tools\\\\fetch\\\\fetch_deps.py debs "
                  f"--profile default --profile cpp-gui --profile tauri --mirror snapshot)",
                  file=sys.stderr)
            return 1
        suffix = f" ({len(empty_urls)} without upstream url)" if empty_urls else ""
        print(f"{len(data)} entries, all files accounted for{suffix}")
        return 0

    SOURCES_JSON.parent.mkdir(parents=True, exist_ok=True)
    SOURCES_JSON.write_text(json.dumps(dict(sorted(data.items())), indent=2) + "\n",
                            encoding="utf-8")
    extra = f", {pruned} pruned" if pruned else ""
    print(f"{len(added)} entr{'y' if len(added) == 1 else 'ies'} added{extra}, "
          f"{len(data)} total -> {SOURCES_JSON.relative_to(REPO_ROOT)}")
    if empty_urls and args.strict_urls:
        return 1
    return 0 if not missing else 1


if __name__ == "__main__":
    sys.exit(main())
