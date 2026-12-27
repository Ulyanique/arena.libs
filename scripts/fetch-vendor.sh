#!/usr/bin/env bash
# Run this on a machine that DOES have Debian/rust-lang network access, to
# complete or refresh the vendored set for the restricted VM.
#
#   scripts/fetch-vendor.sh --missing            # fetch the known gaps
#   scripts/fetch-vendor.sh --add libgl1 libxpm4 # fetch specific packages
#   scripts/fetch-vendor.sh --rust               # add rust-std + cargo
#   scripts/fetch-vendor.sh --list-missing       # just show what is missing
#
# After it finishes: commit vendor/, run scripts/gen-manifest.sh, then on the
# target VM run scripts/install-debs.sh --strict && scripts/verify.sh.
#
# This script never runs inside the restricted sandbox: deb.debian.org,
# static.rust-lang.org and proxy.golang.org are unreachable there.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# The single source of truth for gaps is manifest/missing-packages.txt; this
# fallback is only used if that file is unreadable.
FALLBACK_MISSING=(
    libgl1 libglx0 libegl-mesa0 libdrm2 libdrm-common libgbm1 libgl1-mesa-dri
    libglapi-mesa libxpm4 libsm6 libice6 x11-common x11-utils x11proto-core-dev
    xorg-sgml-doctools xfonts-utils libpthread-stubs0-dev libsensors-config
    libxft2 libfontconfig1-dev libcairo2 libpango-1.0-0 libgtk-3-0 tcl tk
    python3-tk xterm x11-apps xdotool scrot x11vnc file gdb
)

# Read package names out of the manifest (comments and blank lines ignored).
manifest_missing() {
    local f="$REPO_ROOT/manifest/missing-packages.txt"
    if [ -r "$f" ]; then
        sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$f" | awk 'NF {print $1}'
    else
        printf '%s\n' "${FALLBACK_MISSING[@]}"
    fi
}

ACTION=""
PKGS=()
RUST_VERSION="1.97.0"
TARGET_DIR="$VENDOR_DEB_DIR"

while [ $# -gt 0 ]; do
    case "$1" in
        --missing)      ACTION="fetch"; mapfile -t PKGS < <(manifest_missing); shift ;;
        --add)          ACTION="fetch"; shift; while [ $# -gt 0 ] && [[ "$1" != --* ]]; do PKGS+=("$1"); shift; done ;;
        --list-missing) ACTION="list"; shift ;;
        --rust)         ACTION="rust"; shift ;;
        --rust-version) RUST_VERSION="$2"; shift 2 ;;
        -h|--help)      sed -n '2,16p' "$0"; exit 0 ;;
        *)              die "unknown argument: $1" ;;
    esac
done

case "$ACTION" in
    list)
        head1 "Packages that are not vendored yet"
        mapfile -t names < <(manifest_missing)
        printf '  %s\n' "${names[@]}"
        printf '\nInstall them on a networked machine with:\n  scripts/fetch-vendor.sh --missing\n'
        exit 0
        ;;
    fetch)
        head1 "Downloading Debian packages"
        command -v apt-get >/dev/null || die "apt-get not available"
        [ "$(id -u)" -eq 0 ] || warn "not root: apt-get --download-only may still work"
        info "refreshing apt lists"
        as_root apt-get update -qq || warn "apt-get update failed, continuing"

        cache="$(mktemp -d)"
        info "resolving dependencies for: ${PKGS[*]}"
        # --download-only puts the package AND its dependencies into the cache.
        as_root apt-get install -y --download-only \
            -o Dir::Cache::archives="$cache" \
            -o Dir::Cache::pkgcache="" \
            -o APT::Get::Download-Only=true \
            "${PKGS[@]}" || warn "apt-get reported problems, keeping what was downloaded"

        mkdir -p "$TARGET_DIR"
        n=0
        for deb in "$cache"/*.deb; do
            [ -e "$deb" ] || continue
            base="$(basename "$deb")"
            if [ -e "$TARGET_DIR/$base" ]; then
                debug "already present: $base"
            else
                cp "$deb" "$TARGET_DIR/$base"; n=$((n + 1))
                info "added $base"
            fi
        done
        rm -rf "$cache"
        ok "$n new package(s) in vendor/deb/bookworm/amd64"
        "$REPO_ROOT/scripts/gen-manifest.sh" >/dev/null
        ok "manifest regenerated - commit the changes"
        ;;
    rust)
        head1 "Downloading the missing Rust components"
        base="https://static.rust-lang.org/dist"
        for comp in rust-std cargo; do
            url="$base/${comp}-${RUST_VERSION}-x86_64-unknown-linux-gnu.tar.xz"
            out="$VENDOR_TOOLCHAIN_DIR/$(basename "$url")"
            info "$url"
            if ! curl -fsSL --retry 3 -o "$out" "$url"; then
                err "download failed: $url"
                err "check that version $RUST_VERSION exists (rustc --version on the VM)"
                rm -f "$out"; continue
            fi
            ok "saved $(basename "$out") ($(du -h "$out" | cut -f1))"
        done
        "$REPO_ROOT/scripts/gen-manifest.sh" >/dev/null
        ok "manifest regenerated"
        cat >&2 <<'EOF'

Next: extend scripts/install-toolchains.sh to unpack these components, e.g.

  tar xJf vendor/toolchains/rust-std-*.tar.xz -C "$tmp"
  ( cd "$tmp"/rust-std-*/ && ./install.sh --prefix=/opt/arena/libs/rustc --disable-ldconfig )
  tar xJf vendor/toolchains/cargo-*.tar.xz -C "$tmp"
  ( cd "$tmp"/cargo-*/ && ./install.sh --prefix=/opt/arena/libs/rustc --disable-ldconfig )

(rust-std must land in the same prefix as rustc so rustlib/ is shared.)
EOF
        ;;
    *)
        sed -n '2,16p' "$0"
        ;;
esac
