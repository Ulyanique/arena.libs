#!/usr/bin/env bash
# Unpack the vendored toolchains into $ARENA_PREFIX (default /opt/arena/libs)
# and expose their binaries on PATH.
#
#   cmake  3.31.12  -> $ARENA_PREFIX/cmake    (cmake, ctest, cpack)
#   rustc  1.97.0   -> $ARENA_PREFIX/rustc    (rustc, rustdoc; std may be absent)
#   pdfium 152.0    -> $ARENA_PREFIX/pdfium   (headers + libpdfium.so + CMake config)
#
# Usage: scripts/install-toolchains.sh [--only cmake|rust|pdfium] [--force]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ONLY="all"
FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --only)  ONLY="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_x86_64
mkdir_state
CMAKE_TB="$VENDOR_TOOLCHAIN_DIR/cmake-3.31.12-linux-x86_64.tar.gz"
RUST_TB="$VENDOR_TOOLCHAIN_DIR/rustc-1.97.0-x86_64-unknown-linux-gnu.tar.xz"
PDFIUM_TB="$VENDOR_TOOLCHAIN_DIR/pdfium-linux-x64.tgz"

link_bin() {
    local src="$1" name="$2"
    [ -x "$src" ] || return 1
    if [ -w "$ARENA_BIN_LINK_DIR" ]; then
        ln -sf "$src" "$ARENA_BIN_LINK_DIR/$name"
    else
        as_root ln -sf "$src" "$ARENA_BIN_LINK_DIR/$name"
    fi
    ok "linked $ARENA_BIN_LINK_DIR/$name -> $src"
}

# --- cmake ------------------------------------------------------------------
install_cmake() {
    head1 "CMake"
    [ -f "$CMAKE_TB" ] || { warn "missing $CMAKE_TB"; return 0; }
    if [ -x "$ARENA_PREFIX/cmake/bin/cmake" ] && [ "$FORCE" -eq 0 ]; then
        ok "already installed: $("$ARENA_PREFIX/cmake/bin/cmake" --version | head -n1)"
        link_bin "$ARENA_PREFIX/cmake/bin/cmake" cmake
        link_bin "$ARENA_PREFIX/cmake/bin/ctest" ctest
        link_bin "$ARENA_PREFIX/cmake/bin/cpack" cpack
        return 0
    fi
    info "extracting $(basename "$CMAKE_TB")"
    local tmp; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
    tar xzf "$CMAKE_TB" -C "$tmp"
    as_root mkdir -p "$ARENA_PREFIX"
    as_root rm -rf "$ARENA_PREFIX/cmake"
    as_root mv "$tmp"/cmake-*-linux-x86_64 "$ARENA_PREFIX/cmake"
    link_bin "$ARENA_PREFIX/cmake/bin/cmake" cmake
    link_bin "$ARENA_PREFIX/cmake/bin/ctest" ctest
    link_bin "$ARENA_PREFIX/cmake/bin/cpack" cpack
    ok "$("$ARENA_PREFIX/cmake/bin/cmake" --version | head -n1)"
}

# --- rustc ------------------------------------------------------------------
install_rust() {
    head1 "Rust"
    [ -f "$RUST_TB" ] || { warn "missing $RUST_TB"; return 0; }
    if [ -x "$ARENA_PREFIX/rustc/bin/rustc" ] && [ "$FORCE" -eq 0 ]; then
        ok "already installed: $("$ARENA_PREFIX/rustc/bin/rustc" --version)"
    else
        info "extracting $(basename "$RUST_TB")"
        local tmp; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
        tar xJf "$RUST_TB" -C "$tmp"
        local src; src="$(find "$tmp" -maxdepth 2 -name install.sh -printf '%h\n' | head -n1)"
        [ -n "$src" ] || { err "install.sh not found in rustc tarball"; return 0; }
        as_root mkdir -p "$ARENA_PREFIX/rustc"
        # rust-installer is the supported path: it handles lib/ layout for us.
        ( cd "$src" && as_root ./install.sh --prefix="$ARENA_PREFIX/rustc" \
              --components=rustc --disable-ldconfig --verbose ) 2>&1 | tail -n 5
        link_bin "$ARENA_PREFIX/rustc/bin/rustc" rustc
        link_bin "$ARENA_PREFIX/rustc/bin/rustdoc" rustdoc
    fi

    # Honest capability check: without libstd, rustc can only build no_std code.
    local rlibs; rlibs="$(find "$ARENA_PREFIX/rustc/lib/rustlib" -name 'libstd-*.rlib' 2>/dev/null | head -n1)"
    if [ -z "$rlibs" ]; then
        warn "libstd is NOT present in this toolchain: 'rustc hello.rs' will fail with E0463"
        warn "only no_std/core crates can be compiled. Fix with:"
        warn "  scripts/fetch-vendor.sh --rust     (downloads rust-std + cargo, needs network)"
    else
        ok "libstd present, rustc can build normal binaries"
    fi
    if ! have cargo; then
        warn "cargo is not installed (not part of the vendored rustc component)"
    fi
}

# --- pdfium -----------------------------------------------------------------
install_pdfium() {
    head1 "PDFium"
    [ -f "$PDFIUM_TB" ] || { warn "missing $PDFIUM_TB"; return 0; }
    if [ -f "$ARENA_PREFIX/pdfium/lib/libpdfium.so" ] && [ "$FORCE" -eq 0 ]; then
        ok "already installed: $(cat "$ARENA_PREFIX/pdfium/VERSION" 2>/dev/null | tr '\n' ' ')"
    else
        info "extracting $(basename "$PDFIUM_TB")"
        local tmp; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
        tar xzf "$PDFIUM_TB" -C "$tmp"
        as_root mkdir -p "$ARENA_PREFIX"
        as_root rm -rf "$ARENA_PREFIX/pdfium"
        as_root mv "$tmp" "$ARENA_PREFIX/pdfium"
        ok "extracted to $ARENA_PREFIX/pdfium"
    fi
    # Make the shared library findable without LD_LIBRARY_PATH juggling.
    if [ -d /etc/ld.so.conf.d ] && lc="$(ldconfig_bin)"; then
        echo "$ARENA_PREFIX/pdfium/lib" | as_root tee /etc/ld.so.conf.d/arena-libs-pdfium.conf >/dev/null
        as_root "$lc" || warn "ldconfig failed"
        ok "registered $ARENA_PREFIX/pdfium/lib with ldconfig"
    else
        warn "ldconfig not available: link with -Wl,-rpath,\$PDFIUM_ROOT/lib"
    fi
    printf '  headers : %s\n' "$ARENA_PREFIX/pdfium/include"
    printf '  library : %s\n' "$ARENA_PREFIX/pdfium/lib/libpdfium.so"
    printf '  cmake   : -DCMAKE_PREFIX_PATH=%s\n' "$ARENA_PREFIX/pdfium"
}

case "$ONLY" in
    cmake)   install_cmake ;;
    rust)    install_rust ;;
    pdfium)  install_pdfium ;;
    all)     install_cmake; install_rust; install_pdfium ;;
    *)       die "unknown --only value: $ONLY" ;;
esac

head1 "Summary"
printf '  prefix : %s\n' "$ARENA_PREFIX"
printf '  cmake  : %s\n' "$(version_of cmake --version)"
printf '  rustc  : %s\n' "$(version_of rustc --version)"
[ -f "$ARENA_PREFIX/pdfium/lib/libpdfium.so" ] && printf '  pdfium : %s\n' \
    "$(awk -F= '{printf "%s%s", (NR==1?"":"."), $2}' "$ARENA_PREFIX/pdfium/VERSION" 2>/dev/null)"
