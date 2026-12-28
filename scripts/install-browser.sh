#!/usr/bin/env bash
# Install headless Chromium for visual checks (screenshots, PDFs, WebGL, DOM).
#
#   scripts/install-browser.sh              # install / repair
#   scripts/install-browser.sh --warm       # + pre-extract the browser binary
#   scripts/install-browser.sh --clean      # remove the install first
#
# The browser is @sparticuz/chromium: a brotli-packed Chromium built for AWS
# Lambda / Amazon Linux 2023. It comes from the npm registry, which the VM can
# reach, so no upload and no GitHub release download (release assets are blocked
# on the VM - release-assets.githubusercontent.com resolves to nothing).
#
# Two things make it work on Debian 12 rather than only on Lambda:
#   1. the package bundles the AL2023 NSS/NSPR libraries in al2023.tar.br; we
#      unpack them and point LD_LIBRARY_PATH at them (see scripts/browser.sh);
#   2. CHROME_DEVEL_SANDBOX/--no-sandbox and --disable-dev-shm-usage are set for
#      containers.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

WARM=0
CLEAN=0
FORCE=0
BROWSER_PKG="@sparticuz/chromium"
PUPPETEER_PKG="puppeteer-core"

while [ $# -gt 0 ]; do
    case "$1" in
        --warm)  WARM=1; shift ;;
        --clean) CLEAN=1; shift ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

have node || die "node is required (base image) - the browser is driven through Node"
have npm  || die "npm is required to install the browser packages"

if [ "$CLEAN" = "1" ]; then
    head1 "Removing previous install"
    as_root rm -rf "$ARENA_BROWSER_DIR"
    ok "removed $ARENA_BROWSER_DIR"
fi

export ARENA_BROWSER_DIR   # used by the node helpers below and by cli.mjs

head1 "Headless Chromium"
printf '  node    : %s\n' "$(node --version)"
printf '  npm     : %s\n' "$(npm --version)"
printf '  target  : %s\n' "$ARENA_BROWSER_DIR"

# npm writes as the calling user, so the tree must be writable by them even when
# an earlier root install created it.
if [ ! -d "$ARENA_BROWSER_DIR" ]; then
    as_root install -d -o "$(id -u)" -g "$(id -g)" "$ARENA_BROWSER_DIR"
elif [ ! -w "$ARENA_BROWSER_DIR" ]; then
    as_root chown -R "$(id -u):$(id -g)" "$ARENA_BROWSER_DIR"
fi

# --- package.json -----------------------------------------------------------
# Versions can be pinned from tools/fetch/spec.json ("browser" section) so the
# same pins are used by the fetcher and by this installer.
read -r browser_version puppeteer_version < <(python3 - "$REPO_ROOT/tools/fetch/spec.json" <<'PY' 2>/dev/null || echo "latest latest"
import json, sys
try:
    spec = json.load(open(sys.argv[1]))
    b = spec.get("browser", {})
    print(b.get("chromium", "latest"), b.get("puppeteer", "latest"))
except Exception:
    print("latest latest")
PY
)

cat > "$ARENA_BROWSER_DIR/package.json" <<JSON
{
  "name": "arena-libs-browser",
  "private": true,
  "type": "module",
  "description": "Headless Chromium for visual checks (arena.libs)",
  "dependencies": {
    "$BROWSER_PKG": "$browser_version",
    "$PUPPETEER_PKG": "$puppeteer_version"
  }
}
JSON

cp "$REPO_ROOT/tools/browser/cli.mjs" "$ARENA_BROWSER_DIR/cli.mjs"

# --- npm install ------------------------------------------------------------
head1 "Installing packages from the npm registry"
install_args=(--no-audit --no-fund --loglevel=error)
[ "$FORCE" = "1" ] && install_args+=(--force)
if ! ( cd "$ARENA_BROWSER_DIR" && npm install "${install_args[@]}" ) >"$ARENA_STATE_DIR/npm-browser.log" 2>&1; then
    err "npm install failed:"
    tail -n 15 "$ARENA_STATE_DIR/npm-browser.log" >&2
    die "see $ARENA_STATE_DIR/npm-browser.log"
fi
ok "packages installed ($(du -sh "$ARENA_BROWSER_DIR/node_modules" | cut -f1))"

# --- AL2023 libraries -------------------------------------------------------
head1 "Unpacking the bundled Amazon Linux 2023 libraries"
# @sparticuz/chromium ships libnss3/libnspr4/... for AL2023; Debian has no
# libnspr4/libnss3 in the vendor set, so without these Chromium cannot start:
#   /tmp/chromium: error while loading shared libraries: libnspr4.so
node --input-type=module -e "
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { brotliDecompressSync } from 'node:zlib';
const src = process.env.ARENA_BROWSER_DIR + '/node_modules/@sparticuz/chromium/bin/al2023.tar.br';
const tar = brotliDecompressSync(readFileSync(src));
writeFileSync('/tmp/arena-al2023.tar', tar);
console.log('  al2023 archive: ' + (tar.length / 1024 / 1024).toFixed(1) + ' MiB');
" || die "could not decompress al2023.tar.br"

rm -rf "$ARENA_BROWSER_DIR/al2023"
mkdir -p "$ARENA_BROWSER_DIR/al2023"
tar xf /tmp/arena-al2023.tar -C "$ARENA_BROWSER_DIR/al2023" \
    || die "extracting the AL2023 libraries failed"
as_root chmod -R a+rX "$ARENA_BROWSER_DIR/al2023"
rm -f /tmp/arena-al2023.tar
ok "libraries in $ARENA_BROWSER_DIR/al2023/lib ($(ls "$ARENA_BROWSER_DIR/al2023/lib" | wc -l) files)"

# --- wrapper ----------------------------------------------------------------
head1 "Wrapper"
as_root install -d "$ARENA_BIN_LINK_DIR"
if as_root ln -sf "$REPO_ROOT/scripts/browser.sh" "$ARENA_BIN_LINK_DIR/arena-browser"; then
    ok "$ARENA_BIN_LINK_DIR/arena-browser -> scripts/browser.sh"
else
    warn "cannot write $ARENA_BIN_LINK_DIR/arena-browser; use scripts/browser.sh"
fi

# --- smoke test -------------------------------------------------------------
head1 "Smoke test"
if [ "$WARM" = "1" ]; then
    info "extracting the browser binary (first run only, ~2 s)"
fi
if out="$("$REPO_ROOT/scripts/browser.sh" version 2>&1)"; then
    [ "$(id -u)" -eq 0 ] && chmod -R a+rX /tmp/chromium /tmp/locales /tmp/fonts 2>/dev/null || true
    printf '%s\n' "$out" | sed 's/^/  /'
    ok "Chromium launches"
else
    err "Chromium did not start:"
    printf '%s\n' "$out" | tail -n 10 >&2
    exit 1
fi

head1 "Use it"
cat <<EOF
  scripts/browser.sh screenshot https://example.com --out /tmp/shot.png
  cat page.html | scripts/browser.sh screenshot - --out /tmp/shot.png --width 1440
  scripts/browser.sh check https://app/ --out /tmp/app.png \\
      --expect-text "Dashboard" --fail-on-console-error
  scripts/browser.sh pdf https://example.com --out /tmp/page.pdf

  From Node directly: tools/browser/cli.mjs (see --help for every flag)
  No X display is involved: Chromium renders headlessly on its own.
EOF
