#!/usr/bin/env python3
"""arena.libs dependency fetcher.

Run this on ANY machine with internet access (Windows, macOS, Linux) to collect
everything the arena.ai VM needs but cannot download itself. The VM only reaches
pypi.org, registry.npmjs.org, github.com, codeload.github.com and api.github.com;
apt, crates.io, static.rust-lang.org and proxy.golang.org are blocked.

Typical Windows session (PowerShell):

    py -3 tools\\fetch\\fetch_deps.py doctor           # what works here
    py -3 tools\\fetch\\fetch_deps.py debs --profile cpp-gui
    py -3 tools\\fetch\\fetch_deps.py rust --version 1.97.0
    py -3 tools\\fetch\\fetch_deps.py crates --lock C:\\path\\to\\Cargo.lock
    py -3 tools\\fetch\\fetch_deps.py bundle           # -> dist/arena-libs-bundle-*.zip

Then upload the bundle (or push it as a GitHub release) and on the VM:

    unzip arena-libs-bundle-*.zip -d /path/to/arena.libs
    sudo scripts/bootstrap.sh
    scripts/verify.sh

Design rules:
  * standard library only - no pip install, works on a clean Windows Python;
  * every download is verified against a checksum (Debian SHA256, PyPI sha256,
    Cargo.lock checksum, rust-lang .sha256 files) when one is available;
  * provenance is written to manifest/sources.json so any artifact can be
    re-fetched and re-verified later;
  * idempotent - re-running skips files whose hash already matches.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
import textwrap
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
VENDOR = REPO_ROOT / "vendor"
DEB_DIR = VENDOR / "deb" / "bookworm" / "amd64"
TOOLCHAIN_DIR = VENDOR / "toolchains"
CRATE_DIR = VENDOR / "crates"
MANIFEST = REPO_ROOT / "manifest"
SOURCES_JSON = MANIFEST / "sources.json"
BASE_IMAGE_LIST = MANIFEST / "base-image-packages.txt"

DEFAULT_SUITE = "bookworm"
DEFAULT_ARCH = "amd64"
# The VM's sources.list pins snapshot.debian.org/archive/debian/20260610T000000Z,
# so the default mirror is that same snapshot: versions then match the base image
# exactly and there is no "vendored -dev pins an older runtime" drift.
DEFAULT_SNAPSHOT = "20260610T000000Z"
USER_AGENT = "arena-libs-fetch/1.0 (+https://github.com/Ulyanique/arena.libs)"

MIRROR_PRESETS = {
    "snapshot": f"https://snapshot.debian.org/archive/debian/{DEFAULT_SNAPSHOT}",
    "debian": "https://deb.debian.org/debian",
}
SECURITY_PRESETS = {
    "snapshot": f"https://snapshot.debian.org/archive/debian-security/{DEFAULT_SNAPSHOT}",
    "debian": "https://security.debian.org/debian-security",
}

# ---------------------------------------------------------------------------
# small utilities
# ---------------------------------------------------------------------------


class Color:
    on = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None

    @staticmethod
    def _c(code: str, text: str) -> str:
        return f"\033[{code}m{text}\033[0m" if Color.on else text

    @staticmethod
    def info(t):  print(Color._c("34", f"==> {t}"))
    @staticmethod
    def ok(t):    print(Color._c("32", f" ok  {t}"))
    @staticmethod
    def warn(t):  print(Color._c("33", f"warn {t}"))
    @staticmethod
    def err(t):   print(Color._c("31", f"fail {t}"), file=sys.stderr)
    @staticmethod
    def head(t):  print(Color._c("1", f"\n{t}"))


def die(message: str, code: int = 1):
    Color.err(message)
    sys.exit(code)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def human(size: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB"):
        if size < 1024 or unit == "GiB":
            return f"{size:.1f} {unit}"
        size /= 1024
    return f"{size:.1f} GiB"


def http_get(url: str, *, retries: int = 3, timeout: int = 120) -> bytes:
    last = None
    for attempt in range(1, retries + 1):
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.read()
        except urllib.error.HTTPError as exc:
            last = exc
            if exc.code in (404, 410):
                break
            if exc.code in (429, 500, 502, 503, 504):
                time.sleep(2 * attempt)
                continue
            break
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last = exc
            time.sleep(2 * attempt)
    raise RuntimeError(f"GET {url} failed: {last}") from last


def download(url: str, dest: Path, expected_sha256: str | None = None,
             *, retries: int = 3) -> tuple[bool, int]:
    """Download to dest unless a file with the expected hash is already there."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        if expected_sha256 and sha256_file(dest) == expected_sha256:
            return False, dest.stat().st_size
        if not expected_sha256:
            return False, dest.stat().st_size

    last = None
    for attempt in range(1, retries + 1):
        tmp = dest.with_suffix(dest.suffix + f".part{os.getpid()}")
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=120) as response, open(tmp, "wb") as fh:
                shutil.copyfileobj(response, fh, 1 << 20)
            size = tmp.stat().st_size
            if expected_sha256:
                got = sha256_file(tmp)
                if got != expected_sha256:
                    raise ValueError(f"checksum mismatch: expected {expected_sha256}, got {got}")
            tmp.replace(dest)
            return True, size
        except Exception as exc:                      # noqa: BLE001 - report and retry
            last = exc
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass
            if attempt < retries:
                time.sleep(2 * attempt)
    raise RuntimeError(f"download failed: {url}: {last}") from last


_SOURCES_LOCK = threading.Lock()


def _write_sources_atomic(data: dict) -> None:
    MANIFEST.mkdir(parents=True, exist_ok=True)
    tmp = SOURCES_JSON.with_name(f".sources.{os.getpid()}.{threading.get_ident()}.tmp")
    tmp.write_text(json.dumps(dict(sorted(data.items())), indent=2) + "\n",
                   encoding="utf-8")
    os.replace(tmp, SOURCES_JSON)


