# arena.libs

Vendored build dependencies and provisioning scripts for the **arena.ai agent VM** —
everything needed to *compile*, *run on a virtual display*, *test* and *debug*
software on a machine that cannot reach the Debian mirrors.

```console
$ sudo ./scripts/bootstrap.sh      # install everything that is vendored (add --online for PyPI+npm too)
$ ./scripts/doctor.sh              # what can this VM do right now?
$ ./scripts/verify.sh              # build + run every smoke test (22 checks)
```

One command for everything extra the VM can reach (PyPI + npm) — or pass `--online` to `bootstrap.sh` / run `sudo make setup`:

```console
$ sudo scripts/provision-online.sh   # Rust, Go, bun/deno/tsc, Chromium, zig, pytest
$ scripts/verify.sh                  # 22 checks: build, run, render, debug, reverse, screenshot
$ scripts/resources.sh               # 2 vCPU / 3.9 GB / 9.2+ GB free / no GPU
```

Blocked dependency (GTK3, JDK, .NET, PHP, static CLIs)? Fetch it on Windows, carry it over:

```powershell
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui   # C++ GUI dev chain
py -3 tools\fetch\fetch_deps.py rust --source pypi       # Rust toolchain
py -3 tools\fetch\fetch_deps.py bundle                   # -> dist/*.zip for the VM
```

---

## 1. The problem this repository solves

An arena.ai VM is Debian 12 with a deliberately small base image and an egress
allowlist. Measured on a pristine instance:

| Host | State | Consequence |
|------|-------|-------------|
| `pypi.org`, `files.pythonhosted.org` | reachable | `pip install` works |
| `registry.npmjs.org` | reachable | `npm install` works |
| `github.com`, `codeload.github.com`, `api.github.com` | reachable | `git clone`, release downloads work |
| `raw.githubusercontent.com` | **blocked** | use the `api.github.com` contents/blobs API (see `tools/arena_crates.py`) |
| `deb.debian.org` | **blocked** | `apt-get install` is dead — no headers, no compilers, no X server |
| `static.crates.io` | **blocked** | `cargo add` / `cargo build` cannot fetch crates |
| `proxy.golang.org` | **blocked** | `go get` / `go mod download` cannot fetch modules |
| `sh.rustup.rs`, `static.rust-lang.org` | **blocked** | no `rustup`, no `rust-std`, no `cargo` |

The base image ships `gcc`, `g++`, `make`, `python3`, `node`, `npm`, `perl`,
`git`, `imagemagick` — and nothing else. No `cmake`, no `pkg-config`, no X
headers, no `Xvfb`, no debugger.

So: any dependency that is not in the image must be **in this repository**, and
any script here must work with **zero network access**, on a fresh clone, as a
normal user with `sudo`.

## 2. What you get

