# Stack coverage: what this toolchain can build

Status: **2026-12-27**, measured on a fresh arena.ai VM. Every row says where the
tool comes from, because on this VM *the source matters more than the tool*:

- **base** — already in the VM image
- **PyPI** — reachable from the VM (`scripts/install-pytools.sh`, `install-runtimes.sh --pypi`)
- **npm** — reachable from the VM (`install-node-tools.sh`, `install-browser.sh`)
- **GitHub clone** — reachable (`git clone`, `codeload`, `api.github.com`)
- **vendored** — in this repository (`vendor/**`, `scripts/install-*.sh`)
- **bring it** — blocked on the VM, fetch on Windows (`tools/fetch/fetch_deps.py`)

Legend: ✅ works today on a fresh VM · 🟡 partial · 🔴 needs a carried-in toolchain

---

## 1. The matrix

| Stack | Toolchain | Source | Status | Command / notes |
|-------|-----------|--------|--------|-----------------|
| **C** | gcc 12.2 | base | ✅ | C11/C17, ASan/UBSan, `-fanalyzer` |
| **C++** | g++ 12.2 | base | ✅ | C++17, most of C++20, OpenMP |
| **CMake / CTest** | CMake 3.31.12 | vendored | ✅ | `scripts/install-toolchains.sh` |
| **Make / pkg-config** | make 4.3, pkgconf 1.8.1 | base + vendored | ✅ | `pkg-config` symlinked to `pkgconf` |
| **Ninja / Meson** | ninja 1.13, meson 1.13 | PyPI | ✅ | `install-pytools.sh` |
| **OpenGL (C/C++)** | Mesa 22.3.6 llvmpipe | vendored `.deb` | ✅ | GL 4.5 compat, GLX, software only |
| **X11 / Xlib / Xaw** | libX11 1.8, libxcb 1.15 … | vendored `.deb` | ✅ | `pkg-config --cflags x11` |
| **GTK3 / WebKitGTK** | GTK 3.24, Cairo, Pango, WebKitGTK 4.1, `libsoup-3.0` | vendored (`cpp-gui` + `tauri`) | ✅ | complete 441/441 closure, installs cleanly in `--strict` |
| **Qt5/6, wxWidgets, FLTK** | — | bring it | 🔴 | `debs --add qtbase5-dev` etc. |
| **Rust** | rustc 1.97 + cargo + clippy + rustfmt | PyPI wheels | ✅ | `scripts/install-rust.sh --source pypi` |
| **Rust crates** | `.crate` archives | arena.crates / bundle | ✅ | `install-crates.sh` → `cargo build --locked --offline` |
| **Rust → wasm32** | `rust-std-wasm32` | PyPI wheels | ✅ | `rustc --target wasm32-unknown-unknown` |
| **Python** | CPython 3.11.2 | base | ✅ | venv + PyPI; `uv` available |
| **Python packaging** | maturin, cython, scikit-build-core | PyPI | ✅ | `pip install`; Rust/C++ extensions build |
| **Go** | go 1.27.5 | PyPI (`go-bin`) | ✅ | `install-runtimes.sh --pypi go` |
| **Go modules** | `GOPROXY=direct` → git | GitHub clone | ✅ | verified with `github.com/google/uuid` |
| **Node.js** | node 22.22.3 + npm 10 | base | ✅ | `npm install` from the registry |
| **TypeScript** | tsc 7.1.2 | npm | ✅ | `install-node-tools.sh --profile core` |
| **Bundling** | esbuild 0.28, rollup, vite | npm | ✅ | `--profile bundlers` |
| **Bun** | bun 1.5.0 | npm | ✅ | runs TS directly, `bun install` |
| **Deno** | deno 2.9.10 | npm | ✅ | `deno run` |
| **Native Node addons** | node-gyp + gcc | base | 🟡 | needs headers: see §4 |
| **Headless browser** | Chromium 158 (`@sparticuz/chromium`) | npm | ✅ | `install-browser.sh`, screenshots/PDF/WebGL |
| **Visual checks** | puppeteer-core 26 | npm | ✅ | `scripts/browser.sh check --expect-text …` |
| **Image processing** | sharp 0.35 (libvips) | npm | ✅ | `--profile image` |
| **Java** | Temurin JDK 21 (`javac`, `java`, `jar`, `jshell`) + Temurin JRE 25 | vendored `vendor/stacks/jdk/` + PyPI (`jdk4py`) | ✅ | JDK 21 for compiling/running; JRE 25 kept at `/opt/arena/libs/jdk` for Ghidra |
| **Ghidra** | Ghidra 12.2 (`analyzeHeadless`, `ghidraRun`, `PyGhidra`) | vendored `vendor/stacks/ghidra/` + PyPI (`jdk4py`) | ✅ | headless analysis & GUI via Java 25 (`launch.sh` auto-fallback) |
| **Kotlin / Scala / Groovy** | — | bring it | 🔴 | need a JDK first |
| **.NET** | — | bring it | 🔴 | `stacks --name dotnet` |
| **PHP** | PHP 8.7 (prebuilt, Debian 12) | bring it | 🔴 | `stacks --name php` → `install-runtimes.sh --vendor` |
| **Ruby** | — | bring it | 🔴 | build from source or carry a binary |
| **Zig** | zig 0.17.1 (`zig cc` too) | PyPI | ✅ | `install-pytools.sh --profile zig` |
| **Go/Rust CLI tools** | jq, rg, fzf, gh, yq | bring it | 🔴 | `stacks --name devtools` |
| **Debugger** | gdb 13.1 (+ `libc6-dbg`), strace, ltrace, valgrind, file | vendored `.deb` | ✅ | `scripts/debug-core.sh` for non-interactive core/backtrace; `addr2line`/`readelf` work too |
| **PDF** | PDFium 152 | vendored | ✅ | render/inspect without Poppler |
| **Screenshots (X11)** | ImageMagick `import` | base | ✅ | `scripts/screenshot.sh` |
| **Cross-compiling** | zig cc, `rustc --target wasm32` | PyPI | 🟡 | arm/musl targets need extra std libs |

