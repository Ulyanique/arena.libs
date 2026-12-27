# Fetching blocked dependencies on Windows

The arena.ai VM cannot reach the Debian mirrors, `static.crates.io`,
`static.rust-lang.org`, `sh.rustup.rs` or `proxy.golang.org`. Your own machine
can. This directory contains a single-file, **standard-library-only** Python
fetcher that downloads exactly what the VM needs, so you can carry it over.

Nothing here has to be installed: no pip, no venv, no `requests`. Python 3.8 or
newer is enough (Windows: `py -3 --version`).

```
tools/fetch/
├── fetch_deps.py   the fetcher (one file, ~1500 lines, stdlib only)
├── fetch-all.ps1   one-shot wrapper: download everything, then bundle it
├── spec.json       every version pin and package profile - edit this, not the code
└── README.md       this file
```

---

## 0. One command (PowerShell)

If you just want "everything the VM cannot download", run this and skip to
section 1 for the carry-over:

```powershell
git clone https://github.com/Ulyanique/arena.libs
cd arena.libs
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1
```

Defaults (from `spec.json` → `default_profiles`): check the host, download the
five essential `.deb` profiles (`cpp-base`, `display`, `gl`, `pdf`, `debug`),
the Rust toolchain, verify every checksum, and build a lean, split
`dist\arena-libs-bundle-<stamp>.zip`. `debug` adds `gdb`, `libc6-dbg`, `strace`,
`ltrace`, `valgrind` and `file` (+~25 MB; if `libpython3.11`/`libc6-dbg` pins
drift slightly from the VM base image, `bootstrap.sh`'s default graceful mode
still installs them while `--strict` skips drifted pins). Progress is printed
as `[3/6] ...`, and a transcript is kept in `dist\fetch-<stamp>.log`.

| Flag | Effect |
|---|---|
| `-Everything` | every `.deb` profile (`full`, includes GTK3 and WebKit) **and** the blocked runtimes |
| `-WithStacks` | also Go, JDK with `javac`, .NET, PHP, jq/rg/fzf/gh/yq |
| `-Profile cpp-gui,debug` | pick `.deb` profiles yourself (`cpp-base`, `cpp-gui`, `tauri`, `display`, `gl`, `pdf`, `debug`, `full`) |
| `-LockFile C:\src\app\Cargo.lock` | vendor that project's crates too |
| `-RustVersion 1.97.0` | override the version pinned in `spec.json` |
| `-DryRun` | resolve and print the plan, download nothing |
| `-SkipDebs` / `-SkipRust` / `-SkipBundle` / `-SkipVerify` | turn steps off |
| `-OutDir D:\drop` | put the bundle somewhere else |
| `-SplitMb 95` | also cut the bundle into parts under 100 MB (default; `0` = one archive) |
| `-Full` | carry the Rust wheels (~282 MB) too; the default is a **lean** bundle, since the VM downloads Rust from PyPI itself |
| `-PythonExe "C:\...\python.exe"` | use a specific interpreter when auto-detection fails |
| `-CheckPython` | print how Python was located (or why not), download nothing |

It needs nothing but **Windows PowerShell 5.1** (or PowerShell 7) and Python
3.8+. If the execution policy blocks the file, the `-ExecutionPolicy Bypass`
form above works; a permanent alternative is
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

### "no usable Python 3.8+ interpreter found"

The script probes, in order: `-PythonExe`, `py -3`, `py`, every path the `py`
launcher reports (`py -0p`), `python`, `python3`, then the usual install
directories (`%LOCALAPPDATA%\Programs\Python\Python3*`, `C:\Python3*`,
`%ProgramFiles%\Python3*`, Anaconda/Miniconda) — and prints what each attempt
returned. A `python.exe` that opens the Microsoft Store is detected and skipped
(it is a 0-byte app-execution alias, not an interpreter).

```powershell
# what does Windows think is installed?
where.exe py ; where.exe python ; py -0p

# what does the script see?
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1 -CheckPython
```

| Diagnosis line | Meaning | Fix |
|---|---|---|
| `not found on PATH` | nothing installed / no PATH entry | `winget install --id Python.Python.3.12 -e`, then open a new terminal |
| `Microsoft Store app-alias stub` | a Store alias shadows the real launcher | Settings → Apps → Advanced app settings → App execution aliases → turn off `python.exe` and `python3.exe` |
| `exit code 9009` | same stub, run as `python` | same as above |
| `exit code 1: ... Microsoft Visual C++ ...` | broken interpreter | reinstall Python |
| `Python 2.7 is too old` | ancient interpreter first on PATH | use `-PythonExe` with a 3.x path |

