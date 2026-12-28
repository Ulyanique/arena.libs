#!/usr/bin/env bash
# One-shot provisioning of a fresh arena.ai VM from this repository.
#
#   sudo scripts/bootstrap.sh                 # vendored offline pieces, graceful mode
#   sudo scripts/bootstrap.sh --online        # also install PyPI + npm pieces (Go, browser, bun/deno, zig)
#   sudo scripts/bootstrap.sh --strict        # refuse to force any dependency
#   scripts/bootstrap.sh --check              # only verify, change nothing
#
# What it does, in order:
#   1. sanity-checks OS/architecture
#   2. (optional) verifies vendored file checksums
#   3. installs the vendored .deb set            -> scripts/install-debs.sh
#   4. unpacks cmake / pdfium / Xvfb             -> scripts/install-toolchains.sh
#      plus the self-contained Xvfb builds        -> scripts/install-xvfb-static.sh
#   5. installs Rust when a payload is present   -> scripts/install-rust.sh
#   6. writes /etc/profile.d/arena-libs.sh and $ARENA_PREFIX/env.sh
#   7. (with --online) runs provision-online.sh  -> scripts/provision-online.sh
#   8. prints a capability report                -> scripts/doctor.sh
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

STRICT=0
SKIP_DEBS=0
SKIP_TOOLS=0
SKIP_RUST=0
CHECK_ONLY=0
VERIFY_SUMS=0
FORCE_TOOLS=0
ONLINE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --strict)           STRICT=1 ;;
        --skip-debs)        SKIP_DEBS=1 ;;
        --skip-toolchains)  SKIP_TOOLS=1 ;;
        --skip-rust)        SKIP_RUST=1 ;;
        --online)           ONLINE=1 ;;
        --check)            CHECK_ONLY=1 ;;
        --verify-checksums) VERIFY_SUMS=1 ;;
        --force)            FORCE_TOOLS=1 ;;
        -h|--help)          sed -n '2,23p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done

require_debian
require_x86_64
mkdir_state

head1 "arena.libs bootstrap"
printf '  repository : %s\n' "$REPO_ROOT"
printf '  OS         : %s\n' "$(. /etc/os-release; echo "${PRETTY_NAME:-unknown}")"
printf '  kernel     : %s\n' "$(uname -r)"
printf '  prefix     : %s\n' "$ARENA_PREFIX"
printf '  user       : %s (root via %s)\n' "$(id -un)" "$([ "$(id -u)" -eq 0 ] && echo direct || echo sudo)"

# --- 1. checksums -----------------------------------------------------------
if [ "$VERIFY_SUMS" = "1" ] || [ "$CHECK_ONLY" = "1" ]; then
    if [ -f "$MANIFEST_DIR/SHA256SUMS" ]; then
        head1 "Verifying vendored artifacts"
        ( cd "$REPO_ROOT" && sha256sum -c --quiet "$MANIFEST_DIR/SHA256SUMS" ) \
            && ok "all checksums match" \
            || err "checksum mismatch - a vendored file is corrupt (see manifest/SHA256SUMS)"
    else
        warn "manifest/SHA256SUMS is missing; run scripts/gen-manifest.sh"
    fi
fi

[ "$CHECK_ONLY" = "1" ] && exec "$REPO_ROOT/scripts/doctor.sh"

# --- 2. Debian packages -----------------------------------------------------
if [ "$SKIP_DEBS" = "0" ]; then
    if [ "$STRICT" = "1" ]; then
        "$REPO_ROOT/scripts/install-debs.sh" --strict
    else
        "$REPO_ROOT/scripts/install-debs.sh" --graceful
    fi
else
    warn "skipping .deb installation (--skip-debs)"
fi

# --- 3. Toolchains ----------------------------------------------------------
if [ "$SKIP_TOOLS" = "0" ]; then
    tool_args=()
    [ "$FORCE_TOOLS" = "1" ] && tool_args+=(--force)
    "$REPO_ROOT/scripts/install-toolchains.sh" "${tool_args[@]}"
