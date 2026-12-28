# What works and what is blocked on arena.ai

Status of this document: **measured on 2026-12-27** on a fresh arena.ai VM
(Debian 12 bookworm, kernel 6.x, 2 vCPU, uid 1001 with `sudo`), from commit
`f02cd83` of `main` plus the changes in this branch. Every row below is backed by
a command you can re-run — that is the point: when the platform changes, this
table changes, and the commands tell you which row moved.

Hardware and sandbox ceilings (CPU, RAM, disk, GPU, KVM, containers, devices) are
a separate subject: they are measured in [limits.md](limits.md), because no
`vendor/` entry can change them.

```bash
scripts/resources.sh                   # cpu, RAM, disk, GPU, KVM, ulimits
scripts/doctor.sh                      # the whole matrix, live
scripts/verify.sh                      # 22 build/run/render/debug/reverse checks, PASS/FAIL/SKIP
python3 tools/fetch/fetch_deps.py doctor   # reachability, from the fetcher's view
python3 tools/vendor-audit.py          # is the vendored .deb set complete?
```

---

## 1. Network: what the VM can and cannot reach

| Host | State | What it means for you |
|------|-------|----------------------|
| `pypi.org`, `files.pythonhosted.org` | **reachable** | `pip install`, `scripts/install-pytools.sh`, `install-rust.sh --download` work |
| `registry.npmjs.org` | **reachable** | `npm install`, `npx` work |
| `github.com`, `codeload.github.com`, `api.github.com` | **reachable** | `git clone`, releases, `Ulyanique/arena.crates` |
| `raw.githubusercontent.com` | **blocked** | use the `api.github.com` contents/blobs API instead (`tools/arena_crates.py --route api`) |
| `release-assets.githubusercontent.com`, `objects.githubusercontent.com` | **blocked** | GitHub **release assets** cannot be downloaded on the VM, even though `github.com` itself works; fetch them on Windows (`fetch_deps.py github` / `stacks` / `url`) |
| `go.dev`, `dl.google.com`, `nodejs.org` | **blocked** | Go/Node tarballs and node-gyp headers must be carried in — except Go, which comes from PyPI (`go-bin`) |
| `builds.dotnet.microsoft.com`, `dotnet.microsoft.com` | **blocked** | .NET SDK has to be carried in |
| `storage.googleapis.com` (Chromium for Testing, Puppeteer downloads) | **blocked** | use `@sparticuz/chromium` from npm instead (`scripts/install-browser.sh`) |
| `deb.debian.org`, `snapshot.debian.org`, `security.debian.org` | **blocked** | `apt-get install` and `apt-get download` are dead |
| `static.crates.io`, `index.crates.io` | **blocked** | `cargo build` cannot fetch crates; vendor them |
| `static.rust-lang.org`, `sh.rustup.rs` | **blocked** | no `rustup`; use the PyPI wheels or an uploaded tarball set |
| `proxy.golang.org`, `sum.golang.org` | **blocked** | no Go modules |
| `ppa.launchpadcontent.net`, `packages.microsoft.com` | **blocked** (implied by the same allowlist) | no third-party apt repos |

Consequence, stated plainly: **anything that is not in the base image and not in
this repository must be carried in from a machine that is not restricted.** The
[Windows fetcher](../tools/fetch/README.md) exists to do exactly that.

---

## 2. Capabilities: what you can actually do right now

From `scripts/verify.sh` (22 checks, all green at the time of writing) and
`scripts/doctor.sh`.

