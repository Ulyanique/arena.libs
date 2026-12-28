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
| **TypeScript / Bun / Deno** | tsc 7.1, esbuild 0.28, @swc/core, bun 1.5.0, deno 2.9.10 (npm) | `install-node-tools.sh --profile full` | ✅ full |
| **Perl** | 5.36 (base) | core only, no CPAN mirror | ⚠️ core modules |
| **Rust** | rustc 1.97.0 + cargo + clippy + rustfmt + libstd (PyPI wheels) | rustc, cargo, `--offline` builds from vendored crates | ✅ full, minus `rustdoc` |
| **Go** | go 1.27.5 (PyPI `go-bin`) | `go build/test`, modules via `GOPROXY=direct` (git) | ✅ full (`install-runtimes.sh --pypi go`) |
| **Java** | Temurin JDK 21 (`javac`, `java`) + PyPI JRE 25 (`jdk4py`) | `vendor/stacks/jdk/` (`bootstrap.sh` / `--vendor`) | ✅ full JDK 21 (`javac`/`java`/`jar`/`jshell`) |
| **Ghidra** | Ghidra 12.2 + Java 25 (`jdk4py`) | `vendor/stacks/ghidra/` + `--pypi jre` | ✅ `analyzeHeadless`, `ghidraRun`, PyGhidra |
| **.NET** | — | — | ⚠️ SDK needs `fetch_deps.py stacks --name dotnet` |
| **Ruby** | — | — | ❌ not installed (no Ruby build available from the open hosts) |
| **PHP** | — | — | ⚠️ prebuilt PHP via `fetch_deps.py stacks --name php` |
| **Lua** | — | — | ❌ not installed |
| **Zig** | 0.17.1 (PyPI `ziglang`) | `zig build-exe`, `zig cc` | ✅ via `install-pytools.sh --profile zig` |
| **Haskell** | — | — | ❌ no GHC |
| **OCaml / Swift / Kotlin** | — | — | ❌ not installed |

## C and C++ — what you can and cannot compile

Works: C11/C17, C++17, most C++20 (`gcc 12`), OpenMP, `-fsanitize=address,undefined`
(ASan/UBSan/TSan are in the base image via `libasan8`, `libubsan1`, `libtsan2`),
`-fanalyzer`, static linking against vendored `libpng/libjpeg/libtiff/libwebp/zlib`.

Works too: OpenGL 4.5 through Mesa **llvmpipe** on the virtual display (GLX,
`-lGL`), CMake + CTest, `pkg-config`, static linking, and **GTK3 / Cairo / Pango /
WebKitGTK 4.1** UI toolkits (`pkg-config --cflags --libs gtk+-3.0`).

Does not work yet: Qt/wxWidgets/FLTK (need `debs --add`), `libsoup-3.0-dev`
strict dep `libnghttp2-dev` (see [inventory.md](inventory.md#3-the-vendored-set-exactly)),
Vulkan, `autoconf`-style regeneration of `configure`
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

## Go (installed from PyPI)

```bash
sudo scripts/install-runtimes.sh --pypi go     # go-bin -> /opt/arena/libs/runtimes/bin/go
source /opt/arena/libs/env.sh                  # GOROOT, PATH, module settings
go version                                     # go version go1.27.5 linux/amd64
```

The toolchain lives entirely in `$GOROOT/bin`; nothing else from `go.dev` is
needed. Module downloads use the VCS path instead of `proxy.golang.org`:

| Variable | Value | Why |
|---|---|---|
| `GOPROXY` | `direct` | the module proxy is blocked, but `git`/`https` to the repo is not |
| `GOSUMDB` | `off` | `sum.golang.org` is unreachable |
| `GOTOOLCHAIN` | `local` | otherwise Go tries to download a newer toolchain from `go.dev` |
| `GOFLAGS` | `-mod=mod` | no `go.sum` churn in throwaway projects |

All four are set by `scripts/env.sh`; `/etc/profile.d/arena-libs.sh` exports them
for login shells. Known limits: `go mod tidy` of a module that self-hosts its
proxy still fails, `GOPROXY=off` + `vendor/` is the offline path, and no `gopls`.

## TypeScript, Bun, Deno, bundlers (installed from npm)

```bash
sudo scripts/install-node-tools.sh --profile full
scripts/verify.sh --only nodetools --only bun --only deno
```

| Binary | Package | Version seen |
|---|---|---|
| `tsc` | `typescript` | 7.1.2 |
| `esbuild` | `esbuild` | 0.28.2 |
| `swc` | `@swc/core` | 1.x |
| `bun` | `bun` | 1.5.0 |
| `deno` | `deno` | 2.9.10 |
| `sharp` | `sharp` | 0.35.6 |

Profiles: `core`, `bundlers`, `runtime`, `image`, `full`. The installer merges
the package list into `/opt/arena/libs/node/package.json` and links the binaries
into `/usr/local/bin`; `--reset` rebuilds the directory from scratch.

## Browser (headless Chromium, no X required)

```bash
sudo scripts/install-browser.sh
scripts/browser.sh screenshot http://localhost:3000 --out shot.png
scripts/browser.sh check page.html --expect-text "OK" --fail-on-console-error
```

Chromium comes from npm (`@sparticuz/chromium`, brotli-packed `al2023` build) and
is driven by `puppeteer-core`. This is what makes UI work verifiable on the VM:
screenshots, PDFs, DOM text and WebGL all work with no display, no `--no-sandbox`
and no system NSS packages. See [stack.md](stack.md#36-browser-based-visual-checks).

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
