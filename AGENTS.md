# For the agent that was handed this link

You are on an **arena.ai VM**: Debian 12, no GPU, an egress allowlist, and a
deliberately small base image. This repository exists so you can still build,
run, test and visually check software. Follow this page; the details are linked.

```
repo   : https://github.com/Ulyanique/arena.libs
docs   : docs/stack.md   (what works, per stack)   docs/inventory.md (what is blocked)
verify : scripts/verify.sh (21 checks, PASS/FAIL/SKIP with reasons)
```

---

## 1. Provision (2 minutes, no uploads)

```bash
git clone https://github.com/Ulyanique/arena.libs.git
cd arena.libs
sudo scripts/bootstrap.sh --online   # vendored .debs/toolchains/Rust + PyPI/npm (or `make setup`)
source /opt/arena/libs/env.sh        # PATH, JAVA_HOME, GOPROXY, browser libs
scripts/doctor.sh                    # capabilities, live
scripts/verify.sh                    # prove it: build + run + render + debug (--json supported)
make preflight                       # manifest-check + audit + selftest + verify + resources
```

`bootstrap.sh` alone is strictly offline (`make bootstrap`). Passing `--online`
runs `scripts/provision-online.sh` right afterward using the two hosts the VM
*can* reach — **PyPI** and the **npm registry** — or you can run each piece individually:

```bash
sudo scripts/install-rust.sh --source pypi --download    # rustc, cargo, clippy, rustfmt, libstd
sudo scripts/install-node-tools.sh --profile full        # bun, deno, esbuild, tsc, sharp
sudo scripts/install-browser.sh                          # headless Chromium 158
sudo scripts/install-runtimes.sh --pypi all              # Go 1.27, JRE 25, uv
sudo scripts/install-pytools.sh --profile all            # ninja, meson, pytest, ruff, zig, ...
```

After that you can build **C, C++, Java (JDK 21), Rust, Go, Python, Node/TypeScript, Bun, Deno,
Zig**, reverse-engineer binaries with **Ghidra 12.2** (`analyzeHeadless` using Java 25),
run GUIs on a virtual display with **OpenGL**, produce PDFs through PDFium, and take
**screenshots of web pages** with Chromium.

---

## 2. Daily commands

```bash
# C / C++
gcc -O2 app.c -lm -o app && ./app
cmake -S . -B build && cmake --build build -j"$(nproc)" && ctest --test-dir build

# Rust
cargo new demo && cd demo && cargo run                   # no deps: offline
scripts/install-crates.sh . --from-arena                 # deps via arena.crates
cargo build --locked --offline && cargo clippy -- -D warnings

# Go (modules resolve through git; proxy.golang.org is blocked)
go mod tidy && go build ./... && go test ./...

# Node / TS
npm install && npx tsc --noEmit
npx esbuild src/app.ts --bundle --outfile=dist/app.js
bun run src/app.ts

# Virtual display (GUI apps, screenshots of native windows)
scripts/display.sh start --xvfb static-glx    # prints: export DISPLAY=:99
scripts/run-in-display.sh --screenshot /tmp/app.png -- ./my-gui-app

# Web pages: screenshot, PDF, assertions, console errors
scripts/browser.sh screenshot dist/index.html --out /tmp/shot.png --width 1440
scripts/browser.sh check dist/index.html --out /tmp/shot.png \
    --expect-text "Sign in" --expect-selector "#app" --fail-on-console-error
scripts/browser.sh pdf report.html --out /tmp/report.pdf
```

---

## 3. Rules of this environment

1. **Never `apt-get install`** — the mirrors are blocked. Use `vendor/` (already
   installed by `bootstrap.sh`) or fetch on a non-restricted machine.
2. **`curl`/`pip`/`npm` on the VM work only for PyPI, npm and `github.com`/`api.github.com`.**
   `release-assets.githubusercontent.com`, `go.dev`, `nodejs.org`, `dl.google.com`
   and the .NET CDN are blocked — GitHub *release assets* are blocked too, even
   though the repository page loads.
