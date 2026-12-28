# Architecture

## The constraint drives the design

```
        ┌─────────────────────────── arena.ai VM (Debian 12, amd64) ───────────────────────────┐
        │                                                                                      │
 egress │  pypi ✓   npm ✓   github ✓            deb.debian.org ✗   crates.io ✗   go ✗        │
        │                                                                                      │
        │   base image:  gcc · g++ · make · python3 · node · perl · git · imagemagick          │
        │                 ^ nothing else. no cmake, no X headers, no Xvfb, no gdb              │
        └──────────────────────────────────────────────────────────────────────────────────────┘
                                          ▲
                                          │  git clone (allowed)
                                          │
        ┌─────────────────────────────────┴────────────────────────────────────────────────────┐
        │ arena.libs                                                                           │
        │   vendor/deb/**        → replaces `apt-get install` (441 packages, dependency-ordered)│
        │   vendor/toolchains/** → replaces `apt-get install cmake` / rustup / Xvfb / pdfium    │
        │   vendor/crates/**     → replaces crates.io for `cargo build --offline`               │
        │   manifest/**          → proves what you have (sha256, inventory, provenance, gaps)   │
        │   scripts/**           → provisioning, diagnostics, display, verify                   │
        │   tools/**             → offline resolvers, wheel unpacker, crate vendoring           │
        │   tools/fetch/**       → Windows-side downloader for blocked hosts                    │
        └──────────────────────────────────────────────────────────────────────────────────────┘
```

Nothing in `scripts/` may touch the network. The one script that does,
`fetch-vendor.sh`, is meant to run on a developer machine and writes into
`vendor/` so the restriction never applies to it.

## Component map

| Layer | Files | Responsibility |
|-------|-------|----------------|
| Vendored payload | `vendor/deb/bookworm/amd64/*.deb`, `vendor/toolchains/*` | the bits that the VM cannot download |
| Integrity | `manifest/SHA256SUMS`, `packages.tsv`, `toolchains.tsv` | reproducibility, drift detection |
| Dependency logic | `tools/vendor-audit.py` | offline resolver: installable set, install order, missing packages, version drift, duplicate files |
| Rust | `tools/rust_toolchain.py`, `scripts/install-rust.sh` | unpack the split `arena-rust-toolchain` wheels (no `data4`, no `zstd` binary) |
| Crates | `tools/crates_vendor.py`, `tools/arena_crates.py`, `scripts/install-crates.sh` | checksum-verified `vendor/` tree for `cargo build --offline` |
| Fetching (offline side) | `tools/fetch/fetch_deps.py`, `spec.json` | runs on Windows: deb closure, Rust, crates, GitHub assets, bundle |
| Provisioning | `scripts/bootstrap.sh` → `install-debs.sh`, `install-toolchains.sh`, `install-xvfb-static.sh`, `install-rust.sh` | turn a fresh VM into a build machine |
| Environment | `scripts/env.sh`, `/etc/profile.d/arena-libs.sh` | make toolchains visible in non-login shells |
| Runtime | `scripts/display.sh`, `run-in-display.sh`, `screenshot.sh`, `xvfb-gl-stub.sh` | virtual display lifecycle, three selectable servers (`--xvfb`) |
| Online side | `scripts/provision-online.sh` → `install-pytools.sh`, `install-rust.sh`, `install-node-tools.sh`, `install-browser.sh`, `install-runtimes.sh` | everything the VM can fetch itself (PyPI + npm): Python tools, Rust, bun/deno/tsc/esbuild, headless Chromium, Go/JRE/uv |
| Browser | `scripts/browser.sh`, `tools/browser/cli.mjs` | screenshot / pdf / text / `check` with text, selector and console-error assertions |
| Truth | `scripts/doctor.sh`, `verify.sh`, `resources.sh` | what works (build + render), and what the machine physically has (CPU/RAM/disk/GPU/KVM) |
| Vendor hygiene | `tools/vendor-audit.py`, `tools/prune_debs.py`, `scripts/audit-deps.sh`, `scripts/prune-debs.sh` | closure checks, install order, and removal of superseded `.deb` versions |
| Transport | `tools/fetch/fetch_deps.py bundle|split|join` | zip the tree, cut it under GitHub's 100 MB per-file limit, reassemble with checksums |

