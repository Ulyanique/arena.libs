#!/usr/bin/env bash
# Make a Cargo project buildable offline: fetch .crate archives, verify them
# against Cargo.lock, vendor them, write .cargo/config.toml.
#
#   scripts/install-crates.sh /path/to/project
#   scripts/install-crates.sh /path/to/project --from-arena     # fetch from arena.crates
#   scripts/install-crates.sh /path/to/project --check          # verify only
#   scripts/install-crates.sh /path/to/project --crates-dir /media/usb/crates
#
# Sources for the archives, in order of preference:
#   1. vendor/crates/                      (whatever a bundle from Windows brought)
#   2. arena.crates on GitHub              (--from-arena; works from the VM)
#   3. a directory you point at            (--crates-dir)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROJECT=""
CRATES_DIR="$REPO_ROOT/vendor/crates"
FROM_ARENA=0
CHECK=0
FORCE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --from-arena) FROM_ARENA=1; shift ;;
        --crates-dir) CRATES_DIR="$2"; shift 2 ;;
        --check)      CHECK=1; shift ;;
        --force)      FORCE=1; shift ;;
        -h|--help)    sed -n '2,14p' "$0"; exit 0 ;;
        -*)           die "unknown argument: $1" ;;
        *)            PROJECT="$1"; shift ;;
    esac
done

[ -n "$PROJECT" ] || die "usage: install-crates.sh <project-dir> [options]"
have python3 || die "python3 is required"
[ -f "$PROJECT/Cargo.lock" ] || die "$PROJECT/Cargo.lock not found (run 'cargo generate-lockfile' first)"

head1 "Cargo dependencies"
info "project    : $PROJECT"
info "crates dir : $CRATES_DIR"

if [ "$FROM_ARENA" = "1" ] && [ "$CHECK" = "0" ]; then
    info "fetching missing crates from arena.crates (api.github.com)"
    python3 "$REPO_ROOT/tools/arena_crates.py" \
        --lock "$PROJECT/Cargo.lock" --out "$CRATES_DIR" || \
        warn "arena.crates does not cover every crate; see the notes above"
fi

args=("$PROJECT" --crates-dir "$CRATES_DIR")
[ "$CHECK" = "1" ] && args+=(--check)
[ "$FORCE" = "1" ] && args+=(--force)

python3 "$REPO_ROOT/tools/crates_vendor.py" "${args[@]}"

if [ "$CHECK" = "0" ]; then
    head1 "Next"
    cat <<EOF
  cd $PROJECT
  cargo build --locked --offline
EOF
fi
