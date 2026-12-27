#!/usr/bin/env bash
# Install a complete Rust toolchain (rustc + cargo + clippy + rustfmt + rust-std).
#
# Two sources:
#   pypi    the `arena-rust-toolchain` wheels (rustc/cargo/clippy/rustfmt plus
#           wasm32 std); pypi.org is reachable from the VM, so this works even
#           with nothing uploaded
#   sealed  the official rust-lang distribution tarballs dropped in
#           vendor/toolchains/ (rustc-*, cargo-*, rust-std-*, clippy-*, rustfmt-*)
#
#   scripts/install-rust.sh                                # auto-detect
#   scripts/install-rust.sh --source pypi --download        # pull wheels from PyPI
#   scripts/install-rust.sh --wheels /media/usb/rust-pypi   # wheels from elsewhere
#   scripts/install-rust.sh --source sealed
#   scripts/install-rust.sh --prefix ~/opt/rust             # user-local install
#
# The PyPI route avoids two bugs in the upstream wheel installer (a hardcoded
# data4 package that is never published, and a hard dependency on an external
# `zstd` binary); tools/rust_toolchain.py explains how.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

SOURCE="auto"
PREFIX="$ARENA_PREFIX/rust"
DOWNLOAD=0
LINK=1
FORCE=0
VERSION=""
WHEELS=""

while [ $# -gt 0 ]; do
    case "$1" in
        --source)   SOURCE="$2"; shift 2 ;;
        --prefix)   PREFIX="$2"; shift 2 ;;
        --version)  VERSION="$2"; shift 2 ;;
        --download) DOWNLOAD=1; shift ;;
        --wheels)   WHEELS="$2"; SOURCE="pypi"; shift 2 ;;
        --no-link)  LINK=0; shift ;;
        --force)    FORCE=1; shift ;;
        -h|--help)  sed -n '2,21p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

have python3 || die "python3 is required"
require_x86_64
mkdir_state

PY_WHEELS="${WHEELS:-$VENDOR_TOOLCHAIN_DIR/rust-pypi}"

detect_source() {
    if ls "$PY_WHEELS"/arena_rust_toolchain*.whl >/dev/null 2>&1; then
        echo pypi
    elif ls "$VENDOR_TOOLCHAIN_DIR"/rust-std-*.tar.xz >/dev/null 2>&1 \
         && ls "$VENDOR_TOOLCHAIN_DIR"/cargo-*.tar.xz >/dev/null 2>&1; then
        echo sealed
    elif [ "$DOWNLOAD" = "1" ]; then
        echo pypi
    else
        echo none
    fi
}

[ "$SOURCE" = "auto" ] && SOURCE="$(detect_source)"

head1 "Rust toolchain"
info "source : $SOURCE"
info "prefix : $PREFIX"

if [ "$SOURCE" = "none" ]; then
    warn "no Rust payload in vendor/toolchains/ (and --download not given)"
    cat >&2 <<EOF

  On a machine with internet access:
    py -3 tools\\fetch\\fetch_deps.py rust --version ${VERSION:-1.97.0} --source pypi
  then upload vendor/toolchains/rust-pypi/ here.

  pypi.org is reachable from the VM too:
    scripts/install-rust.sh --source pypi --download --version ${VERSION:-1.97.0}
EOF
    exit 1
fi

