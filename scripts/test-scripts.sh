#!/usr/bin/env bash
# Fast unit and smoke tests for repository scripts themselves (roadmap #8).
# Runs safely in temporary directories without mutating /opt/arena/libs or vendor/.
#
#   scripts/test-scripts.sh
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PASS=0
FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

check() {
    local name="$1"; shift
    if "$@"; then
        ok "$name"
        PASS=$((PASS + 1))
    else
        err "$name"
        FAIL=$((FAIL + 1))
    fi
}

head1 "Script self-tests"

# 1. env.sh cleanly handles bare env -i + set -u + repeated sourcing (no PATH dupe)
test_env_sh() {
    local prefix="$WORK/fake-prefix"
    mkdir -p "$prefix/stacks/jdk/bin" "$prefix/stacks/ghidra/support" "$prefix/pdfium/lib"
    touch "$prefix/stacks/jdk/bin/javac" "$prefix/stacks/jdk/bin/java"
    chmod +x "$prefix/stacks/jdk/bin/javac" "$prefix/stacks/jdk/bin/java"
    cat > "$WORK/run_env.sh" <<'EOF'
set -euo pipefail
ARENA_PREFIX="$1"
# shellcheck disable=SC1091
. "$2/scripts/env.sh"
. "$2/scripts/env.sh"
[ "$JAVA_HOME" = "$ARENA_PREFIX/stacks/jdk" ]
[ "$GHIDRA_INSTALL_DIR" = "$ARENA_PREFIX/stacks/ghidra" ]
[ "$PDFIUM_ROOT" = "$ARENA_PREFIX/pdfium" ]
count="$(printf '%s' "$PATH" | tr ':' '\n' | grep -cxF "$ARENA_PREFIX/stacks/jdk/bin")"
[ "$count" -eq 1 ]
EOF
    env -i PATH="/usr/bin:/bin" HOME="$WORK" bash "$WORK/run_env.sh" "$prefix" "$REPO_ROOT"
    env -i PATH="/usr/bin:/bin" HOME="$WORK" bash -c 'set -euo pipefail; ARENA_PREFIX="$1"; . "$2/scripts/env.sh"' _ "$WORK/empty-prefix" "$REPO_ROOT"
}
check "env.sh clean env + set -u + idempotent PATH" test_env_sh

# 2. audit-deps.sh --summary, --missing-list, --order, --json & combinable flags
test_audit_cli() {
    local sum req_sum order_first
    sum="$("$REPO_ROOT/scripts/audit-deps.sh" --summary)"
    grep -q '^vendored=' <<<"$sum" || return 1
    req_sum="$("$REPO_ROOT/scripts/audit-deps.sh" --require-all --summary)"
    grep -q '^vendored=' <<<"$req_sum" || return 1
    "$REPO_ROOT/scripts/audit-deps.sh" --missing-list >/dev/null || return 1
    order_first="$("$REPO_ROOT/scripts/audit-deps.sh" --require-all --order | head -n1)"
    grep -q '\.deb$' <<<"$order_first" || return 1
    "$REPO_ROOT/scripts/audit-deps.sh" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["vendor_total"] >= 400'
}
check "audit-deps.sh CLI flags (--summary/--missing-list/--order/--json)" test_audit_cli

# 3. install-debs.sh --dry-run (graceful & strict) and install-runtimes.sh --list
test_installer_dry_runs() {
    "$REPO_ROOT/scripts/install-debs.sh" --dry-run >/dev/null || return 1
    "$REPO_ROOT/scripts/install-debs.sh" --strict --dry-run >/dev/null || return 1
    "$REPO_ROOT/scripts/install-runtimes.sh" --list >/dev/null 2>&1 || return 1
    "$REPO_ROOT/scripts/install-pytools.sh" --list >/dev/null || return 1
    grep -qx 'pyghidra' < <("$REPO_ROOT/scripts/verify.sh" --list) || return 1
    grep -qx 'gtk' < <("$REPO_ROOT/scripts/verify.sh" --list)
}
check "installer dry-runs and --list entrypoints" test_installer_dry_runs

# 4. display.sh rejects invalid sizes/dpi cleanly and status/help work without Xvfb running
test_display_cli() {
    "$REPO_ROOT/scripts/display.sh" --help >/dev/null || return 1
    "$REPO_ROOT/scripts/run-in-display.sh" --help >/dev/null || return 1
    if "$REPO_ROOT/scripts/display.sh" start --size "bad-size" >/dev/null 2>&1; then
        return 1
    fi
    if "$REPO_ROOT/scripts/display.sh" start --dpi "abc" >/dev/null 2>&1; then
        return 1
    fi
    env ARENA_STATE_DIR="$WORK/state" "$REPO_ROOT/scripts/display.sh" status >/dev/null 2>&1 || true
    return 0
}
check "display.sh CLI validation + isolated state dir" test_display_cli

