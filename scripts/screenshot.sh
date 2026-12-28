#!/usr/bin/env bash
# Capture the contents of a virtual (or real) X display to an image file, and
# optionally compare against a baseline image for visual regression tests.
#
#   scripts/screenshot.sh out.png                  # whole screen
#   scripts/screenshot.sh out.png --delay 2        # wait first (for slow UIs)
#   scripts/screenshot.sh out.png --window 0x2e00003
#   scripts/screenshot.sh --list-windows
#   scripts/screenshot.sh out.png --compare-with base.png [--threshold 0.5] [--diff-out diff.png] [--json]
#   scripts/screenshot.sh --in shot.png --compare-with base.png [--threshold 0.5] [--json]
#
# Uses ImageMagick's `import` / `compare`, which are part of the base VM image.
# Falls back to xwd+convert, then to a clear error.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

OUT=""
IN_FILE=""
DELAY=0
WINDOW="root"
LIST_ONLY=0
COMPARE_WITH=""
DIFF_OUT=""
THRESHOLD="0.5"
FUZZ="2%"
JSON=0

while [ $# -gt 0 ]; do
    case "$1" in
        --delay)        DELAY="$2"; shift 2 ;;
        --window)       WINDOW="$2"; shift 2 ;;
        --list-windows) LIST_ONLY=1; shift ;;
        --in)           IN_FILE="$2"; shift 2 ;;
        --compare-with) COMPARE_WITH="$2"; shift 2 ;;
        --diff-out)     DIFF_OUT="$2"; shift 2 ;;
        --threshold)    THRESHOLD="$2"; shift 2 ;;
        --fuzz)         FUZZ="$2"; shift 2 ;;
        --json)         JSON=1; shift ;;
        -h|--help)      sed -n '2,14p' "$0"; exit 0 ;;
        -*)             die "unknown option: $1" ;;
        *)              OUT="$1"; shift ;;
    esac
done

if [ -n "$IN_FILE" ]; then
    [ -n "$COMPARE_WITH" ] || die "--in requires --compare-with <baseline.png>"
    [ -f "$IN_FILE" ] || die "input image not found: $IN_FILE"
    OUT="$IN_FILE"
else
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
    if [ "$JSON" = "0" ] && [ -z "$COMPARE_WITH" ]; then
        if have identify; then
            printf '%s  %s\n' "$OUT" "$(identify -format '%wx%h %m' "$OUT" 2>/dev/null)"
        else
            printf '%s  (%s bytes)\n' "$OUT" "$(stat -c%s "$OUT")"
        fi
    fi
fi

if [ -n "$COMPARE_WITH" ]; then
    [ -f "$COMPARE_WITH" ] || die "baseline image not found: $COMPARE_WITH"
    have compare || die "ImageMagick 'compare' is required for --compare-with"
    have identify || die "ImageMagick 'identify' is required for --compare-with"
    if [ -n "$DIFF_OUT" ]; then
        mkdir -p "$(dirname "$DIFF_OUT")"
    fi
    python3 - "$OUT" "$COMPARE_WITH" "$THRESHOLD" "$FUZZ" "$DIFF_OUT" "$JSON" <<'PY'
import json, re, subprocess, sys

cur, base, threshold_s, fuzz, diff_out, json_flag = sys.argv[1:7]
threshold = float(threshold_s)
as_json = json_flag == "1"

def dims(path: str) -> tuple[int, int]:
    out = subprocess.check_output(["identify", "-format", "%w %h", path], text=True).strip().split()
    return int(out[0]), int(out[1])

w1, h1 = dims(cur)
w2, h2 = dims(base)
if (w1, h1) != (w2, h2):
    msg = f"image dimensions differ: {cur} is {w1}x{h1}, baseline {base} is {w2}x{h2}"
    if as_json:
        print(json.dumps({"ok": False, "error": msg, "out": cur, "baseline": base}, indent=2))
    else:
        print(f"fail {msg}", file=sys.stderr)
    sys.exit(2)

dest = diff_out if diff_out else "null:"
ae_res = subprocess.run(["compare", "-metric", "AE", "-fuzz", fuzz, cur, base, dest],
                        capture_output=True, text=True)
if ae_res.returncode not in (0, 1):
    err = ae_res.stderr.strip() or f"compare failed (rc={ae_res.returncode})"
    if as_json:
        print(json.dumps({"ok": False, "error": err, "out": cur, "baseline": base}, indent=2))
    else:
        print(f"fail {err}", file=sys.stderr)
    sys.exit(2)

rmse_res = subprocess.run(["compare", "-metric", "RMSE", cur, base, "null:"],
                          capture_output=True, text=True)
rmse = 0.0
m = re.search(r"\(([^)]+)\)", rmse_res.stderr)
if m:
    rmse = float(m.group(1))
elif rmse_res.stderr.strip():
    try:
        rmse = float(rmse_res.stderr.strip().split()[0])
    except ValueError:
        rmse = 0.0

diff_pixels = int(round(float((ae_res.stderr or "0").strip().splitlines()[-1])))
total_pixels = w1 * h1
diff_pct = (100.0 * diff_pixels / total_pixels) if total_pixels else 0.0
ok = diff_pct <= threshold

payload = {
    "ok": ok,
    "out": cur,
    "baseline": base,
    "width": w1,
    "height": h1,
    "diff_pixels": diff_pixels,
    "total_pixels": total_pixels,
    "diff_pct": round(diff_pct, 4),
    "threshold_pct": threshold,
    "fuzz": fuzz,
    "rmse": round(rmse, 6),
}
if diff_out:
    payload["diff_out"] = diff_out

if as_json:
    print(json.dumps(payload, indent=2))
else:
    status = "ok" if ok else "fail"
    extra = f" diff={diff_out}" if diff_out else ""
    print(f"{status} {cur} vs {base}: {diff_pixels}/{total_pixels} px ({diff_pct:.4f}% <= {threshold}%, rmse={rmse:.5f}){extra}")

sys.exit(0 if ok else 1)
PY
fi
