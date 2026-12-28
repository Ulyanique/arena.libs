#!/usr/bin/env bash
# Manage a long-lived virtual X display (Xvfb) for GUI builds, tests and
# screenshot capture.
#
#   scripts/display.sh start [--size WxHxD] [--dpi N] [--display :N] [--gl-stub auto|on|off]
#                             [--xvfb auto|system|static-glx|static-noglx]
#   scripts/display.sh status
#   scripts/display.sh stop [--display :N] [--all]
#   scripts/display.sh env            # print `export DISPLAY=...` for eval
#
# Defaults: display :99, 1280x800x24, TCP disabled, xauth not required.
# Every display gets a pid file in /tmp/arena-libs so status/stop can find it.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

SIZE="1280x800x24"
DPI=""
DISP=""
GL_STUB="auto"
XVFB_MODE="${XVFB_MODE:-auto}"
ACTION="${1:-status}"; shift || true

while [ $# -gt 0 ]; do
    case "$1" in
        --size)    SIZE="$2"; shift 2 ;;
        --dpi)     DPI="$2"; shift 2 ;;
        --display) DISP="$2"; shift 2 ;;
        --gl-stub) GL_STUB="$2"; shift 2 ;;
        --xvfb)    XVFB_MODE="$2"; shift 2 ;;
        --all)     DISP="all"; shift ;;
        *) die "unknown argument: $1" ;;
    esac
done

if [ -n "$DPI" ]; then
    [[ "$DPI" =~ ^[1-9][0-9]*$ ]] || die "invalid --dpi value '$DPI' (expected positive integer, e.g. 96)"
fi

mkdir_state
pidfile() { echo "$ARENA_STATE_DIR/display${1#:}.pid"; }
logfile() { echo "$ARENA_STATE_DIR/display${1#:}.log"; }

next_free_display() {
    local n=99
    while [ -e "/tmp/.X11-unix/X$n" ] || [ -e "$(pidfile ":$n")" ]; do n=$((n + 1)); done
    echo ":$n"
}

is_running() {
    local d="$1" pf; pf="$(pidfile "$d")"
    [ -f "$pf" ] || return 1
    local pid; pid="$(cat "$pf" 2>/dev/null || true)"
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# --- choose the X server ----------------------------------------------------
STATIC_GLX="$ARENA_PREFIX/xvfb-static/glx/bin/Xvfb"
STATIC_NOGLX="$ARENA_PREFIX/xvfb-static/noglx/bin/Xvfb"

resolve_xvfb() {
    case "$XVFB_MODE" in
        system)
            have Xvfb || die "Debian Xvfb is not installed (scripts/install-debs.sh)"
            command -v Xvfb ;;
        static-glx)
            [ -x "$STATIC_GLX" ] || die "static glx Xvfb missing: scripts/install-xvfb-static.sh --flavor glx"
            echo "$STATIC_GLX" ;;
        static-noglx)
            [ -x "$STATIC_NOGLX" ] || die "static noglx Xvfb missing: scripts/install-xvfb-static.sh --flavor noglx"
            echo "$STATIC_NOGLX" ;;
        auto)
            # Prefer the packaged server (fonts, xauth, GL stack), then the
            # self-contained builds, and let the GL stub handle the last case.
            if have Xvfb && [ -z "$(unresolved_libs "$(command -v Xvfb)")" ]; then
                command -v Xvfb
            elif [ -x "$STATIC_GLX" ]; then
                echo "$STATIC_GLX"
            elif [ -x "$STATIC_NOGLX" ]; then
                echo "$STATIC_NOGLX"
            elif have Xvfb; then
                command -v Xvfb          # will need the GL stub below
            else
                die "no Xvfb available: scripts/install-debs.sh or scripts/install-xvfb-static.sh"
            fi ;;
        *) die "unknown --xvfb value: $XVFB_MODE (auto|system|static-glx|static-noglx)" ;;
    esac
}