If the interpreter lives somewhere odd, skip detection entirely:

```powershell
powershell -ExecutionPolicy Bypass -File tools\fetch\fetch-all.ps1 ^
    -PythonExe "C:\Users\you\AppData\Local\Programs\Python\Python312\python.exe"
```

Re-running is safe: finished files are skipped, and an interrupted download
resumes with the same command. The manual equivalents are in section 1.

## 1. Quick start (PowerShell)

```powershell
cd C:\src\arena.libs

py -3 tools\fetch\fetch_deps.py doctor          # what can this machine reach?
py -3 tools\fetch\fetch_deps.py profiles        # the package profiles

# The two priority targets:
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui     # C++ GUI/GTK dev chain
py -3 tools\fetch\fetch_deps.py rust --source pypi         # Rust toolchain wheels
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\my-app\Cargo.lock

# Everything goes into one archive you can upload to the VM:
py -3 tools\fetch\fetch_deps.py bundle
# -> dist\arena-libs-bundle-20261227-183000.zip (+ .sha256)
```

On the VM:

```bash
unzip arena-libs-bundle-*.zip -d ~/arena.libs
cd ~/arena.libs
sudo scripts/bootstrap.sh
scripts/verify.sh
sudo scripts/gen-manifest.sh    # records checksums of the newly fetched .deb files
```

`bundle` packs `vendor/`, `manifest/`, `scripts/`, `tools/`, `examples/`, `docs/`,
`README*` and `AGENTS.md` (everything `verify.sh` needs) and writes a `.sha256`
next to the archive. Generated directories — `examples/rust-offline/vendor`,
`target`, `.cargo`, `__pycache__` — are skipped, and the executable bit of
`scripts/*.sh` is preserved so the tree still runs after `unzip`. Carry it over
with the arena.ai file panel, `scp`, or a repository the VM can `git clone` —
**not as a GitHub release asset**: `release-assets.githubusercontent.com` is
blocked on the VM, so `gh release download` fails there even if the upload
succeeded.

### Lean bundles: do not carry what the VM can download

`pypi.org` and `registry.npmjs.org` are reachable from the VM, so the Rust
wheels (282 MB) never need to travel — and the sealed `rustc-1.97.0-*.tar.xz`
(77 MB) is useless anyway because it contains no `libstd`. `bundle --lean`
leaves both out and `bootstrap.sh` installs Rust with
`install-rust.sh --source pypi --download` when no payload is present:

```powershell
py -3 tools\fetch\fetch_deps.py bundle --lean --split 95
# lean: leaving out 359.7 MiB the VM can fetch itself
```

Measured: 571 MB → **~211 MB** (a VM-side run without wheels: 236 MB → 159 MB).
`fetch-all.ps1` does this by default; `-Full` puts the wheels back for an offline
target. On the VM the fallback downloads 283 MB from PyPI in about 20 seconds and
installs a working `rustc`/`cargo`, after which `scripts/verify.sh` is 18/18 again.

### Git as the transport: the 100 MB per-file limit

GitHub rejects any file over **100 MB**, and a real bundle is 500–600 MB (191
`.deb`, 282 MB of Rust wheels). `--split` therefore cuts the archive into
fixed-size parts next to it and writes `<name>.parts.json` with the size and
sha256 of every part plus the sha256 of the whole:

```powershell
py -3 tools\fetch\fetch_deps.py bundle --split 95
#   arena-libs-bundle-<stamp>.zip.part-000   95.0 MiB
#   arena-libs-bundle-<stamp>.zip.part-001   95.0 MiB
#   arena-libs-bundle-<stamp>.zip.part-002   46.2 MiB
#   arena-libs-bundle-<stamp>.zip.parts.json
```

Already have a single big archive? Cut it without rebuilding:

```powershell
py -3 tools\fetch\fetch_deps.py split dist\arena-libs-bundle-<stamp>.zip --size 95
```

On the VM, either with the fetcher (verifies each part, then the whole):

