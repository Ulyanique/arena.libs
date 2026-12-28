# Troubleshooting

Every entry below was observed on a real arena.ai VM. Start with
`./scripts/doctor.sh` — it usually names the missing piece directly.

## Provisioning

| Symptom | Cause | Fix |
|---------|-------|-----|
| `dpkg: dependency problems prevent configuration of xvfb` | the vendor set is not a closed closure (`libgl1` and friends are absent) | `sudo ./scripts/install-debs.sh --graceful`, or vendor the gaps: `./scripts/fetch-vendor.sh --missing` |
| `dpkg: error processing archive ... : cannot access archive` | a file with a space in its name reached the shell unquoted | filenames under `vendor/` must be plain Debian names (a stray `name (1).deb` was removed for this reason) |
| `apt-get install` hangs or returns `Temporary failure resolving 'deb.debian.org'` | egress is allowlisted, apt is not | this is by design: use `vendor/`, never apt |
| `error while loading shared libraries: libGL.so.1` when starting `Xvfb` | `libgl1` was not installed | fixed by the vendored GL set; otherwise `./scripts/display.sh start --xvfb static-noglx` (no packages needed) or `./scripts/xvfb-gl-stub.sh` (2D only) |
| `install-toolchains.sh` says *libstd is NOT present* | the vendored Rust tarball is the `rustc` component only | `sudo scripts/install-rust.sh --source pypi` (see [rust.md](rust.md)) |
| scripts cannot write `/opt/arena/libs` | prefix is root-owned | run with `sudo`, or export `ARENA_PREFIX=$HOME/.arena ARENA_BIN_LINK_DIR=$HOME/.local/bin` |

## Resources

