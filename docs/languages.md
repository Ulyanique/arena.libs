# Language status

Current state of each language on the arena.ai VM, measured by
`scripts/doctor.sh`. "Vendored" means it is in `vendor/`, "base" means it ships
with the image.

| Language | Runtime/compiler | Build path | Status |
|----------|------------------|-----------|--------|
| **C** | gcc 12.2 (base) | gcc, make, CMake, autotools | ✅ full |
| **C++** | g++ 12.2 (base) | g++, make, CMake | ✅ C++17, most C++20 |
| **Python** | 3.11.2 (base) + pip → PyPI | pip, venv, setuptools | ✅ full (no `tkinter`) |
| **JavaScript / Node** | Node 22 + npm → registry | npm, ESM, TS via `npx tsc` | ✅ full |
| **Perl** | 5.36 (base) | core only, no CPAN mirror | ⚠️ core modules |
| **Rust** | rustc 1.97 (vendored) | rustc only | ⚠️ **no libstd, no cargo** |
| **Go** | — | — | ❌ not installed, proxy blocked |
| **Java** | — | — | ❌ no JDK |
| **.NET** | — | — | ❌ no SDK |
| **Ruby** | — | — | ❌ not installed |
| **PHP** | — | — | ❌ not installed |
| **Lua** | — | — | ❌ not installed |
| **Zig** | — | — | ❌ not installed |
| **Haskell** | — | — | ❌ no GHC |
| **OCaml / Swift / Kotlin** | — | — | ❌ not installed |

## C and C++ — what you can and cannot compile

Works: C11/C17, C++17, most C++20 (`gcc 12`), OpenMP, `-fsanitize=address,undefined`
(ASan/UBSan/TSan are in the base image via `libasan8`, `libubsan1`, `libtsan2`),
`-fanalyzer`, static linking against vendored `libpng/libjpeg/libtiff/libwebp/zlib`.

Does not work: anything requiring a GUI toolkit (GTK/Qt/wxWidgets/FLTK), OpenGL,
Vulkan, Xft text rendering, `ninja` (use Make or `cmake -G "Unix Makefiles"`),
`autoconf`-style regeneration of `configure` (no `autoconf`/`automake`/`libtool`).

## Python

```bash
python3 -m venv /tmp/venv && /tmp/venv/bin/pip install requests numpy
```

Numpy/pandas wheels work (manylinux wheels bundle their own libs). Anything that
needs a system library at *link* time (`pycairo`, `tkinter`, `PyQt5`) fails —
that is a missing `.deb`, not a pip problem.

## Node

```bash
npm install --no-audit --no-fund   # registry is reachable
```

Native addons (`node-gyp`) need `gcc` (present) plus the relevant `-dev` packages
(often missing). Prebuilt binaries downloaded by `node-gyp` come from GitHub
releases, which works.

## Rust — the honest state

The vendored tarball is the **`rustc` component only**:

```console
$ rustc --version
rustc 1.97.0
$ echo 'fn main(){println!("hi");}' > h.rs && rustc h.rs
error[E0463]: can't find crate for `std`
```

`~/.cargo`, `cargo`, `rust-std`, `clippy`, `rustfmt` and the crate registry are
all absent, and both `static.rust-lang.org` and `static.crates.io` are blocked.
`rustc` is therefore only useful for `#![no_std]` work and as a syntax/parse
checker for fragments.

To make Rust real:

```bash
# on a networked machine
./scripts/fetch-vendor.sh --rust          # rust-std + cargo tarballs
# extend scripts/install-toolchains.sh to unpack rust-std and cargo into the
# same prefix as rustc, then: cargo build --offline (with vendored registry)
```

## Adding a language

Everything follows the same four steps:

1. **Acquire** the toolchain on a machine with network access (GitHub release,
   distribution tarball).
2. **Vendor** it under `vendor/toolchains/<name>-<version>/` and register it in
   `manifest/toolchains.tsv` (extend `scripts/gen-manifest.sh`).
3. **Install** it in `scripts/install-toolchains.sh` with an idempotent block that
   unpacks into `$ARENA_PREFIX/<name>` and symlinks the binaries into
   `$ARENA_BIN_LINK_DIR`.
4. **Prove** it: add `examples/<lang>/hello.*` and a check in `scripts/verify.sh`
   that prints `PASS`/`SKIP` with a reason, plus a line in `scripts/doctor.sh`
   so the capability shows up in the report.

Native dependencies of a language runtime (JVM needs `libz`, .NET needs
`libicu`, PHP needs `libxml2` ...) must be vendored as `.deb`s at the same time —
`audit-deps.sh` will tell you what is still missing.