```bash
python3 tools/fetch/fetch_deps.py join arena-libs-bundle-<stamp>.zip.parts.json --out /tmp/bundle.zip
unzip /tmp/bundle.zip -d ~/arena.libs
```

or with plain tools — the lexicographic order of `part-000`, `part-001`, … is
the correct order:

```bash
cat arena-libs-bundle-<stamp>.zip.part-* > /tmp/bundle.zip
sha256sum /tmp/bundle.zip        # compare with <name>.zip.sha256
```

`dist/` is gitignored, so committing the parts needs `git add -f`, and they
belong in a **throwaway repository** — 600 MB in history stays 600 MB forever:

```powershell
mkdir C:\src\carry ; cd C:\src\carry ; git init -b main
copy ..\arena.libs\dist\arena-libs-bundle-*.zip.part-* .
copy ..\arena.libs\dist\arena-libs-bundle-*.zip.parts.json .
git add -A ; git commit -m "bundle parts"
git remote add origin https://github.com/<you>/arena-carry.git
git push -u origin main          # 7 x ~95 MB; push one part per commit if the link is slow
```

```bash
# on the VM, then delete the repository - nothing stays anywhere
git clone --depth 1 https://github.com/<you>/arena-carry /tmp/carry
cd ~/arena.libs && python3 tools/fetch/fetch_deps.py join /tmp/carry/*.parts.json --out /tmp/bundle.zip
```

### Collapsing a repository to a single commit

To replace all history with one commit that holds the current tree (verified on
a clone: 14 commits → 1, `git diff` against the old head is empty):

```bash
git branch backup-before-squash          # local safety net
git checkout --orphan clean
git add -A
git commit -m "arena.libs: current state"
git branch -M main                       # rename the orphan to the target name
git push --force-with-lease origin main
git remote remove origin                 # only then do old objects become collectable
git reflog expire --expire=now --all && git gc --prune=now
```

Caveats worth knowing before running it:

- force-pushing a PR branch keeps the PR open but rewrites its commits — earlier
  review comments become "outdated"; the PR shows one commit;
- GitHub keeps the unreachable blobs for a while (`git gc` locally does not
  shrink the server); the only complete purge is deleting and recreating the
  repository, or asking GitHub support;
- squashing does **not** make a big repository small: the size here is the
  content (`vendor/` ~476 MB → ~237 MB packed), not the commit count. To get
  smaller, drop files from the tree, not commits from the history —
  `git filter-repo --path dist/ --invert-paths` removes a path from every
  commit (`pip install git-filter-repo`).

> Keep the checkout short: `C:\src\arena.libs`, not
> `C:\Users\Your.Name\Documents\Projects\…`. Windows still hits `MAX_PATH` when
> the bundle is unpacked deep inside a long path.

---

## 2. Commands

| Command | What it does |
|---------|--------------|
| `doctor` | Probes every host this repo depends on and prints reachable/blocked. Run it first; a corporate proxy changes the answer. |
| `profiles` | Lists the package profiles defined in `spec.json`. |
| `debs --profile NAME` | Resolves a package set **with the full dependency closure** (Debian version comparison, `Provides`, alternatives) and downloads the `.deb` files into `vendor/deb/bookworm/amd64/`. Pass `--profile default` for `spec.json`'s `default_profiles`. |
| `debs --add pkg --add pkg2` | Same, for explicit package names instead of a profile (repeatable). |
| `rust` | Downloads the Rust toolchain: `--source pypi` (the `arena-rust-toolchain` wheels, recommended) or the official `static.rust-lang.org` tarballs (`rustc`, `cargo`, `rust-std`, `clippy`, `rustfmt`). |
| `stacks --name go --name jdk` | Language runtimes the VM cannot reach: `go`, `jdk`, `dotnet`, `php`, `devtools` (jq, rg, fzf, gh, yq). Resolves GitHub releases through the API, so the exact asset names always match. |
| `url <https://…>` | Any other file (Node headers, an odd tarball). `--name`/`--out`/`--kind` control the result. |
| `crates --lock Cargo.lock` | Parses `Cargo.lock`, downloads every `.crate` into `vendor/crates/`, verifies SHA-256 against the lockfile. Sources: `crates.io` when reachable, `Ulyanique/arena.crates` otherwise. |
| `github --repo owner/name --pattern '*.zip'` | Downloads release assets (useful for prebuilt binaries). Note: release assets are **blocked on the VM**, so this is a Windows-only capability. |
| `verify` | Re-checks every file recorded in `manifest/sources.json` against its SHA-256. |
| `bundle [--split 95]` | Packs everything for the trip to the VM; `--split` also cuts it into committable parts. |
| `split <archive> --size 95` | Cuts a bundle produced earlier into committable parts. |
| `join <*.parts.json>` | Reassembles a split bundle, verifying every checksum. |
| `selftest` | 22 self-checks of the resolver, the index loader, the parser, default profiles and the split/join round trip. Run it after editing the script. |

