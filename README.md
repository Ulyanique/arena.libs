# arena.libs

Vendored build dependencies and provisioning scripts for the **arena.ai agent VM** —
everything needed to *compile*, *run on a virtual display*, *test* and *debug*
software on a machine that cannot reach the Debian mirrors.

```console
$ sudo ./scripts/bootstrap.sh      # install everything that is vendored
$ ./scripts/doctor.sh              # what can this VM do right now?
$ ./scripts/verify.sh              # build + run every smoke test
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
| Rust | `rustc` 1.97.0 compiler | ⚠️ **no `libstd`, no `cargo`** — only `no_std` code compiles, see [docs/languages.md](docs/languages.md) |
| Zig / Java | via PyPI wheels: `ziglang` 0.17 (also `zig cc`), `jdk4py` 25 (JRE only) | `scripts/install-pytools.sh --profile zig` / `--profile java` |
| Virtual display | `Xvfb` 21.1.7, `xauth`, `xvfb-run` | starts even where `libGL` is missing, via the [GL linkage stub](docs/virtual-display.md) |
| X11 development | `libX11`, `libxcb`, `libXext`, `libXrender`, `libXaw`, `libXt`, `libxkbcommon` headers + libs | enough for hand-written Xlib/Xaw applications |
| Imaging | `libpng`, `libjpeg`, `libtiff`, `libwebp`, `liblcms2`, `zlib`, `liblzma`, `libzstd`, `libdeflate` — runtime **and** `-dev` | as vendored `.deb`s |
| PDF | **PDFium 152.0.7947.0** shared library + headers + CMake config | renders/inspects PDFs without Poppler/Chromium |
| Screenshots | ImageMagick `import`/`convert` (base image) | `scripts/screenshot.sh` wraps it |
| Debugging | `addr2line`, `readelf`, `objdump`, `ldd` | `gdb`, `lldb`, `valgrind`, `strace` are **not** vendored — see [docs/troubleshooting.md](docs/troubleshooting.md) |

Verified end-to-end by `scripts/verify.sh` on a fresh VM:

```
PASS c      PASS cpp    PASS cmake  PASS python  PASS node
PASS x11    PASS pdfium PASS zig    PASS display
SKIP rust   (toolchain has no libstd)
```

![X11 smoke test rendering on Xvfb](docs/assets/x11-smoke.png)

## 3. Layout

```
arena.libs/
├── vendor/
│   ├── deb/bookworm/amd64/      85 .deb files (187 MB) - the offline apt replacement
│   └── toolchains/              cmake, rustc, pdfium archives
├── manifest/
│   ├── SHA256SUMS               checksums of every vendored byte
│   ├── packages.tsv             package/version/size/sha256/depends inventory
│   ├── toolchains.tsv           toolchain inventory
│   ├── INVENTORY.md             human summary
│   └── missing-packages.txt     the known gaps, ready to fetch
├── scripts/
│   ├── bootstrap.sh             provision this VM (debs + toolchains + env)
│   ├── install-debs.sh          .deb set, dependency-ordered
│   ├── install-toolchains.sh    cmake / rustc / pdfium
│   ├── display.sh               start|stop|status a virtual display
│   ├── run-in-display.sh        run a command in a throw-away display
│   ├── screenshot.sh            capture the display to PNG
│   ├── doctor.sh                capability report
│   ├── verify.sh                build+run smoke tests (CI-usable)
│   ├── audit-deps.sh            are the vendored deps closed?
│   ├── xvfb-gl-stub.sh          emergency libGL.so.1 shim
│   ├── gen-manifest.sh          regenerate manifest/
│   ├── env.sh                   PATH/env for non-login shells
│   ├── install-pytools.sh       ninja/meson/pytest/zig/... from PyPI (needs network)
│   └── fetch-vendor.sh          run on a *networked* machine to add packages
├── tools/vendor-audit.py        offline dependency resolver
├── examples/                    C, C++, CMake, Python, Node, X11, PDFium, Rust samples
│   └── ci/github-actions.yml    ready-to-enable CI pipeline (needs `workflows` scope)
└── docs/                        architecture, virtual display, offline recipes, gaps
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
| `--strict` | never force a dependency; skips the 18 packages with unmet deps (including `xvfb`) |
| `--skip-debs`, `--skip-toolchains` | partial runs |
| `--check` | verify only: checksums + capability report, changes nothing |
| `--verify-checksums` | validate every vendored file against `manifest/SHA256SUMS` |

