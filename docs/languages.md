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
| **Rust** | rustc 1.97.0 + cargo + clippy + rustfmt + libstd (PyPI wheels) | rustc, cargo, `--offline` builds from vendored crates | ✅ full, minus `rustdoc` |
| **Go** | — | — | ❌ not installed, proxy blocked |
| **Java** | JRE only (PyPI `jdk4py`) | `java`, no `javac` | ⚠️ runtime only |
| **.NET** | — | — | ❌ no SDK |
| **Ruby** | — | — | ❌ not installed |
| **PHP** | — | — | ❌ not installed |
| **Lua** | — | — | ❌ not installed |
| **Zig** | 0.17.1 (PyPI `ziglang`) | `zig build-exe`, `zig cc` | ✅ via `install-pytools.sh --profile zig` |
| **Haskell** | — | — | ❌ no GHC |
| **OCaml / Swift / Kotlin** | — | — | ❌ not installed |

## C and C++ — what you can and cannot compile

Works: C11/C17, C++17, most C++20 (`gcc 12`), OpenMP, `-fsanitize=address,undefined`
(ASan/UBSan/TSan are in the base image via `libasan8`, `libubsan1`, `libtsan2`),
`-fanalyzer`, static linking against vendored `libpng/libjpeg/libtiff/libwebp/zlib`.

Works too: OpenGL 4.5 through Mesa **llvmpipe** on the virtual display (GLX,
`-lGL`), CMake + CTest, `pkg-config`, static linking.

Does not work yet: GUI toolkits (GTK/Qt/wxWidgets/FLTK — the `-dev` chain is
incomplete, see [inventory.md](inventory.md#3-the-vendored-set-exactly)),
Vulkan, Xft text rendering, `autoconf`-style regeneration of `configure`
(no `autoconf`/`automake`/`libtool`). `ninja` comes from PyPI
(`install-pytools.sh`), the base image has no binary.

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

## Rust

Full support, via the `arena-rust-toolchain` PyPI wheels:

```console
$ rustc --version && cargo --version
rustc 1.97.0 (2d8144b78 2026-07-07)
cargo 1.97.0 (c980f4866 2026-06-30)
$ cargo new /tmp/demo && cd /tmp/demo && cargo run      # no dependencies: works offline
$ scripts/install-crates.sh /path/to/project --from-arena
$ cargo build --locked --offline                       # dependencies from vendor/
```

What is included: `rustc`, `cargo`, `clippy`, `rustfmt`, `libstd`
(`x86_64-unknown-linux-gnu` + `wasm32-unknown-unknown`), LLVM tools
(`llvm-cov`, `llvm-profdata`, `llvm-objcopy`, `llvm-strip`, `rust-lld`).
What is not: `rustdoc` (so no `cargo doc`, no doctests), the `rust-analyzer`
binary, other cross targets.

`static.crates.io` stays blocked, so crates come from the `Ulyanique/arena.crates`
mirror or from a bundle built with the Windows fetcher. Details, the two upstream
installer bugs and the pitfalls are in [rust.md](rust.md).

The old failure mode, kept here because it is easy to hit again:

```console
$ rustc h.rs
error[E0463]: can't find crate for `std`      # a compiler-only tarball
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