# 5. gen-manifest.sh --check passes on repo and fails on tampered checksum copy
test_gen_manifest_check() {
    "$REPO_ROOT/scripts/gen-manifest.sh" --check >/dev/null 2>&1
    python3 - "$REPO_ROOT" "$WORK" <<'PY'
import pathlib, shutil, subprocess, sys
repo, work = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
# Minimal synthetic tree matching gen-manifest.sh --check assumptions
clone = work / "fake-repo"
(clone / "scripts" / "lib").mkdir(parents=True)
(clone / "vendor" / "deb" / "bookworm" / "amd64").mkdir(parents=True)
(clone / "manifest").mkdir(parents=True)
shutil.copy2(repo / "scripts" / "gen-manifest.sh", clone / "scripts" / "gen-manifest.sh")
shutil.copy2(repo / "scripts" / "lib" / "common.sh", clone / "scripts" / "lib" / "common.sh")
(clone / "vendor" / "sample.txt").write_text("ok\n", encoding="utf-8")
(clone / "manifest" / "SHA256SUMS").write_text("0" * 64 + "  vendor/sample.txt\n", encoding="utf-8")
r = subprocess.run([str(clone / "scripts" / "gen-manifest.sh"), "--check"],
                   capture_output=True, text=True)
assert r.returncode != 0, "gen-manifest.sh --check should fail on corrupt hash"
PY
}
check "gen-manifest.sh --check verifies & catches corrupt hash" test_gen_manifest_check

# 6. vendor-audit.py unit check (epoch versions, >> / << operators, dependency groups)
test_vendor_audit_logic() {
    python3 - "$REPO_ROOT/tools/vendor-audit.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("vendor_audit", sys.argv[1])
va = importlib.util.module_from_spec(spec)
spec.loader.exec_module(va)

assert va.version_ok("1:2.3-1", "=", "1:2.3-1")
assert va.version_ok("2:1.8-1", ">>", "1:1.9-1")
assert va.version_ok("1.0~rc1", "<<", "1.0")
assert va.version_ok("1.2.13-1", ">>", "1.2.13")
assert not va.version_ok("1.2.13", ">>", "1.2.13")
assert va.version_ok("1.2.13", "<<", "1.2.14")
groups = va.parse_dep_groups("foo (>= 1.0) | bar:any (<< 2.0), baz:native")
assert groups == [[("foo", ">=", "1.0"), ("bar", "<<", "2.0")], [("baz", "", "")]]
pkg = va.Package.__new__(va.Package)
pkg.name, pkg.version, pkg.file, pkg.path = "libgirepository-1.0-1", "1.74.0-3", "x.deb", sys.argv[1]
pkg.arch, pkg.depends = "amd64", []
pkg.provides = []
import re
for prov in "libgirepository-1.0-1-with-libffi8 (= 1.74.0-3), altprov".split(","):
    m = re.match(r"^([^\s(=]+)\s*(?:\(\s*=\s*([^)]+?)\s*\))?$", prov.strip())
    if m:
        pkg.provides.append((m.group(1), m.group(2) or pkg.version))
assert pkg.provides == [("libgirepository-1.0-1-with-libffi8", "1.74.0-3"), ("altprov", "1.74.0-3")]
res = va.audit([pkg])
assert res["vendor_total"] == 1
PY
}
check "vendor-audit.py version & dependency clause parser" test_vendor_audit_logic

# 7. screenshot.sh --compare-with visual diff scoring + JSON output
test_screenshot_compare() {
    command -v convert >/dev/null 2>&1 && command -v compare >/dev/null 2>&1 || return 0
    local a="$WORK/shot_a.png" b="$WORK/shot_b.png" c="$WORK/shot_c.png" diffp="$WORK/shot_diff.png"
    convert -size 100x100 xc:navy "$a"
    convert -size 100x100 xc:navy "$b"
    convert -size 100x100 xc:navy -fill red -draw "rectangle 0,0 19,19" "$c"

    "$REPO_ROOT/scripts/screenshot.sh" --in "$a" --compare-with "$b" --threshold 0 --json \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["ok"] and d["diff_pct"] == 0.0 and d["diff_pixels"] == 0' || return 1

    local rc=0 json_diff
    json_diff="$("$REPO_ROOT/scripts/screenshot.sh" --in "$c" --compare-with "$b" --threshold 1.0 --diff-out "$diffp" --json)" || rc=$?
    [ "$rc" -eq 1 ] || return 1
    [ -s "$diffp" ] || return 1
    printf '%s' "$json_diff" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert (not d["ok"]) and d["diff_pixels"] == 400 and abs(d["diff_pct"] - 4.0) < 0.01'
}
check "screenshot.sh --compare-with diff & threshold scoring" test_screenshot_compare

head1 "Script self-tests summary"
printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