Common flags: `--dry-run` (resolve and print, download nothing), `--jobs N`
(default 4), `--out DIR`, `--index-file PATH` (use a local `Packages` file
instead of the network), `--no-base-image` (also fetch packages the base image
already provides).

---

## 3. Versions live in `spec.json`

The script never hardcodes a version. `spec.json` holds the pins:

```json
{
  "default_profiles": ["cpp-base", "display", "gl", "pdf", "debug"],
  "profiles": {
    "cpp-base": ["libx11-dev", "libxext-dev", "pkg-config", "..."],
    "cpp-gui":  ["libgtk-3-dev", "libglib2.0-dev", "..."],
    "debug":    ["gdb", "libc6-dbg", "strace", "ltrace", "valgrind", "file"]
  },
  "rust": {
    "version": "1.97.0",
    "target": "x86_64-unknown-linux-gnu",
    "components": ["rustc", "cargo", "rust-std", "clippy", "rustfmt"]
  },
  "crates": {
    "sources": ["crates.io", "arena"],
    "arena_repo": "Ulyanique/arena.crates"
  }
}
```

Asked for "Rust 1.98" or "GTK 3.24.38"? Change the pin (or pass
`--version`/`--add`) and the next run fetches that instead. The fetcher defaults
to `snapshot.debian.org` (`20260610T000000Z`, matching the VM's `sources.list`)
to keep `-dev` pins aligned with the already-installed runtime libraries.

Profiles:

| Profile | For | Adds |
|---------|-----|------|
| `cpp-base` | plain C/C++ (default) | X11/XCB/image `-dev` headers, `pkg-config` |
| `cpp-gui` | GTK3/Qt-ish desktop apps, WebKitGTK, Tauri | `libgtk-3-dev` and its ~40-package closure |
| `tauri` | Tauri 2 toolchains | `cpp-gui` + WebKitGTK/`libsoup-3` + `librsvg2` + `libssl-dev` |
| `gl` | OpenGL/GLX applications (default) | `libgl1-mesa-dri`, `libglx-mesa0`, `libgl-dev`, `libegl1` |
| `display` | virtual display, screenshots (default) | `xvfb`, `xauth`, `x11-utils`, `xdotool`, fonts |
| `debug` | debugging (default, +~25 MB) | `gdb`, `libc6-dbg`, `strace`, `ltrace`, `valgrind`, `file` |
| `pdf` | PDF work (default) | `libpdfium`-adjacent deps (PDFium itself is vendored) |
| `default` | `fetch-all.ps1` default | `default_profiles` (`cpp-base`, `display`, `gl`, `pdf`, `debug`) |
| `full` | everything above | union, minus what the base image already ships |

`manifest/base-image-packages.txt` records the 273 packages a vanilla arena.ai
image already has. The resolver skips those unless you pass
`--no-base-image`, so a bundle stays small.

---

## 4. The three workflows that matter

### 4.1 More C++ (or any `.deb`) packages

```powershell
py -3 tools\fetch\fetch_deps.py debs --profile tauri --dry-run   # preview first
py -3 tools\fetch\fetch_deps.py debs --profile tauri
py -3 tools\fetch\fetch_deps.py verify
```

The resolver walks `Depends`/`Pre-Depends` recursively and understands
`Provides`, alternatives (`a | b`) and Debian version operators, so the result
installs cleanly instead of failing halfway with `unmet dependencies`.
Files land in `vendor/deb/bookworm/amd64/`; `scripts/install-debs.sh` installs
whatever is there, and `tools/vendor-audit.py` tells you what is still missing.

### 4.2 Rust

```powershell
py -3 tools\fetch\fetch_deps.py rust --source pypi     # 4 wheels, ~283 MB
py -3 tools\fetch\fetch_deps.py rust                   # official tarballs, needs static.rust-lang.org
py -3 tools\fetch\fetch_deps.py rust --version 1.98.0
```

The PyPI route is preferred: `pypi.org` is reachable from the VM as well, which
means `scripts/install-rust.sh --source pypi --download` works **without any
upload at all**. See [docs/rust.md](../../docs/rust.md) for the two bugs in the
upstream wheel installer and how `tools/rust_toolchain.py` avoids them.

### 4.2b Language runtimes the VM cannot reach

```powershell
py -3 tools\fetch\fetch_deps.py stacks --list
py -3 tools\fetch\fetch_deps.py stacks --name go          # go.dev tarball
py -3 tools\fetch\fetch_deps.py stacks --name jdk         # Temurin 21 (adoptium release)
py -3 tools\fetch\fetch_deps.py stacks --name php         # prebuilt PHP for Debian 12
py -3 tools\fetch\fetch_deps.py stacks --name devtools    # jq, rg, fzf, gh, yq
py -3 tools\fetch\fetch_deps.py stacks --all
py -3 tools\fetch\fetch_deps.py url https://nodejs.org/dist/v22.22.3/node-v22.22.3-headers.tar.gz
```

Version pins live in the `stacks` section of `spec.json`; entries are either
`{url, version}` (a direct download) or `{repo, tag, pattern}` (a GitHub release,
resolved through `api.github.com` so the asset name is never guessed).

On the VM: `scripts/install-runtimes.sh --vendor` unpacks them into
`/opt/arena/libs/stacks/` and links the binaries. `.tar.zst` archives (the PHP
build) are decompressed with `tools/zstd_decompress.py` — no `zstd` binary needed.

> Note: the VM already gets **Go from PyPI** (`go-bin`) and a **JRE from PyPI**
> (`jdk4py`); `stacks --name go/jdk` is for pinning a different version or for
> getting `javac`. See [../../docs/stack.md](../../docs/stack.md).

### 4.3 Crate dependencies for a project

```powershell
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\my-app\Cargo.lock
```

Every archive is checked against the `checksum =` field in `Cargo.lock`, so a
corrupted or mismatched crate is rejected before it reaches the VM. On the VM:

```bash
scripts/install-crates.sh /path/to/project      # verify + vendor + .cargo/config.toml
cargo build --locked --offline
```

`arena.crates` (`Ulyanique/arena.crates`) mirrors ~814 crates. Crates that are
not in that mirror must be fetched from `crates.io` while you have access.

---

## 5. Provenance and integrity

Every download appends to `manifest/sources.json`:

```json
"arena_rust_toolchain_data1-1.97.0-py3-none-any.whl": {
  "url": "https://files.pythonhosted.org/packages/.../....whl",
  "sha256": "…",
  "size": 99448109,
  "kind": "rust-wheel",
  "version": "1.97.0",
  "fetched_at": "2026-12-27T18:40:12Z"
}
```

`fetch_deps.py verify` re-hashes every recorded file, and `bundle` refuses to
silently ship a file whose hash changed. `gen-manifest.sh` folds the same data
into `manifest/SHA256SUMS`, which `scripts/bootstrap.sh --verify-checksums`
checks before installing anything.

---

## 6. Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `doctor` shows everything BLOCKED | Corporate proxy or offline laptop. Point `HTTPS_PROXY` at the proxy, or use `--index-file` with a `Packages` file you carry on a USB stick. |
| `UnicodeDecodeError` on a `Release` file | Old Python; use `py -3` (3.8+) rather than an older system install. |
| `debs` resolves 0 packages | The snapshot does not carry that name for bookworm/amd64. Try `--add` with the exact `apt-cache search` name, or `--index-file` with a local index. |
| `crates` reports checksum mismatch | The lockfile was generated against a different registry state. Re-run `cargo update -p <crate>` (on a networked machine) and fetch again. |
| Bundle is huge | Add `--no-base-image` is the default; drop a profile, or `--jobs 1` to see what dominates. The Rust wheels alone are 283 MB. |
| Upload is slow / capped | Fetch only `cpp-gui` **or** `rust`, not both; use `github --repo ... --pattern` for individual large tools instead of whole mirrors. |

Exit codes: `0` success, `1` something failed to download/verify, `2` bad usage.
`sources.json` is written only for files that actually exist on disk.
