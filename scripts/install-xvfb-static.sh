#!/usr/bin/env bash
# Install the self-contained (statically linked) Xvfb builds.
#
# Why: Debian's /usr/bin/Xvfb needs libGL.so.1, libxfont2, libaudit1, ... A
# missing single soname means no virtual display at all. These tarballs contain
# one static binary plus licenses, so they work on any x86_64 Linux without dpkg,
# without root and without the vendor .deb set.
#
#   glx     OpenGL through Mesa llvmpipe (software rendering, ~88 MB binary)
#   noglx   smaller, no GLX at all (~9 MB binary)
#
#   scripts/install-xvfb-static.sh                 # both
#   scripts/install-xvfb-static.sh --flavor glx
#   scripts/install-xvfb-static.sh --prefix ~/opt  # user-local
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

FLAVOR="both"
PREFIX="$ARENA_PREFIX/xvfb-static"

while [ $# -gt 0 ]; do
    case "$1" in
        --flavor) FLAVOR="$2"; shift 2 ;;
        --prefix) PREFIX="$2"; shift 2 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_x86_64
mkdir_state

head1 "Static Xvfb"
info "flavor : $FLAVOR"
info "prefix : $PREFIX"

install_flavor() {
    local kind="$1" pattern="$2" dir name
    local archive
    archive="$(ls "$VENDOR_TOOLCHAIN_DIR"/$pattern 2>/dev/null | head -n1 || true)"
    if [ -z "$archive" ]; then
        warn "no archive matching $pattern in vendor/toolchains/"
        return 1
    fi
    dir="$PREFIX/$kind"
    name="$(basename "$archive")"
    if [ -x "$dir/bin/Xvfb" ]; then
        ok "$kind already installed: $("$dir/bin/Xvfb" -version 2>&1 | head -n2 | tail -n1)"
        return 0
    fi
    info "unpacking $name"
    mkdir -p "$PREFIX"
    as_root rm -rf "$dir"
    as_root mkdir -p "$dir"
    as_root tar xzf "$archive" -C "$dir"
    as_root chmod 0755 "$dir/bin/Xvfb"
    ok "$kind -> $dir/bin/Xvfb ($(du -h "$dir/bin/Xvfb" | cut -f1))"
}

rc=0
case "$FLAVOR" in
    glx)    install_flavor glx 'xvfb-static-glx-*.tar.gz' || rc=1 ;;
    noglx)  install_flavor noglx 'xvfb-static-no-glx-*.tar.gz' || rc=1 ;;
    both)   install_flavor glx 'xvfb-static-glx-*.tar.gz' || rc=1
            install_flavor noglx 'xvfb-static-no-glx-*.tar.gz' || rc=1 ;;
    *) die "unknown --flavor: $FLAVOR (glx|noglx|both)" ;;
esac

# --- live check -------------------------------------------------------------
check_binary() {
    local bin="$1" label="$2" disp log pid
    [ -x "$bin" ] || return 0
    disp=":987"
    log="$ARENA_STATE_DIR/xvfb-static-check.log"
    "$bin" "$disp" -screen 0 320x240x24 -nolisten tcp >"$log" 2>&1 &
    pid=$!
    for _ in $(seq 1 50); do
        [ -e "/tmp/.X11-unix/X${disp#:}" ] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if [ -e "/tmp/.X11-unix/X${disp#:}" ]; then
        ok "$label starts (pid $pid)"
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    else
        err "$label failed to start:"
        tail -n 5 "$log" >&2 || true
        kill "$pid" 2>/dev/null || true
        rc=1
    fi
}

head1 "Verify"
check_binary "$PREFIX/glx/bin/Xvfb" "static glx"
check_binary "$PREFIX/noglx/bin/Xvfb" "static noglx"
rm -f /tmp/.X11-unix/X987 2>/dev/null || true

head1 "Usage"
cat <<EOF
  scripts/display.sh start --xvfb static-glx     # OpenGL via llvmpipe, no deps
  scripts/display.sh start --xvfb static-noglx   # smallest possible X server
  scripts/display.sh start --xvfb system         # Debian Xvfb (needs the .deb set)

  # or point anything at it directly:
  $PREFIX/glx/bin/Xvfb :99 -screen 0 1280x800x24 &
  DISPLAY=:99 your-app

  These binaries need no packages, no root and no libraries - good for
  environments where 'sudo dpkg -i' is not available.
EOF
exit "$rc"
