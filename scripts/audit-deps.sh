#!/usr/bin/env bash
# Human-friendly wrapper around tools/vendor-audit.py.
#
#   scripts/audit-deps.sh                  # full report
#   scripts/audit-deps.sh --missing-list   # one line: names to re-fetch
#   scripts/audit-deps.sh --order          # dpkg install order
#   scripts/audit-deps.sh --require-all    # exit 1 when something is missing
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

case "${1:-}" in
    --missing-list)
        shift
        audit_json | python3 -c '
import json, sys
d = json.load(sys.stdin)
names = list(d.get("missing_names") or [])
for k in (d.get("version_drift") or {}):
    if k not in names:
        names.append(k)
print(" ".join(sorted(names)))
' ;;
    --order)
        shift
        exec python3 "$REPO_ROOT/tools/vendor-audit.py" --order "$@" ;;
    "")
        exec python3 "$REPO_ROOT/tools/vendor-audit.py" ;;
    -h|--help)
        sed -n '2,9p' "$0" ;;
    *)
        exec python3 "$REPO_ROOT/tools/vendor-audit.py" "$@" ;;
esac
