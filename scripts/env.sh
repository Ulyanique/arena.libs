# shellcheck shell=bash
# Environment for arena.libs toolchains.
#
# Source it:   . /opt/arena/libs/env.sh
# or eval it:  eval "$(scripts/env.sh)"
#
# Agents usually run non-login, non-interactive shells, where /etc/profile.d is
# never read — that is exactly why this file exists. Everything below is
# presence-tested, so it is safe to source on a machine where only some of the
# pieces are installed.

ARENA_PREFIX="${ARENA_PREFIX:-/opt/arena/libs}"

_prepend_path() {  # _prepend_path <dir>
    [ -d "$1" ] || return 0
    case ":$PATH:" in *":$1:"*) : ;; *) PATH="$1:$PATH" ;; esac
}

_prepend_ld() {    # _prepend_ld <dir>
    [ -d "$1" ] || return 0
    case ":${LD_LIBRARY_PATH:-}:" in *":$1:"*) : ;; *) LD_LIBRARY_PATH="$1${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;; esac
}

# --- build tools ------------------------------------------------------------
_prepend_path "$ARENA_PREFIX/cmake/bin"          # cmake, ctest, cpack
_prepend_path "$ARENA_PREFIX/bin"                # ninja/meson/pytest/ruff from PyPI

# --- Rust -------------------------------------------------------------------
# The arena-rust-toolchain layout puts the binaries in <prefix>/prefix/bin;
# official tarball installs (rustup-style) use <prefix>/bin.
_prepend_path "$ARENA_PREFIX/rust/prefix/bin"
_prepend_path "$ARENA_PREFIX/rust/bin"

# --- Node tooling and headless Chromium -------------------------------------
_prepend_path "$ARENA_PREFIX/node/node_modules/.bin"   # bun, deno, esbuild, tsc, swc
if [ -d "$ARENA_PREFIX/browser/al2023/lib" ]; then
    ARENA_BROWSER_DIR="${ARENA_BROWSER_DIR:-$ARENA_PREFIX/browser}"
    ARENA_CHROMIUM_LIBS="${ARENA_CHROMIUM_LIBS:-$ARENA_PREFIX/browser/al2023/lib}"
    export ARENA_BROWSER_DIR ARENA_CHROMIUM_LIBS
    # Chromium from @sparticuz/chromium needs the bundled AL2023 NSS libraries.
    _prepend_ld "$ARENA_CHROMIUM_LIBS"
fi

# --- Extra runtimes (fetched on a networked machine or from PyPI) -----------
_prepend_path "$ARENA_PREFIX/stacks/go/bin"
_prepend_path "$ARENA_PREFIX/stacks/jdk/bin"
_prepend_path "$ARENA_PREFIX/stacks/dotnet"
_prepend_path "$ARENA_PREFIX/stacks/php"
_prepend_path "$ARENA_PREFIX/stacks/ghidra"
_prepend_path "$ARENA_PREFIX/stacks/ghidra/support"
_prepend_path "$ARENA_PREFIX/pyghidra/bin"
_prepend_path "$ARENA_PREFIX/stacks/debug/bin"
_prepend_path "$ARENA_PREFIX/stacks/devtools"

if [ -d "$ARENA_PREFIX/stacks/ghidra" ]; then
    GHIDRA_INSTALL_DIR="${GHIDRA_INSTALL_DIR:-$ARENA_PREFIX/stacks/ghidra}"
    export GHIDRA_INSTALL_DIR
fi

if [ -d "$ARENA_PREFIX/stacks/go/bin" ] || command -v go >/dev/null 2>&1; then
    if [ -d "$ARENA_PREFIX/stacks/go/bin" ]; then
        GOROOT="${GOROOT:-$ARENA_PREFIX/stacks/go}"
        export GOROOT
    fi
    # $HOME keeps the module cache writable for non-root agents.
    GOPATH="${GOPATH:-$HOME/go}"
    GOCACHE="${GOCACHE:-/tmp/arena-build/go-cache}"
    # proxy.golang.org is blocked on the VM; `direct` clones modules from
    # github.com, which is allowed. GOSUMDB must be off for that to work.
    GOPROXY="${GOPROXY:-direct}"
    GOSUMDB="${GOSUMDB:-off}"
    GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
    GOFLAGS="${GOFLAGS:--mod=mod}"
    export GOPATH GOCACHE GOPROXY GOSUMDB GOTOOLCHAIN GOFLAGS
fi

if [ -z "${JAVA_HOME:-}" ]; then
    for _jdk in "$ARENA_PREFIX/stacks/jdk" "$ARENA_PREFIX/jdk"; do
        [ -x "$_jdk/bin/javac" ] && { JAVA_HOME="$_jdk"; export JAVA_HOME; break; }
        [ -x "$_jdk/bin/java" ] && { JAVA_HOME="$_jdk"; export JAVA_HOME; break; }
    done
    unset _jdk
fi

# --- PDFium ----------------------------------------------------------------
if [ -d "$ARENA_PREFIX/pdfium" ]; then
    PDFIUM_ROOT="$ARENA_PREFIX/pdfium"
    PDFIUM_DIR="$ARENA_PREFIX/pdfium"
    CMAKE_PREFIX_PATH="$ARENA_PREFIX/pdfium${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
    PKG_CONFIG_PATH="$ARENA_PREFIX/pdfium/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    _prepend_ld "$ARENA_PREFIX/pdfium/lib"
    export PDFIUM_ROOT PDFIUM_DIR CMAKE_PREFIX_PATH PKG_CONFIG_PATH
fi

# --- Virtual display -------------------------------------------------------
# A running display managed by scripts/display.sh wins; otherwise leave DISPLAY
# alone (the user may have started Xvfb themselves).
if [ -z "${DISPLAY:-}" ] && [ -f "$ARENA_PREFIX/display/DISPLAY" ]; then
    DISPLAY="$(cat "$ARENA_PREFIX/display/DISPLAY")"
    export DISPLAY
fi

# Keep build output out of the repository when a project does not say otherwise.
: "${ARENA_BUILD_DIR:=/tmp/arena-build}"

export ARENA_PREFIX ARENA_BUILD_DIR PATH
[ -n "${LD_LIBRARY_PATH:-}" ] && export LD_LIBRARY_PATH

# When executed (not sourced), print the exports so `eval "$(scripts/env.sh)"`
# works from any shell, including sh/dash.
if [ "${BASH_SOURCE[0]:-}" = "$0" ]; then
    printf 'export PATH=%q\n' "$PATH"
    printf 'export ARENA_PREFIX=%q\n' "$ARENA_PREFIX"
    for _var in PDFIUM_ROOT PDFIUM_DIR CMAKE_PREFIX_PATH LD_LIBRARY_PATH \
                JAVA_HOME GHIDRA_INSTALL_DIR GOPATH GOCACHE GOPROXY GOSUMDB GOTOOLCHAIN GOFLAGS \
                ARENA_BROWSER_DIR ARENA_CHROMIUM_LIBS DISPLAY; do
        eval "_val=\${$_var:-}"
        [ -n "$_val" ] && printf 'export %s=%q\n' "$_var" "$_val"
    done
    unset _var _val
    exit 0
fi

unset -f _prepend_path _prepend_ld