## Provisioning flow

```
bootstrap.sh
 ├─ require_debian / require_x86_64          # refuse to pretend on the wrong host
 ├─ gen-manifest.sh --check (optional)       # sha256 of every vendored byte
 ├─ install-debs.sh
 │   ├─ vendor-audit.py --json               # → install_order[], blocked[], missing[]
 │   ├─ dpkg -i <ordered files>              # graceful: + --force-depends on the blocked tail
 │   ├─ dpkg --configure -a                  # pick up anything left unconfigured
 │   ├─ alias pkg-config → pkgconf           # gap in the base image
 │   └─ post-flight: libraries + Xvfb runnable?
 ├─ install-toolchains.sh
 │   ├─ cmake  → /opt/arena/libs/cmake/bin/{cmake,ctest,cpack} → /usr/local/bin
 │   ├─ rustc  → /opt/arena/libs/rustc (legacy, compiler only) → skipped if a real toolchain exists
 │   └─ pdfium → /opt/arena/libs/pdfium + /etc/ld.so.conf.d/arena-libs-pdfium.conf
 ├─ install-xvfb-static.sh                    # dependency-free Xvfb (glx + noglx)
 ├─ install-rust.sh                           # when a payload is present
 │   ├─ wheels → tools/rust_toolchain.py → /opt/arena/libs/rust/prefix/bin
 │   └─ verify libstd, run a smoke build
 ├─ write /etc/profile.d/arena-libs.sh + /opt/arena/libs/env.sh
 └─ doctor.sh                                 # report, never fail the bootstrap
```

`install-debs.sh` is the only place that touches the system package database, and
it always goes through the auditor's ordering so that `dpkg` never has to guess.

## Filesystem contract

| Path | Contents | Writable by |
|------|----------|-------------|
| `/opt/arena/libs` (`$ARENA_PREFIX`) | toolchains, pdfium, `gl-stub/`, `env.sh` | root |
| `/usr/local/bin` (`$ARENA_BIN_LINK_DIR`) | symlinks: `cmake`, `ctest`, `cpack`, `rustc`, `rustdoc`, `pkg-config` | root |
| `/tmp/arena-libs` (`$ARENA_STATE_DIR`) | display pid files, Xauthority, dpkg log | user |
| `/tmp/arena-build` (`$ARENA_BUILD_DIR`) | `verify.sh` build tree | user |

Every path is overridable by environment variable, so an unprivileged user can do
`ARENA_PREFIX=$HOME/.arena ARENA_BIN_LINK_DIR=$HOME/.local/bin ARENA_STATE_DIR=/tmp/x ./scripts/bootstrap.sh`
and get a user-local install (dpkg aside).

## Why a python dependency resolver instead of `apt`

`apt-get -f install` needs an index and a mirror. `dpkg -i *.deb` gives no
pre-flight information at all: it will happily unpack 441 packages, fail to
configure 13 of them, and leave you reading `/var/log/dpkg.log` to find out why
builds fail later. `tools/vendor-audit.py` answers the same questions locally in
~1.5 s, understands `Provides`, version operators, architecture qualifiers and
alternatives (`a | b`), and prints the fix instead of an error code.

## Verify flow

