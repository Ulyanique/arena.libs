# Rust on the arena.ai VM

**Rust works.** `rustc 1.97.0` with `libstd`, `cargo`, `clippy`, `rustfmt`, LLVM
tools, wasm32 std, and offline crate builds. This page records how that was
reached, what is still missing, and the traps along the way.

Status was different in `main` before this branch: a lone `rustc` tarball from
`static.rust-lang.org` (blocked anyway) ships **the compiler only**, so every
build died with `error[E0463]: can't find crate for 'std'`. Both the compiler
*and* the standard library now come from the `arena-rust-toolchain` PyPI wheels,
whose payload we unpack ourselves.

---

## 1. Install

```bash
sudo scripts/install-rust.sh                    # auto-detect the payload
sudo scripts/install-rust.sh --source pypi --download   # no upload needed
sudo scripts/install-rust.sh --wheels /media/usb/rust-pypi
make rust                                       # same thing
```

What you get, measured:

```console
$ rustc --version
rustc 1.97.0 (2d8144b78 2026-07-07)
$ cargo --version
cargo 1.97.0 (c980f4866 2026-06-30)
$ clippy-driver --version
clippy 0.1.97 (2d8144b788 2026-07-07)
$ rustfmt --version
rustfmt 1.9.0-stable (2d8144b788 2026-07-07)
```

| Included | Not included |
|----------|--------------|
| `rustc`, `cargo` | `rustdoc` → no `cargo doc`, no `cargo test --doc` |
| `clippy`, `rustfmt` | `rustup` (and there is nothing to manage with it) |
| `libstd` for `x86_64-unknown-linux-gnu` | `libstd` for other targets except wasm32 |
| `libstd` for `wasm32-unknown-unknown` | `miri`, `rust-src` component |
| `llvm-tools`: `llvm-cov`, `llvm-profdata`, `llvm-objcopy`, `llvm-strip`, `llvm-ar`, `llvm-nm`, `opt`, `llc`, `rust-lld` | the `rust-analyzer` binary itself (only its proc-macro server) |
| `rust-analysis` metadata | cross-compilation targets for arm/musl |

Coverage and size profiles therefore work:

```bash
export RUSTC=/opt/arena/libs/rust/prefix/bin/rustc
cargo test                         # works for binary/integration tests (no doctests)
llvm-profdata merge -sparse default_*.profraw -o merged.profdata
llvm-cov report ./target/debug/my-app --instr-profile=merged.profdata
```

WebAssembly works (no `wasm-bindgen`, that crate must be vendored):

```console
$ rustc --target wasm32-unknown-unknown -O lib.rs -o lib.wasm   # 1.5 MB for a trivial module
```

Installed size: 891 MB under `/opt/arena/libs/rust` (the wheels are 283 MB
compressed; most of the rest is `libLLVM`), so budget disk accordingly.

---

## 2. Where the toolchain comes from

Three sources, in the order `--source auto` tries them:

1. **`arena-rust-toolchain` wheels** (vendored in `vendor/toolchains/rust-pypi/`,
   or downloaded from PyPI, which the VM *can* reach). 4 wheels, 283 MB, split
   payload `part_1`, `part_2`, `part_3` = one `tar.zst`.
2. **Official rust-lang tarballs** in `vendor/toolchains/` (`rustc-*`,
   `cargo-*`, `rust-std-*`, `clippy-*`, `rustfmt-*`), each with an `install.sh`.
   Requires `static.rust-lang.org` access at fetch time, and `rust-std` must be
   included or nothing compiles.
3. Nothing — the installer explains what to fetch.

### Why not just `pip install "arena-rust-toolchain[all]"`?

Two defects in the upstream wheel installer (`arena_rust_toolchain/_install.py`):

| Defect | Symptom | Fix in `tools/rust_toolchain.py` |
|--------|---------|----------------------------------|
| `_DATA_PACKAGES` lists `data1..data4`, but only `data1..data3` are published | `ImportError: arena_rust_toolchain_data4` | discover the parts that actually exist |
| `shutil.which("zstd")` is required | `RuntimeError: 'zstd' not found on PATH` — and Debian's base image has no `zstd` binary | decompress with `libzstd.so.1` through `ctypes` (already in the image), falling back to the `zstandard` module or a `zstd` binary |

`tools/rust_toolchain.py` also reads the parts straight out of the `.whl` files
with `zipfile`, so a wheel directory is enough — no `pip install`, no
`site-packages` surgery, nothing to clean up afterwards.

