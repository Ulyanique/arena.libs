#!/usr/bin/env bash
# Headless Chromium for visual checks: screenshots, PDFs, DOM text, assertions.
#
#   scripts/browser.sh screenshot https://example.com --out /tmp/shot.png
#   cat page.html | scripts/browser.sh screenshot - --out /tmp/shot.png --width 1440
#   scripts/browser.sh check https://app/ --out /tmp/app.png \
#       --expect-text "Dashboard" --fail-on-console-error
#   scripts/browser.sh pdf https://example.com --out /tmp/page.pdf
#   scripts/browser.sh version
#
# Wraps tools/browser/cli.mjs with the environment it needs on Debian
# (LD_LIBRARY_PATH for the AL2023 NSS libraries bundled in @sparticuz/chromium).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

have node || die "node is required (it ships with the base image)"
[ -f "$ARENA_BROWSER_DIR/cli.mjs" ] || die "browser not installed - run: scripts/install-browser.sh"

export ARENA_BROWSER_DIR
export ARENA_CHROMIUM_LIBS="$ARENA_BROWSER_DIR/al2023/lib"
export LD_LIBRARY_PATH="$ARENA_CHROMIUM_LIBS${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export NODE_PATH="$ARENA_BROWSER_DIR/node_modules${NODE_PATH:+:$NODE_PATH}"

exec node "$ARENA_BROWSER_DIR/cli.mjs" "$@"
