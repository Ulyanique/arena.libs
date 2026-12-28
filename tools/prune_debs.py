#!/usr/bin/env python3
"""Drop superseded .deb files from the vendor set.

Fetching from a moving Debian snapshot and keeping a hand-picked vendor set in
the same directory produces pairs like

    xvfb_21.1.7-3+deb12u12_amd64.deb     (snapshot 2026-06-10)
    xvfb_21.1.7-3+deb12u13_amd64.deb     (already in the repository)

dpkg cannot install both, `vendor-audit.py` reports the pair as a superseded
duplicate and `install-debs.sh` installs only the newest - so the older file is
dead weight in the bundle. This tool removes it.

    python3 tools/prune_debs.py                 # dry run: show what would go
    python3 tools/prune_debs.py --apply         # delete the old versions
    python3 tools/prune_debs.py --dir /tmp/x    # look somewhere else
    python3 tools/prune_debs.py --keep-older    # keep both, just report

The newest version of every package wins; version comparison is dpkg's, taken
from the fetcher so both sides agree.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "tools" / "fetch"))

try:                                            # reuse the tested dpkg ordering
    from fetch_deps import version_compare      # type: ignore
except Exception as exc:                        # pragma: no cover - import guard
    sys.stderr.write(f"cannot import the version comparator: {exc}\n")
    sys.stderr.write("run this from the repository, with tools/fetch/ in place\n")
    raise SystemExit(2)

DEFAULT_DIR = REPO_ROOT / "vendor" / "deb" / "bookworm" / "amd64"
NAME_RE = re.compile(r"^(?P<name>[^_]+)_(?P<version>[^_]+)_(?P<arch>[^_]+)\.deb$")


def human(size: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB"):
        if size < 1024 or unit == "GiB":
            return f"{size:.1f} {unit}" if unit != "B" else f"{int(size)} B"
        size /= 1024
    return f"{size:.1f} GiB"


def scan(directory: Path) -> tuple[dict[tuple[str, str], list[tuple[str, Path]]], list[Path]]:
    groups: dict[tuple[str, str], list[tuple[str, Path]]] = {}
    unparsed: list[Path] = []
    for path in sorted(directory.glob("*.deb")):
        match = NAME_RE.match(path.name)
        if not match:
            unparsed.append(path)
            continue
        key = (match.group("name"), match.group("arch"))
        groups.setdefault(key, []).append((match.group("version"), path))
    return groups, unparsed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", default=str(DEFAULT_DIR),
                        help=f"directory to scan (default: {DEFAULT_DIR})")
    parser.add_argument("--apply", action="store_true",
                        help="actually delete the superseded files")
    parser.add_argument("--keep-older", action="store_true",
                        help="report superseded versions but delete nothing")
    args = parser.parse_args(argv)

    directory = Path(args.dir)
    if not directory.is_dir():
        sys.stderr.write(f"no such directory: {directory}\n")
        return 2

    groups, unparsed = scan(directory)
    doomed: list[tuple[Path, str, Path]] = []       # (old, old_version, kept)
    for (name, arch), entries in sorted(groups.items()):
        # newest first; equal versions are impossible (the name would repeat)
        ordered = sorted(entries, key=lambda item: _Key(item[0]), reverse=True)
        keep_version, keep_path = ordered[0]
        for version, path in ordered[1:]:
            doomed.append((path, version, keep_path))

    print()
    print(f"vendored packages : {len(groups)} package(s) in {directory}"
          f" ({sum(len(v) for v in groups.values())} files)")
    for path in unparsed:
        print(f"  ? cannot parse the name, left alone: {path.name}")

    if not doomed:
        print("  ok  every package appears in exactly one version - nothing to prune")
        print()
        return 0

    freed = sum(path.stat().st_size for path, _, _ in doomed)
    print()
    print(f"superseded versions: {len(doomed)} file(s), {human(freed)}")
    for path, version, keep_path in doomed:
        keep_version = NAME_RE.match(keep_path.name).group("version")
        mark = "removed" if args.apply and not args.keep_older else "would remove"
        print(f"  {mark:<12} {path.name}")
        print(f"  {'':<12} keeping {keep_path.name} ({keep_version} > {version})")

    if args.keep_older:
        print()
        print("  --keep-older: nothing was deleted")
        print()
        return 0

    if not args.apply:
        print()
        print(f"  dry run - re-run with --apply to delete these {len(doomed)} file(s)")
        print()
        return 0

    for path, _, _ in doomed:
        path.unlink()
    print()
    print(f"  ok  removed {len(doomed)} file(s), {human(freed)} freed")
    print("  next: scripts/gen-manifest.sh   (refresh SHA256SUMS/packages.tsv)")
    print("        git add -A vendor/ manifest/")
    print()
    return 0


class _Key:
    """Sort key that delegates to dpkg ordering."""

    __slots__ = ("value",)

    def __init__(self, value: str):
        self.value = value

    def __lt__(self, other: "_Key") -> bool:
        return version_compare(self.value, other.value) < 0

    def __eq__(self, other: object) -> bool:
        return isinstance(other, _Key) and version_compare(self.value, other.value) == 0


if __name__ == "__main__":
    raise SystemExit(main())
