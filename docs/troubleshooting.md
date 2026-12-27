# Troubleshooting

Every entry below was observed on a real arena.ai VM. Start with
`./scripts/doctor.sh` — it usually names the missing piece directly.

## Provisioning

| Symptom | Cause | Fix |
|---------|-------|-----|
| `dpkg: dependency problems prevent configuration of xvfb` | the vendor set is not a closed closure (`libgl1` and friends are absent) | `sudo ./scripts/install-debs.sh --graceful`, or vendor the gaps: `./scripts/fetch-vendor.sh --missing` |
| `dpkg: error processing archive ... : cannot access archive` | a file with a space in its name reached the shell unquoted | filenames under `vendor/` must be plain Debian names (a stray `name (1).deb` was removed for this reason) |
| `apt-get install` hangs or returns `Temporary failure resolving 'deb.debian.org'` | egress is allowlisted, apt is not | this is by design: use `vendor/`, never apt |
| `error while loading shared libraries: libGL.so.1` when starting `Xvfb` | `libgl1` is not vendored | `./scripts/xvfb-gl-stub.sh` then `./scripts/display.sh start` (2D only) |
| `install-toolchains.sh` says *libstd is NOT present* | the vendored Rust tarball is the `rustc` component only | expected; see [languages.md](languages.md) |
| scripts cannot write `/opt/arena/libs` | prefix is root-owned | run with `sudo`, or export `ARENA_PREFIX=$HOME/.arena ARENA_BIN_LINK_DIR=$HOME/.local/bin` |

## Building C/C++

| Symptom | Cause | Fix |
|---------|-------|-----|
| `fatal error: X11/Xlib.h: No such file or directory` | `libx11-dev` not installed | `sudo ./scripts/install-debs.sh` |
| `/usr/bin/ld: cannot find -lX11` | dev package absent or `ldconfig` cache stale | install the `.deb`, then `sudo /sbin/ldconfig` |
| `pkg-config: command not found` | base image ships `pkgconf` under a different name | `sudo ./scripts/install-debs.sh` creates the `pkg-config` alias |
| `CMake Error: Could not create named generator Unix` | a quoted generator was split into two arguments | use an array: `cmake -G "Unix Makefiles"` |
| `CMake Error: generator : Ninja does not match the generator used previously` | stale `CMakeCache.txt` from another generator | delete the build dir (`verify.sh` now always does) |
| `cannot find -lGL` / GLX headers missing | no GL stack at all | impossible offline today; see [roadmap.md](roadmap.md) |

## Python / Node

| Symptom | Cause | Fix |
|---------|-------|-----|
| `error: externally-managed-environment` (PEP 668) | Debian's system Python refuses `pip install` | `python3 -m venv /tmp/venv && /tmp/venv/bin/pip install ...` (this repo's `install-pytools.sh` does exactly that) |
| `ModuleNotFoundError: No module named 'tkinter'` | `python3-tk` not installed, no toolkit libs | not available; use a web UI or raw X11 |
| `npm ERR! network` only for some packages | package pulls from a non-allowlisted registry | pin to packages served by `registry.npmjs.org`, or vendor a tarball |

## Rust

| Symptom | Cause | Fix |
|---------|-------|-----|
| `error[E0463]: can't find crate for 'std'` | toolchain has no `libstd` | `./scripts/fetch-vendor.sh --rust` (networked machine) |
| `cargo: command not found` | cargo is a separate component | same as above; or build with `rustc` for `no_std` |
| `error: no matching package named ...` | `static.crates.io` is blocked | vendor with `cargo vendor` on a networked machine |

## Virtual display

| Symptom | Cause | Fix |
|---------|-------|-----|
| `Error: Can't open display: ` | `DISPLAY` unset in a non-login shell | `eval "$(./scripts/display.sh env)"` |
| screenshot is a 2-colour grey PNG | nothing was drawn yet (empty root window) | draw after the first `Expose`; add `--delay` |
| app never returns | no window manager, app waits for a WM | run with `--timeout`, or make the app self-terminate |
| `xdpyinfo: command not found` | `x11-utils` is not vendored | add it: `./scripts/fetch-vendor.sh --add x11-utils`; meanwhile `display.sh status` reports geometry |
| two parallel jobs clash on `:99` | fixed display number | let `display.sh` pick, or pass `--display :101` |

## Files, tools, misc

| Symptom | Cause | Fix |
|---------|-------|-----|
| `file: command not found` | not in the base image | `sudo ./scripts/install-debs.sh`; if still absent, `readelf`/`objdump`/`ldd` cover most needs |
| `gdb`/`strace`/`valgrind` missing | not vendored | build with `-g -fsanitize=address,undefined`, use core dumps (`ulimit -c unlimited` + `addr2line`), or add gdb via `fetch-vendor.sh` |
| ImageMagick refuses to convert PDF (`not authorized`) | Debian's `policy.xml` blocks the PDF coder (Ghostscript dependency) | use PDFium (`$PDFIUM_ROOT`) instead of `convert` for PDF work |
| clock/locale weirdness in tests | container locale is `C`, TZ is UTC | set `TZ=UTC LC_ALL=C.UTF-8` explicitly in tests |
| `sha256sum -c` fails after a `git clone` | a vendored file was truncated or transformed | re-clone; never let a text-mode tool touch `vendor/` (`.gitattributes` marks them `binary`) |

## Escalation checklist

1. `./scripts/doctor.sh` — capability report.
2. `./scripts/audit-deps.sh` — is the vendored set closed?
3. `./scripts/gen-manifest.sh --check` — is `vendor/` intact and complete?
4. `./scripts/verify.sh --keep` — the smoke suite, with the build tree kept in
   `/tmp/arena-build` and a full log at `/tmp/arena-build/verify.log`.