```
verify.sh (23 checks, --only / --json / --keep / --list)
 ├─ c          → examples/c/hello.c                 → compile + run
 ├─ cpp        → examples/cpp/hello.cpp             → compile + run
 ├─ cmake      → examples/cmake                     → configure, build, ctest
 ├─ python3    → examples/python/hello.py           → run
 ├─ node       → examples/node/hello.mjs            → run
 ├─ x11        → examples/x11/window.c              → Xvfb + screenshot + colour check
 ├─ gtk        → examples/gtk/hello_gtk.c           → GTK3 + Cairo + Pango + WebKitGTK check + screenshot
 ├─ pdfium     → examples/pdfium/pdf_pages.c        → open a generated PDF
 ├─ rust       → examples/rust/hello.rs             → PASS or SKIP (E0463 = no libstd)
 ├─ cargo      → cargo --version                    → PASS or SKIP
 ├─ crates     → examples/rust-offline              → cargo build --locked --offline
 ├─ gl         → examples/gl/gl_info.c              → GLX context + llvmpipe pixel check
 ├─ go         → examples/go/hello.go               → compile + run
 ├─ java       → Hello.java (temp fixture)          → javac + java
 ├─ bun        → examples/ts/hello.ts               → direct TS execution
 ├─ deno       → examples/ts/hello.ts               → direct TS execution
 ├─ nodetools  → examples/ts/hello.ts               → esbuild bundle + tsc --noEmit
 ├─ browser    → examples/browser/dashboard.html    → screenshot + assertions + PDF + console gate
 ├─ zig        → examples/c/hello.c                 → zig cc compile + run
 ├─ debug      → examples/debug/crash_demo.c        → gdb core dump + symbolized backtrace
 ├─ ghidra     → examples/c/hello.c ELF             → analyzeHeadless import + analysis (Java 25)
 ├─ pyghidra   → examples/ghidra/decompile_demo.py  → CPython PyGhidra DecompInterface on ELF main()
 └─ display    → display.sh start/stop              → socket up + clean teardown
```

A check that cannot run prints `SKIP` with the reason and the remediation command
— never a false `PASS`. Exit code is non-zero only for real failures.
`make preflight` chains `manifest-check`, `audit`, `selftest`, `verify`, and
`resources` into one command.

## Machine-readable output (`--json` schemas)

Tooling and agents should prefer `--json` over parsing terminal tables.
Scripts that run slow checks (`verify.sh --json`, `doctor.sh --json`) write
human progress to `stderr` and pure JSON to `stdout`, so `... --json | jq .`
works without noise.

### `scripts/verify.sh --json` (schema v1)

```json
{
  "schema_version": 1,
  "measured_at": "2026-12-27T20:00:00Z",
  "ok": true,
  "build_dir": "/tmp/arena-build",
  "log": "/tmp/arena-build/verify.log",
  "summary": {
    "total": 23,
    "passed": 23,
    "failed": 0,
    "skipped": 0
  },
  "failed": [],
  "checks": [
    {
      "name": "c",
      "status": "pass",
      "detail": "gcc + libc + libm",
      "duration_ms": 68
    }
  ]
}
```

| Field | Type | Notes |
|---|---|---|
| `schema_version` | `int` | currently `1`; incremented only on breaking field changes |
| `measured_at` | `string` | UTC ISO-8601 timestamp (`YYYY-MM-DDTHH:MM:SSZ`) |
| `ok` | `bool` | `true` iff `summary.failed == 0` (exit code is `0` when `true`, `1` when `false`) |
| `build_dir` / `log` | `string` | paths used during this invocation |
| `summary` | `object` | integer counts `total`, `passed`, `failed`, `skipped` (`total == len(checks)`) |
| `failed` | `string[]` | check names whose status is `"fail"` (`[]` when `ok` is `true`) |
| `checks[]` | `object[]` | ordered results: `name`, `status` (`"pass" \| "fail" \| "skip"`), `detail` (single line), `duration_ms` (`int`) |

### Other `--json` entry points

- `scripts/doctor.sh --json` → `{"prefix": "...", "capabilities": {...}}` (`ok` / `partial` / `no`).
- `scripts/resources.sh --json` → CPU, memory, disk, `/dev/shm`, GPU, virtualization, privileges/ulimits.
- `scripts/audit-deps.sh --json` → `vendor_total`, `selected`, `installable[]`, `blocked[]`, `missing_names[]`, `version_drift{}`, `install_order[]`.
- `scripts/browser.sh check ... --json` → `{"command": "check", "ok": bool, "errors": [...], "out": "...", "bytes": int, "ms": int}`.
- `scripts/screenshot.sh ... --compare-with base.png --json` → `{"ok": bool, "diff_pixels": int, "total_pixels": int, "diff_pct": float, "threshold_pct": float, "rmse": float}`.

