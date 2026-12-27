#!/usr/bin/env python3
"""Decompress a .zst / .tar.zst file without an external `zstd` binary.

The base image has no `zstd` executable, but it does have libzstd.so.1 (the
`libzstd1` package), so this uses ctypes. Same technique as
tools/rust_toolchain.py, kept separate because shell scripts call it directly.

    python3 tools/zstd_decompress.py archive.tar.zst -          # to stdout
    python3 tools/zstd_decompress.py archive.tar.zst out.tar
    tar xf out.tar -C /opt/somewhere
"""

from __future__ import annotations

import ctypes
import ctypes.util
import shutil
import sys
from pathlib import Path

CHUNK = 1 << 20


def load_libzstd():
    for name in ("libzstd.so.1", "libzstd.so", "libzstd.1.dylib", "libzstd.dylib", "zstd.dll"):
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


def decompress(src, dst) -> int:
    lib = load_libzstd()
    if lib is None:
        raise SystemExit("libzstd not found (install libzstd1 or a zstd binary)")
    lib.ZSTD_createDStream.restype = ctypes.c_void_p
    lib.ZSTD_freeDStream.argtypes = [ctypes.c_void_p]
    lib.ZSTD_initDStream.argtypes = [ctypes.c_void_p]
    lib.ZSTD_initDStream.restype = ctypes.c_size_t
    lib.ZSTD_decompressStream.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
    lib.ZSTD_decompressStream.restype = ctypes.c_size_t
    lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
    lib.ZSTD_isError.restype = ctypes.c_uint
    lib.ZSTD_getErrorName.argtypes = [ctypes.c_size_t]
    lib.ZSTD_getErrorName.restype = ctypes.c_char_p

    class Buf(ctypes.Structure):
        _fields_ = [("dst", ctypes.c_void_p), ("size", ctypes.c_size_t),
                    ("pos", ctypes.c_size_t)]

    stream = lib.ZSTD_createDStream()
    if not stream:
        raise SystemExit("ZSTD_createDStream failed")
    written = 0
    try:
        rc = lib.ZSTD_initDStream(stream)
        if lib.ZSTD_isError(rc):
            raise SystemExit(lib.ZSTD_getErrorName(rc).decode())
        out_buf = ctypes.create_string_buffer(CHUNK * 4)
        out_struct = Buf(ctypes.cast(out_buf, ctypes.c_void_p), len(out_buf), 0)
        while True:
            chunk = src.read(CHUNK)
            if not chunk:
                break
            in_buf = ctypes.create_string_buffer(chunk, len(chunk))
            in_struct = Buf(ctypes.cast(in_buf, ctypes.c_void_p), len(chunk), 0)
            while in_struct.pos < in_struct.size:
                out_struct.pos = 0
                rc = lib.ZSTD_decompressStream(stream, ctypes.byref(out_struct),
                                               ctypes.byref(in_struct))
                if lib.ZSTD_isError(rc):
                    raise SystemExit(lib.ZSTD_getErrorName(rc).decode())
                if out_struct.pos:
                    dst.write(ctypes.string_at(out_buf, out_struct.pos))
                    written += out_struct.pos
    finally:
        lib.ZSTD_freeDStream(stream)
    return written


def main(argv) -> int:
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    source, target = Path(argv[1]), argv[2]
    with open(source, "rb") as src:
        if target == "-":
            written = decompress(src, sys.stdout.buffer)
            sys.stdout.buffer.flush()
            print(f"decompressed {written / (1 << 20):.1f} MiB to stdout", file=sys.stderr)
        else:
            with open(target, "wb") as dst:
                written = decompress(src, dst)
            print(f"{target}: {written / (1 << 20):.1f} MiB", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
