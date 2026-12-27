# shellcheck shell=bash
# Environment for arena.libs toolchains.
#
# Source it:   . /opt/arena/libs/env.sh
# or eval it:  eval "$(scripts/env.sh)"
#
# Agents usually run non-login, non-interactive shells, where /etc/profile.d is
# never read — that is exactly why this file exists.

ARENA_PREFIX="${ARENA_PREFIX:-/opt/arena/libs}"

# CMake (ctest/cpack ship next to it)
if [ -d "$ARENA_PREFIX/cmake/bin" ]; then
    case ":$PATH:" in *":$ARENA_PREFIX/cmake/bin:"*) : ;; *) PATH="$ARENA_PREFIX/cmake/bin:$PATH" ;; esac
fi

# Rust (compiler only; cargo is a separate component)
if [ -d "$ARENA_PREFIX/rustc/bin" ]; then
    case ":$PATH:" in *":$ARENA_PREFIX/rustc/bin:"*) : ;; *) PATH="$ARENA_PREFIX/rustc/bin:$PATH" ;; esac
fi

# PDFium: pkg-config-ish and CMake discovery
if [ -d "$ARENA_PREFIX/pdfium" ]; then
    PDFIUM_ROOT="$ARENA_PREFIX/pdfium"
    PDFIUM_DIR="$ARENA_PREFIX/pdfium"
    CMAKE_PREFIX_PATH="$ARENA_PREFIX/pdfium${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
    PKG_CONFIG_PATH="$ARENA_PREFIX/pdfium/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    case ":${LD_LIBRARY_PATH:-}:" in
        *":$ARENA_PREFIX/pdfium/lib:"*) : ;;
        *) LD_LIBRARY_PATH="$ARENA_PREFIX/pdfium/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
    esac
    export PDFIUM_ROOT PDFIUM_DIR CMAKE_PREFIX_PATH PKG_CONFIG_PATH LD_LIBRARY_PATH
fi

# Keep build output out of the repository when a project does not say otherwise.
: "${ARENA_BUILD_DIR:=/tmp/arena-build}"

export ARENA_PREFIX ARENA_BUILD_DIR PATH

# When executed (not sourced), print the exports so `eval "$(scripts/env.sh)"`
# works from any shell, including sh/dash.
if [ "${BASH_SOURCE[0]:-}" = "$0" ]; then
    printf 'export PATH=%q\n' "$PATH"
    printf 'export ARENA_PREFIX=%q\n' "$ARENA_PREFIX"
    [ -n "${PDFIUM_ROOT:-}" ] && printf 'export PDFIUM_ROOT=%q PDFIUM_DIR=%q\n' "$PDFIUM_ROOT" "$PDFIUM_DIR"
    [ -n "${CMAKE_PREFIX_PATH:-}" ] && printf 'export CMAKE_PREFIX_PATH=%q\n' "$CMAKE_PREFIX_PATH"
    [ -n "${LD_LIBRARY_PATH:-}" ] && printf 'export LD_LIBRARY_PATH=%q\n' "$LD_LIBRARY_PATH"
    exit 0
fi
