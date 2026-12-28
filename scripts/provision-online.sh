#!/usr/bin/env bash
# One command that installs everything reachable from the VM itself.
#
# `bootstrap.sh` is strictly offline (vendored bytes only). This script adds the
# pieces that come from the two hosts the VM can reach - PyPI and the npm
# registry - so a fresh VM becomes a full polyglot build machine without anyone
# uploading a bundle.
#
#   scripts/provision-online.sh              # Rust, node tools, browser, Go/JRE, pytools
#   scripts/provision-online.sh --minimal    # Rust + browser only
#   scripts/provision-online.sh --skip-rust --skip-browser
#
# It is idempotent: every step re-checks what is already installed.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

SKIP_RUST=0; SKIP_NODE=0; SKIP_BROWSER=0; SKIP_RUNTIMES=0; SKIP_PYTOOLS=0
MINIMAL=0

while [ $# -gt 0 ]; do
    case "$1" in
        --minimal)       MINIMAL=1 ;;
        --skip-rust)     SKIP_RUST=1 ;;
        --skip-node)     SKIP_NODE=1 ;;
        --skip-browser)  SKIP_BROWSER=1 ;;
        --skip-runtimes) SKIP_RUNTIMES=1 ;;
        --skip-pytools)  SKIP_PYTOOLS=1 ;;
        -h|--help)       sed -n '2,14p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done

[ "$MINIMAL" = "1" ] && { SKIP_NODE=1; SKIP_RUNTIMES=1; SKIP_PYTOOLS=1; }

head1 "arena.libs online provisioning"
printf '  PyPI and the npm registry are the only hosts this needs.\n'
printf '  Everything else is expected to come from bootstrap.sh (vendored).\n'

step() { head1 "$1"; }
trap 'warn "step failed - continuing (see the message above)"' ERR

[ "$SKIP_PYTOOLS" = "0" ] && {
    step "PyPI tools (ninja, meson, pytest, ruff, zig, ...)"
    "$REPO_ROOT/scripts/install-pytools.sh" --profile all || warn "pytools: partial"
}

[ "$SKIP_RUST" = "0" ] && {
    step "Rust toolchain"
    "$REPO_ROOT/scripts/install-rust.sh" --source pypi --download || warn "rust failed"
}

[ "$SKIP_NODE" = "0" ] && {
    step "Node/TS toolchain and runtimes"
    "$REPO_ROOT/scripts/install-node-tools.sh" --profile full || warn "node tools failed"
}

[ "$SKIP_BROWSER" = "0" ] && {
    step "Headless Chromium"
    "$REPO_ROOT/scripts/install-browser.sh" || warn "browser failed"
}

[ "$SKIP_RUNTIMES" = "0" ] && {
    step "Go / JRE / uv from PyPI"
    "$REPO_ROOT/scripts/install-runtimes.sh" --pypi all || warn "runtimes failed"
}

head1 "Summary"
"$REPO_ROOT/scripts/doctor.sh" | tail -n 20 || true

head1 "Next"
cat <<EOF
  source $ARENA_PREFIX/env.sh
  scripts/verify.sh                 # 21 checks: build, run, render, debug, reverse, screenshot
  docs/stack.md                     # per-stack recipes
EOF
