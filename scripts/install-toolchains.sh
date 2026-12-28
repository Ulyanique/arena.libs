#!/usr/bin/env bash
# Unpack the vendored toolchains into $ARENA_PREFIX (default /opt/arena/libs)
# and expose their binaries on PATH.
#
#   cmake  3.31.12  -> $ARENA_PREFIX/cmake    (cmake, ctest, cpack)
#   pdfium 152.0    -> $ARENA_PREFIX/pdfium   (headers + libpdfium.so + CMake config)
#
# Rust is handled separately by scripts/install-rust.sh.
#
# Usage: scripts/install-toolchains.sh [--only cmake|pdfium|rust] [--force]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ONLY="all"
FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --only)  ONLY="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_x86_64
mkdir_state
CMAKE_TB="$VENDOR_TOOLCHAIN_DIR/cmake-3.31.12-linux-x86_64.tar.gz"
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
    as_root chmod -R a+rX "$ARENA_PREFIX/cmake"
    link_bin "$ARENA_PREFIX/cmake/bin/cmake" cmake
    link_bin "$ARENA_PREFIX/cmake/bin/ctest" ctest
    link_bin "$ARENA_PREFIX/cmake/bin/cpack" cpack
    ok "$("$ARENA_PREFIX/cmake/bin/cmake" --version | head -n1)"
}

# --- rustc (legacy cleanup / explicit delegation) ---------------------------
install_rust() {
    # Clean up broken symlinks from earlier legacy rustc-only installs.
    if [ -L "$ARENA_BIN_LINK_DIR/rustdoc" ] && [ ! -e "$ARENA_BIN_LINK_DIR/rustdoc" ]; then
        as_root rm -f "$ARENA_BIN_LINK_DIR/rustdoc" || true
    fi
    "$REPO_ROOT/scripts/install-rust.sh"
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
        as_root chmod -R a+rX "$ARENA_PREFIX/pdfium"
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
    all)     install_cmake; install_pdfium
             if [ -L "$ARENA_BIN_LINK_DIR/rustdoc" ] && [ ! -e "$ARENA_BIN_LINK_DIR/rustdoc" ]; then
                 as_root rm -f "$ARENA_BIN_LINK_DIR/rustdoc" || true
             fi
             ;;
    *)       die "unknown --only value: $ONLY" ;;
esac

head1 "Summary"
printf '  prefix : %s\n' "$ARENA_PREFIX"
printf '  cmake  : %s\n' "$(version_of cmake --version)"
[ -f "$ARENA_PREFIX/pdfium/lib/libpdfium.so" ] && printf '  pdfium : %s\n' \
    "$(awk -F= '{printf "%s%s", (NR==1?"":"."), $2}' "$ARENA_PREFIX/pdfium/VERSION" 2>/dev/null)"
