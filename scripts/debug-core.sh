#!/usr/bin/env bash
# Non-interactive gdb helper (no PTY required).
#
# Modes:
#   scripts/debug-core.sh <binary> <core>
#       Inspect an existing ELF core file and print threads + full backtrace.
#
#   scripts/debug-core.sh [--core-out PATH] <binary> [-- arg1 arg2 ...]
#       Launch <binary> under gdb -batch, catch any fatal signal/abort,
#       optionally write a core file, and print the full backtrace.
#
# Note: in sandboxed VMs where `ulimit -Hc` is 0, `--core-out` uses gdb's
# `generate-core-file` so you still get a core file without kernel dumps.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

CORE_OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --core-out)
            [ $# -ge 2 ] || die "--core-out requires a path"
            CORE_OUT="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,16p' "$0"; exit 0 ;;
        --)
            shift; break ;;
        -*)
            die "unknown argument: $1" ;;
        *)
            break ;;
    esac
done

[ $# -ge 1 ] || die "usage: scripts/debug-core.sh [--core-out PATH] <binary> [<core> | -- args...]"
have gdb || die "gdb not installed (scripts/install-debs.sh)"

BIN="$1"
shift
[ -e "$BIN" ] || die "binary not found: $BIN"

# Two-arg form without `--` where $1 is a readable file and not starting with -:
# treat as <binary> <core>.
if [ $# -eq 1 ] && [ -f "$1" ] && [ -z "$CORE_OUT" ]; then
    CORE="$1"
    exec gdb -batch \
        -ex "set pagination off" \
        -ex "set print pretty on" \
        -ex "info program" \
        -ex "thread apply all bt full" \
        "$BIN" "$CORE"
fi

# Live run under gdb -batch.
GDB_ARGS=(
    -batch
    -ex "set pagination off"
    -ex "set print pretty on"
    -ex "run"
)
if [ -n "$CORE_OUT" ]; then
    GDB_ARGS+=(-ex "generate-core-file $CORE_OUT")
fi
GDB_ARGS+=(
    -ex "thread apply all bt full"
    -ex "info registers"
)

if [ $# -gt 0 ]; then
    exec gdb "${GDB_ARGS[@]}" --args "$BIN" "$@"
else
    exec gdb "${GDB_ARGS[@]}" "$BIN"
fi
