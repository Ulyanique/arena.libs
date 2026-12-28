#!/usr/bin/env bash
# Human-friendly wrapper around tools/vendor-audit.py.
#
#   scripts/audit-deps.sh                  # full report
#   scripts/audit-deps.sh --summary        # compact counts + missing/drift overview
#   scripts/audit-deps.sh --missing-list   # one line: names to re-fetch
#   scripts/audit-deps.sh --order          # dpkg install order
#   scripts/audit-deps.sh --require-all    # exit 1 when something is missing (combinable with --summary/--order)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

MODE=""
declare -a AUDIT_ARGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        --summary)
            MODE="summary"; shift ;;
        --missing-list)
            MODE="missing"; shift ;;
        -h|--help)
            sed -n '2,9p' "$0"; exit 0 ;;
        *)
            AUDIT_ARGS+=("$1"); shift ;;
    esac
done

case "$MODE" in
    summary|missing)
        rc=0
        raw="$(python3 "$REPO_ROOT/tools/vendor-audit.py" --json "${AUDIT_ARGS[@]+"${AUDIT_ARGS[@]}"}")" || rc=$?
        printf '%s' "$raw" | python3 -c '
import json, sys
mode = sys.argv[1]
d = json.load(sys.stdin)
if mode == "summary":
    vt = d["vendor_total"]
    sel = d["selected"]
    inst = len(d["installable"])
    blk = len(d.get("blocked") or [])
    mis = len(d.get("missing_names") or [])
    drf = len(d.get("version_drift") or {})
    print(f"vendored={vt} distinct={sel} installable={inst} blocked={blk} missing={mis} drift={drf}")
    if d.get("missing_names"):
        print("missing: " + " ".join(sorted(d["missing_names"])))
    if d.get("version_drift"):
        drifts = ", ".join(k + "=" + str(v.get("installed", "?")) for k, v in sorted(d["version_drift"].items()))
        print("drift  : " + drifts)
else:
    names = list(d.get("missing_names") or [])
    for k in (d.get("version_drift") or {}):
        if k not in names:
            names.append(k)
    print(" ".join(sorted(names)))
' "$MODE"
        exit "$rc"
        ;;
    "")
        exec python3 "$REPO_ROOT/tools/vendor-audit.py" "${AUDIT_ARGS[@]+"${AUDIT_ARGS[@]}"}" ;;
esac
