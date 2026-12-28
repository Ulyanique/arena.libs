#!/usr/bin/env bash
# shellcheck shell=bash
#
# Shared helpers for every arena.libs script. Source it, do not execute it:
#
#   . "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
#
# It resolves REPO_ROOT, defines logging, privilege escalation and a few
# capability probes. Everything here must work on a bare Debian 12 container
# with no network access and no extra dependencies.

set -euo pipefail

# --- layout -----------------------------------------------------------------
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
# The directories below are consumed by the scripts that source this file.
# shellcheck disable=SC2034
readonly VENDOR_DEB_DIR="$REPO_ROOT/vendor/deb/bookworm/amd64"
# shellcheck disable=SC2034
readonly VENDOR_TOOLCHAIN_DIR="$REPO_ROOT/vendor/toolchains"
# shellcheck disable=SC2034
readonly MANIFEST_DIR="$REPO_ROOT/manifest"

# Where extracted toolchains (cmake, rustc, pdfium) and the GL fallback land.
# Override with ARENA_PREFIX to keep everything inside a build directory.
readonly ARENA_PREFIX="${ARENA_PREFIX:-/opt/arena/libs}"
readonly ARENA_BIN_LINK_DIR="${ARENA_BIN_LINK_DIR:-/usr/local/bin}"
readonly ARENA_STATE_DIR="${ARENA_STATE_DIR:-/tmp/arena-libs}"
# npm-based tools: headless Chromium (visual checks) and the JS/TS runtime set.
readonly ARENA_BROWSER_DIR="${ARENA_BROWSER_DIR:-$ARENA_PREFIX/browser}"
readonly ARENA_NODE_DIR="${ARENA_NODE_DIR:-$ARENA_PREFIX/node}"
# Language runtimes fetched on a networked machine (Go, JDK, .NET, PHP ...).
readonly VENDOR_STACK_DIR="$REPO_ROOT/vendor/stacks"
readonly ARENA_STACK_DIR="${ARENA_STACK_DIR:-$ARENA_PREFIX/stacks}"

# --- colours ----------------------------------------------------------------
if [ -t 2 ] && [ "${NO_COLOR:-0}" = "0" ]; then
    C_RESET=$'\033[0m'; C_DIM=$'\033[2m'; C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_BOLD=$'\033[1m'
else
    C_RESET=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_BOLD=""
fi

_log()   { printf '%s%s%s\n' "$1" "$2" "$C_RESET" >&2; }
info()   { _log "$C_BLUE"   "==> $*"; }
ok()     { _log "$C_GREEN"  " ok  $*"; }
warn()   { _log "$C_YELLOW" "warn $*"; }
err()    { _log "$C_RED"    "fail $*"; }
debug()  { [ "${ARENA_VERBOSE:-0}" = "1" ] && _log "$C_DIM" "  .  $*" || true; }
head1()  { printf '\n%s%s%s\n' "$C_BOLD" "$*" "$C_RESET" >&2; }
die()    { err "$*"; exit 1; }

# --- small utilities --------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

# Run as root: use sudo when not already root, and fail with a clear message
# instead of a cryptic "Permission denied".
as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif have sudo; then
        sudo -n "$@" 2>/dev/null || sudo "$@"
    else
        die "need root for: $* (no sudo available)"
    fi
}

version_of() {
    local cmd="$1"; shift || true
    have "$cmd" || { echo "-"; return 0; }
    "$cmd" "$@" 2>/dev/null | head -n1 | tr -d '\r'
}

require_debian() {
    [ -r /etc/os-release ] || die "cannot read /etc/os-release"
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}${ID_LIKE:-}" in
        *debian*|*ubuntu*) : ;;
        *) warn "this repo targets Debian 12 (bookworm); detected ${PRETTY_NAME:-unknown}" ;;
    esac
}

require_x86_64() {
    local arch; arch="$(uname -m)"
    [ "$arch" = "x86_64" ] || die "vendored packages are amd64 only; this machine is $arch"
}

# /sbin is not on PATH for unprivileged users, but this is where ldconfig lives.
ldconfig_bin() {
    local c
    c="$(command -v ldconfig 2>/dev/null)" && { echo "$c"; return 0; }
    for c in /sbin/ldconfig /usr/sbin/ldconfig; do
        [ -x "$c" ] && { echo "$c"; return 0; }
    done
    return 1
}

# True when a shared library can be resolved by the dynamic loader.
lib_present() {
    local soname="$1" lc
    if lc="$(ldconfig_bin)"; then
        local cache
        cache="$("$lc" -p 2>/dev/null)"
        grep -q "[[:space:]]${soname} " <<<"$cache" && return 0
    fi
    for d in /lib/x86_64-linux-gnu /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib; do
        [ -e "$d/$soname" ] && return 0
    done
    return 1
}

# True when every DT_NEEDED of a binary resolves. Prints unresolved sonames.
unresolved_libs() {
    local bin="$1"
    have ldd || { echo ""; return 0; }
    ldd "$bin" 2>/dev/null | awk '/not found/ {print $1}'
}

mkdir_state() {
    mkdir -p "$ARENA_STATE_DIR"
    if [ "$(id -u)" -eq 0 ]; then
        chmod 1777 "$ARENA_STATE_DIR" 2>/dev/null || true
    fi
}

# --- python helper: run the vendor auditor ----------------------------------
# Prints JSON on stdout. Fails if the tool is missing so callers can degrade.
audit_json() {
    python3 "$REPO_ROOT/tools/vendor-audit.py" --json 2>/dev/null
}

# Read a field out of audit JSON:  audit_field install_order
audit_field() {
    local key="$1"
    audit_json | python3 -c '
import json, sys
key = sys.argv[1]
data = json.load(sys.stdin)
val = data.get(key)
if isinstance(val, list):
    for item in val:
        print(item if not isinstance(item, dict) else item.get("package", ""))
else:
    print(val if val is not None else "")
' "$key"
}
