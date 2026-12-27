# Offline recipes

What to do when the mirror you need is blocked. Ordered from cheapest to most
expensive, per ecosystem.

The one-command answer for most of them is the fetcher you run on Windows:

```powershell
py -3 tools\fetch\fetch_deps.py debs --profile cpp-gui   # Debian closure
py -3 tools\fetch\fetch_deps.py rust --source pypi       # Rust toolchain
py -3 tools\fetch\fetch_deps.py crates --lock Cargo.lock # crates
py -3 tools\fetch\fetch_deps.py github --repo X/Y --pattern '*.deb'
py -3 tools\fetch\fetch_deps.py bundle                   # dist/*.zip for the VM
```

See [../tools/fetch/README.md](../tools/fetch/README.md). The per-ecosystem notes
below explain the mechanics when you need to do it by hand.

## The network facts

| Host | Reachable | Meaning |
|------|-----------|---------|
| `pypi.org`, `files.pythonhosted.org` | ✅ | pip works normally |
| `registry.npmjs.org` | ✅ | npm works normally |
| `github.com`, `codeload.github.com`, `api.github.com` | ✅ | `git clone`, tarballs, release assets, `gh` |
| `raw.githubusercontent.com` | ❌ | use the contents/blobs API (`tools/arena_crates.py --route api`) |
| `deb.debian.org` | ❌ | no apt, no `apt-get build-dep`, no `apt-get source` |
| `static.crates.io`, `index.crates.io` | ❌ | cargo cannot resolve crates |
| `proxy.golang.org`, `sum.golang.org` | ❌ | go modules cannot be downloaded |
| `static.rust-lang.org`, `sh.rustup.rs` | ❌ | no rustup, no rust-std, no cargo |

`scripts/doctor.sh` re-measures this on the current VM; do not trust the table
above over a live probe.

## Debian packages

1. **Already vendored?** `./scripts/audit-deps.sh --order | grep <name>` and check
   `manifest/packages.tsv`.
2. **Not vendored?** Add it from a networked machine:
   `./scripts/fetch-vendor.sh --add <name>` (downloads the package *and* its
   dependency closure into `vendor/deb/bookworm/amd64/`), then
   `./scripts/gen-manifest.sh` and commit.
3. **Need it right now, cannot fetch?** Build from source (GitHub is allowed):
   ```bash
   curl -L https://github.com/<owner>/<repo>/archive/refs/tags/v1.2.3.tar.gz | tar xz
   ./configure --prefix=/opt/arena/extra && make -j"$(nproc)" && sudo make install
   # or: cmake -B build -DCMAKE_INSTALL_PREFIX=/opt/arena/extra && cmake --build build -j
   ```
   Vendored `-dev` packages give you `zlib`, `liblzma`, `libzstd`, `libpng`,
   `libjpeg`, `libtiff`, `libwebp`, X11/Xft-less stack — enough for most
   `./configure` scripts.
4. **Version drift** (`zlib1g`, `liblzma5`, `libzstd1`): the vendored `-dev`
   package pins an exact runtime version that the base image does not have. Either
   vendor the matching runtime, or drop the `-dev` package — never mix them and
   expect the linker to be honest.

## Python

Normal `pip install` works. For hermeticity use a venv inside `/tmp`:

```bash
python3 -m venv /tmp/venv
/tmp/venv/bin/pip install -q -r requirements.txt
```

If a wheel needs a system library (e.g. `cairo`, `tk`), pip will *not* bring it —
that is a `.deb` problem, see above.

## Node

Normal `npm install` works. Keep `node_modules` out of the repository
(`.gitignore` already does). Offline mirrors already fetched into
`node_modules/` can be frozen with `npm ci --offline` on a machine that has the
cache.

## Rust

Rust is installed by `scripts/install-rust.sh`. Two routes and their trade-offs:

| Route | Command | Needs | Notes |
|-------|---------|-------|-------|
| PyPI wheels (recommended) | `scripts/install-rust.sh --source pypi [--download]` | `pypi.org` only | rustc + cargo + clippy + rustfmt + libstd + LLVM tools + wasm32 std, 283 MB of wheels, 891 MB installed |
| Official tarballs | `fetch_deps.py rust` then `install-rust.sh --source sealed` | `static.rust-lang.org` | needs `rust-std` explicitly; `rustc` alone gives `error[E0463]` |

Never run `pip install "arena-rust-toolchain[all]"` directly: the upstream
installer imports a `data4` package that does not exist and requires an external
`zstd` binary. `tools/rust_toolchain.py` unpacks the same wheels without pip and
decompresses through `libzstd.so.1` with `ctypes`.

Crates: `static.crates.io` is blocked, so vendor them.

```bash
# on a networked machine: exact set from the lockfile, checksum-verified
py -3 tools\fetch\fetch_deps.py crates --lock C:\src\app\Cargo.lock
# or, on the VM, from the arena.crates mirror via the GitHub API
python3 tools/arena_crates.py --lock Cargo.lock --out vendor/crates

scripts/install-crates.sh /path/to/project      # vendor/ + .cargo/config.toml
cargo build --locked --offline
```

`cargo vendor` from a networked machine also works if you copy the whole tree;
the difference is that this repo verifies every archive against `Cargo.lock`
before writing anything. Git dependencies cannot be vendored this way — clone
them and use a path dependency.

## Go

No toolchain and no module proxy. Options: fetch the `go1.x.linux-amd64.tar.gz`
distribution through a GitHub mirror of your choice, then use `GOFLAGS=-mod=vendor`
with `go mod vendor` output committed. Not supported by this repo yet — see
[roadmap.md](roadmap.md).

## GitHub as the universal mirror

Because `github.com` and `codeload.github.com` are reachable, the fallback for
*any* blocked artifact is "is there a GitHub release/tag that contains it?".
Patterns that work:

- source tarballs: `https://codeload.github.com/<owner>/<repo>/tar.gz/refs/tags/vX.Y.Z`
- release assets: `https://github.com/<owner>/<repo>/releases/download/vX.Y.Z/<file>`
- mirrored Debian packages: pin a commit and record the URL in `manifest/`

Anything fetched this way must be checksummed: add it to `manifest/SHA256SUMS`
via `scripts/gen-manifest.sh` so the next VM can prove it got the same bytes.