---

## 2. "Give the agent a link" workflow

The intended usage: hand an agent the repository URL and this page. It can then
provision everything that is reachable **without anyone uploading anything**:

```bash
git clone https://github.com/Ulyanique/arena.libs.git && cd arena.libs
sudo scripts/bootstrap.sh                 # base image -> build machine (offline)
source /opt/arena/libs/env.sh             # PATH, JAVA_HOME, GOPROXY, …

# network-backed additions, all from inside the VM:
sudo scripts/install-rust.sh --source pypi --download   # Rust + cargo + libstd
sudo scripts/install-node-tools.sh --profile full        # bun, deno, esbuild, tsc, sharp
sudo scripts/install-browser.sh                          # headless Chromium
sudo scripts/install-runtimes.sh --pypi all              # Go, JRE, uv
sudo scripts/install-pytools.sh --profile all            # ninja, meson, pytest, ruff, zig, native, sqlite-utils
sudo scripts/install-crates.sh /path/to/project --from-arena   # offline cargo deps

scripts/doctor.sh        # what can this VM do now?
scripts/verify.sh        # 23 checks: build + run + render + gtk + debug + reverse + screenshot
```

That covers C, C++, CMake, Rust, Go, Python, Node/TypeScript, Bun, Deno, Zig,
Java (runtime), OpenGL, X11, PDF and headless-browser visual checks — with
**zero uploads**. Only the 🔴 rows need a bundle (see [../tools/fetch/README.md](../tools/fetch/README.md)).

`AGENTS.md` at the repository root is the one-page version of this for an agent
that has nothing but the URL.

---

## 3. Recipes

### 3.1 C / C++

```bash
gcc -O2 app.c -lm -o app && ./app
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j"$(nproc)"
ctest --test-dir build --output-on-failure
pkg-config --cflags --libs x11            # X11 headers/libs are vendored
gcc -O2 gui.c -o gui $(pkg-config --cflags --libs x11) -lGL
./scripts/display.sh start --xvfb static-glx && DISPLAY=:99 ./gui
```

Static analysis without a debugger: `-Wall -Wextra -fanalyzer`,
`-fsanitize=address,undefined`, `gcc -g` + `addr2line`.

### 3.2 Rust

```bash
cargo new demo && cd demo && cargo run            # no deps: works offline
scripts/install-crates.sh . --from-arena          # deps from arena.crates
cargo build --locked --offline
cargo clippy --all-targets -- -D warnings         # clippy ships with the toolchain
cargo fmt --check
rustc --target wasm32-unknown-unknown -O lib.rs -o lib.wasm
```

No `rustdoc`: `cargo doc` and doctests are unavailable. Coverage works through
`llvm-cov`/`llvm-profdata` (both shipped).

### 3.3 Go

```bash
go mod init example.com/app
go mod tidy          # GOPROXY=direct => git clone from github.com
go build ./... && go test ./... && go vet ./...
```

`scripts/env.sh` sets `GOPROXY=direct GOSUMDB=off GOTOOLCHAIN=local GOFLAGS=-mod=mod`
and a writable `GOPATH=$HOME/go`. Modules hosted on GitHub work; modules on
arbitrary vanity domains may not (their `?go-get=1` page is unreachable).

### 3.4 Node / TypeScript / Bun / Deno

```bash
npm install                       # registry is open
npx tsc --noEmit                  # after install-node-tools.sh
npx esbuild src/app.ts --bundle --outfile=dist/app.js --minify
bun run src/app.ts                # bun runs TS without a build step
deno run --allow-read src/app.ts
node --experimental-strip-types app.ts     # node 22 can also run TS directly
```

### 3.5 Python

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
uv pip install -r requirements.txt        # much faster; uv is on the VM
pytest -n auto                            # pytest + xdist from install-pytools.sh
```

Rust/C++ extension builds (`maturin`, `scikit-build-core`, `cython`) work because
compilers and CMake are present.

### 3.6 Browser-based visual checks

```bash
scripts/browser.sh screenshot https://localhost:3000 --out shot.png --width 1440
scripts/browser.sh check dist/index.html --out shot.png \
    --expect-text "Sign in" --expect-selector "#app" --fail-on-console-error