# --- start ------------------------------------------------------------------
start_display() {
    local server
    server="$(resolve_xvfb)"

    [ -n "$DISP" ] || DISP="$(next_free_display)"
    case "$DISP" in :*) : ;; *) DISP=":$DISP" ;; esac

    if is_running "$DISP"; then
        warn "display $DISP already running (pid $(cat "$(pidfile "$DISP")"))"
        echo "export DISPLAY=$DISP"
        return 0
    fi

    local extra_env=()
    local un=""
    case "$server" in *xvfb-static*) : ;; *) un="$(unresolved_libs "$server")" ;; esac
    if [ -n "$un" ]; then
        if grep -qx 'libGL\.so\.1' <<<"$un" && [ "$GL_STUB" != "off" ]; then
            warn "Xvfb needs libGL.so.1 (package libgl1 is not installed)"
            local stub="$ARENA_PREFIX/gl-stub"
            if [ ! -e "$stub/libGL.so.1" ]; then
                info "building the emergency GL linkage stub"
                "$REPO_ROOT/scripts/xvfb-gl-stub.sh" >/dev/null
            fi
            extra_env+=("LD_LIBRARY_PATH=$stub${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}")
            warn "using linkage stub -> X11 works, OpenGL does NOT (see docs/virtual-display.md)"
        else
            die "Xvfb cannot start, unresolved libraries: $(echo "$un" | tr '\n' ' ')"
        fi
    fi

    # Optional niceties that are not always installed.
    local xauth_args=()
    if have xauth; then
        local authfile="$ARENA_STATE_DIR/Xauthority$DISP"
        local cookie; cookie="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
        XAUTHORITY="$authfile" xauth -q -f "$authfile" add "$DISP" . "$cookie" 2>/dev/null || true
        [ -f "$authfile" ] && xauth_args=(-auth "$authfile")
    fi

    local dpi_args=()
    [ -n "$DPI" ] && dpi_args=(-dpi "$DPI")

    local log; log="$(logfile "$DISP")"
    info "starting $server on $DISP ($SIZE${DPI:+, ${DPI} dpi})"
    env "${extra_env[@]}" "$server" "$DISP" \
        -screen 0 "$SIZE" \
        "${dpi_args[@]+"${dpi_args[@]}"}" \
        -nolisten tcp \
        -ac \
        "${xauth_args[@]+"${xauth_args[@]}"}" \
        >"$log" 2>&1 &
    local pid=$!
    echo "$pid" > "$(pidfile "$DISP")"
    echo "$SIZE" > "$ARENA_STATE_DIR/display${DISP#:}.size"
    echo "$server" > "$ARENA_STATE_DIR/display${DISP#:}.server"

    # Wait for the socket to appear (usually instant, 10 s is generous).
    for _ in $(seq 1 100); do
        if [ -e "/tmp/.X11-unix/X${DISP#:}" ]; then break; fi
        kill -0 "$pid" 2>/dev/null || { err "Xvfb died:"; tail -n 15 "$log" >&2; rm -f "$(pidfile "$DISP")"; exit 1; }
        sleep 0.1
    done
    if [ ! -e "/tmp/.X11-unix/X${DISP#:}" ]; then
        err "Xvfb did not create its socket in time"; tail -n 15 "$log" >&2; exit 1
    fi

    ok "display $DISP is up (pid $pid, $SIZE)"
    printf 'export DISPLAY=%s\n' "$DISP"
}

# --- status -----------------------------------------------------------------
show_status() {
    local found=0
    for pf in "$ARENA_STATE_DIR"/display*.pid; do
        [ -e "$pf" ] || continue
        local d pid
        d=":$(basename "$pf" .pid | sed 's/^display//')"
        pid="$(cat "$pf" 2>/dev/null || true)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            local size="?"
            [ -f "$ARENA_STATE_DIR/display${d#:}.size" ] && size="$(cat "$ARENA_STATE_DIR/display${d#:}.size")"
            local server="?"; [ -f "$ARENA_STATE_DIR/display${d#:}.server" ] && server="$(basename "$(cat "$ARENA_STATE_DIR/display${d#:}.server")")"
            printf 'running  %-5s pid %-8s %-12s %s\n' "$d" "$pid" "$size" "$server"
            echo "export DISPLAY=$d"
        else
            printf 'stale    %-5s pid %s (removing pid file)\n' "$d" "${pid:-?}"
            rm -f "$pf"
        fi
        found=1
    done
    [ "$found" = "1" ] || warn "no managed virtual display is running (start one with: scripts/display.sh start)"
}

# --- stop -------------------------------------------------------------------
stop_display() {
    local target="$1"
    if [ "$target" = "all" ]; then
        for pf in "$ARENA_STATE_DIR"/display*.pid; do
            [ -e "$pf" ] || continue
            stop_display ":$(basename "$pf" .pid | sed 's/^display//')" || true
        done
        return 0
    fi
    case "$target" in :*) : ;; *) target=":$target" ;; esac
    local pf; pf="$(pidfile "$target")"
    if [ ! -f "$pf" ]; then
        # Fall back to an unmanaged Xvfb for this display.
        local pid; pid="$(pgrep -f "Xvfb ${target} " | head -n1 || true)"
        [ -n "$pid" ] || { warn "display $target is not running"; return 0; }
        as_root kill "$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
        ok "stopped unmanaged Xvfb on $target (pid $pid)"
        return 0
    fi
    local pid; pid="$(cat "$pf" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || as_root kill "$pid" 2>/dev/null || true
        for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        kill -9 "$pid" 2>/dev/null || true
        ok "stopped display $target (pid $pid)"
    else
        warn "display $target was not running"
    fi
    rm -f "$pf" "$ARENA_STATE_DIR/display${target#:}.size" \
          "$ARENA_STATE_DIR/display${target#:}.server" "$ARENA_STATE_DIR/Xauthority${target}"
}

case "$ACTION" in
    start)  start_display ;;
    stop)   stop_display "${DISP:-all}" ;;
    restart) stop_display "${DISP:-all}"; DISP="${DISP}"; start_display ;;
    status) show_status ;;
    env)    show_status >/dev/null; for pf in "$ARENA_STATE_DIR"/display*.pid; do
                [ -e "$pf" ] || continue
                pid="$(cat "$pf" 2>/dev/null || true)"
                [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && { echo "export DISPLAY=:$(basename "$pf" .pid | sed 's/^display//')"; break; }
            done ;;
    -h|--help|help) sed -n '2,16p' "$0" ;;
    *) die "unknown action: $ACTION (use start|stop|restart|status|env)" ;;
esac