```bash
python3 tools/rust_toolchain.py info    --wheels vendor/toolchains/rust-pypi
python3 tools/rust_toolchain.py install --wheels vendor/toolchains/rust-pypi \
                                        --prefix /opt/arena/libs/rust \
                                        --link-dir /usr/local/bin
```

Installation takes ~5 s on 2 vCPU; no external binaries are invoked.

---

## 3. Crates: `cargo build --offline`

`static.crates.io` and `index.crates.io` are blocked, so dependencies must be
vendored. Two repositories make that practical:

| Repository | Content |
|------------|---------|
| `Ulyanique/arena.crates` | ~814 `.crate` archives + sparse index ("CrateVault") |
| `Ulyanique/arena-rust-toolchain` (PyPI) | the split toolchain described above |

### 3.1 Fetch (Windows or any unrestricted machine)

```powershell
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\my-app\Cargo.lock
```

Every archive is verified against the `checksum =` entry in `Cargo.lock`.
Alternatively, on the VM itself, `arena.crates` is reachable through the GitHub
API (not `raw.githubusercontent.com`):

```bash
python3 tools/arena_crates.py --lock Cargo.lock --out vendor/crates   # --route api
```

### 3.2 Vendor and build

```bash
scripts/install-crates.sh /path/to/project            # verify + extract + config
cargo build --locked --offline
```

`install-crates.sh` wraps `tools/crates_vendor.py`, which for each registry
package:

1. finds `<name>-<version>.crate`, checks its SHA-256 against the lockfile,
   refusing to continue on mismatch;
2. extracts it to `vendor/<name>-<version>/`;
3. writes `.cargo-checksum.json` (`{"files": {}, "package": "<sha256>"}`) — the
   manifest Cargo's directory source requires;
4. writes `.cargo/config.toml` replacing `crates-io` with `directory = "vendor"`
   and setting `[net] offline = true`.

It refuses to touch an existing `vendor/` or `.cargo/config.toml` without
`--force`, because silently replacing either one is how working builds break.

The repository ships a tiny example at `examples/rust-offline/` (`crc32fast` +
`cfg-if`, 50 KB of archives) that `scripts/verify.sh` builds with
`--locked --offline` on every run.

### 3.3 What still needs `crates.io`

Crates that are neither in `arena.crates` nor in your bundle. `arena_crates.py`
prints them, `fetch_deps.py crates` reports a non-zero exit. Git dependencies
(`source = "git+…"`) cannot be vendored this way at all — clone them and use a
`[patch]`/path dependency, or vendor them with `cargo vendor` on a networked
machine and copy the resulting tree.

---

## 4. Traps

| Symptom | Cause | Fix |
|---------|-------|-----|
| `error[E0463]: can't find crate for 'core'` while `cargo build` | `cargo` and `rustc` come from different toolchains: a stale `rustc` earlier in `PATH` (e.g. `/opt/arena/libs/rustc/bin` from an old install) | put the toolchain first in `PATH`, or pass `RUSTC=/opt/arena/libs/rust/prefix/bin/rustc`. `verify.sh` now pins `RUSTC` explicitly |
| `cargo build --manifest-path …` ignores `vendor/` | Cargo reads `.cargo/config.toml` from the **current directory**, not from the manifest's directory | `cd` into the project (this is what `env -C` does in `verify.sh`) |
| `error: no matching package named X found` with `--offline` | `vendor/` missing, or `.cargo/config.toml` not in the cwd | re-run `scripts/install-crates.sh <project>` |
| `failed to load source for dependency` / checksum mismatch | `.crate` fetched from a different registry state than the lockfile | regenerate the lockfile on a networked machine (`cargo update -p <crate>`) and re-fetch |
| `cargo doc` fails | `rustdoc` is not part of the PyPI toolchain | use `rust-analysis` metadata with an editor, or fetch official `rust-docs` tarballs |
| build tries to hit the network | `[net] offline = true` is missing | `CARGO_NET_OFFLINE=true cargo build` for a one-off, and fix the config |

---

## 5. Verification

```bash
scripts/install-rust.sh          # prints versions, libstd location, smoke build
make verify                      # PASS rust, PASS cargo, PASS crates
```

`scripts/verify.sh` compiles `examples/rust/hello.rs`, runs it, then builds
`examples/rust-offline` with `--locked --offline` against the vendored crates —
all part of the 22-check suite that gates this repository.