### 4.2 A virtual display

```bash
./scripts/display.sh start --size 1600x900x24   # prints: export DISPLAY=:99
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
```

### 4.4 Testing and debugging

```bash
./scripts/verify.sh                      # all smoke tests, exit 1 on failure
./scripts/verify.sh --only x11 --keep    # one check, keep the build tree
./scripts/doctor.sh --json               # capability map for tooling
```

`scripts/verify.sh` is the regression suite for this repository: run it after
any change to `vendor/`, `scripts/` or the base image.

Debugging has no `gdb`, `lldb`, `valgrind` or `strace` in the image — see
[docs/troubleshooting.md](docs/troubleshooting.md) for what to do instead
(`addr2line`, `catchsegv`-free core dumps via `ulimit -c`, `LD_DEBUG`, sanitizers
built into gcc, and adding `gdb` through `fetch-vendor.sh`).

### 4.5 Extra tools from PyPI

PyPI is reachable from the VM even though apt is not, and several "apt-only"
tools ship as self-contained wheels:

```bash
./scripts/install-pytools.sh                  # ninja, meson, pytest, pytest-xdist (default)
./scripts/install-pytools.sh --profile lint   # ruff, shellcheck, clang-format, mypy
./scripts/install-pytools.sh --profile zig    # ziglang: zig + `zig cc` as a C compiler
./scripts/install-pytools.sh --profile java   # jdk4py: JRE (no javac)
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
from *version drift*. On a pristine VM it reports 12 missing packages and 3
version drifts — the honest state of this repository, documented in
[manifest/missing-packages.txt](manifest/missing-packages.txt).

## 5. Extending the vendor set

The VM cannot fetch packages; a developer machine can.

```bash
# on a machine with Debian mirror access:
./scripts/fetch-vendor.sh --missing              # the known gaps
./scripts/fetch-vendor.sh --add libgl1 x11-utils # anything else
./scripts/fetch-vendor.sh --rust                 # rust-std + cargo (static.rust-lang.org)
./scripts/gen-manifest.sh                        # refresh checksums + inventory
git add vendor manifest && git commit -m "vendor: add libgl1"

# back on the arena VM:
git pull && ./scripts/install-debs.sh --strict && ./scripts/verify.sh
```

Rules for adding a vendored file:

1. it must be reproducible from a public URL recorded in `manifest/`;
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

See [docs/roadmap.md](docs/roadmap.md) for the prioritized list. The headline
items: the `.deb` closure is incomplete (no `libgl1`, `libxpm4`, `x11-common`,
`x11-utils`, no GUI toolkit at all), Rust cannot build normal binaries, there is
no debugger, and no `.NET`/Java/Go/Ruby/PHP/Lua/Zig/Haskell toolchain is vendored
— so "any language" is currently only C, C++, Python, Node and Perl.

## 8. Docs

| Document | Contents |
|----------|----------|
| [docs/architecture.md](docs/architecture.md) | how the pieces fit, script reference, data flow |
| [docs/virtual-display.md](docs/virtual-display.md) | Xvfb, the GL stub, screenshots, GUI gotchas |
| [docs/offline-recipes.md](docs/offline-recipes.md) | what to do when a mirror is blocked (per ecosystem) |
| [docs/languages.md](docs/languages.md) | per-language status and how to add each |
| [docs/troubleshooting.md](docs/troubleshooting.md) | symptom → cause → fix table |
| [docs/roadmap.md](docs/roadmap.md) | proposed improvements, prioritized |

Русская версия: [README.ru.md](README.ru.md).

## License

MIT — see [LICENSE](LICENSE). Vendored binaries keep their own licenses; the
`.deb` files are unmodified Debian bookworm packages, and `manifest/packages.tsv`
records exactly which versions are shipped.