| Capability | Status | Version / evidence |
|------------|--------|-------------------|
| Compile C | **yes** | gcc 12.2.0, `__STDC_VERSION__=201710` |
| Compile C++ | **yes** | g++ 12.2.0, `__cplusplus=201703` |
| CMake projects | **yes** | CMake 3.31.12 + CTest, vendored archive |
| `pkg-config` | **yes** | `pkgconf` 1.8.1 vendored, symlinked as `pkg-config` |
| Run Python | **yes** | CPython 3.11.2 base image; PyPI open |
| Run Node.js | **yes** | node 22.22.3, npm 10.9.8 |
| Compile Rust | **yes** | rustc 1.97.0 + libstd + cargo + clippy + rustfmt (PyPI wheels) |
| Offline `cargo build` | **yes** | vendored `.crate`s, `--locked --offline`, smoke crate build passes |
| Virtual X display | **yes** | Xvfb 21.1.7 (packaged) **and** a dependency-free static build |
| Headless browser | **yes** | Chromium 158 from npm (`@sparticuz/chromium`), puppeteer-core 26, WebGL via SwiftShader |
| Web visual checks | **yes** | screenshots, PDF, DOM text, `--expect-text/--expect-selector`, console-error gate |
| Compile Go | **yes** | go 1.27.5 from PyPI (`go-bin`); modules resolve with `GOPROXY=direct` over git |
| Bun / Deno | **yes** | bun 1.5.0, deno 2.9.10 from npm (single-binary packages) |
| TS toolchain | **yes** | tsc 7.1.2, esbuild 0.28, @swc/core, vite/rollup, sharp (libvips) |
| Screenshots | **yes** | ImageMagick `import`/`convert` |
| OpenGL rendering | **yes** | Mesa 22.3.6 llvmpipe, GL 4.5 compatibility, GLX on both servers |
| PDF rendering | **yes** | PDFium 152.0.7947.0 |
| Non-Latin UI text | **yes** | `xfonts-base`, `xfonts-utils`, `fonts-urw-base35`, `fonts-dejavu-core` + `libfreetype` all vendored |
| Run Go | **yes** | `install-runtimes.sh --pypi go`; `GOPROXY=direct` clones modules from GitHub |
| Run/compile Java | **yes** | Temurin **JDK 21** (`javac`, `java`, `jar`, `jshell`) vendored in `vendor/stacks/jdk/`; PyPI `jdk4py` JRE 25 coexists at `/opt/arena/libs/jdk` |
| Reverse engineer (Ghidra) | **yes** | **Ghidra 12.2** (`analyzeHeadless`, `ghidraRun`, `PyGhidra`) vendored in `vendor/stacks/ghidra/`; auto-uses Java 25 JRE (`jdk4py`) |
| Run .NET / PHP / Ruby | **no** | all need a carried-in toolchain (`fetch_deps.py stacks`) |
| Debug with gdb | **yes** | `gdb` 13.1 (+ `libc6-dbg`), `strace`, `ltrace`, `valgrind`, `file` vendored; `scripts/debug-core.sh` extracts backtraces without a PTY |
| GTK3 / WebKitGTK development | **partial** | 208/221 vendored `.deb`s install cleanly; 13 blocked (7 GTK3/WebKitGTK `-dev` + 6 drifted `-dev`/mesa pins) — see §3 |

`SKIP` in `verify.sh` is not a failure: it means the toolchain is absent and the
check reported why.

---

## 2b. The two open doors

| Door | Reaches | Buys you |
|------|---------|----------|
| **PyPI** | `pypi.org`, `files.pythonhosted.org` | Rust toolchain (`arena-rust-toolchain`), Go (`go-bin`), JRE (`jdk4py`), `uv`, zig, ninja, meson, pytest, ruff, clang-format, libclang, cppyy |
| **npm** | `registry.npmjs.org` | Chromium (`@sparticuz/chromium`), puppeteer-core, bun, deno, esbuild, typescript, @swc/core, sharp, playwright-core |
| GitHub (clone/API only) | `github.com`, `api.github.com`, `codeload.github.com` | `Ulyanique/arena.crates` (814 crates), `go get` module fetches, source tarballs |
| Everything else | — | blocked: Debian mirrors, crates.io, rust-lang, goproxy, **GitHub release assets**, go.dev, nodejs.org, .NET CDN |

That is why `scripts/provision-online.sh` can turn a bare VM into a polyglot
build machine with no uploads, while a JDK/.NET/PHP/gdb still needs the Windows
fetcher. Per-stack recipes: [stack.md](stack.md).

## 3. The vendored set, exactly

```
vendor/deb/bookworm/amd64/   221 .deb files, 134 MB
vendor/toolchains/           8 files (incl. 4 rust-pypi wheels), 376 MB
  cmake-3.31.12-linux-x86_64.tar.gz
  pdfium-linux-x64.tgz                     (152.0.7947.0)
  rust-pypi/arena_rust_toolchain*.whl      (4 wheels, 283 MB — offline Rust + wasm32)
  xvfb-static-glx-llvmpipe-linux-x86_64.tar.gz   (34 MB, self-contained, GLX)
  xvfb-static-no-glx-linux-x86_64.tar.gz         (4 MB, self-contained, no GLX)
vendor/crates/               .crate archives for offline cargo builds
```

Audit of that `.deb` set (`python3 tools/vendor-audit.py`):

| | count |
|---|---|
| vendored packages | 221 |
| installable as-is | **208** |
| not installable (unmet dependency) | **13** |
| package names still missing from the VM | 38 |
| version drift vs. installed libs | 7 (`libglapi-mesa`, `liblzma5`, `librsvg2-2`, `libssl3`, `libxi6`, `libzstd1`, `zlib1g`) |

The 13 that cannot install cleanly in `--strict` mode yet:

