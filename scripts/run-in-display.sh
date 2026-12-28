#!/usr/bin/env bash
# Run any command inside a throw-away virtual display and optionally grab a
# screenshot of what it drew. This is the one-liner agents should reach for:
#
#   scripts/run-in-display.sh -- ./my-gui-app --selftest
#   scripts/run-in-display.sh --screenshot /tmp/app.png --while-running -- ./my-gui-app
#   scripts/run-in-display.sh --size 1920x1080x24 --dpi 96 -- python3 examples/x11_window.py
#
# The command inherits DISPLAY. The display is torn down afterwards even if the
# command crashes, and its exit code is passed through to the caller.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

SIZE="1280x800x24"
DPI=""
SHOT=""
SHOT_DELAY=2
WHILE_RUNNING=0
TIMEOUT=""
CMD=()

while [ $# -gt 0 ]; do
    case "$1" in
        --size)          SIZE="$2"; shift 2 ;;
        --dpi)           DPI="$2"; shift 2 ;;
        --screenshot)    SHOT="$2"; shift 2 ;;
        --shot-delay|--delay) SHOT_DELAY="$2"; shift 2 ;;
        --while-running) WHILE_RUNNING=1; shift ;;
        --timeout)       TIMEOUT="$2"; shift 2 ;;
        --)              shift; CMD=("$@"); break ;;
        -h|--help)       sed -n '2,13p' "$0"; exit 0 ;;
        *)               CMD=("$@"); break ;;
    esac
done

[ "${#CMD[@]}" -gt 0 ] || die "no command given (usage: scripts/run-in-display.sh -- <command> [args...])"
have Xvfb || die "Xvfb not installed. Run: scripts/bootstrap.sh"

# Start a private display; strip the export line and use the DISPLAY value.
disp_args=(start --size "$SIZE")
[ -n "$DPI" ] && disp_args+=(--dpi "$DPI")
DISP_OUT="$("$REPO_ROOT/scripts/display.sh" "${disp_args[@]}" 2>/dev/null | tail -n1)"
DISP="${DISP_OUT#export DISPLAY=}"
[ -n "$DISP" ] || die "could not start a virtual display"

cleanup() { "$REPO_ROOT/scripts/display.sh" stop --display "$DISP" >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

info "display $DISP ($SIZE${DPI:+, ${DPI} dpi})"
info "running: ${CMD[*]}"

RC=0
export DISPLAY="$DISP"
if [ -n "$SHOT" ] && [ "$WHILE_RUNNING" = "1" ]; then
    if [ -n "$TIMEOUT" ] && have timeout; then
        timeout --foreground "$TIMEOUT" "${CMD[@]}" &
    else
        "${CMD[@]}" &
    fi
    cmd_pid=$!
    sleep "$SHOT_DELAY"
    if "$REPO_ROOT/scripts/screenshot.sh" "$SHOT"; then :; else
        warn "screenshot failed (the app may have exited before capture)"
    fi
    wait "$cmd_pid" || RC=$?
else
    if [ -n "$TIMEOUT" ] && have timeout; then
        timeout --foreground "$TIMEOUT" "${CMD[@]}" || RC=$?
    else
        "${CMD[@]}" || RC=$?
    fi
    if [ -n "$SHOT" ]; then
        if "$REPO_ROOT/scripts/screenshot.sh" "$SHOT" --delay "$SHOT_DELAY"; then :; else
            warn "screenshot failed (the app may have already exited)"
        fi
    fi
fi
info "command exited with $RC"

exit "$RC"
