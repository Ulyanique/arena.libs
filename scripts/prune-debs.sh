#!/usr/bin/env bash
# Remove superseded .deb files: when the same package exists in two versions
# (the hand-picked vendor set plus a fetch from a Debian snapshot), keep the
# newest and drop the rest.
#
# Why: dpkg cannot install two versions at once, tools/vendor-audit.py reports
# the pair as a superseded duplicate, install-debs.sh installs only the newest,
# and the older file just inflates the bundle.
#
# Usage:
#   scripts/prune-debs.sh                  # dry run, lists what would go
#   scripts/prune-debs.sh --apply          # delete the superseded files
#   scripts/prune-debs.sh --dir /tmp/debs  # scan another directory
#   scripts/prune-debs.sh --keep-older     # only report, delete nothing
#
# After --apply, refresh the manifest: scripts/gen-manifest.sh
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

exec python3 "$REPO_ROOT/tools/prune_debs.py" "$@"
