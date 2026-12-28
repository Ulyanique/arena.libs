#!/usr/bin/env bash
# Install the vendored Debian packages from vendor/deb/bookworm/amd64.
#
# Two modes:
#   graceful (default) - installs the whole set with --force-depends, so
#                        packages whose dependencies are absent still get their
#                        files on disk. This is what makes Xvfb work on a bare
#                        VM today (see docs/offline-recipes.md for the details).
#   --strict           - only installs packages whose dependencies are fully
#                        satisfied by the VM or by the vendor set. Nothing is
#                        forced; dpkg can never end up in a half-configured
#                        state, but the X11 runtime packages are skipped.
#
# Usage:
#   scripts/install-debs.sh [--strict|--graceful] [--force] [--dry-run] [--quiet]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

MODE="graceful"
DRY_RUN=0
FORCE=0
for arg in "$@"; do
    case "$arg" in
        --strict)   MODE="strict" ;;
        --graceful) MODE="graceful" ;;
        --force)    FORCE=1 ;;
        --dry-run)  DRY_RUN=1 ;;
        -h|--help)  sed -n '2,17p' "$0"; exit 0 ;;
        *)          die "unknown argument: $arg" ;;
    esac
done

require_debian
require_x86_64
have dpkg || die "dpkg not found"
[ -d "$VENDOR_DEB_DIR" ] || die "vendor directory missing: $VENDOR_DEB_DIR"

head1 "Vendored Debian packages"
info "repository : $REPO_ROOT"
info "packages   : $VENDOR_DEB_DIR"
info "mode       : $MODE"

# The audit tool decides what is installable and in which order.
AUDIT_JSON="$(audit_json)" || die "vendor-audit.py failed; run: python3 tools/vendor-audit.py"

ORDER_FILES=()
while IFS= read -r line; do [ -n "$line" ] && ORDER_FILES+=("$VENDOR_DEB_DIR/$line"); done \
    < <(printf '%s' "$AUDIT_JSON" | python3 -c 'import json,sys; [print(f) for f in json.load(sys.stdin)["install_order"]]')

BLOCKED_FILES=()
BLOCKED_SUMMARY=""
while IFS=$'\t' read -r file needs; do
    [ -n "$file" ] || continue
    BLOCKED_FILES+=("$VENDOR_DEB_DIR/$file")
    BLOCKED_SUMMARY+="    - ${file}: ${needs}"$'\n'
