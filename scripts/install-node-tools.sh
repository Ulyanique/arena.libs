#!/usr/bin/env bash
# Install the JS/TS toolchain and alternative runtimes from the npm registry.
#
# The npm registry is reachable from the VM, and several "you would normally apt
# install it" tools ship there as packages that bundle their own native binary:
#
#   bun            a whole JS runtime + package manager     (single static binary)
#   deno           a whole JS/TS runtime                    (single static binary)
#   esbuild        the bundler used by vite/svelte/etc.      (native binary)
#   typescript     tsc / tsserver                            (pure JS)
#   @swc/core      Rust-based JS/TS compiler                 (native binding)
#   sharp          libvips image processing                  (prebuilt binaries)
#   playwright-core  driver only (needs a browser: use scripts/install-browser.sh)
#
#   scripts/install-node-tools.sh                 # profile "core": esbuild + tsc
#   scripts/install-node-tools.sh --profile runtime   # + bun + deno
#   scripts/install-node-tools.sh --profile full
#   scripts/install-node-tools.sh --profile full --reset   # start from scratch
#   scripts/install-node-tools.sh --list
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="core"
FORCE=0
RESET=0

while [ $# -gt 0 ]; do
    case "$1" in
        --profile) PROFILE="$2"; shift 2 ;;
        --force)   FORCE=1; shift ;;
        --reset)   RESET=1; shift ;;
        --list)    python3 - "$REPO_ROOT/tools/fetch/spec.json" <<'PY'
import json, sys
spec = json.load(open(sys.argv[1]))
profiles = spec.get("node_tools", {}).get("profiles", {})
for name, pkgs in profiles.items():
    print(f"  {name:<10} {', '.join(pkgs)}")
PY
                   exit 0 ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

have node || die "node is required (base image)"
have npm  || die "npm is required (base image)"
mkdir_state

PACKAGES="$(python3 - "$REPO_ROOT/tools/fetch/spec.json" "$PROFILE" <<'PY'
import json, sys
spec = json.load(open(sys.argv[1]))
profiles = spec.get("node_tools", {}).get("profiles", {})
name = sys.argv[2]
if name not in profiles:
    sys.exit(f"unknown profile '{name}' (known: {', '.join(profiles)})")
print(" ".join(profiles[name]))
PY
)" || die "profile lookup failed"

head1 "Node tools"
printf '  node    : %s\n' "$(node --version)"
printf '  profile : %s\n' "$PROFILE"
printf '  packages: %s\n' "$PACKAGES"

if [ ! -d "$ARENA_NODE_DIR" ]; then
    as_root install -d -o "$(id -u)" -g "$(id -g)" "$ARENA_NODE_DIR"
elif [ ! -w "$ARENA_NODE_DIR" ]; then
    as_root chown -R "$(id -u):$(id -g)" "$ARENA_NODE_DIR"
fi

# Profiles accumulate: installing "core" after "runtime" must not delete bun/deno
# (npm would otherwise prune anything missing from package.json).
python3 - "$ARENA_NODE_DIR/package.json" "$RESET" $PACKAGES <<'PY'
import json, sys
path, reset = sys.argv[1], sys.argv[2] == "1"
wanted = sys.argv[3:]
try:
    data = json.load(open(path))
except (OSError, json.JSONDecodeError):
    data = {}
if reset:
    data = {}
data.setdefault("name", "arena-libs-node-tools")
data.setdefault("private", True)
data.setdefault(
    "description", "JS/TS toolchain and runtimes installed from the npm registry")
deps = {} if reset else dict(data.get("dependencies", {}))
for name in wanted:
    deps.setdefault(name, "latest")
data["dependencies"] = dict(sorted(deps.items()))
json.dump(data, open(path, "w"), indent=2)
open(path, "a").write("\n")
print("  package.json now lists: " + ", ".join(data["dependencies"]))
PY

install_args=(--no-audit --no-fund --loglevel=error)
[ "$FORCE" = "1" ] && install_args+=(--force)
info "npm install"
if ! ( cd "$ARENA_NODE_DIR" && npm install "${install_args[@]}" ) \
        >"$ARENA_STATE_DIR/npm-tools.log" 2>&1; then
    err "npm install failed:"
    tail -n 20 "$ARENA_STATE_DIR/npm-tools.log" >&2
    exit 1
fi
ok "installed ($(du -sh "$ARENA_NODE_DIR/node_modules" | cut -f1))"

# --- expose the binaries ----------------------------------------------------
head1 "Linking binaries"
as_root install -d "$ARENA_BIN_LINK_DIR"
linked=0
for bin in "$ARENA_NODE_DIR"/node_modules/.bin/*; do
    [ -e "$bin" ] || continue
    name="$(basename "$bin")"
    if as_root ln -sf "$bin" "$ARENA_BIN_LINK_DIR/$name" 2>/dev/null; then
        linked=$((linked + 1))
    fi
done
ok "$linked binaries linked into $ARENA_BIN_LINK_DIR"
# PATH for anyone who does not source env.sh
export PATH="$ARENA_NODE_DIR/node_modules/.bin:$PATH"

# --- report -----------------------------------------------------------------
head1 "Versions"
report() {  # report <binary> <args...>
    local bin="$1"; shift
    if [ -x "$ARENA_NODE_DIR/node_modules/.bin/$bin" ]; then
        printf '  %-12s %s\n' "$bin" "$("$ARENA_NODE_DIR/node_modules/.bin/$bin" "$@" 2>&1 | head -n1)"
    fi
}
report esbuild --version
report tsc --version
report bun --version
report deno --version
report swc --version 2>/dev/null || true
if node -e "require('$ARENA_NODE_DIR/node_modules/sharp')" 2>/dev/null; then
    printf '  %-12s %s\n' sharp "$(node -p "require('$ARENA_NODE_DIR/node_modules/sharp/package.json').version") (libvips)"
fi

head1 "Use it"
cat <<EOF
  esbuild app.ts --bundle --outfile=out.js
  bun run script.ts            # bun as a runtime/package manager
  deno run script.ts
  tsc --init && tsc

  In Node projects: npm install <pkg> still works directly (registry is open).
  Headless browser for visual checks: scripts/install-browser.sh
EOF
