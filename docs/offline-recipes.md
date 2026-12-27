# Offline recipes

What to do when the mirror you need is blocked. Ordered from cheapest to most
expensive, per ecosystem.

## The network facts

| Host | Reachable | Meaning |
|------|-----------|---------|
| `pypi.org`, `files.pythonhosted.org` | ✅ | pip works normally |
| `registry.npmjs.org` | ✅ | npm works normally |
| `github.com`, `codeload.github.com`, `api.github.com` | ✅ | `git clone`, tarballs, release assets, `gh` |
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

`cargo` is **not** installed and `static.crates.io` is blocked, so:

| You want | Do this |
|----------|---------|
| build a normal Rust binary | fetch `rust-std` + `cargo` once: `./scripts/fetch-vendor.sh --rust`, extend `install-toolchains.sh` to unpack them, then `cargo build --offline` with a vendored `~/.cargo/registry` |
| compile a `no_std` crate | the vendored `rustc` already works (`#![no_std]`, `#![no_main]`, core only) |
| check syntax / types only | `rustc --emit=metadata` fails without `libstd` too — no workaround |

`cargo vendor` on a networked machine plus `.cargo/config.toml` with
`[source.crates-io] replace-with = "vendored-sources"` is the standard offline
pattern and works well with this repo once `cargo` itself is vendored.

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
