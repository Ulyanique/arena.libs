#!/usr/bin/env python3
"""Install the Rust toolchain from the split `arena-rust-toolchain` PyPI wheels.

Why this exists
---------------
`pip install "arena-rust-toolchain[all]"` looks like a one-liner, but the
upstream installer (`arena_rust_toolchain._install`) has two problems on a
fresh arena.ai VM:

  1. it hardcodes data1..data4 while the release only publishes data1..data3,
     so `import arena_rust_toolchain_data4` raises ImportError;
  2. it shells out to an external `zstd` binary that is not in the base image.

This script does the same job without either dependency:

  * reads `part_1, part_2, ...` straight out of the wheels with `zipfile`
    (no pip install, no site-packages surgery);
  * decompresses the concatenated tar.zst with libzstd through `ctypes`
    (`libzstd.so.1` is already in the base image), falling back to the
    `zstandard` module or the `zstd` binary if they exist;
  * extracts with `tarfile` and symlinks rustc/cargo/clippy/rustfmt.

Usage
-----
    python3 tools/rust_toolchain.py info  --wheels vendor/toolchains/rust-pypi
    python3 tools/rust_toolchain.py install --wheels vendor/toolchains/rust-pypi \
                                            --prefix /opt/arena/libs/rust

    # or from an existing venv:
    python3 tools/rust_toolchain.py install --site-packages /opt/arena/libs/pytools

Exit codes: 0 ok, 1 failure, 2 bad usage.
"""

from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import os
import re
import shutil
import sys
import tarfile
import time
import zipfile
from pathlib import Path

ZSTD_CHUNK = 1 << 20


# ---------------------------------------------------------------------------
# zstd decompression without external binaries
# ---------------------------------------------------------------------------
class ZstdError(RuntimeError):
    pass


def _load_libzstd():
    for name in ("libzstd.so.1", "libzstd.so", "libzstd.dylib", "zstd.dll", "libzstd.1.dylib"):
        try:
            return ctypes.CDLL(name)
        except OSError:
            continue
    found = ctypes.util.find_library("zstd")
    if found:
        try:
            return ctypes.CDLL(found)
        except OSError:
            pass
    return None