done < <(printf '%s' "$AUDIT_JSON" | python3 -c '
import json, sys
for pkg in json.load(sys.stdin)["blocked"]:
    print(pkg["file"] + "\t" + ", ".join(pkg["needs"]))
')

info "ready to install : ${#ORDER_FILES[@]} packages"
if [ "${#BLOCKED_FILES[@]}" -gt 0 ]; then
    warn "unmet dependencies : ${#BLOCKED_FILES[@]} packages"
    printf '%s' "$BLOCKED_SUMMARY" >&2
fi

TO_INSTALL=("${ORDER_FILES[@]}")
if [ "$MODE" = "graceful" ] && [ "${#BLOCKED_FILES[@]}" -gt 0 ]; then
    TO_INSTALL+=("${BLOCKED_FILES[@]}")
    warn "graceful mode: these will be installed with --force-depends"
    warn "their missing dependencies are optional acceleration/metric packages;"
    warn "see docs/offline-recipes.md to complete the closure properly"
fi

[ "${#TO_INSTALL[@]}" -gt 0 ] || { warn "nothing to install"; exit 0; }

if [ "$FORCE" = "0" ] && [ "$DRY_RUN" = "0" ]; then
    # Skip packages already in `install ok installed` at the exact .deb version.
    # Anything missing or half-configured still goes through dpkg -i.
    FILTERED=()
    SKIPPED_INSTALLED=0
    filtered_out="$(python3 - "${TO_INSTALL[@]}" <<'PY'
import subprocess, sys
from concurrent.futures import ThreadPoolExecutor

installed = {}
out = subprocess.check_output(
    ["dpkg-query", "-W", "-f=${Status}\t${Package}\t${Version}\n"],
    text=True, stderr=subprocess.DEVNULL,
)
for line in out.splitlines():
    parts = line.split("\t")
    if len(parts) == 3 and parts[0] == "install ok installed":
        installed[parts[1]] = parts[2]

def read_meta(deb_path: str) -> tuple[str, str, str]:
    pv = subprocess.check_output(
        ["dpkg-deb", "-W", "--showformat=${Package}\t${Version}\n", deb_path],
        text=True, stderr=subprocess.DEVNULL,
    ).strip()
    pkg, _, ver = pv.partition("\t")
    return deb_path, pkg, ver

to_install = sys.argv[1:]
with ThreadPoolExecutor(max_workers=8) as ex:
    for deb_path, pkg, ver in ex.map(read_meta, to_install):
        if pkg and ver and installed.get(pkg) == ver:
            continue
        print(deb_path)
PY
)" || die "failed to inspect already-installed package versions"
    while IFS= read -r f; do
        [ -n "$f" ] && FILTERED+=("$f")
    done <<<"$filtered_out"
    SKIPPED_INSTALLED=$(( ${#TO_INSTALL[@]} - ${#FILTERED[@]} ))
    TO_INSTALL=("${FILTERED[@]}")
    if [ "$SKIPPED_INSTALLED" -gt 0 ]; then
        ok "skipping $SKIPPED_INSTALLED already-installed package(s) (--force to reinstall)"
    fi
    [ "${#TO_INSTALL[@]}" -gt 0 ] || { ok "all vendored .deb packages already installed"; exit 0; }
fi

if [ "$DRY_RUN" = "1" ]; then
    head1 "Would run"
    printf 'dpkg -i%s\n' "$([ "$MODE" = "graceful" ] && echo ' --force-depends')"
    printf '  %s\n' "${TO_INSTALL[@]##*/}"
    exit 0
fi

head1 "Installing"
if [ "$MODE" = "graceful" ]; then
    if ! as_root dpkg -i --force-depends "${TO_INSTALL[@]}" >"$ARENA_STATE_DIR/dpkg.log" 2>&1; then
        warn "dpkg reported problems, log: $ARENA_STATE_DIR/dpkg.log"
        grep -E '^(dpkg: (error|warning)|Errors were)' "$ARENA_STATE_DIR/dpkg.log" | tail -n 15 >&2 || true
    fi
    # Configure anything that was unpacked but left behind.
    as_root dpkg --configure -a >/dev/null 2>&1 || true
else
    if ! as_root dpkg -i "${TO_INSTALL[@]}" >"$ARENA_STATE_DIR/dpkg.log" 2>&1; then
        err "dpkg failed, see $ARENA_STATE_DIR/dpkg.log"
        grep -E '^(dpkg: (error|warning)|Errors were)' "$ARENA_STATE_DIR/dpkg.log" | tail -n 15 >&2 || true
        exit 1
    fi
fi
ok "dpkg finished"

# Post-flight: what is still missing after this run?
head1 "Post-install check"
POST_JSON="$(audit_json || true)"
if [ -n "$POST_JSON" ]; then
    printf '%s' "$POST_JSON" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print("installable       : %d" % len(d["installable"]))
print("still blocked     : %d" % len(d["blocked"]))
missing = d.get("missing_names") or []
drift = d.get("version_drift") or {}
if missing:
    print("missing from VM   : " + " ".join(missing))
if drift:
    print("version drift     : " + ", ".join(
        "%s (have %s)" % (k, v["installed"]) for k, v in sorted(drift.items())))
'
else
    warn "audit unavailable after install"
fi

# --- glue the base image is missing -----------------------------------------
# pkgconf-bin is vendored, but the `pkg-config` command name lives in a separate
# package; autotools and plenty of CMake modules call it by name.
if ! have pkg-config && have pkgconf; then
    target="$ARENA_BIN_LINK_DIR/pkg-config"
    if [ -w "$ARENA_BIN_LINK_DIR" ]; then
        ln -sf "$(command -v pkgconf)" "$target"
    else
        as_root ln -sf "$(command -v pkgconf)" "$target"
    fi
    ok "aliased pkg-config -> pkgconf ($target)"
fi

printf '\nlibrary check:\n'
for lib in libX11.so.6 libGL.so.1 libxcb.so.1 libXext.so.6 libfreetype.so.6; do
    if lib_present "$lib"; then printf '  %-18s present\n' "$lib"; else printf '  %-18s MISSING\n' "$lib"; fi
done

if have Xvfb; then
    un="$(unresolved_libs "$(command -v Xvfb)")"
    if [ -z "$un" ]; then
        ok "Xvfb is runnable"
    elif [ "$un" = "libGL.so.1" ] && [ -f "$ARENA_PREFIX/gl-stub/libGL.so.1" ]; then
        ok "Xvfb is runnable through the GL linkage stub (2D only)"
    else
        warn "Xvfb cannot start, unresolved: $(echo "$un" | tr '\n' ' ')"
        warn "quick fix : scripts/xvfb-gl-stub.sh   (2D only, see docs/virtual-display.md)"
        warn "proper fix: scripts/fetch-vendor.sh --add libgl1   (on a networked machine)"
    fi
else
    warn "Xvfb is not installed (see docs/offline-recipes.md)"
fi
