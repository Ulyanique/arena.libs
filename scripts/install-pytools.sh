#!/usr/bin/env bash
# Install extra build/test tools from PyPI.
#
# PyPI is one of the few hosts the arena.ai VM may reach even though apt cannot,
# and several "apt-only" tools are published there as wheels with the binary
# inside. This is the cheapest way to widen the toolchain without vendoring
# anything:
#
#   ninja, meson, scons   build systems (apt would need a mirror)
#   patchelf, maturin     ELF RPATH patching + Rust/Python PyO3 wheel builds
#   sqlite-utils, duckdb  SQLite/analytical CLIs (when apt sqlite3 is missing)
#   pytest, coverage      test runner that CMake/CTest does not give you
#   ruff, shellcheck-py, clang-format, mypy   linters, all as self-contained wheels
#   ziglang               complete Zig compiler *and* `zig cc` as a C compiler
#   jdk4py                Java runtime (JRE, no javac)
#
# Usage:
#   scripts/install-pytools.sh                     # base profile, needs network
#   scripts/install-pytools.sh --profile lint
#   scripts/install-pytools.sh --profile all
#   scripts/install-pytools.sh --list
#
# The venv lives in $ARENA_PREFIX/pytools; every console script it creates is
# symlinked into $ARENA_BIN_LINK_DIR, so `ninja`, `pytest`, `ruff`, `zig` behave
# like ordinary system commands afterwards.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="base"
VENV="$ARENA_PREFIX/pytools"

declare -A PROFILES=(
    [base]="ninja meson pytest pytest-xdist pytest-timeout"
    [test]="pytest pytest-xdist pytest-timeout coverage hypothesis"
    [lint]="ruff shellcheck-py clang-format mypy"
    [cxx]="cppyy libclang"
    [native]="scons patchelf maturin"
    [data]="sqlite-utils duckdb"
    [zig]="ziglang"
    [java]="jdk4py"
    [all]="ninja meson scons patchelf maturin sqlite-utils pytest pytest-xdist pytest-timeout coverage ruff shellcheck-py clang-format mypy ziglang"
)

while [ $# -gt 0 ]; do
    case "$1" in
        --profile) PROFILE="$2"; shift 2 ;;
        --list)    printf 'profiles:\n'; for k in "${!PROFILES[@]}"; do printf '  %-6s %s\n' "$k" "${PROFILES[$k]}"; done | sort; exit 0 ;;
        -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "${PROFILES[$PROFILE]:-}" ] || die "unknown profile '$PROFILE' (try --list)"
PKGS="${PROFILES[$PROFILE]}"

head1 "PyPI toolchain"
info "profile : $PROFILE"
info "packages: $PKGS"
info "venv    : $VENV"

# Fail fast and clearly when the network really is closed.
# Small endpoint, generous timeout: /simple/ is a multi-megabyte page and a
# short timeout there produces bogus "network is down" failures.
if ! curl -sf -m 20 -o /dev/null https://pypi.org/pypi/pip/json; then
    err "pypi.org is unreachable from this VM - this script needs network access"
    err "offline alternative: vendor the .deb packages (scripts/fetch-vendor.sh)"
    exit 1
fi

have python3 || die "python3 not installed"

if [ ! -x "$VENV/bin/pip" ]; then
    # $ARENA_PREFIX is root-owned; create the venv there but hand it to us so
    # that pip can write to it without sudo.
    if [ ! -w "$(dirname "$VENV")" ]; then
        as_root mkdir -p "$(dirname "$VENV")"
        as_root install -d -o "$(id -u)" -g "$(id -g)" "$VENV"
    fi
    info "creating venv"
    # NOTE: $VENV itself cannot be removed (parent /opt/arena/libs is root-owned),
    # so clear its contents instead of the directory.
    mkdir -p "$VENV"
    find "$VENV" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
    python3 -m venv "$VENV" || die "cannot create venv (python3-venv missing?)"
