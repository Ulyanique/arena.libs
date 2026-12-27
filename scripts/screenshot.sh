#!/usr/bin/env bash
# Capture the contents of a virtual (or real) X display to an image file.
#
#   scripts/screenshot.sh out.png                  # whole screen
#   scripts/screenshot.sh out.png --delay 2        # wait first (for slow UIs)
#   scripts/screenshot.sh out.png --window 0x2e00003
#   scripts/screenshot.sh --list-windows
#
# Uses ImageMagick's `import`, which is part of the base arena.ai VM image.
# Falls back to xwd+convert, then to a clear error.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

OUT=""
DELAY=0
WINDOW="root"
LIST_ONLY=0

while [ $# -gt 0 ]; do
    case "$1" in
        --delay)        DELAY="$2"; shift 2 ;;
        --window)       WINDOW="$2"; shift 2 ;;
        --list-windows) LIST_ONLY=1; shift ;;
        -h|--help)      sed -n '2,11p' "$0"; exit 0 ;;
        -*)             die "unknown option: $1" ;;
        *)              OUT="$1"; shift ;;
    esac
done

[ -n "${DISPLAY:-}" ] || die "DISPLAY is not set. Start one: scripts/display.sh start"

if [ "$LIST_ONLY" = "1" ]; then
    # `import -window root` cannot list windows; xwininfo can, when installed.
    if have xwininfo; then exec xwininfo -root -children; fi
    die "xwininfo not available (x11-utils). Try: sudo dpkg -i vendor/deb/bookworm/amd64/libx11-dev*.deb"
fi

[ -n "$OUT" ] || OUT="/tmp/arena-shot-$(date +%Y%m%d-%H%M%S).png"
mkdir -p "$(dirname "$OUT")"

[ "$DELAY" != "0" ] && sleep "$DELAY"

capture() {
    if have import; then
        import -display "$DISPLAY" -window "$WINDOW" "$OUT" && return 0
    fi
    if have xwd && have convert; then
        xwd -display "$DISPLAY" -root -silent | convert xwd:- "$OUT" && return 0
    fi
    return 1
}

if ! capture; then
    err "no capture tool found (need ImageMagick 'import' or xwd+convert)"
    exit 1
fi

[ -s "$OUT" ] || die "capture produced an empty file"
if have identify; then
    printf '%s  %s\n' "$OUT" "$(identify -format '%wx%h %m' "$OUT" 2>/dev/null)"
else
    printf '%s  (%s bytes)\n' "$OUT" "$(stat -c%s "$OUT")"
fi