def zstd_decompress_stream(src, dst) -> int:
    """Decompress a zstd stream using libzstd via ctypes. Returns bytes written."""
    lib = _load_libzstd()
    if lib is None:
        raise ZstdError("libzstd not found (install zstandard or the zstd binary)")

    lib.ZSTD_createDStream.restype = ctypes.c_void_p
    lib.ZSTD_freeDStream.argtypes = [ctypes.c_void_p]
    lib.ZSTD_initDStream.argtypes = [ctypes.c_void_p]
    lib.ZSTD_initDStream.restype = ctypes.c_size_t
    lib.ZSTD_decompressStream.argtypes = [
        ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
    lib.ZSTD_decompressStream.restype = ctypes.c_size_t
    lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
    lib.ZSTD_isError.restype = ctypes.c_uint
    lib.ZSTD_getErrorName.argtypes = [ctypes.c_size_t]
    lib.ZSTD_getErrorName.restype = ctypes.c_char_p

    class Buf(ctypes.Structure):
        _fields_ = [("dst", ctypes.c_void_p), ("size", ctypes.c_size_t),
                    ("pos", ctypes.c_size_t)]

    dstream = lib.ZSTD_createDStream()
    if not dstream:
        raise ZstdError("ZSTD_createDStream failed")
    try:
        rc = lib.ZSTD_initDStream(dstream)
        if lib.ZSTD_isError(rc):
            raise ZstdError(lib.ZSTD_getErrorName(rc).decode())

        out_buf = ctypes.create_string_buffer(ZSTD_CHUNK * 4)
        out_struct = Buf(ctypes.cast(out_buf, ctypes.c_void_p), len(out_buf), 0)
        total = 0

        while True:
            chunk = src.read(ZSTD_CHUNK)
            if not chunk:
                break
            in_buf = ctypes.create_string_buffer(chunk, len(chunk))
            in_struct = Buf(ctypes.cast(in_buf, ctypes.c_void_p), len(chunk), 0)
            while in_struct.pos < in_struct.size:
                out_struct.pos = 0
                rc = lib.ZSTD_decompressStream(
                    dstream,
                    ctypes.byref(out_struct),
                    ctypes.byref(in_struct),
                )
                if lib.ZSTD_isError(rc):
                    raise ZstdError(lib.ZSTD_getErrorName(rc).decode())
                if out_struct.pos:
                    dst.write(ctypes.string_at(out_buf, out_struct.pos))
                    total += out_struct.pos
        return total
    finally:
        lib.ZSTD_freeDStream(dstream)


def decompress_stream(src, dst) -> str:
    """Decompress with whatever is available; returns the method used."""
    try:
        import zstandard  # type: ignore
    except ImportError:
        zstandard = None

    if zstandard is not None:
        decomp = zstandard.ZstdDecompressor()
        with decomp.stream_reader(src) as reader:
            shutil.copyfileobj(reader, dst, ZSTD_CHUNK)
        return "python-zstandard"

    try:
        zstd_decompress_stream(src, dst)
        return "ctypes/libzstd"
    except ZstdError:
        pass

    binary = shutil.which("zstd") or shutil.which("unzstd")
    if binary:
        import subprocess
        src.seek(0)
        with tempfile_copy(src) as tmp:
            subprocess.run([binary, "-d", "-c", str(tmp)], check=True, stdout=dst)
        return "zstd-binary"

    raise ZstdError(
        "no zstd decoder available: need libzstd.so.1, the zstandard module, "
        "or a zstd executable"
    )


class tempfile_copy:
    """Context manager that materialises a binary stream into a temp file."""

    def __init__(self, stream):
        self.stream = stream
        self.path = None

    def __enter__(self):
        import tempfile
        fd, name = tempfile.mkstemp(suffix=".zst")
        os.close(fd)
        with open(name, "wb") as fh:
            shutil.copyfileobj(self.stream, fh, ZSTD_CHUNK)
        self.path = name
        return Path(name)

    def __exit__(self, *exc):
        if self.path:
            Path(self.path).unlink(missing_ok=True)
        return False


# ---------------------------------------------------------------------------
# wheel payload discovery
# ---------------------------------------------------------------------------
PART_RE = re.compile(r"part[_-]?(\d+)$")


def _part_index(name: str) -> int:
    match = PART_RE.search(Path(name).stem)
    return int(match.group(1)) if match else 10 ** 6


def collect_from_wheels(wheel_dir: Path) -> list[tuple[Path, str, int]]:
    """Return [(wheel_path, member_name, part_index)] sorted by part index."""
    wheels = sorted(wheel_dir.glob("*.whl"))
    if not wheels:
        raise SystemExit(f"no wheels in {wheel_dir}")
    parts: list[tuple[Path, str, int]] = []
    for wheel in wheels:
        try:
            with zipfile.ZipFile(wheel) as zf:
                for member in zf.namelist():
                    base = Path(member).name
                    if zf.getinfo(member).file_size and (
                            PART_RE.search(base) or base in ("toolchain.tar.zst",)):
                        parts.append((wheel, member, _part_index(base)))
        except zipfile.BadZipFile:
            print(f"warn not a wheel: {wheel}", file=sys.stderr)
    parts.sort(key=lambda item: item[2])
    return parts


def collect_from_site_packages(root: Path) -> list[tuple[Path, str, int]]:
    """Return parts from an installed (pip) tree, e.g. .../site-packages."""
    parts: list[tuple[Path, str, int]] = []
    for data_dir in sorted(root.glob("arena_rust_toolchain_data*")):
        if not data_dir.is_dir():
            continue
        for item in sorted(p for p in data_dir.iterdir() if p.is_file()
                           and not p.name.startswith("_")):
            parts.append((data_dir, item.name, _part_index(item.name)))
    parts.sort(key=lambda item: item[2])
    return parts


def stream_parts(parts: list[tuple[Path, str, int]], dst):
    """Concatenate all parts into dst (a binary file object)."""
    total = 0
    for container, member, _ in parts:
        if container.is_dir():
            with open(container / member, "rb") as src:
                shutil.copyfileobj(src, dst, ZSTD_CHUNK)
                total += (container / member).stat().st_size
        else:
            with zipfile.ZipFile(container) as zf, zf.open(member) as src:
                shutil.copyfileobj(src, dst, ZSTD_CHUNK)
                total += zf.getinfo(member).file_size
    return total


# ---------------------------------------------------------------------------
# install
# ---------------------------------------------------------------------------
def find_toolchain_root(prefix: Path) -> Path | None:
    candidates = [prefix / "prefix"]
    candidates += sorted(p for p in prefix.glob("rust-*") if p.is_dir())
    candidates += [prefix]
    for candidate in candidates:
        if (candidate / "bin" / "rustc").exists() or (candidate / "bin" / "rustc.exe").exists():
            return candidate
    return None


def install(parts: list[tuple[Path, str, int]], prefix: Path, *, keep_archive=False,
            verbose=True) -> Path:
    prefix = prefix.expanduser()
    prefix.mkdir(parents=True, exist_ok=True)

    archive = prefix / "_toolchain.tar.zst"
    started = time.time()
    if verbose:
        print(f"==> concatenating {len(parts)} part(s) -> {archive.name}", file=sys.stderr)
    with open(archive, "wb") as out:
        payload = stream_parts(parts, out)
    if verbose:
        print(f"    combined {payload / (1 << 20):.1f} MiB", file=sys.stderr)

    if verbose:
        print("==> decompressing and extracting", file=sys.stderr)
    with open(archive, "rb") as src, tempfile_copy_stream() as tar_stream:
        method = decompress_stream(src, tar_stream)
        if verbose:
            print(f"    decoder: {method}", file=sys.stderr)
        tar_stream.seek(0)
        with tarfile.open(fileobj=tar_stream, mode="r|") as tar:
            # `filter=` only exists on newish Python; detect instead of guessing.
            import inspect
            if "filter" in inspect.signature(tar.extractall).parameters:
                tar.extractall(prefix, filter="data")
            else:
                tar.extractall(prefix)

    if not keep_archive:
        archive.unlink(missing_ok=True)

    root = find_toolchain_root(prefix)
    if root is None:
        raise SystemExit(f"extraction finished but no bin/rustc under {prefix}")
    if verbose:
        print(f" ok  toolchain root: {root} ({time.time() - started:.1f}s)", file=sys.stderr)
    return root


class tempfile_copy_stream:
    """Spool decompressed bytes to a temp file so tarfile can stream them."""

    def __enter__(self):
        import tempfile
        self._fh = tempfile.TemporaryFile()
        return self._fh

    def __exit__(self, *exc):
        self._fh.close()
        return False


def link_binaries(root: Path, link_dir: Path, *, dry_run=False) -> list[str]:
    link_dir = link_dir.expanduser()
    targets = ["rustc", "cargo", "rustdoc", "clippy-driver", "cargo-clippy",
               "cargo-fmt", "rustfmt", "rust-gdb", "rust-lldb"]
    linked = []
    for name in targets:
        src = root / "bin" / name
        if not src.exists():
            continue
        dst = link_dir / name
        if dry_run:
            linked.append(f"{dst} -> {src}")
            continue
        try:
            if dst.is_symlink() or dst.exists():
                dst.unlink()
            dst.symlink_to(src)
            linked.append(f"{dst} -> {src}")
        except PermissionError:
            print(f"warn cannot write {dst} (need root); use {root}/bin in PATH",
                  file=sys.stderr)
    return linked


def cmd_info(args) -> int:
    if args.wheels:
        parts = collect_from_wheels(Path(args.wheels))
        container_kind = "wheels"
    elif args.site_packages:
        parts = collect_from_site_packages(Path(args.site_packages))
        container_kind = "site-packages"
    else:
        print("need --wheels DIR or --site-packages DIR", file=sys.stderr)
        return 2
    if not parts:
        print("no toolchain payload found", file=sys.stderr)
        return 1
    total = 0
    for container, member, index in parts:
        if container.is_dir():
            size = (container / member).stat().st_size
        else:
            with zipfile.ZipFile(container) as zf:
                size = zf.getinfo(member).file_size
        total += size
        print(f"  part {index:<3} {member:<24} {size / (1 << 20):8.1f} MiB   {container.name}")
    print(f"\n  {len(parts)} part(s), {total / (1 << 20):.1f} MiB "
          f"({container_kind}), zstd decoder: "
          f"{'libzstd' if _load_libzstd() else 'unavailable'}")
    return 0


def cmd_install(args) -> int:
    if args.wheels:
        parts = collect_from_wheels(Path(args.wheels))
    elif args.site_packages:
        parts = collect_from_site_packages(Path(args.site_packages))
    else:
        print("need --wheels DIR or --site-packages DIR", file=sys.stderr)
        return 2
    if not parts:
        print("no toolchain payload found", file=sys.stderr)
        return 1

    print(f"==> installing Rust from {len(parts)} part(s) into {args.prefix}",
          file=sys.stderr)
    root = install(parts, Path(args.prefix), keep_archive=args.keep_archive)
    print(f" ok  toolchain: {root}", file=sys.stderr)

    if args.link_dir:
        linked = link_binaries(root, Path(args.link_dir), dry_run=args.dry_run)
        for line in linked:
            print(f" ok  {line}", file=sys.stderr)

    rustc = root / "bin" / "rustc"
    cargo = root / "bin" / "cargo"
    if rustc.exists():
        print(f"    {rustc} --version")
    if cargo.exists():
        print(f"    {cargo} --version")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Install Rust from the split arena-rust-toolchain PyPI wheels "
                    "without pip, without data4 and without an external zstd binary.")
    sub = parser.add_subparsers(dest="command", required=True)

    for name, handler in (("install", cmd_install), ("info", cmd_info)):
        p = sub.add_parser(name)
        p.add_argument("--wheels", help="directory with arena_rust_toolchain*.whl")
        p.add_argument("--site-packages",
                       help="directory containing installed arena_rust_toolchain_data*")
        if name == "install":
            p.add_argument("--prefix", required=True, help="where to extract the toolchain")
            p.add_argument("--link-dir", help="directory to symlink rustc/cargo into")
            p.add_argument("--keep-archive", action="store_true")
            p.add_argument("--dry-run", action="store_true")
        p.set_defaults(func=handler)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
