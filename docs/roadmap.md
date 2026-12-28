# Proposed improvements (roadmap)

Ordered by (impact ÷ effort). Each item states the current state, why it hurts,
what "done" looks like, and how to check it.

**Done in this branch** (kept below for the record, with the outcome):

| Item | Outcome |
|------|---------|
| #1 close the `.deb` closure | nearly done for base/display/gl/pdf/debug: **221** vendored, **208** installable, **13** blocked (7 GTK3/WebKitGTK + 6 version drift) → §1 |
| #2 make Rust real | **done**: rustc 1.97.0 + cargo + clippy + rustfmt + libstd + LLVM tools + wasm32 (wheels vendored in `vendor/toolchains/rust-pypi/`), offline crate builds ([rust.md](rust.md)) |
| #3 ship a debugger | **done**: `gdb` 13.1 (+ `libc6-dbg`), `strace`, `ltrace`, `valgrind`, `file` vendored; `scripts/debug-core.sh`; `verify.sh` `debug` core+bt check passes |
| #6 missing languages (Go, Java, Ghidra, Zig, PyGhidra) | **done**: Temurin JDK 21 + PyPI JRE 25 (`jdk4py`), Ghidra 12.2 + offline `PyGhidra` (`arena-pyghidra`, `examples/ghidra/decompile_demo.py`), Go 1.27 (`GOPROXY=direct`), Zig 0.17 (`zig cc`) |
| #7 display layer | **done**: three selectable servers incl. two static `Xvfb` builds, real OpenGL, `xdotool`, `scrot`, `x11vnc`, `xfonts-base`/`xfonts-utils` ([virtual-display.md](virtual-display.md)) |
| #8 script self-tests | **done**: `scripts/test-scripts.sh` (clean `env.sh`, `audit-deps.sh --summary`, `--dry-run`, `display.sh`, `gen-manifest.sh --check`, `vendor-audit.py`) wired into `make selftest` & CI |
| #16 faster idempotent `.deb` bootstrap | **done**: `scripts/install-debs.sh` skips packages already `install ok installed` at the exact `(Package, Version)` unless `--force` |
| — Windows fetcher | **done**: `tools/fetch/fetch_deps.py` (`debs`/`rust`/`crates`/`github`/`stacks`/`bundle`/`split`/`join`) + `spec.json` (`default_profiles` incl. `debug`) + `fetch-all.ps1` |
| — "what is blocked" & limits | **done**: [inventory.md](inventory.md) and [limits.md](limits.md) (`scripts/resources.sh`), regenerated from measurements |
| — machine-readable & preflight | **done**: `verify.sh --json` (schema v1, [architecture.md](architecture.md#machine-readable-output---json-schemas)), `audit-deps.sh --summary`, and `make preflight` |

---

## P0 — the remaining closure gap

### 1. Close the `.deb` dependency closure (GTK3/WebKitGTK + drift)

**Now:** 221 vendored packages, 208 installable, **13 cannot be configured in
`--strict` mode**, 38 names missing — exclusively the GTK3/WebKitGTK `-dev`
chain (`libatk*`, `libcairo2-dev`, `libpango1.0-dev`, `libgdk-pixbuf-2.0-dev`,
`libepoxy-dev`, `libffi-dev`, `libmount-dev`, `libpcre2-dev`, `gir1.2-*`,
`libgtk-3-0/-common`, `libwebkit2gtk-4.1-0` …) plus 6 exact-version runtime
drifts (`libegl-mesa0`, `liblzma-dev`, `libssl-dev`, `libxi-dev`,
`libzstd-dev`, `zlib1g-dev`). Full list:
[inventory.md](inventory.md#3-the-vendored-set-exactly).

**Fastest fix:** `py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui` on
Windows (it resolves the closure), then `bundle` and re-run `tools/vendor-audit.py`.

**Why it hurts:** `cpp-base`, `display`, `gl`, `pdf`, and `debug` now all
install cleanly, so only GTK3/WebKitGTK projects remain blocked in strict mode.
An "offline package repository" that fails `--strict` on its remaining `-dev`
tail still trips callers expecting zero unmet deps.

**Done when:** `./scripts/audit-deps.sh --require-all` exits 0, and
`sudo ./scripts/install-debs.sh --strict` succeeds with zero forced dependencies.

**How:** fetch `cpp-gui` (and matching runtime pins or drop the unneeded GTK3
stubs), run `./scripts/gen-manifest.sh`, commit, then `./scripts/verify.sh` on
the VM. Add a CI job that runs `audit-deps.sh --require-all` against a
`debian:12` container so the closure cannot silently rot again.

### 2. Make Rust real ✅ done

**Was:** `rustc` 1.97 without `libstd` — `rustc hello.rs` failed with `E0463`, no
`cargo`, no crates.

**Now:** the 4 `arena-rust-toolchain` wheels (283 MB) are vendored in
`vendor/toolchains/rust-pypi/`, `scripts/install-rust.sh` installs them
offline through `tools/rust_toolchain.py` (fixes the upstream `data4` import and
the external-`zstd` dependency), `scripts/install-crates.sh` builds a verified
`vendor/` tree, and `verify.sh` passes `rust`, `cargo` and `crates`.

**Remaining:** `rustdoc` (no `cargo doc`), the `rust-analyzer` binary, and
cross-targets other than `x86_64` + `wasm32`. Options: fetch the official
`rust-docs`/`rust-src` components, or add them to the PyPI payload.

### 3. Ship a debugger ✅ done

**Was:** no `gdb`, `lldb`, `strace`, `ltrace`, `valgrind`; `scripts/doctor.sh`
reported `debug with gdb: NO`.

**Now:** the `debug` profile (`gdb` 13.1, `libc6-dbg`, `strace` 6.1, `ltrace`
0.7.3, `valgrind` 3.19.0, `file` 5.44) is vendored in `vendor/deb/` and included
in `default_profiles` in `tools/fetch/spec.json`; `scripts/debug-core.sh` extracts
core files and symbolized backtraces without a PTY (even with `ulimit -Hc = 0`);
`scripts/doctor.sh` reports `debug with gdb: YES`; and `scripts/verify.sh` runs
the `debug` check (compiles `examples/debug/crash_demo.c`, captures a core dump,
loads it in `gdb`, and verifies symbolized frames).

### 4. CI that mirrors the VM

**Now:** the pipeline exists at `.github/workflows-updates/ci.yml` but is not
active, because the GitHub App that pushes here cannot write to
`.github/workflows/`.

**Done when:** a GitHub Actions workflow runs, inside `debian:12`. The pipeline
is already written — copy `.github/workflows-updates/ci.yml` (the App that pushes
here cannot write to `.github/workflows/`) to
`.github/workflows/ci.yml` (that step needs a token with `workflows` permission):

```yaml
- run: ./scripts/gen-manifest.sh --check
- run: ./scripts/audit-deps.sh --require-all
- run: sudo ./scripts/install-debs.sh --strict
- run: sudo ./scripts/install-toolchains.sh
- run: ./scripts/doctor.sh --strict
- run: ./scripts/verify.sh
- run: shellcheck -x scripts/*.sh scripts/lib/*.sh   # shellcheck-py wheel
- run: python3 -m py_compile tools/vendor-audit.py
```

Plus a scheduled job that compares the vendored set against a fresh
`apt-get install --print-uris` resolution to catch upstream removals.

---

## P1 — capability gaps that block real projects

### 5. A GUI toolkit set (the display can render; almost nothing can use it)

> Status: the display now does OpenGL, but no toolkit is installed. The `cpp-gui`
> and `tauri` profiles in `tools/fetch/spec.json` resolve the whole chain.

**Now:** raw Xlib/Xaw only. No Xft, cairo, pango, GTK, Qt, Tcl/Tk, `python3-tk`.
Every "build a desktop app and screenshot it" request fails at `./configure`.

**Done when:** `examples/gtk/hello.c` and a Tkinter script both run under
`run-in-display.sh` and produce non-empty screenshots.

**How:** vendor `libxft2`, `libfontconfig1-dev`, `libcairo2(-dev)`,
`libpango1.0(-dev)`, `libgdk-pixbuf-2.0-0`, `libgtk-3(-dev)`, `qtbase5-dev`,
`tcl`, `tk`, `python3-tk`. That is ~60 packages — worth a second vendor group,
e.g. `vendor/deb/bookworm/amd64/gui/`, installed by `install-debs.sh --group gui`.

### 6. Add the missing languages

| Language | Cheapest realistic path | Status here |
|----------|------------------------|-------------|
| Zig | `scripts/install-pytools.sh --profile zig` (PyPI wheel) | ✅ done in this repo |
| Java (JRE) | `scripts/install-pytools.sh --profile java` (jdk4py 25 wheel; won't shadow JDK `javac`) | ✅ done (used by Ghidra 12.2) |
| Java (JDK) | Temurin 21 split archive in `vendor/stacks/jdk/` (`bootstrap.sh` / `--vendor`) | ✅ done (`javac`, `java`, `jar`, `jshell`) |
| Ghidra + PyGhidra | Ghidra 12.2 split archive in `vendor/stacks/ghidra/` + `jdk4py` 25 + offline `PyGhidra` wheels | ✅ done (`analyzeHeadless`, `ghidraRun`, `arena-pyghidra`) |
| Go | PyPI `golang-bin` (`install-runtimes.sh --pypi go`) + `GOPROXY=direct` | ✅ done (`verify.sh` `go`) |
| Native/Data PyPI CLIs | `scripts/install-pytools.sh --profile native` / `--profile data` | ✅ done (`patchelf`, `maturin`, `scons`, `sqlite-utils`, `duckdb`) |
| .NET | Microsoft's tarball is on `dot.net`, blocked; fetch via `fetch_deps.py stacks --name dotnet` | bundle slot ready |
| Ruby / PHP / Lua | prebuilt archive in `vendor/stacks/` (`fetch_deps.py stacks --name php`) or compile from GitHub source | PHP slot ready / Ruby, Lua todo |
| Haskell / OCaml | large, low demand → last | todo |

Each addition follows the four-step pattern in [languages.md](languages.md):
acquire → vendor → install idempotently → prove with an example + a `verify.sh`
check + a `doctor.sh` line.

### 7. Make the display layer production-grade

- `--dpi` and font path plumbing (`fontconfig` config written by `display.sh`).
- Optional tiny window manager so multi-window apps behave (needs `twm`/`fluxbox`).
- `xdotool` for synthetic clicks/typing → real UI interaction tests.
- `x11vnc` + a small web viewer for live inspection from the Arena preview.
- Video capture (`ffmpeg -f x11grab`) for "prove the animation ran" checks.
- A `screenshot --compare-with baseline.png` mode returning a diff score, so
  visual regressions are testable rather than eyeballed.

### 8. Self-tests for the scripts ✅ done

`scripts/test-scripts.sh` (wired into `make selftest`, `make preflight`, and
`.github/workflows-updates/ci.yml`) tests the repository scripts in isolated
temporary directories without mutating `/opt/arena/libs`:
`env.sh` in clean `env -i` + `set -u` + idempotent `PATH`,
`audit-deps.sh --summary/--missing-list/--order/--json`,
installer dry-runs and `--list` entrypoints, `display.sh` state validation,
`gen-manifest.sh --check` positive/corrupt-hash checks, and `vendor-audit.py`
version/dependency parsing.

---

## P2 — hygiene and ergonomics

9. **Record provenance.** ✅ **manifest provenance** live via
   `tools/vendor_sources.py --check` and `manifest/sources.json`.
10. **Repository weight.** ~1.3 GB in `vendor/` (773 MB `vendor/stacks/` for
    JDK 21 + Ghidra 12.2, 283 MB Rust PyPI wheels, 134 MB `.deb`s, 94 MB
    CMake/PDFium/static Xvfb; legacy compiler-only tarball removed). Options:
    keep as-is (simplest, 100% offline), or generate lean transfer bundles with
    `fetch_deps.py bundle --lean`.
11. **Machine-readable output everywhere.** ✅ **done**: `doctor.sh --json`,
    `resources.sh --json`, `audit-deps.sh --json`, `audit-deps.sh --summary`,
    `browser.sh check --json`, and `verify.sh --json` (schema v1) are all
    implemented and documented in
    [architecture.md](architecture.md#machine-readable-output---json-schemas).
12. **`--offline` hardening.** Add a `scripts/assert-offline.sh` used by CI to
    fail if any provisioning script references a non-allowlisted host; run the
    suite inside a network namespace with only the allowlist routed.
13. **arm64 support.** Everything is `amd64`-only. Structure the vendor tree by
    architecture (`vendor/deb/bookworm/{amd64,arm64}/`) so a second target does
    not require a rewrite.
14. **SBOM + licenses.** `manifest/INVENTORY.md` lists packages; generate a
    proper SPDX/CycloneDX SBOM (`dpkg-deb` fields + checksums) so downstream can
    audit licensing.
15. **Signed manifests.** `SHA256SUMS` currently proves integrity, not
    authenticity. Add `SHA256SUMS.minisig` and verify it in `bootstrap.sh`.
16. **Faster bootstrap.** ✅ **partially done**: `scripts/install-debs.sh` skips
    already-installed packages matching `install ok installed` at the exact
    `(Package, Version)` unless `--force` is passed.

---

## What is deliberately *not* planned

- **A full apt replacement** (PEP-425-style solver, repository metadata, signatures).
  `tools/vendor-audit.py` is ~400 lines and solves the actual problem; a real
  solver is not worth the maintenance here.
- **ISOLATED containers inside the VM.** The sandbox is already the isolation
  boundary.
- **Chasing upstream versions.** The set targets Debian 12 exactly. Mixing
  suites is how "works on my machine" starts.