case "$SOURCE" in
    pypi)
        if [ "$FORCE" -eq 0 ] && [ -x "$PREFIX/prefix/bin/rustc" ] && [ -x "$PREFIX/prefix/bin/cargo" ] \
           && [ -n "$(find "$PREFIX/prefix/lib/rustlib" -name 'libstd-*.rlib' -print -quit 2>/dev/null)" ]; then
            RUST_BIN="$PREFIX/prefix/bin"
            ok "already installed: $("$RUST_BIN/rustc" --version) (use --force to reinstall)"
            if [ "$LINK" = "1" ]; then
                for tool in rustc cargo clippy-driver cargo-clippy rustfmt cargo-fmt; do
                    [ -x "$RUST_BIN/$tool" ] || continue
                    if [ -w "$ARENA_BIN_LINK_DIR" ]; then
                        ln -sf "$RUST_BIN/$tool" "$ARENA_BIN_LINK_DIR/$tool"
                    else
                        as_root ln -sf "$RUST_BIN/$tool" "$ARENA_BIN_LINK_DIR/$tool"
                    fi
                done
            fi
        else
            if ! ls "$PY_WHEELS"/arena_rust_toolchain*.whl >/dev/null 2>&1; then
                [ "$DOWNLOAD" = "1" ] || die "no wheels in $PY_WHEELS (use --download to fetch them)"
                info "downloading arena-rust-toolchain wheels from PyPI"
                mkdir -p "$PY_WHEELS"
                # The repo's own fetcher first: stdlib only, no pip, and it records
                # checksums in manifest/sources.json. pip3 is the fallback for a
                # custom --wheels directory (the fetcher always writes to vendor/).
                fetch_args=(rust --source pypi)
                [ -n "$VERSION" ] && fetch_args+=(--version "$VERSION")
                if [ "$PY_WHEELS" = "$VENDOR_TOOLCHAIN_DIR/rust-pypi" ] \
                   && python3 "$REPO_ROOT/tools/fetch/fetch_deps.py" "${fetch_args[@]}"; then
                    ok "wheels in $PY_WHEELS"
                else
                    have pip3 || die "cannot download the wheels: fetcher failed and no pip3"
                    spec="arena-rust-toolchain[all]"
                    [ -n "$VERSION" ] && spec="arena-rust-toolchain[all]==$VERSION"
                    pip3 download --no-input -q -d "$PY_WHEELS" "$spec" \
                        || die "pip download failed (see docs/offline-recipes.md)"
                    ok "wheels in $PY_WHEELS"
                fi
            fi

            info "installing from $(find "$PY_WHEELS" -name '*.whl' | wc -l) wheel(s)"
            link_args=()
            [ "$LINK" = "1" ] && link_args=(--link-dir "$ARENA_BIN_LINK_DIR")
            as_root python3 "$REPO_ROOT/tools/rust_toolchain.py" install \
                --wheels "$PY_WHEELS" \
                --prefix "$PREFIX" \
                "${link_args[@]}"
            RUST_BIN="$PREFIX/prefix/bin"
        fi
        ;;
    sealed)
        tmp="$(mktemp -d)"
        trap 'rm -rf "$tmp"' EXIT
        for archive in "$VENDOR_TOOLCHAIN_DIR"/{rustc,cargo,rust-std,clippy,rustfmt}-*.tar.xz; do
            [ -e "$archive" ] || continue
            info "unpacking $(basename "$archive")"
            tar xJf "$archive" -C "$tmp"
        done
        as_root mkdir -p "$PREFIX"
        for dir in "$tmp"/*/; do
            [ -x "$dir/install.sh" ] || continue
            ( cd "$dir" && as_root ./install.sh --prefix="$PREFIX" --disable-ldconfig ) \
                | tail -n 2
        done
        RUST_BIN="$PREFIX/bin"
        if [ "$LINK" = "1" ]; then
            for tool in rustc cargo clippy-driver cargo-clippy rustfmt cargo-fmt rustdoc; do
                [ -x "$RUST_BIN/$tool" ] || continue
                if [ -w "$ARENA_BIN_LINK_DIR" ]; then
                    ln -sf "$RUST_BIN/$tool" "$ARENA_BIN_LINK_DIR/$tool"
                else
                    as_root ln -sf "$RUST_BIN/$tool" "$ARENA_BIN_LINK_DIR/$tool"
                fi
            done
            ok "linked tools into $ARENA_BIN_LINK_DIR"
        fi
        ;;
    *)
        die "unknown --source: $SOURCE (pypi|sealed|auto)"
        ;;
esac

# --- verify -----------------------------------------------------------------
head1 "Verify"
[ -x "$RUST_BIN/rustc" ] || die "rustc missing under $RUST_BIN"
printf '  %-14s %s\n' rustc "$("$RUST_BIN/rustc" --version)"

if [ -x "$RUST_BIN/cargo" ]; then
    printf '  %-14s %s\n' cargo "$("$RUST_BIN/cargo" --version)"
else
    warn "cargo not installed: dependencies cannot be built"
fi
for extra in clippy-driver rustfmt; do
    if [ -x "$RUST_BIN/$extra" ]; then
        printf '  %-14s %s\n' "$extra" "$("$RUST_BIN/$extra" --version 2>/dev/null | head -n1)"
    fi
done

# libstd is the reason the old sealed tarball could not compile anything.
sysroot="$("$RUST_BIN/rustc" --print sysroot 2>/dev/null || true)"
libstd=""
if [ -n "$sysroot" ]; then
    libstd="$(find "$sysroot/lib/rustlib" -name 'libstd-*.rlib' -print -quit 2>/dev/null || true)"
fi
if [ -n "$libstd" ]; then
    ok "libstd present ($sysroot)"
    cat > "$ARENA_STATE_DIR/rust-smoke.rs" <<'EOF'
fn main() { let v: Vec<u32> = (1..=5).map(|n| n * n).collect(); println!("{v:?}"); }
EOF
    printf '  smoke: '
    if "$RUST_BIN/rustc" -O "$ARENA_STATE_DIR/rust-smoke.rs" -o "$ARENA_STATE_DIR/rust-smoke" \
            2>"$ARENA_STATE_DIR/rust-smoke.err"; then
        "$ARENA_STATE_DIR/rust-smoke"
    else
        warn "smoke build failed:"
        tail -n 5 "$ARENA_STATE_DIR/rust-smoke.err" >&2
        exit 1
    fi
else
    warn "libstd NOT found: only no_std code can be compiled"
    exit 1
fi

if [ ! -x "$RUST_BIN/rustdoc" ]; then
    warn "rustdoc is not part of the pypi toolchain (no 'cargo doc')"
fi

head1 "Next"
cat <<EOF
  export PATH=$RUST_BIN:\$PATH        # non-login shells
  cargo new /tmp/demo && cd /tmp/demo && cargo run

  Offline crates:
    scripts/install-crates.sh /path/to/project --from-arena
    cargo build --locked --offline
EOF