scripts/browser.sh pdf report.html --out report.pdf
cat page.html | scripts/browser.sh screenshot - --out shot.png --no-animations
```

- no X display needed — Chromium renders headlessly;
- WebGL runs on SwiftShader (`ANGLE (Google, Vulkan 1.3.0 (SwiftShader …))`), so
  three.js-style pages render;
- `--fail-on-console-error` turns runtime JS errors into a non-zero exit code —
  that is the "test" part of visual testing;
- PNG output can be compared byte-for-byte or with ImageMagick:
  `compare -metric AE a.png b.png null:`.

![Browser visual check](assets/browser-smoke.png)

### 3.7 Java, Ghidra & PyGhidra

```bash
javac App.java && java App              # Temurin JDK 21 (vendored in vendor/stacks/jdk/)
jshell                                  # JDK 21 REPL
analyzeHeadless /tmp/proj P -import ./bin -deleteProject   # Ghidra 12.2 (uses Java 25 JRE at /opt/arena/libs/jdk)
arena-pyghidra examples/ghidra/decompile_demo.py ./bin main   # CPython PyGhidra 3.2 API + DecompInterface
```

---

## 4. Things that need a bundle (and how to get them)

One command does all of the below and zips the result:

```powershell
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1 -Everything
# -> dist\arena-libs-bundle-<stamp>.zip
```

The individual steps, if you want to pick and choose:

```powershell
# on Windows, inside the repository checkout
py -3 tools\fetch\fetch_deps.py stacks --all        # go, jdk, dotnet, php, devtools
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui --profile debug
py -3 tools\fetch\fetch_deps.py bundle              # dist\*.zip
```

| Want | Command | Ends up in |
|------|---------|-----------|
| Go at a pinned version (not PyPI's) | `stacks --name go` | `vendor/stacks/go/` |
| Full JDK (javac) | `stacks --name jdk` | `vendor/stacks/jdk/` |
| .NET SDK | `stacks --name dotnet` | `vendor/stacks/dotnet/` |
| PHP (Debian 12 prebuilt) | `stacks --name php` | `vendor/stacks/php/` |
| jq / rg / fzf / gh / yq | `stacks --name devtools` | `vendor/stacks/devtools/` |
| GTK3 dev chain, gdb, strace, valgrind | `debs --profile cpp-gui --profile debug` | `vendor/deb/bookworm/amd64/` |
| Node addon headers | `url https://nodejs.org/dist/v22.22.3/node-v22.22.3-headers.tar.gz` | `vendor/stacks/manual/` |
| Anything else | `url <https://…>` | `vendor/stacks/manual/` |

On the VM: `scripts/install-runtimes.sh --vendor` (runtimes),
`scripts/install-debs.sh --strict` (packages), then `scripts/verify.sh`.

Why these specifically: `release-assets.githubusercontent.com`,
`objects.githubusercontent.com`, `go.dev`, `dl.google.com`,
`builds.dotnet.microsoft.com`, `nodejs.org` and `dotnet.microsoft.com` are all
**unreachable** from the VM, and even a `github.com/.../releases/download/…` URL
redirects into the blocked host. The npm registry, PyPI and plain `git clone`
are the only open doors.

---

## 5. Known limits

1. **GTK3 / WebKitGTK 4.1 / Tauri `.deb` closure is complete (441/441)** —
   2D/OpenGL/`x11vnc`/`xdotool`/`scrot`, GTK3 3.24, Cairo, Pango, `libsoup-3.0`,
   OpenSSL (`libssl-dev`), and WebKitGTK 4.1 all install cleanly with `--strict`
   (`0` blocked, `0` missing, `0` drift). Qt/wxWidgets/FLTK still need `debs --add`.
2. **Interactive `gdb` needs a PTY** — `gdb`, `strace`, `ltrace`, `valgrind`,
   and `file` are vendored and work, and `ulimit -Hc` is `0` in sandboxed
   shells; use `scripts/debug-core.sh [--core-out ...]` (runs `gdb -batch`).
3. **Rust**: no `rustdoc`/`cargo doc`, no `rust-analyzer` binary, no cross targets
   beyond wasm32.
4. **Java & Ghidra**: JDK 21 provides `javac`/`java` by default; Ghidra 12.2 requires Java 25+ and automatically uses PyPI `jdk4py` (`25.0.5.1`) at `/opt/arena/libs/jdk`. Compiling custom `.java` Ghidra scripts inside Ghidra needs a Java 25 `javac` (`PyGhidra`/built-in analyzers work without it).
5. **Software rendering only** — no GPU, no Vulkan, no hardware video decode.
6. **Go modules** from GitHub work; modules from vanity domains or private
   registries may not.
7. **`--offline` cargo/crates**: a crate that is neither in `arena.crates` nor in
   your bundle cannot be resolved.

Update this file whenever `scripts/doctor.sh` or `scripts/verify.sh` disagrees
with it — those two are the source of truth.