else
    warn "skipping toolchain installation (--skip-toolchains)"
fi

# --- 3b. Self-contained X server -------------------------------------------
if [ "$SKIP_TOOLS" = "0" ] && ls "$VENDOR_TOOLCHAIN_DIR"/xvfb-static-*.tar.gz >/dev/null 2>&1; then
    "$REPO_ROOT/scripts/install-xvfb-static.sh" || warn "static Xvfb install had problems"
fi

# --- 3c. Rust ---------------------------------------------------------------
if [ "$SKIP_RUST" = "0" ]; then
    if ls "$VENDOR_TOOLCHAIN_DIR"/rust-pypi/arena_rust_toolchain*.whl >/dev/null 2>&1 \
       || ls "$VENDOR_TOOLCHAIN_DIR"/rust-std-*.tar.xz >/dev/null 2>&1; then
        "$REPO_ROOT/scripts/install-rust.sh" || warn "Rust install had problems"
    else
        # A lean bundle leaves the wheels out on purpose: pypi.org is reachable
        # from the VM, so 282 MB of wheels need not travel.
        info "no Rust payload in vendor/ - trying PyPI (pypi.org is reachable here)"
        if "$REPO_ROOT/scripts/install-rust.sh" --source pypi --download; then
            ok "Rust installed from PyPI"
        else
            warn "Rust not installed; retry with:"
            warn "  scripts/install-rust.sh --source pypi --download"
            warn "  (or carry vendor/toolchains/rust-pypi/ in the bundle)"
        fi
    fi
fi

# --- 3d. Extra vendored stacks (JDK, Ghidra, Go, .NET, PHP, devtools) --------
if [ "$SKIP_TOOLS" = "0" ] && [ -d "$VENDOR_STACK_DIR" ] \
   && [ -n "$(find "$VENDOR_STACK_DIR" -mindepth 2 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ]; then
    "$REPO_ROOT/scripts/install-runtimes.sh" --vendor || warn "vendored stacks install had problems"
fi

# --- 4. Environment ---------------------------------------------------------
head1 "Environment"
PROFILE="/etc/profile.d/arena-libs.sh"
if as_root tee "$PROFILE" >/dev/null <<PROFILEEOF
# Generated by arena.libs bootstrap on $(date -u +%Y-%m-%dT%H:%M:%SZ)
# Toolchains vendored in $REPO_ROOT
[ -f "$ARENA_PREFIX/env.sh" ] && . "$ARENA_PREFIX/env.sh"
PROFILEEOF
then
    ok "wrote $PROFILE (login shells)"
else
    warn "cannot write $PROFILE; use: source $ARENA_PREFIX/env.sh"
fi

as_root mkdir -p "$ARENA_PREFIX"
as_root cp "$REPO_ROOT/scripts/env.sh" "$ARENA_PREFIX/env.sh"
ok "wrote $ARENA_PREFIX/env.sh (source it from non-login shells)"

# --- 5. Online additions (optional) -----------------------------------------
if [ "$ONLINE" = "1" ]; then
    online_args=()
    if [ "$SKIP_RUST" = "1" ] || { [ -x "$ARENA_PREFIX/rust/prefix/bin/rustc" ] && [ -x "$ARENA_PREFIX/rust/prefix/bin/cargo" ]; }; then
        online_args+=(--skip-rust)
    fi
    "$REPO_ROOT/scripts/provision-online.sh" "${online_args[@]}" || warn "online provisioning had problems"
fi

# --- 6. Capability report ---------------------------------------------------
"$REPO_ROOT/scripts/doctor.sh" || true

head1 "Next steps"
cat <<EOF
  source $ARENA_PREFIX/env.sh          # non-login shells
  scripts/display.sh start             # virtual X display on :99
  scripts/display.sh start --xvfb static-glx   # self-contained server with OpenGL
  scripts/verify.sh                    # build + run smoke tests
  scripts/run-in-display.sh --screenshot /tmp/app.png -- ./your-gui-app
EOF