| package | blocked by |
|---------|-----------|
| `libgtk-3-dev`, `libglib2.0-dev`, `librsvg2-dev`, `libsoup-3.0-dev` | the atk/cairo/pango/gdk-pixbuf/epoxy/ffi/mount/pcre2 `-dev` & runtime chain |
| `libwebkit2gtk-4.1-dev`, `libjavascriptcoregtk-4.1-dev`, `libayatana-appindicator3-dev` | `gir1.2-*` typelibs and WebKit runtime libs |
| `libegl-mesa0`, `liblzma-dev`, `libssl-dev`, `libxi-dev`, `libzstd-dev`, `zlib1g-dev` | exact-version pins that drifted from the installed runtime libs |

Those 7 GTK3/WebKitGTK gaps are 38 missing files. Fetch them in one command
on a machine with Debian access:

```powershell
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui --dry-run
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui
```

Then `python3 tools/vendor-audit.py` should report `0 not installable`.

> Why the version drift matters: `libzstd-dev 1.5.4+dfsg2-5+deb12u1` demands
> exactly `libzstd1` of the same version, but the base image ships
> `1.5.4+dfsg2-5`. The fetcher resolves against the same snapshot the VM's
> `sources.list` points at, which keeps pins aligned; if it still drifts, install
> the matching runtime pair together.

---

## 4. How each capability was obtained (and why it is not `apt`)

| Thing | Route | Why not `apt` |
|-------|-------|---------------|
| Compilers, Node, Python, Perl, ImageMagick | base image | already there |
| CMake 3.31.12 | Kitware release tarball, vendored | `deb.debian.org` blocked |
| PDFium 152 | Chrome-for-Testing era binary, vendored | not packaged in Debian at all |
| Xvfb + X11 libs | 221 vendored `.deb`s, `dpkg -i` (graceful on the 13 GTK3/drifted tail) | mirror blocked |
| OpenGL (llvmpipe) | `libgl1`, `libglx-mesa0`, `libglapi-mesa`, `libgl1-mesa-dri`, `libdrm2`, `llvm15` from the vendor set | mirror blocked |
| Dependency-free X server | `xvfb-static-*` archives (single static binary) | survives a VM with *no* packages installed at all |
| Rust 1.97.0 | `vendor/toolchains/rust-pypi/` wheels (283 MB, also on PyPI) | `static.rust-lang.org` + `rustup` blocked |
| Crates | `Ulyanique/arena.crates` mirror (814 crates) or an uploaded `Cargo.lock` set | `static.crates.io` blocked |
| Zig, ninja, meson, pytest, ruff, shellcheck, clang-format, libclang | PyPI wheels via `scripts/install-pytools.sh` | PyPI is reachable |
| Go | **PyPI `go-bin`** (1.27.5), modules via `GOPROXY=direct` | goproxy blocked, but git is not |
| JDK (full), .NET, PHP | nothing yet | CDNs blocked; `fetch_deps.py stacks` + bundle |
| gdb / strace / ltrace / valgrind | vendored `.deb`s (`fetch_deps.py debs --profile debug`) | mirror blocked |

The rule that emerges: **PyPI, npm and plain `git clone` are the open doors.**
Everything in this repo uses one of them, or is vendored, or is carried in from
a machine that is not restricted.

---

## 5. Known dead ends (do not retry)

| Attempt | Result |
|---------|--------|
| `apt-get install <anything>` | connection refused to the mirror |
| `curl https://sh.rustup.rs \| sh` | blocked |
| `rustc-1.97.0-…tar.xz` from rust-lang, alone | `error[E0463]: can't find crate for 'std'` — the official tarball ships the *compiler* only (removed from `vendor/` in favour of `rust-pypi/`) |
| `pip install "arena-rust-toolchain[all]"` then `install("/opt/rust")` | upstream installer imports `arena_rust_toolchain_data4`, which is never published, then requires an external `zstd` binary. Use `tools/rust_toolchain.py` or `scripts/install-rust.sh` |
| `cargo build` against crates.io | blocked; must vendor |
| `raw.githubusercontent.com` for `arena.crates` | blocked on the VM; `api.github.com` (contents/blobs) works |
| Running Debian `/usr/bin/Xvfb` without `libGL.so.1` | dies at startup; the stub shim only patches the loader, it does not give you OpenGL. Now unnecessary: real GLX works |
| `dpkg -i --force-depends` and calling it done | installs but leaves `dpkg` in a broken state; `tools/vendor-audit.py` is the honest gate |

---

## 6. Re-checking this document

The numbers here are generated, not written by hand:

```bash
make audit        # 221 / 208 / 13 and the missing-name list
make manifest     # manifest/INVENTORY.md + SHA256SUMS
make verify       # the capability table in §2
make doctor       # network + capability verdict, live
```

Update this file when `make audit` or `make verify` disagrees with it. The
roadmap in [roadmap.md](roadmap.md) tracks the gaps in §4.