| Area | Provided | Notes |
|------|----------|-------|
| C / C++ toolchain | `gcc` / `g++` 12.2 (base image) | C11/C17, C++17, most of C++20 |
| Build systems | **CMake 3.31.12** (`cmake`, `ctest`, `cpack`), GNU Make 4.3, `pkg-config` (aliased to `pkgconf` 1.8.1) | Ninja/Meson come from PyPI, see §4.6 |
| Scripting | Python 3.11 (+pip → PyPI), Node 22 (+npm → npm registry), Perl 5.36 | no `tkinter` |
| Rust | **rustc 1.97.0 + `libstd` + cargo + clippy + rustfmt + LLVM tools + wasm32 std**, offline crate builds | from the `arena-rust-toolchain` PyPI wheels; see [docs/rust.md](docs/rust.md) |
| Go | **go 1.27.5**, module builds via `GOPROXY=direct` (git) | PyPI `go-bin`; pinned versions via `fetch_deps.py stacks --name go` |
| Bun / Deno / TS | **bun 1.5.0**, **deno 2.9.10**, tsc 7.1, esbuild 0.28, @swc/core, sharp | from the npm registry; `scripts/install-node-tools.sh --profile full` |
| Headless browser | **Chromium 158** (`@sparticuz/chromium`) + puppeteer-core 26 | screenshots, PDF, DOM text, WebGL (SwiftShader), console-error gates → [docs/stack.md](docs/stack.md#36-browser-based-visual-checks) |
| Zig / Java | **Temurin JDK 21** (`javac`, `java`, `jar`, `jshell`) vendored in `vendor/stacks/jdk/`; plus **Java 25 JRE** (`jdk4py`) and **ziglang** 0.17 (`zig cc`) from PyPI | `bootstrap.sh` installs JDK 21 automatically; `install-runtimes.sh --pypi all` keeps Java 25 JRE for Ghidra |
| Reverse engineering | **Ghidra 12.2** (`analyzeHeadless`, `ghidraRun`, `PyGhidra`) vendored in `vendor/stacks/ghidra/` | requires Java 25+; `install-runtimes.sh --vendor` wires fallback to PyPI `jdk4py` 25 cleanly alongside JDK 21 |
| Virtual display | `Xvfb` 21.1.7, `xauth`, `xdotool`, `scrot`, `x11vnc`, `xvfb-run` **and** two dependency-free static `Xvfb` builds | `display.sh --xvfb auto|system|static-glx|static-noglx` |
| OpenGL | Mesa 22.3.6 **llvmpipe**, GL 4.5 compatibility, GLX | software rendering only; verified with `examples/gl/gl_info.c` |
| X11 development | `libX11`, `libxcb`, `libXext`, `libXrender`, `libXaw`, `libXt`, `libxkbcommon` headers + libs | enough for hand-written Xlib/Xaw applications |
| Imaging | `libpng`, `libjpeg`, `libtiff`, `libwebp`, `liblcms2`, `zlib`, `liblzma`, `libzstd`, `libdeflate` — runtime **and** `-dev` | as vendored `.deb`s |
| PDF | **PDFium 152.0.7947.0** shared library + headers + CMake config | renders/inspects PDFs without Poppler/Chromium |
| Screenshots | ImageMagick `import`/`convert` (base image) | `scripts/screenshot.sh` wraps it |
| Crates | `.crate` archives in `vendor/crates/`, verified against `Cargo.lock` | `scripts/install-crates.sh <project>` then `cargo build --locked --offline` |
| Fetching | `tools/fetch/fetch_deps.py` — stdlib-only, runs on Windows | deb closure resolver, Rust toolchain, crates, GitHub releases, bundle + checksums |
| Debugging | **`gdb` 13.1** (+ `libc6-dbg`), **`strace`**, **`ltrace`**, **`valgrind`**, `file`, `addr2line`, `readelf`, `objdump`, `ldd` | vendored; `scripts/debug-core.sh` extracts backtraces without a PTY |

Verified end-to-end by `scripts/verify.sh` on a fresh VM:

```
PASS c    PASS cpp     PASS cmake  PASS python  PASS node    PASS x11
PASS pdfium PASS rust  PASS cargo  PASS crates  PASS gl      PASS go
PASS java PASS bun     PASS deno   PASS nodetools PASS browser PASS zig
PASS debug PASS ghidra PASS display
22 passed, 0 failed, 0 skipped
```

Native GUI on Xvfb (X11 + OpenGL 4.5 llvmpipe) and a web page rendered by the
headless browser — both produced inside the VM:

| X11 + OpenGL | Headless Chromium |
|---|---|
| ![X11 smoke test](docs/assets/x11-smoke.png) | ![Browser visual check](docs/assets/browser-smoke.png) |

## 3. Layout

```
arena.libs/
├── vendor/
│   ├── deb/bookworm/amd64/      439 .deb files (249 MB) - the offline apt replacement
│   ├── toolchains/              cmake, pdfium, static Xvfb x2
│   │   └── rust-pypi/           the 4 arena-rust-toolchain wheels (283 MB, offline Rust)
│   ├── crates/                  .crate archives for offline cargo builds
│   └── stacks/                  jdk/ (JDK 21, 206 MB), ghidra/ (12.2, 567 MB) + Go/.NET/PHP/devtools slots
├── manifest/
│   ├── SHA256SUMS               checksums of every vendored byte (458 entries)
│   ├── packages.tsv             package/version/size/sha256/depends inventory
│   ├── toolchains.tsv           toolchain and stack archive inventory (17 artifacts)
│   ├── INVENTORY.md             human summary
│   ├── base-image-packages.txt  the 273 packages a vanilla VM already has
│   ├── sources.json             provenance of every fetched file (URL + sha256)
│   └── missing-packages.txt     the known gaps, ready to fetch
├── scripts/
│   ├── bootstrap.sh             provision this VM (debs + toolchains + Rust + env)
│   ├── install-debs.sh          .deb set, dependency-ordered
│   ├── install-toolchains.sh    cmake / pdfium
│   ├── install-rust.sh          Rust toolchain (pypi wheels or sealed tarballs)
│   ├── install-crates.sh        offline crate vendoring for a project
│   ├── install-xvfb-static.sh   dependency-free X servers
│   ├── install-browser.sh       headless Chromium for visual checks
│   ├── install-node-tools.sh    bun / deno / esbuild / tsc / sharp from npm
│   ├── install-runtimes.sh      Go / JRE / uv from PyPI, runtimes from vendor/stacks
│   ├── provision-online.sh      one command: everything reachable from the VM
│   ├── browser.sh               screenshot / pdf / check / text via Chromium
│   ├── display.sh               start|stop|status a virtual display
│   ├── run-in-display.sh        run a command in a throw-away display
│   ├── screenshot.sh            capture the display to PNG
│   ├── doctor.sh                capability report
│   ├── debug-core.sh            non-interactive gdb core/backtrace helper (no PTY)
│   ├── verify.sh                build+run smoke tests (CI-usable)
│   ├── audit-deps.sh            are the vendored deps closed?
│   ├── xvfb-gl-stub.sh          emergency libGL.so.1 shim (now rarely needed)
│   ├── gen-manifest.sh          regenerate manifest/
│   ├── env.sh                   PATH/env for non-login shells
│   ├── install-pytools.sh       ninja/meson/pytest/zig/... from PyPI (needs network)
│   └── fetch-vendor.sh          run on a *networked* machine to add packages
├── tools/
│   ├── vendor-audit.py          offline dependency resolver for the .deb set
│   ├── rust_toolchain.py        install Rust from the split PyPI wheels, no zstd binary
│   ├── crates_vendor.py         .crate archives -> cargo `vendor/` + checksums
│   ├── arena_crates.py          fetch crates from arena.crates over api.github.com
│   ├── zstd_decompress.py       .tar.zst without a zstd binary (ctypes)
│   ├── browser/cli.mjs          the browser CLI (screenshot/pdf/check/text)
│   └── fetch/fetch_deps.py      Windows-friendly fetcher (debs, rust, crates, bundle)
│       └── spec.json            every version pin and package profile
├── examples/                    C, C++, CMake, Python, Node, TS, Go, X11, PDFium, Rust, OpenGL
│   ├── rust-offline/            cargo project built with --locked --offline
│   ├── browser/dashboard.html   page used by the browser smoke test
│   └── go/, ts/                 Go and TypeScript samples
├── .github/workflows-updates/   ci.yml — copy to .github/workflows/ci.yml
├── AGENTS.md                    one page for an agent that only has the URL
└── docs/                        stack coverage, inventory, Rust, display, recipes
```

## 4. Usage

### 4.1 Provision a fresh VM

```bash
git clone https://github.com/Ulyanique/arena.libs && cd arena.libs
sudo ./scripts/bootstrap.sh                 # ~40 s, idempotent
source /opt/arena/libs/env.sh               # non-login shells (agents!)
```

`bootstrap.sh` installs the `.deb` set in dependency order, unpacks the
toolchains into `/opt/arena/libs`, writes `/etc/profile.d/arena-libs.sh` and
`/opt/arena/libs/env.sh`, then prints a capability report.

Flags worth knowing:

| Flag | Effect |
|------|--------|
| `--strict` | never force a dependency; skips blocked packages (`libsoup-3.0-dev` until `libnghttp2-dev` is added) |
| `--skip-debs`, `--skip-toolchains` | partial runs |
| `--check` | verify only: checksums + capability report, changes nothing |
| `--verify-checksums` | validate every vendored file against `manifest/SHA256SUMS` |

### 4.2 A virtual display

```bash
./scripts/display.sh start --size 1600x900x24   # prints: export DISPLAY=:99
./scripts/display.sh start --xvfb static-glx    # dependency-free server with OpenGL
./scripts/display.sh start --xvfb static-noglx  # smallest server (4 MB), no GLX
eval "$(./scripts/display.sh env)"              # or adopt an existing display
./scripts/screenshot.sh /tmp/shot.png --delay 1
./scripts/display.sh stop --all
```

For one-shot runs (auto start, auto teardown, screenshot, exit code preserved):

```bash
./scripts/run-in-display.sh --screenshot /tmp/app.png -- ./my-gui-app --selftest
./scripts/run-in-display.sh --timeout 30 -- ./my-app
```

Details, gotchas (no window manager, DPI, fonts, the GL stub) are in
[docs/virtual-display.md](docs/virtual-display.md).

### 4.2b Headless browser: web screenshots and visual checks

No X display is involved — Chromium renders on its own, and the package ships its
own NSS libraries, so nothing has to be installed system-wide.

```bash
sudo scripts/install-browser.sh                     # Chromium 158 + puppeteer-core

scripts/browser.sh screenshot https://localhost:3000 --out /tmp/shot.png --width 1440
scripts/browser.sh check dist/index.html --out /tmp/shot.png \
    --expect-text "Sign in" --expect-selector "#app" --fail-on-console-error
scripts/browser.sh pdf report.html --out /tmp/report.pdf
cat page.html | scripts/browser.sh screenshot - --out /tmp/shot.png --no-animations
scripts/browser.sh text https://example.com          # DOM text, no pixels
```

`check` is the interesting one: it fails (exit 1) when the text or selector is
missing or when the page logs a console error — a real UI assertion, not just a
picture. WebGL works through SwiftShader, so canvas/three.js pages render too.

### 4.3 Building things

```bash
# C / C++
gcc -O2 -o /tmp/hello examples/c/hello.c -lm && /tmp/hello

# CMake + CTest
cmake -S examples/cmake -B /tmp/build -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/build -j"$(nproc)"
ctest --test-dir /tmp/build --output-on-failure

# X11 application (headers + libs are vendored)
gcc examples/x11/window.c -o /tmp/win -lX11

# PDFium
export PDFIUM_ROOT=/opt/arena/libs/pdfium
gcc examples/pdfium/pdf_pages.c -I"$PDFIUM_ROOT/include" \
    -L"$PDFIUM_ROOT/lib" -lpdfium -Wl,-rpath,"$PDFIUM_ROOT/lib" -o /tmp/pdf_pages

# Python / Node
python3 -m venv /tmp/venv && /tmp/venv/bin/pip install -q requests
node --version && npm install --no-audit --no-fund some-package

# Rust (rustc + libstd), then a project with vendored crates
rustc -O examples/rust/hello.rs -o /tmp/hello_rs && /tmp/hello_rs
scripts/install-crates.sh examples/rust-offline
cd examples/rust-offline && cargo run --locked --offline

# Go (modules resolve through git)
go mod init example.com/app && go build ./... && go test ./...

# TypeScript / bundling / alternative runtimes
npx tsc --noEmit
npx esbuild src/app.ts --bundle --outfile=dist/app.js
bun run src/app.ts && deno run --allow-read src/app.ts

# OpenGL on the virtual display (llvmpipe, GL 4.5)
./scripts/display.sh start --xvfb static-glx
gcc -O2 examples/gl/gl_info.c -o /tmp/gl_info -lGL -lX11 && /tmp/gl_info
./scripts/display.sh stop --all
```

### 4.4 Testing and debugging

```bash
./scripts/verify.sh                      # all smoke tests, exit 1 on failure
./scripts/verify.sh --only x11 --keep    # one check, keep the build tree
./scripts/verify.sh --json               # machine-readable report (schema in docs/architecture.md)
./scripts/doctor.sh --json               # capability map for tooling
make preflight                           # manifest-check + audit + selftest + verify + resources
```

`scripts/verify.sh` is the regression suite for this repository: run it after
any change to `vendor/`, `scripts/` or the base image.

Debugging works out of the box with vendored `gdb` 13.1 (+ `libc6-dbg`),
`strace`, `ltrace`, `valgrind`, and `file`. Because sandboxed shells have
`ulimit -Hc = 0` and no PTY, use `scripts/debug-core.sh` for non-interactive
backtraces and core extraction:

```bash
./scripts/debug-core.sh --core-out /tmp/app.core ./my-app
./scripts/debug-core.sh ./my-app /tmp/app.core
```

See [docs/troubleshooting.md](docs/troubleshooting.md) for sanitizers and `addr2line`.

### 4.5 Extra tools from PyPI

PyPI is reachable from the VM even though apt is not, and several "apt-only"
tools ship as self-contained wheels:

```bash
./scripts/install-pytools.sh                  # ninja, meson, pytest, pytest-xdist (default)
./scripts/install-pytools.sh --profile lint   # ruff, shellcheck, clang-format, mypy
./scripts/install-pytools.sh --profile zig    # ziglang: zig + `zig cc` as a C compiler
./scripts/install-pytools.sh --profile java   # jdk4py: JRE 25 (won't shadow full JDK javac)
./scripts/install-pytools.sh --profile native # scons, patchelf, maturin
./scripts/install-pytools.sh --profile data   # sqlite-utils, duckdb
./scripts/install-pytools.sh --profile all
./scripts/install-pytools.sh --list
```

Everything lands in a venv at `/opt/arena/libs/pytools` and is symlinked into
`/usr/local/bin`, so `ninja`, `pytest`, `ruff`, `zig` behave like system
commands. This is the only network-dependent installer in the repo — `bootstrap.sh`
stays strictly offline.

### 4.6 Knowing whether the vendored set is complete

```bash
./scripts/audit-deps.sh                 # full report
./scripts/audit-deps.sh --missing-list  # names to re-fetch
./scripts/audit-deps.sh --order         # dependency-correct dpkg order
```

The auditor resolves every `Depends`/`Pre-Depends` clause against what this VM
already has plus what `vendor/` provides, and separates *truly missing* packages
from *version drift*. Current state on a pristine VM: **439 vendored packages,
438 installable, 1 blocked (`libsoup-3.0-dev`), 1 missing (`libnghttp2-dev`),
0 version drifts** — itemised in
[docs/inventory.md](docs/inventory.md#3-the-vendored-set-exactly) and
[manifest/missing-packages.txt](manifest/missing-packages.txt).

## 5. Extending the vendor set

The VM cannot fetch packages; your machine can. Two ways to do it.

### 5.0 From the VM itself (works for PyPI/npm/GitHub-only pieces)

```bash
sudo scripts/provision-online.sh          # Rust, Go, bun/deno/tsc, Chromium, zig, pytest
```

### 5.1 From Windows (one command)

On a machine that is not firewalled like the VM:

```powershell
git clone https://github.com/Ulyanique/arena.libs
cd arena.libs
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1
# -Everything   -> every .deb profile + Go, JDK, .NET, PHP, jq/rg/fzf/gh
# -WithStacks   -> just those runtimes
# -DryRun       -> show the plan, download nothing
# -Full         -> carry the Rust wheels (282 MB) instead of fetching them on the VM
```

It checks the host, downloads the essential `.deb` profiles (`cpp-base`,
`display`, `gl`, `pdf`, `debug` — `debug` adds `gdb`/`strace`/`valgrind`/`ltrace`,
~25 MB, and may need `bootstrap.sh`'s default graceful mode if `libpython3.11`/`libc6-dbg`
pins drift slightly) plus the Rust toolchain, verifies every checksum and leaves
`dist\arena-libs-bundle-<stamp>.zip` to carry over — **lean by default** (the VM
downloads Rust from PyPI, so 282 MB of wheels stay home) and split into `-SplitMb 95`
parts, because GitHub refuses files over 100 MB and a "full" bundle is 500–600 MB:

```powershell
# parts: ...zip.part-000 / part-001 / … + ...zip.parts.json
git add -f dist\arena-libs-bundle-*.zip.part-* dist\arena-libs-bundle-*.zip.parts.json
# on the VM:
python3 tools/fetch/fetch_deps.py join arena-libs-bundle-*.zip.parts.json --out /tmp/bundle.zip
unzip /tmp/bundle.zip -d ~/arena.libs
```

The steps it wraps are listed below.

### 5.2 From Windows (manual, step by step)

```powershell
py -3 tools\fetch\fetch_deps.py doctor                    # what is reachable here?
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui    # 40+ packages, full closure
py -3 tools\fetch\fetch_deps.py debs --add libpq-dev --add libsqlite3-dev
py -3 tools\fetch\fetch_deps.py rust --source pypi --version 1.97.0
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\app\Cargo.lock
py -3 tools\fetch\fetch_deps.py stacks --all              # Go, JDK, .NET, PHP, jq/rg/fzf/gh
py -3 tools\fetch\fetch_deps.py url https://nodejs.org/dist/.../node-...-headers.tar.gz
py -3 tools\fetch\fetch_deps.py bundle                    # -> dist/*.zip + .sha256
```

Then unzip the bundle on the VM, `sudo scripts/bootstrap.sh`, `scripts/verify.sh`.
If a fetch added a second version of a package, `scripts/prune-debs.sh` (or
`make vendor-prune`) drops the older `.deb` before you bundle.
Full guide: [tools/fetch/README.md](tools/fetch/README.md). Versions live in
[tools/fetch/spec.json](tools/fetch/spec.json) — change the pin, re-run, done.

### 5.3 From a Linux machine with mirror access

```bash
./scripts/fetch-vendor.sh --missing              # the known gaps
./scripts/fetch-vendor.sh --add libgl1 x11-utils # anything else
./scripts/fetch-vendor.sh --rust                 # official rust-lang tarballs
./scripts/gen-manifest.sh                        # refresh checksums + inventory
git add vendor manifest && git commit -m "vendor: add libgl1"

# back on the arena VM:
git pull && ./scripts/install-debs.sh --strict && ./scripts/verify.sh
```

Rules for adding a vendored file:

1. it must be reproducible from a public URL recorded in `manifest/sources.json`;
2. its **entire** dependency closure must be vendored (run `audit-deps.sh`);
3. `scripts/gen-manifest.sh` output must be committed with it;
4. `scripts/verify.sh` must stay green.

## 6. Design rules

- **No network in any provisioning script.** `fetch-vendor.sh` is the single
  exception and it refuses to run inside the sandbox.
- **Idempotent.** Every script can be re-run; `dpkg -i` on installed packages is
  harmless, toolchains are replaced only with `--force`.
- **Non-login shells first.** Agents rarely get a login shell, so env is exported
  through `/opt/arena/libs/env.sh`, not just `/etc/profile.d`.
- **Degrade, don't lie.** Missing capability → explicit `SKIP`/`PARTIAL` with the
  reason and the fix, never a silent pass. `doctor.sh` and `verify.sh` are the
  single source of truth about what works.
- **Hacks are labelled.** The `libGL` linkage stub is opt-in, clearly reported,
  and lives outside the loader's default path.

## 7. Known gaps

See [docs/inventory.md](docs/inventory.md) for the measured state,
[docs/limits.md](docs/limits.md) for what the machine physically is and
[docs/roadmap.md](docs/roadmap.md) for the prioritized list. Headline items:

- **Hardware**: 2 vCPU, 3.9 GB RAM, ~10 GB free disk, **no GPU**, **no
  `/dev/kvm`**, no container engine, no audio/camera. No bundle fixes any of
  that — but swap, ulimits and parallelism do help. Measured numbers, the
  "can I run X here?" table and the mitigations: [docs/limits.md](docs/limits.md).

- **GUI toolkits**: GTK3 3.24, Cairo, Pango, GDK-Pixbuf, Adwaita, and WebKitGTK
  4.1 are vendored and link cleanly (438/439 `.deb`s installable, 0 drift); only
  `libnghttp2-dev` (+ `libssl-dev` from `bookworm-security`) remains to finish
  the `--profile tauri` `--strict` closure (`fetch_deps.py debs --profile tauri`).
- **Languages**: Java 21 (`javac`/`java`), Go, Bun, Deno, Zig, and Rust all work;
  still missing are .NET, Ruby, Lua, Haskell, and PHP — all need
  `fetch_deps.py stacks` + a bundle. (Note: Ghidra 12.2 runs headless analysis
  and GUI via PyPI `jdk4py` Java 25 JRE; compiling custom `.java` Ghidra
  scripts inside Ghidra requires Java 25 `javac`, whereas Python/built-in
  analyzers work out of the box.)
- **Rust**: no `rustdoc` (no `cargo doc`), no `rust-analyzer` binary, no
  cross-targets beyond `x86_64-unknown-linux-gnu` and `wasm32-unknown-unknown`.

## 8. Docs

| Document | Contents |
|----------|----------|
| [AGENTS.md](AGENTS.md) | **the one page to hand an agent together with the repo URL** |
| [docs/stack.md](docs/stack.md) | **stack coverage matrix** and a recipe per ecosystem |
| [docs/limits.md](docs/limits.md) | **VM resources and the limits no download can fix** (no GPU, no KVM, 2 vCPU, 4 GB RAM) |
| [docs/inventory.md](docs/inventory.md) | **what works and what is blocked on arena.ai**, measured |
| [docs/architecture.md](docs/architecture.md) | how the pieces fit, script reference, data flow |
| [docs/rust.md](docs/rust.md) | Rust toolchain routes, offline crates, the pitfalls |
| [docs/virtual-display.md](docs/virtual-display.md) | Xvfb, the GL stub, screenshots, GUI gotchas |
| [docs/offline-recipes.md](docs/offline-recipes.md) | what to do when a mirror is blocked (per ecosystem) |
| [docs/languages.md](docs/languages.md) | per-language status and how to add each |
| [docs/troubleshooting.md](docs/troubleshooting.md) | symptom → cause → fix table |
| [docs/roadmap.md](docs/roadmap.md) | proposed improvements, prioritized |
| [tools/fetch/README.md](tools/fetch/README.md) | the Windows fetcher: commands, profiles, workflows |
| [.github/workflows-updates/ci.yml](.github/workflows-updates/ci.yml) | CI (copy to `.github/workflows/ci.yml`) |

Русская версия: [README.ru.md](README.ru.md).

## License

MIT — see [LICENSE](LICENSE). Vendored binaries keep their own licenses; the
`.deb` files are unmodified Debian bookworm packages, and `manifest/packages.tsv`
records exactly which versions are shipped.