| Symptom | Cause | Fix |
|---|---|---|
| build or test dies with `Killed` / `signal: killed` | OOM: 3.9 GB RAM, no swap | `-j2`, `CARGO_PROFILE_DEV_DEBUG=0`, or add a swapfile — see [limits.md](limits.md#3-soft-limits--fixable-here) |
| `Too many open files` / `EMFILE` (Chromium, watchers, large projects) | `nofile` default is 1024 | `ulimit -n 65535` before the command (hard limit is 524288) |
| a build takes far longer than on a laptop | 2 vCPU, software rendering | expected; parallelism above 2 gains nothing, and llvmpipe screenshots are CPU-bound |
| CUDA/ROCm/torch wants a device | no `/dev/dri`, no driver | impossible here; use CPU wheels, `llama.cpp`, `onnxruntime` — see [limits.md](limits.md#21-no-gpu) |
| `docker build` / `docker compose` / testcontainers fail | no engine, no socket, no `/dev/kvm` | not fixable; use `chroot`/`unshare`, or run the container elsewhere — [limits.md](limits.md#23-no-container-engine) |
| `systemctl start x` → `Failed to connect to bus` | systemd is pid 1 but there is no dbus | start the process directly in the background (`nohup … &`) |
| earlier session's toolchains are gone | only the repository is snapshot-persisted | re-run `sudo scripts/bootstrap.sh` (and `provision-online.sh` if needed) |
| command killed after ~30 minutes | harness cap on a single foreground command | run it as a background process and read the log |
| non-ASCII text breaks in C programs | `LANG` is empty (Python is UTF-8 anyway) | `export LANG=C.UTF-8 LC_ALL=C.UTF-8` |

## Rust and cargo

| Symptom | Cause | Fix |
|---------|-------|-----|
| `error[E0463]: can't find crate for 'core'` / `'std'` while `cargo build` runs | `cargo` and `rustc` come from different toolchains (a stale `rustc` earlier in `PATH`) | `export PATH=/opt/arena/libs/rust/prefix/bin:$PATH`, or `RUSTC=/opt/arena/libs/rust/prefix/bin/rustc cargo build` |
| `pip install "arena-rust-toolchain[all]"` → `ImportError: arena_rust_toolchain_data4` | upstream installer hardcodes a package that is never published | `sudo scripts/install-rust.sh --source pypi` (`tools/rust_toolchain.py` discovers the real parts) |
| `RuntimeError: 'zstd' not found on PATH` | upstream installer shells out to a `zstd` binary the image does not have | same: our installer decompresses through `libzstd.so.1` with `ctypes` |
| `cargo build --offline` → `no matching package named X found` | `.cargo/config.toml` is read from the **cwd**, not from `--manifest-path` | `cd` into the project and re-run; `scripts/install-crates.sh <project>` writes the config |
| checksum mismatch while vendoring | archives do not match the lockfile's registry state | regenerate `Cargo.lock` on a networked machine, refetch |
| `cargo doc` fails / no `rustdoc` | `rustdoc` is not part of the PyPI payload | expected; use `rust-analysis` metadata or the official `rust-docs` tarball |
| `crates` reports *arena.crates does not cover every crate* | the mirror has ~814 crates | fetch those from `crates.io` with `fetch_deps.py crates --lock`, or switch to a path dependency |

## Fetching on Windows

| Symptom | Cause | Fix |
|---------|-------|-----|
| `fetch-all.ps1` → *no usable Python 3.8+ interpreter found* | no Python on PATH, or an app-execution alias (Microsoft Store stub) shadowing it | run `powershell -File tools\fetch\fetch-all.ps1 -CheckPython` to see each probe; then `winget install --id Python.Python.3.12 -e`, or pass `-PythonExe C:\path\python.exe` |
| `git push` rejected: *File … is 571.00 MB; this exceeds GitHub's file size limit of 100.00 MB* | the bundle is a single archive | `bundle --split 95` (or `-SplitMb 95`), commit the parts, `join` them on the VM |
| `doctor` reports every host BLOCKED | corporate proxy / offline laptop | set `HTTPS_PROXY`, or use `--index-file` with a `Packages` file carried on a USB stick |
| `debs` resolves 0 packages from `--index-file` | the file has no blank line between stanzas (some tools concatenate them) | re-download the index, or let the fetcher's built-in tolerance handle it (it keeps one record per stanza) |
| bundle unpacking fails on Windows with a path error | `MAX_PATH` (260 chars) | use a short checkout such as `C:\src\arena.libs` |
| `raw.githubusercontent.com` timeouts **on the VM** | that host is blocked there | `tools/arena_crates.py --route api` (uses `api.github.com`) |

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

## Virtual display

| Symptom | Cause | Fix |
|---------|-------|-----|
| `Error: Can't open display: ` | `DISPLAY` unset in a non-login shell | `eval "$(./scripts/display.sh env)"` |
| screenshot is a 2-colour grey PNG | nothing was drawn yet (empty root window) | draw after the first `Expose`; add `--delay` |
| app never returns | no window manager, app waits for a WM | run with `--timeout`, or make the app self-terminate |
| `xdpyinfo: command not found` | `x11-utils` not installed yet | `sudo ./scripts/install-debs.sh` (already vendored); `display.sh status` also reports geometry |
| two parallel jobs clash on `:99` | fixed display number | let `display.sh` pick, or pass `--display :101` |

## Files, tools, misc

| Symptom | Cause | Fix |
|---------|-------|-----|
| `file: command not found` | not in the base image | `sudo ./scripts/install-debs.sh`; if still absent, `readelf`/`objdump`/`ldd` cover most needs |
| `gdb`/`strace`/`valgrind` missing or no core dump (`ulimit -c` EPERM) | not installed yet, or `ulimit -Hc = 0` in sandbox | `sudo ./scripts/install-debs.sh` (`debug` `.deb`s are vendored); use `scripts/debug-core.sh --core-out /tmp/c.core <bin>` instead of `ulimit -c unlimited` |
| ImageMagick refuses to convert PDF (`not authorized`) | Debian's `policy.xml` blocks the PDF coder (Ghostscript dependency) | use PDFium (`$PDFIUM_ROOT`) instead of `convert` for PDF work |
| clock/locale weirdness in tests | container locale is `C`, TZ is UTC | set `TZ=UTC LC_ALL=C.UTF-8` explicitly in tests |
| `sha256sum -c` fails after a `git clone` | a vendored file was truncated or transformed | re-clone; never let a text-mode tool touch `vendor/` (`.gitattributes` marks them `binary`) |

## Escalation checklist

1. `./scripts/doctor.sh` — capability report.
2. `./scripts/audit-deps.sh` — is the vendored set closed?
3. `./scripts/gen-manifest.sh --check` — is `vendor/` intact and complete?
4. `./scripts/verify.sh --keep` — the smoke suite, with the build tree kept in
   `/tmp/arena-build` and a full log at `/tmp/arena-build/verify.log`.