fi

BEFORE="$(ls "$VENV/bin" 2>/dev/null | sort)"

info "installing (this downloads from pypi.org)"
"$VENV/bin/pip" install --disable-pip-version-check --no-input -q $PKGS \
    || die "pip install failed"

# --- expose the new console scripts ----------------------------------------
link_tool() { # link_tool <name> <target>
    local name="$1" target="$2"
    [ -e "$target" ] || return 1
    if [ -w "$ARENA_BIN_LINK_DIR" ]; then ln -sf "$target" "$ARENA_BIN_LINK_DIR/$name"
    else as_root ln -sf "$target" "$ARENA_BIN_LINK_DIR/$name"; fi
}

AFTER="$(ls "$VENV/bin" 2>/dev/null | sort)"
NEW="$(comm -13 <(printf '%s\n' "$BEFORE") <(printf '%s\n' "$AFTER"))"
count=0
while IFS= read -r bin; do
    [ -n "$bin" ] || continue
    case "$bin" in
        python*|pip*|activate*|Activate*|meson|ninja) : ;;   # handled below / not tools
    esac
    link_tool "$bin" "$VENV/bin/$bin" && count=$((count + 1))
done < <(printf '%s\n' "$NEW")
# Tools that may already have existed in the venv from a previous run.
for tool in ninja meson scons patchelf maturin sqlite-utils duckdb pytest ruff shellcheck clang-format mypy coverage; do
    [ -x "$VENV/bin/$tool" ] && link_tool "$tool" "$VENV/bin/$tool" && count=$((count + 1))
done
ok "$count command(s) symlinked into $ARENA_BIN_LINK_DIR"

# --- special cases ----------------------------------------------------------
if [ -x "$VENV/bin/python-zig" ]; then
    cat > "$VENV/bin/zig" <<EOF
#!/bin/sh
# wrapper created by arena.libs install-pytools.sh (ziglang wheel)
exec "$VENV/bin/python-zig" "\$@"
EOF
    chmod +x "$VENV/bin/zig"
    link_tool zig "$VENV/bin/zig"
    ok "zig -> $VENV/bin/zig ($("$VENV/bin/zig" version 2>/dev/null || echo '?'))"
    printf '  also usable as a C compiler: zig cc -o out main.c\n'
fi

JDK_HOME="$(find "$VENV" -maxdepth 6 -type d -name 'java-runtime' 2>/dev/null | head -n1)"
if [ -n "$JDK_HOME" ]; then
    as_root ln -sfn "$JDK_HOME" "$ARENA_PREFIX/jdk"
    if [ -x "$ARENA_STACK_DIR/jdk/bin/javac" ]; then
        ok "Java 25 JRE ready at $ARENA_PREFIX/jdk -> $JDK_HOME (keeping $ARENA_STACK_DIR/jdk javac/java in $ARENA_BIN_LINK_DIR)"
    else
        cat > "$VENV/bin/java" <<EOF
#!/bin/sh
# wrapper created by arena.libs install-pytools.sh (jdk4py wheel)
JAVA_HOME="$JDK_HOME"
export JAVA_HOME
exec "\$JAVA_HOME/bin/java" "\$@"
EOF
        chmod +x "$VENV/bin/java"
        link_tool java "$VENV/bin/java"
        ok "java -> JRE at $JDK_HOME (runtime only, no javac)"
    fi
fi

head1 "Installed"
for t in ninja meson scons patchelf maturin sqlite-utils duckdb pytest ruff shellcheck clang-format mypy zig java; do
    if have "$t"; then printf '  %-14s %s\n' "$t" "$(command -v "$t")"; fi
done

cat >&2 <<EOF

${C_DIM}Nothing here is vendored: every run re-downloads from pypi.org, which the VM
is allowed to reach. For hermetic builds pin versions and use a lock file, or
vendor the wheels with: pip download -d vendor/wheels -r requirements.txt${C_RESET}
EOF