def record_source(filename: str, *, url: str, sha256: str, size: int | None,
                  kind: str, extra: dict | None = None):
    """Append provenance to manifest/sources.json (consumed by gen-manifest.sh)."""
    with _SOURCES_LOCK:
        MANIFEST.mkdir(parents=True, exist_ok=True)
        data = {}
        if SOURCES_JSON.exists():
            try:
                data = json.loads(SOURCES_JSON.read_text(encoding="utf-8"))
            except json.JSONDecodeError:
                data = {}
        entry = {
            "url": url,
            "sha256": sha256,
            "size": size,
            "kind": kind,
            "fetched_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        if extra:
            entry.update(extra)
        data[filename] = entry
        _write_sources_atomic(data)


# ---------------------------------------------------------------------------
# Debian version comparison (the subset dpkg actually needs)
# ---------------------------------------------------------------------------
def _split_version(version: str) -> tuple[int, str, str]:
    epoch = 0
    if ":" in version:
        head, version = version.split(":", 1)
        epoch = int(head)
    if "-" in version:
        upstream, revision = version.rsplit("-", 1)
    else:
        upstream, revision = version, ""
    return epoch, upstream, revision


def _order(ch: str) -> int:
    if ch == "~":
        return -1
    if ch.isdigit():
        return 0
    if ch.isalpha():
        return ord(ch)
    return ord(ch) + 256


def _compare_part(a: str, b: str) -> int:
    i = j = 0
    while i < len(a) or j < len(b):
        while (i < len(a) and not a[i].isdigit()) or (j < len(b) and not b[j].isdigit()):
            ac = _order(a[i]) if i < len(a) else 0
            bc = _order(b[j]) if j < len(b) else 0
            if ac != bc:
                return -1 if ac < bc else 1
            i += 1
            j += 1
        si = i
        while i < len(a) and a[i].isdigit():
            i += 1
        sj = j
        while j < len(b) and b[j].isdigit():
            j += 1
        an = int(a[si:i] or "0")
        bn = int(b[sj:j] or "0")
        if an != bn:
            return -1 if an < bn else 1
    return 0


def version_compare(a: str, b: str) -> int:
    ea, ua, ra = _split_version(a)
    eb, ub, rb = _split_version(b)
    if ea != eb:
        return -1 if ea < eb else 1
    res = _compare_part(ua, ub)
    if res:
        return res
    return _compare_part(ra, rb)


def version_satisfies(have: str, op: str, want: str) -> bool:
    if not op:
        return True
    res = version_compare(have, want)
    return {
        "=": res == 0, "==": res == 0,
        ">=": res >= 0, "<=": res <= 0,
        ">>": res > 0, ">": res > 0,
        "<<": res < 0, "<": res < 0,
    }.get(op, True)


# ---------------------------------------------------------------------------
# Debian package index + dependency resolution
# ---------------------------------------------------------------------------
DEP_RE = re.compile(
    r"^\s*(?P<name>[^\s(:|,]+)(?::(?P<arch>[a-z0-9-]+))?"
    r"\s*(?:\(\s*(?P<op><<|<=|>=|>>|=|<|>)\s*(?P<ver>[^)]+?)\s*\))?"
    r"\s*(?:\[[^\]]*\])?\s*(?:<[^>]*>)?\s*$"
)

# Never fetch these: they are the OS itself, or provided by the base image.
BUILTIN_SKIP = {
    "libc6", "libc-bin", "libc-dev-bin", "base-files", "base-passwd", "bash",
    "coreutils", "dash", "debconf", "debianutils", "diffutils", "dpkg", "gcc",
    "g++", "libgcc-s1", "libstdc++6", "perl-base", "tar", "zlib1g",
}


class Stanza(dict):
    """One package record from a Packages index."""

    @property
    def name(self) -> str:
        return self["Package"]

    @property
    def version(self) -> str:
        return self.get("Version", "")

    @property
    def arch(self) -> str:
        return self.get("Architecture", "")

    @property
    def filename(self) -> str:
        return self.get("Filename", "")

    @property
    def sha256(self) -> str:
        return self.get("SHA256", "")

    @property
    def provides(self) -> list[str]:
        out = []
        for item in self.get("Provides", "").split(","):
            item = item.strip()
            if not item:
                continue
            out.append(item.split("(")[0].strip())
        return out

    def dep_groups(self) -> list[list[tuple[str, str, str]]]:
        groups = []
        for field in ("Pre-Depends", "Depends"):
            for group in self.get(field, "").split(","):
                alternatives = []
                for alt in group.split("|"):
                    match = DEP_RE.match(alt)
                    if match:
                        alternatives.append((
                            match.group("name"),
                            (match.group("op") or "").strip(),
                            (match.group("ver") or "").strip(),
                        ))
                if alternatives:
                    groups.append(alternatives)
        return groups


class DebIndex:
    def __init__(self):
        self.by_name: dict[str, list[Stanza]] = {}
        self.by_provides: dict[str, list[Stanza]] = {}
        self.loaded: list[str] = []

    # -- loading ----------------------------------------------------------
    def parse(self, text: str, origin: str = "") -> int:
        count = 0
        for chunk in re.split(r"\n\s*\n", text.replace("\r\n", "\n")):
            if not chunk.strip():
                continue
            stanza = Stanza()
            last_key = None
            for line in chunk.split("\n"):
                if line.startswith((" ", "\t")) and last_key:
                    stanza[last_key] += "\n" + line.strip()
                    continue
                if ":" not in line:
                    continue
                key, _, value = line.partition(":")
                last_key = key.strip()
                stanza[last_key] = value.strip()
            if "Package" not in stanza:
                continue
            if isinstance(stanza.get("Package"), str) and "\n" in stanza["Package"]:
                # malformed concatenation: keep the first record only
                stanza["Package"] = stanza["Package"].split("\n")[0]
            stanza["_origin"] = origin
            self.by_name.setdefault(stanza.name, []).append(stanza)
            for provided in stanza.provides:
                self.by_provides.setdefault(provided, []).append(stanza)
            count += 1
        return count

    def load_mirror(self, mirror: str, security: str, suite: str, arch: str,
                    components=("main",), quiet: bool = False) -> None:
        if isinstance(components, str):
            components = (components,)
        sources = []
        for comp in components:
            sources.append(
                (f"{mirror}/dists/{suite}/{comp}/binary-{arch}/Packages.xz",
                 f"{suite}/{comp}"))
            sources.append(
                (f"{mirror}/dists/{suite}-updates/{comp}/binary-{arch}/Packages.xz",
                 f"{suite}-updates/{comp}"))
            sources.append(
                (f"{security}/dists/{suite}-security/{comp}/binary-{arch}/Packages.xz",
                 f"{suite}-security/{comp}"))
        for url, label in sources:
            try:
                raw = http_get(url)
            except RuntimeError as exc:
                if not quiet:
                    Color.warn(f"index unavailable ({label}): {exc}")
                continue
            try:
                import lzma
                text = lzma.decompress(raw).decode("utf-8", "replace")
            except Exception:                          # noqa: BLE001 - try gzip/plain
                if url.endswith(".xz"):
                    try:
                        import gzip
                        text = gzip.decompress(raw).decode("utf-8", "replace")
                    except Exception:
                        continue
                else:
                    continue
            added = self.parse(text, url)
            self.loaded.append(f"{label}: {added} packages")
            if not quiet:
                Color.ok(f"index {label}: {added} packages")

    # -- resolution -------------------------------------------------------
    def candidates(self, name: str, op: str, want: str) -> list[Stanza]:
        pool = list(self.by_name.get(name, []))
        pool += [s for s in self.by_provides.get(name, []) if s not in pool]
        if op:
            pool = [s for s in pool if version_satisfies(s.version, op, want)]
        return sorted(pool, key=lambda s: _VersionKey(s.version), reverse=True)

    def resolve(self, roots: list[str], base: "BaseImage", arch: str) -> tuple[list[Stanza], list[str]]:
        chosen: dict[str, Stanza] = {}
        missing: list[str] = []
        queue: list[tuple[str, str, str, str]] = [(n, "", "", "requested") for n in roots]
        seen: set[tuple[str, str, str]] = set()

        while queue:
            name, op, want, why = queue.pop(0)
            key = (name, op, want)
            if key in seen:
                continue
            seen.add(key)

            if base.satisfies(name, op, want):
                continue
            if name in BUILTIN_SKIP and not op:
                continue
            if name in chosen and (not op or version_satisfies(chosen[name].version, op, want)):
                continue

            cands = [c for c in self.candidates(name, op, want)
                     if c.arch in (arch, "all")]
            if not cands:
                if name in chosen:
                    continue
                missing.append(f"{name}" + (f" ({op} {want})" if op else "") + f"  <- {why}")
                continue
            stanza = cands[0]
            if stanza.name in chosen:
                continue
            chosen[stanza.name] = stanza
            for group in stanza.dep_groups():
                # pick the first alternative that the base image or the index can satisfy
                picked = None
                for alt_name, alt_op, alt_ver in group:
                    if base.satisfies(alt_name, alt_op, alt_ver) or \
                       self.candidates(alt_name, alt_op, alt_ver):
                        picked = (alt_name, alt_op, alt_ver)
                        break
                if picked:
                    queue.append((*picked, stanza.name))
                else:
                    missing.append(" | ".join(a[0] for a in group) + f"  <- {stanza.name}")

        return list(chosen.values()), missing


class _VersionKey:
    """Sort key that orders Debian versions ascending."""

    __slots__ = ("value",)

    def __init__(self, value: str):
        self.value = value

    def __lt__(self, other):
        return version_compare(self.value, other.value) < 0

    def __eq__(self, other):
        return version_compare(self.value, other.value) == 0


class BaseImage:
    """Packages already present on the arena.ai VM (name -> version)."""

    def __init__(self, packages: dict[str, str] | None = None):
        self.packages = packages or {}

    @classmethod
    def load(cls, path: Path | None = None) -> "BaseImage":
        path = path or BASE_IMAGE_LIST
        packages: dict[str, str] = {}
        if path.exists():
            for line in path.read_text(encoding="utf-8").splitlines():
                line = line.split("#", 1)[0].strip()
                if not line:
                    continue
                parts = line.split()
                packages[parts[0]] = parts[1] if len(parts) > 1 else ""
        return cls(packages)

    def satisfies(self, name: str, op: str, want: str) -> bool:
        if name not in self.packages:
            return False
        have = self.packages[name]
        if not have:
            return not op
        return version_satisfies(have, op, want)


# ---------------------------------------------------------------------------
# profiles / spec
# ---------------------------------------------------------------------------
SPEC_PATH = REPO_ROOT / "tools" / "fetch" / "spec.json"

DEFAULT_SPEC = {
    "default_profiles": ["cpp-base", "display", "gl", "pdf", "debug"],
    "profiles": {
        "cpp-base": [
            "libx11-dev", "libxext-dev", "libxrender-dev", "libxi-dev",
            "libxfixes-dev", "libxcursor-dev", "libxrandr-dev", "libxkbcommon-dev",
            "libxkbcommon-x11-dev", "libxcb1-dev", "libxcb-xkb-dev",
            "libfreetype-dev", "libfontconfig-dev", "zlib1g-dev", "libpng-dev",
            "libjpeg-dev", "libtiff-dev", "libwebp-dev", "pkg-config",
        ],
        "cpp-gui": [
            "libgtk-3-dev", "libglib2.0-dev", "libcairo2-dev", "libpango1.0-dev",
            "libgdk-pixbuf-2.0-dev", "librsvg2-dev", "libxft-dev", "libepoxy-dev",
        ],
        "tauri": [
            "libgtk-3-dev", "libwebkit2gtk-4.1-dev", "libjavascriptcoregtk-4.1-dev",
            "libsoup-3.0-dev", "libayatana-appindicator3-dev", "librsvg2-dev",
            "libssl-dev", "libxdo-dev", "libglib2.0-dev", "pkg-config",
        ],
        "gl": [
            "libgl1", "libgl1-mesa-dri", "libglapi-mesa", "libglx-mesa0",
            "libglx0", "libegl1", "libgles2", "libgl-dev", "libegl-dev",
        ],
        "display": [
            "xvfb", "xauth", "x11-utils", "xfonts-base", "xfonts-utils",
            "x11-common", "xterm",
        ],
        "debug": ["gdb", "libc6-dbg", "strace", "ltrace", "valgrind", "file"],
        "full": [],
    },
    "rust": {
        "version": "1.97.0",
        "target": "x86_64-unknown-linux-gnu",
        "components": ["rustc", "cargo", "rust-std", "clippy", "rustfmt"],
    },
    "crates": {
        "sources": ["crates.io", "arena"],
        "arena_repo": "Ulyanique/arena.crates",
    },
}


def load_spec() -> dict:
    if SPEC_PATH.exists():
        try:
            spec = json.loads(SPEC_PATH.read_text(encoding="utf-8"))
            merged = json.loads(json.dumps(DEFAULT_SPEC))
            for key, value in spec.items():
                if isinstance(value, dict) and isinstance(merged.get(key), dict):
                    merged[key].update(value)
                else:
                    merged[key] = value
            return merged
        except json.JSONDecodeError as exc:
            die(f"spec.json is not valid JSON: {exc}")
    return DEFAULT_SPEC


# ---------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------
def build_index(args) -> DebIndex:
    preset = args.mirror
    if preset in MIRROR_PRESETS:
        mirror, security = MIRROR_PRESETS[preset], SECURITY_PRESETS[preset]
    elif preset in ("", "offline"):
        die("--mirror offline needs --index-file")
    else:
        base = preset.rstrip("/")
        mirror = base
        security = base.replace("/debian", "/debian-security") if "/debian" in base else base

    index = DebIndex()
    if args.index_file:
        files = args.index_file if isinstance(args.index_file, list) else [args.index_file]
        for path in files:
            text = Path(path).read_text(encoding="utf-8", errors="replace")
            Color.ok(f"index {path}: {index.parse(text, str(path))} packages")
    else:
        Color.info(f"loading Debian index ({preset}, suite {args.suite})")
        index.load_mirror(mirror, security, args.suite, args.arch)
    if not index.by_name:
        die("no package index available - check your network or pass --index-file")
    return index


def expand_profiles(spec: dict, requested: list[str]) -> list[str]:
    profiles = spec.get("profiles", {})
    defaults = list(spec.get("default_profiles", DEFAULT_SPEC["default_profiles"]))
    roots: list[str] = []

    expanded: list[str] = []
    for name in requested:
        if name == "default":
            expanded.extend(defaults)
        elif name == "full":
            expanded.extend(k for k in profiles if k != "full")
        else:
            expanded.append(name)

    for profile in expanded:
        if profile not in profiles:
            known = ", ".join(["default", *profiles])
            die(f"unknown profile '{profile}' (known: {known})")
        for pkg in profiles[profile]:
            if pkg not in roots:
                roots.append(pkg)
    return roots


def cmd_debs(args) -> int:
    spec = load_spec()
    index = build_index(args)

    roots = expand_profiles(spec, args.profile)
    for pkg in args.add:
        if pkg not in roots:
            roots.append(pkg)

    if not roots:
        die("nothing to fetch: pass --profile and/or --add <package> (try --profile default)")

    base = BaseImage.load(Path(args.base_image_file)) if not args.no_base_image else BaseImage()
    Color.info(f"resolving closure for {len(roots)} requested packages "
               f"({len(base.packages)} base-image packages skipped)")

    selected, missing = index.resolve(roots, base, args.arch)

    total = sum(int(s.get("Size", "0") or 0) for s in selected)
    Color.head("Closure")
    print(f"  packages to download : {len(selected)}")
    print(f"  download size        : {human(total)}")
    if missing:
        print(f"  unresolved           : {len(missing)}")
        for item in missing[:20]:
            print(f"    - {item}")

    if args.dry_run:
        print()
        for stanza in sorted(selected, key=lambda s: s.name):
            print(f"  {stanza.name:<32} {stanza.version:<28} {stanza.arch}")
        return 0

    DEB_DIR.mkdir(parents=True, exist_ok=True)
    jobs = []
    for stanza in selected:
        url = f"{args.pool_url.rstrip('/')}/{stanza.filename}" if args.pool_url else \
              f"{_pool_base(args, stanza)}/{stanza.filename}"
        dest = DEB_DIR / Path(stanza.filename).name
        jobs.append((stanza, url, dest))

    Color.head("Downloading")
    done = 0
    failed: list[str] = []

    def work(job):
        stanza, url, dest = job
        changed, size = download(url, dest, stanza.sha256 or None)
        record_source(dest.name, url=url, sha256=stanza.sha256 or sha256_file(dest),
                      size=size, kind="deb",
                      extra={"package": stanza.name, "version": stanza.version,
                             "arch": stanza.arch, "suite": args.suite})
        return stanza.name, stanza.version, changed, size

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = {pool.submit(work, job): job for job in jobs}
        for future in concurrent.futures.as_completed(futures):
            stanza = futures[future][0]
            try:
                name, version, changed, size = future.result()
                done += 1
                mark = "added" if changed else "have "
                print(f"  {mark} {name:<32} {version:<28} {human(size)}")
            except Exception as exc:                    # noqa: BLE001
                failed.append(f"{stanza.name}: {exc}")
                Color.err(f"{stanza.name}: {exc}")

    Color.head("Summary")
    print(f"  downloaded : {done - len(failed)}")
    print(f"  failed     : {len(failed)}")
    if missing:
        print(f"  unresolved : {len(missing)}")
    print(f"  directory  : {DEB_DIR}")
    print(f"  provenance : {SOURCES_JSON}")
    if failed:
        for item in failed:
            Color.err(item)
        return 1
    if missing:
        Color.warn("some dependencies could not be resolved; check the mirror or add them manually")
        return 1
    return 0


def _pool_base(args, stanza: Stanza) -> str:
    origin = stanza.get("_origin", "")
    if "/dists/" in origin:
        return origin.split("/dists/", 1)[0]
    preset = args.mirror
    is_security = stanza.filename.startswith("pool/updates/") or "-security" in origin
    if preset in MIRROR_PRESETS:
        return SECURITY_PRESETS[preset] if is_security else MIRROR_PRESETS[preset]
    base = preset.rstrip("/")
    if is_security and "/debian" in base and "/debian-security" not in base:
        return base.replace("/debian", "/debian-security")
    return base


def cmd_rust(args) -> int:
    spec = load_spec().get("rust", {})
    version = args.version or spec.get("version", "1.97.0")
    target = args.target or spec.get("target", "x86_64-unknown-linux-gnu")
    components = args.components.split(",") if args.components else \
        list(spec.get("components", ["rustc", "cargo", "rust-std"]))
    source = args.source
    TOOLCHAIN_DIR.mkdir(parents=True, exist_ok=True)

    if source == "pypi":
        return _rust_from_pypi(version, args)

    Color.head(f"Rust {version} ({target}) from static.rust-lang.org")
    base = "https://static.rust-lang.org/dist"
    failed = []
    for component in components:
        # rust-std is target specific, everything else is host specific.
        if component == "rust-std":
            name = f"rust-std-{version}-{target}.tar.xz"
        elif component in ("rustc", "cargo", "clippy", "rustfmt", "rust-docs"):
            name = f"{component}-{version}-{target}.tar.xz"
        else:
            name = f"{component}-{version}-{target}.tar.xz"
        url = f"{base}/{name}"
        dest = TOOLCHAIN_DIR / name
        try:
            checksum = http_get(url + ".sha256").decode().split()[0].strip()
        except RuntimeError:
            checksum = None
            Color.warn(f"no .sha256 published for {name}")
        try:
            changed, size = download(url, dest, checksum)
            print(f"  {'added' if changed else 'have '} {name:<52} {human(size)}")
            record_source(name, url=url, sha256=checksum or sha256_file(dest), size=size,
                          kind="rust", extra={"component": component, "version": version,
                                              "target": target})
        except RuntimeError as exc:
            failed.append(name)
            Color.err(str(exc))

    # Convenience: the "install everything" order the VM installer expects.
    print()
    if failed:
        Color.err(f"{len(failed)} component(s) failed; retry or adjust --version/--components")
        return 1
    Color.ok(f"Rust {version} components ready in {TOOLCHAIN_DIR}")
    print(textwrap.indent(
        "On the VM:\n"
        "  sudo scripts/install-rust.sh            # unpacks vendor/toolchains/rust-*\n"
        "  rustc --version && cargo --version", "  "))
    return 0


def _rust_from_pypi(version: str, args) -> int:
    """Pull the user's arena-rust-toolchain wheels (toolchain split over packages)."""
    Color.head(f"Rust {version} from PyPI (arena-rust-toolchain)")
    try:
        meta = json.loads(http_get(f"https://pypi.org/pypi/arena-rust-toolchain/{version}/json"))
    except RuntimeError as exc:
        die(f"cannot read PyPI metadata: {exc}")

    urls = meta.get("urls", [])
    # Companion data packages hold the split tar.zst payload; their exact names
    # come from the wheel's Requires-Dist extras.
    data_pkgs = [d for d in (meta.get("info", {}).get("requires_dist") or [])
                 if "data" in d.lower()]
    def _wheels_only(payload_urls):
        # Each PyPI release ships a wheel *and* an sdist; the sdist of a data
        # package is another ~95 MB copy of the same bytes.
        return [(u["filename"], u["url"], u["digests"]["sha256"], u["size"])
                for u in payload_urls if u.get("packagetype") == "bdist_wheel"]

    wheels = _wheels_only(urls)
    for dep in data_pkgs:
        name = re.split(r"[\s;\[<>=!~]", dep.strip())[0]
        try:
            dep_meta = json.loads(http_get(f"https://pypi.org/pypi/{name}/{version}/json"))
        except RuntimeError as exc:
            Color.warn(f"cannot resolve {name}: {exc}")
            continue
        wheels.extend(_wheels_only(dep_meta.get("urls", [])))

    # de-duplicate: extras can pull the same data package twice
    seen = {}
    for entry in wheels:
        seen[entry[0]] = entry
    wheels = sorted(seen.values())

    out = TOOLCHAIN_DIR / "rust-pypi"
    out.mkdir(parents=True, exist_ok=True)
    total = 0
    for filename, url, sha, size in wheels:
        changed, got = download(url, out / filename, sha)
        total += got
        print(f"  {'added' if changed else 'have '} {filename:<52} {human(got)}")
        record_source(filename, url=url, sha256=sha, size=got, kind="rust-wheel",
                      extra={"version": version})

    Color.ok(f"{len(wheels)} wheel(s), {human(total)} in {out}")
    print(textwrap.indent(
        "On the VM:\n"
        "  sudo scripts/install-rust.sh --source pypi\n"
        "  rustc --version && cargo --version", "  "))
    return 0


LOCK_PACKAGE_RE = re.compile(r"^\[\[package\]\]$", re.MULTILINE)


def parse_cargo_lock(path: Path) -> list[dict]:
    text = path.read_text(encoding="utf-8", errors="replace")
    packages = []
    for block in LOCK_PACKAGE_RE.split(text)[1:]:
        entry: dict[str, str] = {}
        for line in block.splitlines():
            key, _, value = line.strip().partition("=")
            if not _ or not key:
                continue
            entry[key.strip()] = value.strip().strip('"')
        if "name" in entry and "version" in entry:
            packages.append(entry)
    return packages


def cmd_crates(args) -> int:
    spec = load_spec()
    lock = Path(args.lock)
    if not lock.exists():
        die(f"Cargo.lock not found: {lock}")

    packages = parse_cargo_lock(lock)
    wanted = []
    skipped = []
    for pkg in packages:
        source = pkg.get("source", "")
        if source.startswith("registry+https://github.com/rust-lang/crates.io-index"):
            wanted.append(pkg)
        elif source:
            skipped.append(f"{pkg['name']} {pkg['version']} ({source.split('+')[0]})")

    Color.head(f"Cargo.lock: {len(packages)} packages")
    print(f"  crates.io    : {len(wanted)}")
    print(f"  skipped      : {len(skipped)}  (git / local / other registries)")
    for item in skipped[:10]:
        print(f"    - {item}")

    if args.dry_run:
        for pkg in wanted:
            print(f"  {pkg['name']:<32} {pkg['version']}")
        return 0

    CRATE_DIR.mkdir(parents=True, exist_ok=True)
    arena_repo = (args.arena_repo or spec["crates"]["arena_repo"]).strip("/")
    jobs = []
    for pkg in wanted:
        name, version = pkg["name"], pkg["version"]
        filename = f"{name}-{version}.crate"
        crates_io = f"https://static.crates.io/crates/{name}/{filename}"
        arena = (f"https://raw.githubusercontent.com/{arena_repo}/main/"
                 f"crates/{name}/{version}.crate")
        url = crates_io if args.source == "crates.io" else arena
        jobs.append((pkg, url, CRATE_DIR / filename))

    Color.head("Downloading crates")
    failed = []
    done = 0

    def work(job):
        pkg, url, dest = job
        expected = pkg.get("checksum") or None
        try:
            changed, size = download(url, dest, expected, retries=2)
        except RuntimeError:
            if args.source == "crates.io" and args.allow_arena_fallback:
                fallback = (f"https://raw.githubusercontent.com/{arena_repo}/main/"
                            f"crates/{pkg['name']}/{pkg['version']}.crate")
                changed, size = download(fallback, dest, expected, retries=1)
                url = fallback
            else:
                raise
        record_source(dest.name, url=url, sha256=expected or sha256_file(dest), size=size,
                      kind="crate", extra={"name": pkg["name"], "version": pkg["version"]})
        return pkg["name"], pkg["version"], changed, size

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = {pool.submit(work, job): job for job in jobs}
        for future in concurrent.futures.as_completed(futures):
            job = futures[future]
            try:
                name, version, changed, size = future.result()
                done += 1
                print(f"  {'added' if changed else 'have '} {name}-{version}.crate"
                      f"{'':<20} {human(size)}")
            except Exception as exc:                    # noqa: BLE001
                failed.append(f"{job[0]['name']} {job[0]['version']}: {exc}")
                Color.err(f"{job[0]['name']} {job[0]['version']}: {exc}")

    Color.head("Summary")
    print(f"  downloaded : {done}/{len(jobs)}")
    print(f"  directory  : {CRATE_DIR}")
    if failed:
        for item in failed:
            Color.err(item)
        Color.warn("not every crate is on crates.io/arena.crates; "
                   "git and path dependencies must be bundled manually")
        return 1
    Color.ok("all locked crates are bundled")
    print(textwrap.indent(
        "On the VM:\n"
        "  scripts/install-crates.sh /path/to/project   # builds vendor/ + .cargo/config.toml\n"
        "  cargo build --locked --offline", "  "))
    return 0


def cmd_github(args) -> int:
    Color.head(f"GitHub release assets: {args.repo}@{args.tag}")
    try:
        release = json.loads(http_get(
            f"https://api.github.com/repos/{args.repo}/releases/tags/{args.tag}"))
    except RuntimeError:
        release = json.loads(http_get(f"https://api.github.com/repos/{args.repo}/releases"))
        release = next((r for r in release if r.get("tag_name") == args.tag), None)
        if release is None:
            die(f"release {args.tag} not found in {args.repo}")

    out = Path(args.out) if args.out else TOOLCHAIN_DIR
    out.mkdir(parents=True, exist_ok=True)
    matched = 0
    for asset in release.get("assets", []):
        name = asset["name"]
        if args.pattern and not any(
                re.fullmatch(p.replace(".", r"\.").replace("*", ".*"), name)
                for p in args.pattern):
            continue
        matched += 1
        url = asset["browser_download_url"]
        dest = out / name
        changed, size = download(url, dest)
        print(f"  {'added' if changed else 'have '} {name:<52} {human(size)}")
        record_source(name, url=url, sha256=sha256_file(dest), size=size,
                      kind="github", extra={"repo": args.repo, "tag": args.tag})
    if not matched:
        die("no asset matched --pattern")
    Color.ok(f"{matched} asset(s) in {out}")
    return 0


def _stacks_spec() -> dict:
    return load_spec().get("stacks", {})


def cmd_stacks(args) -> int:
    """Fetch language runtimes that the VM cannot reach on its own."""
    stacks = _stacks_spec()
    names = [n for n in stacks if not n.startswith("_")]

    if args.list:
        Color.head("Runtimes in spec.json")
        for name in names:
            entry = stacks[name]
            if name == "devtools":
                tools = [t for t in entry if not t.startswith("_")]
                print(f"  {name:<10} {', '.join(tools)}")
            elif entry.get("repo"):
                print(f"  {name:<10} {'latest':<10} {entry['repo']} "
                      f"{entry.get('pattern', [])}")
            else:
                print(f"  {name:<10} {entry.get('version', '?'):<10} {entry.get('url', '')}")
        return 0

    wanted = names if args.all else args.name
    if not wanted:
        die("pass --name <runtime> (repeatable) or --all")

    total_bytes = 0
    failed: list[str] = []

    for name in wanted:
        if name not in stacks:
            die(f"unknown runtime '{name}' (known: {', '.join(names)})")
        entry = stacks[name]

        if name == "devtools":
            targets = [(tool, url) for tool, url in entry.items()
                       if not tool.startswith("_")]
            dest_dir = VENDOR / "stacks" / "devtools"
        elif entry.get("repo"):
            # GitHub release: ask the API for the exact asset names, because
            # every project names them differently and tags move.
            dest_dir = REPO_ROOT / entry.get("dest", f"vendor/stacks/{name}")
            tag = entry.get("tag", "latest")
            api_url = (f"https://api.github.com/repos/{entry['repo']}/releases/latest"
                       if tag == "latest"
                       else f"https://api.github.com/repos/{entry['repo']}/releases/tags/{tag}")
            try:
                release = json.loads(http_get(api_url))
            except RuntimeError as exc:
                Color.err(f"{name}: {exc}")
                failed.append(name)
                continue
            print(f"  {entry['repo']} {release.get('tag_name', '?')}")
            targets = []
            for asset in release.get("assets", []):
                if any(re.fullmatch(pat.replace(".", r"\.").replace("*", ".*"), asset["name"])
                       for pat in entry.get("pattern", ["*"])):
                    targets.append((asset["name"], asset["browser_download_url"]))
            if not targets:
                Color.err(f"{name}: no asset matched {entry.get('pattern')}")
                failed.append(name)
                continue
        else:
            version = entry.get("version", "")
            url = entry.get("url", "").replace("{version}", version)
            if not url:
                continue
            targets = [(url.rsplit("/", 1)[-1], url)]
            dest_dir = REPO_ROOT / entry.get("dest", f"vendor/stacks/{name}")

        Color.head(name)
        dest_dir.mkdir(parents=True, exist_ok=True)
        for filename, url in targets:
            dest = dest_dir / filename
            try:
                changed, size = download(url, dest)
            except RuntimeError as exc:
                Color.err(f"{filename}: {exc}")
                failed.append(filename)
                continue
            total_bytes += size
            print(f"  {'added' if changed else 'have '} {filename:<52} {human(size)}")
            record_source(filename, url=url, sha256=sha256_file(dest), size=size,
                          kind="stack", extra={"runtime": name})

    print()
    if failed:
        Color.err(f"{len(failed)} item(s) failed: {', '.join(failed)}")
        Color.info("GitHub release assets need github.com + release-assets.githubusercontent.com; "
                   "run this on the Windows machine, not on the VM")
        return 1
    Color.ok(f"{human(total_bytes)} in vendor/stacks/")
    print(textwrap.indent(
        "On the VM:\n"
        "  scripts/install-runtimes.sh --vendor\n"
        "  source /opt/arena/libs/env.sh && go version", "  "))
    return 0


def cmd_url(args) -> int:
    """Download arbitrary URLs (anything not covered by the other commands)."""
    out = Path(args.out) if args.out else VENDOR / "stacks" / "manual"
    out.mkdir(parents=True, exist_ok=True)
    Color.head(f"Direct downloads -> {out}")
    failed = []
    for url in args.urls:
        filename = args.name or url.rsplit("/", 1)[-1].split("?")[0] or "download.bin"
        dest = out / filename
        try:
            changed, size = download(url, dest)
        except RuntimeError as exc:
            Color.err(f"{filename}: {exc}")
            failed.append(filename)
            continue
        print(f"  {'added' if changed else 'have '} {filename:<52} {human(size)}")
        record_source(filename, url=url, sha256=sha256_file(dest), size=size,
                      kind=args.kind, extra={"manual": True})
    if failed:
        return 1
    Color.ok(f"{len(args.urls)} URL(s) in {out}")
    return 0


# ---------------------------------------------------------------------------
# bundle transport: split into parts, reassemble on the other side
# ---------------------------------------------------------------------------
GITHUB_FILE_LIMIT = 100 * 1024 * 1024       # nothing bigger can be committed


def split_archive(path: Path, part_bytes: int) -> tuple[list[dict], Path]:
    """Cut `path` into <= part_bytes files next to it; return (parts, manifest)."""
    entries: list[dict] = []
    sha = hashlib.sha256()
    with path.open("rb") as fh:
        index = 0
        while True:
            chunk = fh.read(part_bytes)
            if not chunk:
                break
            sha.update(chunk)
            part = path.with_name(f"{path.name}.part-{index:03d}")
            part.write_bytes(chunk)
            entries.append({"name": part.name, "size": len(chunk),
                            "sha256": hashlib.sha256(chunk).hexdigest()})
            index += 1
    manifest = {
        "archive": path.name,
        "size": path.stat().st_size,
        "sha256": sha.hexdigest(),
        "part_bytes": part_bytes,
        "parts": entries,
    }
    manifest_path = path.with_name(path.name + ".parts.json")
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return entries, manifest_path


def load_parts_manifest(path: Path) -> tuple[Path, dict]:
    """Accept the *.parts.json itself, its directory, or the archive name."""
    if path.is_dir():
        found = sorted(path.glob("*.parts.json"))
        if not found:
            raise RuntimeError(f"no *.parts.json inside {path}")
        path = found[0]
    elif not path.exists():
        guess = Path(str(path) + ".parts.json")
        if guess.exists():
            path = guess
        else:
            raise RuntimeError(f"manifest not found: {path}")
    return path, json.loads(path.read_text(encoding="utf-8"))


def join_parts(manifest_path: Path, out: Path, verify: bool = True) -> Path:
    path, data = load_parts_manifest(manifest_path)
    parts = data.get("parts") or []
    if not parts:
        raise RuntimeError(f"{path} lists no parts")
    out.parent.mkdir(parents=True, exist_ok=True)
    sha = hashlib.sha256()
    written = 0
    with out.open("wb") as dst:
        for entry in parts:
            part = path.parent / entry["name"]
            if not part.exists():
                raise RuntimeError(f"missing part: {part}")
            payload = part.read_bytes()
            if verify and hashlib.sha256(payload).hexdigest() != entry["sha256"]:
                raise RuntimeError(f"checksum mismatch in {part.name}")
            dst.write(payload)
            sha.update(payload)
            written += len(payload)
    if verify:
        if written != data.get("size"):
            raise RuntimeError(f"size mismatch: {written} != {data.get('size')}")
        if sha.hexdigest() != data.get("sha256"):
            raise RuntimeError("reassembled archive does not match the recorded sha256")
    return out


def cmd_split(args) -> int:
    path = Path(args.archive)
    if not path.exists():
        Color.err(f"no such archive: {path}")
        return 1
    part_bytes = int(args.size * 1024 * 1024)
    total = path.stat().st_size
    Color.head("Splitting bundle")
    print(f"  archive  : {path}  {human(total)}")
    if total <= part_bytes and not args.force:
        Color.ok(f"fits in one {args.size:g} MiB part - nothing to split")
        return 0
    entries, manifest_path = split_archive(path, part_bytes)
    Color.ok(f"{len(entries)} parts of <= {args.size:g} MiB  ({manifest_path.name})")
    for entry in entries:
        print(f"    {entry['name']:<58} {human(entry['size'])}")
    print()
    print("  Commit the parts, not the archive (dist/ is gitignored -> -f):")
    print(f"    git add -f {path.name}.part-* {manifest_path.name}")
    print()
    print("  On the VM:")
    print(f"    python3 tools/fetch/fetch_deps.py join {manifest_path.name} --out /tmp/bundle.zip")
    print("    unzip /tmp/bundle.zip -d ~/arena.libs")
    print(f"    # or: cat {path.name}.part-* > /tmp/bundle.zip")
    return 0


def cmd_join(args) -> int:
    manifest = Path(args.manifest)
    try:
        path, data = load_parts_manifest(manifest)
    except RuntimeError as exc:
        Color.err(str(exc))
        return 1
    out = Path(args.out) if args.out else path.with_name(data["archive"])
    Color.head("Reassembling bundle")
    print(f"  parts    : {len(data.get('parts', []))} next to {path.name}")
    print(f"  archive  : {data.get('archive')}  {human(data.get('size', 0))}")
    try:
        join_parts(path, out, verify=args.verify)
    except RuntimeError as exc:
        Color.err(str(exc))
        return 1
    Color.ok(f"{out}  {human(out.stat().st_size)}")
    print(f"  sha256 : {sha256_file(out)}")
    print()
    print("  Next:")
    print(f"    unzip {out.name} -d ~/arena.libs")
    print("    cd ~/arena.libs && sudo scripts/bootstrap.sh && scripts/verify.sh")
    return 0


def cmd_bundle(args) -> int:
    out_dir = Path(args.out) if args.out else REPO_ROOT / "dist"
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    target = out_dir / f"arena-libs-bundle-{stamp}.zip"

    prune_sources()
    Color.head("Building bundle")
    files = []
    # Everything `scripts/verify.sh` and `scripts/bootstrap.sh` touch must be in
    # the archive, otherwise "unzip then verify" fails on a fresh VM.
    generated = ("examples/rust-offline/vendor", "examples/rust-offline/target",
                 "examples/rust-offline/.cargo", "dist")
    for base in (VENDOR, MANIFEST, REPO_ROOT / "scripts", REPO_ROOT / "tools",
                 REPO_ROOT / "examples", REPO_ROOT / "docs"):
        if not base.exists():
            continue
        for path in base.rglob("*"):
            if not path.is_file() or path.suffix == ".pyc":
                continue
            if "__pycache__" in path.parts:
                continue
            rel = path.relative_to(REPO_ROOT).as_posix()
            if any(rel == d or rel.startswith(d + "/") for d in generated):
                continue
            files.append(path)
    for name in ("README.md", "README.ru.md", "AGENTS.md", "Makefile", ".gitattributes"):
        path = REPO_ROOT / name
        if path.is_file():
            files.append(path)

    dropped: list[tuple[str, int]] = []
    if getattr(args, "lean", False):
        kept: list[Path] = []
        for path in files:
            rel = path.relative_to(REPO_ROOT).as_posix()
            lean_skip = (
                rel.startswith("vendor/toolchains/rust-pypi/")          # PyPI on the VM
                or (rel.startswith("vendor/toolchains/rustc-")
                    and rel.endswith(".tar.xz"))                        # sealed, no libstd
            )
            if lean_skip:
                dropped.append((rel, path.stat().st_size))
            else:
                kept.append(path)
        files = kept

    Color.info(f"{len(files)} files, this takes a moment")
    if dropped:
        dropped_bytes = sum(size for _, size in dropped)
        Color.ok(f"lean: leaving out {human(dropped_bytes)} the VM can fetch itself")
        shown = dropped[:5]
        for rel, size in shown:
            print(f"    {rel:<62} {human(size)}")
        rest = len(dropped) - len(shown)
        if rest > 0:
            print(f"    ... and {rest} more file(s)")
        print("    Rust is then installed by bootstrap.sh from PyPI "
              "(install-rust.sh --source pypi --download)")
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for path in files:
            arc = path.relative_to(REPO_ROOT).as_posix()
            # Files unpacked from .crate archives carry a 1970 mtime, and zip
            # cannot store dates before 1980 - clamp, and keep the exec bit so
            # scripts/*.sh stay runnable after unzip.
            stat = path.stat()
            when = max(stat.st_mtime, 315532800.0)          # 1980-01-01
            info = zipfile.ZipInfo(arc, time.localtime(when)[:6])
            info.compress_type = zipfile.ZIP_DEFLATED
            mode = 0o755 if stat.st_mode & 0o111 else 0o644
            info.external_attr = (0o100000 | mode) << 16
            with open(path, "rb") as src, zf.open(info, "w") as dst:
                shutil.copyfileobj(src, dst)
        lean_note = ""
        if dropped:
            lean_note = ("This is a lean bundle: the Rust wheels and the sealed rustc\n"
                         "tarball were left out on purpose. bootstrap.sh downloads the\n"
                         "wheels from PyPI (pypi.org is reachable from the VM); keep\n"
                         "them in the archive only for an offline target.")
        zf.writestr("BUNDLE-INFO.txt", textwrap.dedent(f"""\
            arena.libs bundle
            created : {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}
            host    : {sys.platform}
            files   : {len(files)}

            Install on the arena.ai VM:
              unzip {target.name} -d /path/to/arena.libs
              cd /path/to/arena.libs && sudo scripts/bootstrap.sh && scripts/verify.sh
              sudo scripts/gen-manifest.sh    # records the new .deb checksums

            Move it with the arena.ai file panel or scp - NOT as a GitHub release
            asset: the VM cannot reach release-assets.githubusercontent.com.
            {lean_note}
            """))

    digest = sha256_file(target)
    (out_dir / f"{target.name}.sha256").write_text(f"{digest}  {target.name}\n", encoding="utf-8")
    Color.ok(f"{target}  {human(target.stat().st_size)}")
    print(f"  sha256 : {digest}")
    print()

    split_mb = float(getattr(args, "split", 0) or 0)
    parts: list[dict] = []
    manifest_path = None
    if split_mb > 0 and target.stat().st_size > int(split_mb * 1024 * 1024):
        parts, manifest_path = split_archive(target, int(split_mb * 1024 * 1024))
        Color.ok(f"split into {len(parts)} parts of <= {split_mb:g} MiB "
                 f"({manifest_path.name})")
        for entry in parts:
            print(f"    {entry['name']:<58} {human(entry['size'])}")
        print()
        print("  Transport by git works now: every part is under GitHub's 100 MB")
        print("  per-file limit. Commit the parts and the .parts.json:")
        print(f"    git add -f {target.name}.part-* {manifest_path.name}   # dist/ is gitignored")
        print("  then on the VM:")
        print("    git clone <repo> /tmp/transfer && cd /tmp/transfer")
        print(f"    python3 tools/fetch/fetch_deps.py join {manifest_path.name} --out /tmp/bundle.zip")
        print(f"    # parts only? cat {target.name}.part-* > /tmp/bundle.zip")
        print()
        print(f"  The whole archive is still here ({target.name}) for a direct upload.")
        print()
    elif target.stat().st_size > GITHUB_FILE_LIMIT:
        Color.warn(f"this archive is {human(target.stat().st_size)} - larger than GitHub's "
                   f"100 MB per-file limit")
        Color.info("re-run with --split 95 to get committable parts "
                   "(or use the file panel / scp)")
        print()
    print("  Carry it to the VM - any of these works:")
    print("    * upload it in the arena.ai chat/file panel (it lands in the workspace)")
    print("    * scp/sftp it from this machine")
    print("    * push it to a repository the VM can `git clone`")
    print("  NOT via a GitHub release asset: release-assets.githubusercontent.com is")
    print("  blocked on the VM, so `gh release download` fails there even though the")
    print("  upload itself succeeds.")
    print()
    print("  On the VM:")
    if parts and manifest_path is not None:
        print(f"    python3 tools/fetch/fetch_deps.py join {manifest_path.name} --out /tmp/bundle.zip")
        print("    unzip /tmp/bundle.zip -d ~/arena.libs")
    else:
        print(f"    unzip {target.name} -d ~/arena.libs")
        print(f"    # no unzip? python3 -m zipfile -e {target.name} ~/arena.libs")
    print("    cd ~/arena.libs")
    print("    sudo ./scripts/bootstrap.sh")
    print("    ./scripts/verify.sh")
    print("    sudo ./scripts/gen-manifest.sh   # records checksums of the new .deb files")
    return 0


def cmd_doctor(args) -> int:
    Color.head("Fetcher self-check")
    print(f"  python      : {sys.version.split()[0]} ({sys.platform})")
    print(f"  repository  : {REPO_ROOT}")
    print(f"  vendor/deb  : {DEB_DIR.exists()} ({len(list(DEB_DIR.glob('*.deb'))) if DEB_DIR.exists() else 0} files)")
    print(f"  toolchains  : {len(list(TOOLCHAIN_DIR.glob('*'))) if TOOLCHAIN_DIR.exists() else 0} artifacts")
    print(f"  crates      : {len(list(CRATE_DIR.glob('*.crate'))) if CRATE_DIR.exists() else 0} archives")
    print(f"  spec        : {SPEC_PATH.name if SPEC_PATH.exists() else 'built-in defaults'}")
    base = BaseImage.load()
    print(f"  base image  : {len(base.packages)} packages known")
    print()
    Color.info("checking hosts reachable from this machine")
    hosts = {
        "deb mirror": f"{MIRROR_PRESETS['snapshot']}/dists/bookworm/Release",
        "security":   "https://security.debian.org/debian-security/dists/bookworm-security/Release",
        "crates.io":  "https://static.crates.io/crates/cfg-if/cfg-if-1.0.0.crate",
        "rust-lang":  "https://static.rust-lang.org/dist/channel-rust-stable.toml",
        "pypi":       "https://pypi.org/pypi/arena-rust-toolchain/json",
        "github":     "https://api.github.com/repos/Ulyanique/arena.crates",
    }
    failures = 0
    for label, url in hosts.items():
        try:
            data = http_get(url, timeout=45)
            print(f"  {label:<12} reachable ({len(data)} bytes)")
        except RuntimeError as exc:
            failures += 1
            print(f"  {label:<12} FAILED: {exc}")
    print()
    if failures:
        Color.warn(f"{failures} host(s) unreachable - some commands will fail")
    else:
        Color.ok("this machine can fetch everything the VM needs")
    return 0


def locate_artifact(filename: str) -> Path | None:
    candidates = [
        DEB_DIR / filename, TOOLCHAIN_DIR / filename, CRATE_DIR / filename,
        TOOLCHAIN_DIR / "rust-pypi" / filename, VENDOR / filename,
    ]
    found = next((c for c in candidates if c.exists()), None)
    if found is not None:
        return found
    stack_dir = VENDOR / "stacks"
    if stack_dir.is_dir():
        for sub in stack_dir.iterdir():
            cand = sub / filename
            if cand.is_file():
                return cand
    return None


def prune_sources(*, quiet: bool = False) -> int:
    """Drop provenance entries whose file is gone (deleted pins, replaced versions)."""
    with _SOURCES_LOCK:
        if not SOURCES_JSON.exists():
            return 0
        try:
            data = json.loads(SOURCES_JSON.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            return 0
        keep = {name: entry for name, entry in data.items() if locate_artifact(name)}
        dropped = len(data) - len(keep)
        if dropped:
            _write_sources_atomic(keep)
            if not quiet:
                Color.info(f"pruned {dropped} stale provenance entr"
                           f"{'y' if dropped == 1 else 'ies'} from sources.json")
        return dropped


def cmd_verify(args) -> int:
    Color.head("Verifying fetched artifacts")
    prune_sources()
    problems = 0
    if SOURCES_JSON.exists():
        data = json.loads(SOURCES_JSON.read_text(encoding="utf-8"))
        for filename, entry in sorted(data.items()):
            path = locate_artifact(filename)
            if path is None:
                Color.warn(f"missing: {filename}")
                problems += 1
                continue
            if entry.get("sha256") and sha256_file(path) != entry["sha256"]:
                Color.err(f"checksum mismatch: {path}")
                problems += 1
        print(f"  recorded artifacts: {len(data)}")
    else:
        Color.warn("manifest/sources.json does not exist yet - nothing to verify")

    # Cargo.lock cross-check, if one was passed
    if args.lock:
        lock = Path(args.lock)
        packages = [p for p in parse_cargo_lock(lock)
                    if p.get("source", "").startswith("registry+")]
        missing = [p for p in packages
                   if not (CRATE_DIR / f"{p['name']}-{p['version']}.crate").exists()]
        print(f"  lockfile crates   : {len(packages)}, missing {len(missing)}")
        for pkg in missing[:20]:
            Color.err(f"missing crate: {pkg['name']} {pkg['version']}")
        problems += len(missing)

    if problems:
        Color.err(f"{problems} problem(s) found")
        return 1
    Color.ok("everything checks out")
    return 0


def cmd_selftest(args) -> int:
    """Resolver tests that need no network - safe to run anywhere."""
    Color.head("Resolver self-test")

    fixture = textwrap.dedent("""\
        Package: libfoo
        Version: 1:2.3-1
        Architecture: amd64
        Depends: libbar (>= 1.0), libmissing | libbaz
        Provides: libfoo-abi (= 1:2.3)
        Filename: pool/main/libf/libfoo/libfoo_2.3-1_amd64.deb
        SHA256: 1111
        Size: 100

        Package: libbar
        Version: 1.2-3
        Architecture: amd64
        Filename: pool/main/libb/libbar/libbar_1.2-3_amd64.deb
        SHA256: 2222
        Size: 200

        Package: libbaz
        Version: 4.0-1
        Architecture: all
        Depends: libfoo
        Filename: pool/main/libb/libbaz/libbaz_4.0-1_all.deb
        SHA256: 3333
        Size: 300
        """)

    checks = []

    def check(name, condition):
        checks.append((name, bool(condition)))
        print(f"  {'PASS' if condition else 'FAIL'}  {name}")

    check("version 1:2.3-1 == 1:2.3-1", version_compare("1:2.3-1", "1:2.3-1") == 0)
    check("version 1.10 > 1.9", version_compare("1.10", "1.9") > 0)
    check("version 1.0~rc1 < 1.0", version_compare("1.0~rc1", "1.0") < 0)
    check("version 2.4.114-1+b1 >= 2.4.108", version_satisfies("2.4.114-1+b1", ">=", "2.4.108"))
    check("version 1:1.2.13 != 1.2.13", version_compare("1:1.2.13", "1.2.13") != 0)

    index = DebIndex()
    index.parse(fixture, "fixture")
    check("index parses 3 stanzas", len(index.by_name) == 3)
    check("Provides indexed", "libfoo-abi" in index.by_provides)

    # Alternative dependency: libmissing | libbaz.
    # If the base image already provides libmissing, libbaz must NOT be pulled.
    base = BaseImage({"libmissing": ""})
    selected, missing = index.resolve(["libfoo"], base, "amd64")
    names = {s.name for s in selected}
    check("base image satisfies an alternative -> no extra download",
          names == {"libfoo", "libbar"} and not missing)

    # Without it, the second alternative must be pulled instead.
    selected, missing = index.resolve(["libfoo"], BaseImage(), "amd64")
    names = {s.name for s in selected}
    check("alternative resolved from the index when base lacks it",
          names == {"libfoo", "libbar", "libbaz"} and not missing)
    check("dependency cycle terminates (libbaz -> libfoo)",
          sum(1 for s in selected if s.name == "libfoo") == 1)

    # Version pins: a too-new requirement must not be silently satisfied.
    selected, missing = index.resolve(["libbar (>= 9.0)"], BaseImage(), "amd64")
    check("unsatisfiable version pin is reported", not selected and missing)

    # Provides: requesting a virtual name resolves to the provider.
    selected, missing = index.resolve(["libfoo-abi"], BaseImage(), "amd64")
    check("Provides are honoured", "libfoo" in {s.name for s in selected})

    # Unknown package -> reported, not silently dropped.
    selected, missing = index.resolve(["no-such-package"], BaseImage(), "amd64")
    check("unknown package reported as missing", not selected and missing)

    # load_mirror must build one URL per component and parse what comes back.
    # Regression guard: the f-strings once referenced an undefined 'comp', which
    # made every `debs` run die with a NameError before touching the network.
    import gzip as _gzip
    seen_urls: list[str] = []

    def _fake_get(url, *a, **k):
        seen_urls.append(url)
        body = _gzip.compress(
            b"Package: zzz\nVersion: 1\nArchitecture: amd64\n"
            b"Filename: pool/z/zzz/zzz_1_amd64.deb\nSize: 1\n\n", 9)
        return body

    real_get = http_get
    globals()["http_get"] = _fake_get
    try:
        mirror_index = DebIndex()
        mirror_index.load_mirror("https://m/debian", "https://m/debian-security",
                                 "bookworm", "amd64",
                                 components=("main", "contrib"), quiet=True)
    finally:
        globals()["http_get"] = real_get

    check("load_mirror requests 3 URLs per component",
          len(seen_urls) == 6 and all("/binary-amd64/" in u for u in seen_urls))
    check("load_mirror covers every component",
          any("/contrib/" in u for u in seen_urls) and any("/main/" in u for u in seen_urls))
    check("load_mirror parses the downloaded index", "zzz" in mirror_index.by_name)

    # split/join round trip: this is how a >100 MB bundle reaches the VM by git.
    import tempfile as _tempfile
    with _tempfile.TemporaryDirectory() as tmp:
        blob = bytes((i * 37) % 251 for i in range(5000))
        whole = Path(tmp) / "example.zip"
        whole.write_bytes(blob)
        entries, manifest_path = split_archive(whole, 1024)
        check("split produces ceil(size/part) parts", len(entries) == 5)
        check("split writes a per-part sha256",
              all(len(e["sha256"]) == 64 for e in entries))
        rebuilt = Path(tmp) / "rebuilt.zip"
        join_parts(manifest_path, rebuilt)
        check("join restores the original bytes", rebuilt.read_bytes() == blob)
        try:
            bad = Path(tmp) / entries[0]["name"]
            bad.write_bytes(b"x" * 1024)
            join_parts(manifest_path, Path(tmp) / "bad.zip")
            check("join rejects a corrupted part", False)
        except RuntimeError:
            check("join rejects a corrupted part", True)

    spec_loaded = load_spec()
    defaults = spec_loaded.get("default_profiles", [])
    check("default_profiles includes debug", "debug" in defaults and "cpp-base" in defaults)
    default_roots = expand_profiles(spec_loaded, ["default"])
    check("default profile expands cleanly without duplicates",
          "gdb" in default_roots and "libx11-dev" in default_roots
          and len(default_roots) == len(set(default_roots)))

    sec_stanza = Stanza({
        "Package": "libssl-dev",
        "Filename": "pool/updates/main/o/openssl/libssl-dev_3.0.20-1~deb12u2_amd64.deb",
        "_origin": f"{SECURITY_PRESETS['snapshot']}/dists/bookworm-security/main/binary-amd64/Packages.xz",
    })
    main_stanza = Stanza({
        "Package": "libgtk-3-dev",
        "Filename": "pool/main/g/gtk+3.0/libgtk-3-dev_3.24.38-2~deb12u3_amd64.deb",
        "_origin": f"{MIRROR_PRESETS['snapshot']}/dists/bookworm/main/binary-amd64/Packages.xz",
    })
    fake_args = argparse.Namespace(mirror="snapshot")
    check("_pool_base routes security updates to debian-security",
          _pool_base(fake_args, sec_stanza) == SECURITY_PRESETS["snapshot"]
          and _pool_base(fake_args, main_stanza) == MIRROR_PRESETS["snapshot"])

    with tempfile.TemporaryDirectory() as tmpdir:
        saved = (globals()["MANIFEST"], globals()["SOURCES_JSON"])
        try:
            tmanifest = Path(tmpdir)
            tsources = tmanifest / "sources.json"
            globals()["MANIFEST"] = tmanifest
            globals()["SOURCES_JSON"] = tsources
            with concurrent.futures.ThreadPoolExecutor(max_workers=8) as tpool:
                list(tpool.map(
                    lambda i: record_source(f"pkg-{i}.deb", url=f"https://example/{i}",
                                            sha256="a" * 64, size=i, kind="deb"),
                    range(24),
                ))
            written = json.loads(tsources.read_text(encoding="utf-8"))
            check("record_source is thread-safe under parallel workers", len(written) == 24)
        finally:
            globals()["MANIFEST"], globals()["SOURCES_JSON"] = saved

    failed = [name for name, ok in checks if not ok]
    print()
    if failed:
        Color.err(f"{len(failed)} of {len(checks)} checks failed")
        return 1
    Color.ok(f"{len(checks)} checks passed")
    return 0


def cmd_profiles(args) -> int:
    spec = load_spec()
    Color.head("Available profiles")
    for name, packages in sorted(spec.get("profiles", {}).items()):
        if name == "full":
            continue
        preview = ", ".join(packages[:4])
        more = f" (+{len(packages) - 4} more)" if len(packages) > 4 else ""
        print(f"  {name:<10} {preview}{more}")
    defaults = spec.get("default_profiles", DEFAULT_SPEC["default_profiles"])
    print(f"  {'default':<10} {', '.join(defaults)} (fetch-all.ps1 default)")
    print("  full       union of all of the above")
    rust = spec.get("rust", {})
    print(f"\n  rust       {rust.get('version')} components: "
          f"{', '.join(rust.get('components', []))}")
    print(f"  crates     sources: {', '.join(spec.get('crates', {}).get('sources', []))}")
    print(f"\n  spec file  {SPEC_PATH} (edit it to add versions/packages)")
    return 0


# ---------------------------------------------------------------------------
# entry point
# ---------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="fetch_deps.py",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description="Download everything the arena.ai VM needs but cannot fetch itself.",
        epilog=textwrap.dedent("""\
            examples (Windows PowerShell):
              py -3 tools\\fetch\\fetch_deps.py doctor
              py -3 tools\\fetch\\fetch_deps.py profiles
              py -3 tools\\fetch\\fetch_deps.py debs --profile cpp-gui --dry-run
              py -3 tools\\fetch\\fetch_deps.py debs --add libxpm4 libsm6 x11-utils
              py -3 tools\\fetch\\fetch_deps.py rust --version 1.97.0
              py -3 tools\\fetch\\fetch_deps.py crates --lock C:\\work\\app\\Cargo.lock
              py -3 tools\\fetch\\fetch_deps.py bundle
              py -3 tools\\fetch\\fetch_deps.py bundle --split 95
              py -3 tools\\fetch\\fetch_deps.py join dist\\*.parts.json --out C:\\tmp\\bundle.zip
            """),
    )
    sub = parser.add_subparsers(dest="command", required=False)

    p = sub.add_parser("debs", help="resolve + download a Debian package closure")
    p.add_argument("--profile", action="append", default=[],
                   help="profile name from spec.json (repeatable)")
    p.add_argument("--add", nargs="*", action="extend", default=[],
                   help="extra package names (repeatable)")
    p.add_argument("--mirror", default="snapshot",
                   help=f"mirror preset or base URL (default snapshot = {DEFAULT_SNAPSHOT})")
    p.add_argument("--suite", default=DEFAULT_SUITE)
    p.add_argument("--arch", default=DEFAULT_ARCH)
    p.add_argument("--pool-url", default="", help="override the download base URL")
    p.add_argument("--base-image-file", default=str(BASE_IMAGE_LIST))
    p.add_argument("--no-base-image", action="store_true",
                   help="ignore what the VM already has (fetches everything)")
    p.add_argument("--index-file", action="append", default=[],
                   help="use a local Packages file instead of the network")
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(func=cmd_debs)

    p = sub.add_parser("rust", help="download the Rust toolchain")
    p.add_argument("--version", default="", help="e.g. 1.97.0 (default from spec.json)")
    p.add_argument("--target", default="", help="e.g. x86_64-unknown-linux-gnu")
    p.add_argument("--components", default="",
                   help="comma separated: rustc,cargo,rust-std,clippy,rustfmt")
    p.add_argument("--source", choices=["rust-lang", "pypi"], default="rust-lang")
    p.set_defaults(func=cmd_rust)

    p = sub.add_parser("crates", help="download .crate files for a Cargo.lock")
    p.add_argument("--lock", required=True)
    p.add_argument("--source", choices=["crates.io", "arena"], default="crates.io")
    p.add_argument("--arena-repo", default="")
    p.add_argument("--no-arena-fallback", dest="allow_arena_fallback",
                   action="store_false", default=True)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(func=cmd_crates)

    p = sub.add_parser("github", help="download release assets from a GitHub repo")
    p.add_argument("--repo", required=True, help="owner/name")
    p.add_argument("--tag", required=True)
    p.add_argument("--pattern", action="append", default=[],
                   help="glob for asset names, repeatable (default: all)")
    p.add_argument("--out", default="")
    p.set_defaults(func=cmd_github)

    p = sub.add_parser("stacks", help="download language runtimes the VM cannot reach")
    p.add_argument("--name", action="append", default=[],
                   help="runtime from spec.json: go, jdk, dotnet, php, devtools")
    p.add_argument("--all", action="store_true")
    p.add_argument("--list", action="store_true")
    p.set_defaults(func=cmd_stacks)

    p = sub.add_parser("url", help="download arbitrary URLs into vendor/stacks/manual")
    p.add_argument("urls", nargs="+")
    p.add_argument("--name", default="", help="output filename (single URL only)")
    p.add_argument("--out", default="", help="output directory")
    p.add_argument("--kind", default="manual", help="provenance label")
    p.set_defaults(func=cmd_url)

    p = sub.add_parser("bundle", help="zip vendor/ for transport to the VM")
    p.add_argument("--out", default="")
    p.add_argument("--split", type=float, default=0.0, metavar="MIB",
                   help="also split into parts of at most MIB (GitHub rejects "
                        "files over 100 MB, so 95 is a safe value)")
    p.add_argument("--lean", action="store_true",
                   help="leave out the Rust wheels and the sealed rustc tarball - "
                        "the VM installs Rust from PyPI (saves ~360 MB)")
    p.set_defaults(func=cmd_bundle)

    p = sub.add_parser("split", help="cut an existing bundle into committable parts")
    p.add_argument("archive", help="the .zip produced by `bundle`")
    p.add_argument("--size", type=float, default=95.0, metavar="MIB",
                   help="max size of one part (default 95, under GitHub's 100 MB)")
    p.add_argument("--force", action="store_true",
                   help="split even when the archive already fits in one part")
    p.set_defaults(func=cmd_split)

    p = sub.add_parser("join", help="reassemble a bundle split with --split")
    p.add_argument("manifest", help="*.parts.json, its directory, or the archive name")
    p.add_argument("--out", default="", help="where to write the archive")
    p.add_argument("--no-verify", dest="verify", action="store_false", default=True,
                   help="skip per-part and whole-archive checksum checks")
    p.set_defaults(func=cmd_join)

    p = sub.add_parser("verify", help="re-check checksums of fetched artifacts")
    p.add_argument("--lock", default="")
    p.set_defaults(func=cmd_verify)

    p = sub.add_parser("doctor", help="self-check and host reachability")
    p.set_defaults(func=cmd_doctor)

    p = sub.add_parser("profiles", help="list profiles from spec.json")
    p.set_defaults(func=cmd_profiles)

    p = sub.add_parser("selftest", help="offline resolver tests")
    p.set_defaults(func=cmd_selftest)

    args = parser.parse_args(argv)
    if not getattr(args, "func", None):
        parser.print_help()
        return 0
    try:
        return args.func(args)
    except KeyboardInterrupt:
        Color.err("interrupted")
        return 130


if __name__ == "__main__":
    sys.exit(main())