3. **`raw.githubusercontent.com` is blocked**: use `api.github.com` (see
   `tools/arena_crates.py`) or `codeload.github.com` tarballs.
4. **Check before you claim.** `scripts/doctor.sh` (capabilities) and
   `scripts/verify.sh` (build/run) are the source of truth; run them after any
   provisioning step and quote their output.
5. **Prefer `--offline` builds** when the dependency set is fixed
   (`cargo build --locked --offline`, `pip install --no-index -f …`), so a later
   run cannot silently change.
6. **Report gaps honestly.** If something is missing, say which row of
   `docs/stack.md` it is and which command closes it.
7. **Respect the hardware budget.** The VM has **2 vCPU, 3.9 GB RAM, ~10 GB
   free disk, no GPU, no `/dev/kvm`, no container engine**. Nothing you install
   changes that: no CUDA, no `docker build`, no Android emulator, and a 3 GB
   model does not fit. Build with `-j2`, keep one heavy service at a time, and
   for "can I run X here?" read [docs/limits.md](docs/limits.md) — or run
   `scripts/resources.sh` and quote its verdict line.

---

## 4. When something is missing

```powershell
# On a Windows/macOS machine with normal internet access, inside a checkout.
# One command does the whole sequence below (cpp-base, display, gl, pdf, debug + bundle):
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1
#   -Everything  -> every .deb profile plus Go, JDK, .NET, PHP, jq/rg/fzf/gh
#   -WithStacks  -> only those runtimes        -DryRun -> plan only

# Manual equivalent, step by step:
py -3 tools\fetch\fetch_deps.py doctor                  # what is reachable here
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui  # Debian closures (GTK3, gdb, ...)
py -3 tools\fetch\fetch_deps.py rust --source pypi
py -3 tools\fetch\fetch_deps.py crates --lock Cargo.lock
py -3 tools\fetch\fetch_deps.py stacks --all            # Go, JDK, .NET, PHP, jq/rg/fzf/gh
py -3 tools\fetch\fetch_deps.py url <https://…>         # anything else
py -3 tools\fetch\fetch_deps.py bundle                  # dist\arena-libs-bundle-*.zip
```

Bring the zip to the VM (file panel, `scp`, release asset, gist), unzip it over
the checkout, then:

```bash
sudo scripts/bootstrap.sh && scripts/verify.sh
scripts/install-runtimes.sh --vendor
```

Versions are pins in `tools/fetch/spec.json` — no code changes needed to switch
Rust/Go/JDK/Chromium versions.

---

## 5. Capability summary (short)

Hardware ceiling, measured with `scripts/resources.sh`: 2 vCPU (AVX2/AVX-512),
3.9 GB RAM, no swap by default, 20 GB disk with ~10 GB free after provisioning,
no GPU (`llvmpipe`/SwiftShader only), no `/dev/kvm`, no docker, no audio/video
devices. Everything outside the repository is wiped between sessions.


| Works now, no upload | Needs a bundle |
|----------------------|----------------|
| C, C++ (gcc 12), CMake, Make, ASan/UBSan | GTK3/Qt/wxWidgets GUI dev |
| Java 21 (`javac`, `java`, `jar`, `jshell`) + Java 25 JRE | .NET SDK |
| Ghidra 12.2 (`analyzeHeadless`, `ghidraRun`, PyGhidra) | PHP, Ruby |
| Rust 1.97 (rustc/cargo/clippy/fmt/libstd/wasm32) | cross-targets (arm/musl) |
| Go 1.27 + modules via git | jq, rg, fzf, gh, yq |
| Python 3.11 (+uv, pytest, ruff) | |
| Node 22, TypeScript, esbuild, bun, deno | |
| Zig 0.17 (`zig cc`) | |
| Chromium 158: screenshots, PDF, WebGL, console checks | |
| Xvfb + OpenGL 4.5 (llvmpipe), PDFium 152 | |
| `gdb`, `strace`, `ltrace`, `valgrind` | |

Full table with sources: [`docs/stack.md`](docs/stack.md).
