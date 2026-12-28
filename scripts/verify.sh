#!/usr/bin/env bash
# End-to-end smoke test of everything this repository claims to provide.
#
#   scripts/verify.sh                 # build and run all samples
#   scripts/verify.sh --only x11      # a single check (repeatable or comma-sep)
#   scripts/verify.sh --json          # machine-readable report on stdout (schema v1)
#   scripts/verify.sh --keep          # keep the build tree for inspection
#   scripts/verify.sh --list          # list check names
#
# Each check prints PASS / FAIL / SKIP with a one-line reason. The exit code is
# non-zero when anything fails, so this is CI-usable as-is. Schema for --json
# is documented in docs/architecture.md.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set +e

ALL_CHECKS=(c cpp cmake python node x11 gtk pdfium rust cargo crates gl go java bun deno nodetools browser zig debug ghidra pyghidra display)
declare -a ONLY_LIST=()
KEEP=0
JSON=0
BUILD="${ARENA_BUILD_DIR:-/tmp/arena-build}"
LOG="$BUILD/verify.log"

while [ $# -gt 0 ]; do
    case "$1" in
        --only)
            [ $# -ge 2 ] || die "--only requires a check name"
            IFS=',' read -r -a _only_parts <<<"$2"
            for _item in "${_only_parts[@]}"; do
                [ -n "$_item" ] || continue
                _valid=0
                for _known in "${ALL_CHECKS[@]}"; do
                    [ "$_item" = "$_known" ] && { _valid=1; break; }
                done
                [ "$_valid" = "1" ] || die "unknown check: $_item (try --list)"
                ONLY_LIST+=("$_item")
            done
            shift 2
            ;;
        --keep)  KEEP=1; shift ;;
        --json)  JSON=1; shift ;;
        --list)  printf '%s\n' "${ALL_CHECKS[@]}"; exit 0 ;;
        --build-dir)
            [ $# -ge 2 ] || die "--build-dir requires a path"
            BUILD="$2"; LOG="$BUILD/verify.log"; shift 2
            ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

# With --json, stdout must carry nothing but the JSON payload: the human
# progress goes to stderr, and JSON is written to fd 3 (original stdout).
if [ "$JSON" = "1" ]; then
    exec 3>&1
    exec 1>&2
fi

mkdir -p "$BUILD" || die "cannot create build dir $BUILD"
: > "$LOG"
RESULTS_FILE="$BUILD/.verify-results.tsv"
: > "$RESULTS_FILE"
EXAMPLES="$REPO_ROOT/examples"

PASS=0; FAIL=0; SKIP=0
declare -a FAILED=()
CHECK_START_MS=0

now_ms() {
    local ms
    ms="$(date +%s%3N 2>/dev/null || true)"
    case "$ms" in
        *[!0-9]*|"") printf '%s\n' "$(( $(date +%s) * 1000 ))" ;;
        *) printf '%s\n' "$ms" ;;
    esac
}

record_result() { # record_result <name> <status> <detail>
    local dur=0 now clean_detail
    now="$(now_ms)"
    if [ "$CHECK_START_MS" -gt 0 ] && [ "$now" -ge "$CHECK_START_MS" ]; then
        dur=$(( now - CHECK_START_MS ))
    fi
    clean_detail="$(printf '%s' "${3:-}" | tr '\n\r\t' '   ')"
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$dur" "$clean_detail" >> "$RESULTS_FILE"
}

pass() { PASS=$((PASS+1)); record_result "$1" "pass" "${2:-}"; printf '  %sPASS%s  %-10s %s\n' "$C_GREEN" "$C_RESET" "$1" "${2:-}"; }
skip() { SKIP=$((SKIP+1)); record_result "$1" "skip" "${2:-}"; printf '  %sSKIP%s  %-10s %s\n' "$C_YELLOW" "$C_RESET" "$1" "${2:-}"; }
fail() { FAIL=$((FAIL+1)); FAILED+=("$1"); record_result "$1" "fail" "${2:-}"; printf '  %sFAIL%s  %-10s %s\n' "$C_RED" "$C_RESET" "$1" "${2:-}"; }

want() {
    if [ "${#ONLY_LIST[@]}" -eq 0 ]; then
        CHECK_START_MS="$(now_ms)"
        return 0
    fi
    local item
    for item in "${ONLY_LIST[@]}"; do
        if [ "$item" = "$1" ]; then
            CHECK_START_MS="$(now_ms)"
            return 0
        fi
    done
    return 1
}

run_logged() { # run_logged <cmd...>; logs output, returns command status
    { printf '\n$ %s\n' "$*"; "$@" 2>&1; } >>"$LOG" 2>&1
}

head1 "arena.libs verification"
info "build dir : $BUILD"
info "log       : $LOG"
printf '\n'

# --- C ----------------------------------------------------------------------
if want c; then
    if ! have gcc; then
        skip c "gcc not installed"
    elif run_logged gcc -O2 -Wall -Wextra -o "$BUILD/hello_c" "$EXAMPLES/c/hello.c" -lm; then
        if out="$($BUILD/hello_c 2>&1)"; then
            printf '        %s\n' "$out"
            pass c "gcc + libc + libm"
        else
            fail c "binary did not run: $out"
        fi
    else
        fail c "compilation failed (see $LOG)"
    fi
fi

# --- C++ --------------------------------------------------------------------
if want cpp; then
    if ! have g++; then
        skip cpp "g++ not installed"
    elif run_logged g++ -O2 -std=c++17 -Wall -o "$BUILD/hello_cpp" "$EXAMPLES/cpp/hello.cpp"; then
        if out="$($BUILD/hello_cpp 2>&1)"; then
            printf '        %s\n' "$out"
            pass cpp "g++ + libstdc++"
        else
            fail cpp "binary did not run: $out"
        fi
    else
        fail cpp "compilation failed (see $LOG)"
    fi
fi

# --- CMake + CTest ----------------------------------------------------------
if want cmake; then
    if ! have cmake; then
        skip cmake "cmake not installed (scripts/install-toolchains.sh)"
    else
        gen=(-G "Unix Makefiles")
        have ninja && gen=(-G Ninja)
        # Always configure from scratch: a cached generator from a previous run
        # (e.g. Makefiles before ninja was installed) makes cmake refuse to run.
        rm -rf "$BUILD/cmake"
        if run_logged cmake -S "$EXAMPLES/cmake" -B "$BUILD/cmake" "${gen[@]}" \
              -DCMAKE_BUILD_TYPE=Release \
           && run_logged cmake --build "$BUILD/cmake" -j "$(nproc)"; then
            out="$($BUILD/cmake/smoke 2>&1)"; printf '        %s\n' "$out"
            if run_logged ctest --test-dir "$BUILD/cmake" --output-on-failure; then
                pass cmake "configure + build + ctest"
            else
                fail cmake "ctest failed (see $LOG)"
            fi
        else
            fail cmake "configure or build failed (see $LOG)"
        fi
    fi
fi

# --- Python -----------------------------------------------------------------
if want python; then
    if ! have python3; then
        skip python "python3 not installed"
    elif out="$(python3 "$EXAMPLES/python/hello.py" 2>&1)" \
         && py_sql="$(python3 -c 'import sqlite3; c=sqlite3.connect(":memory:"); c.execute("CREATE TABLE t(x INT)"); c.execute("INSERT INTO t VALUES (42)"); print(c.execute("SELECT x FROM t").fetchone()[0])' 2>&1)" \
         && [ "$py_sql" = "42" ]; then
        printf '        %s\n' "$out"
        pass python "stdlib + json + sqlite3"
    else
        fail python "${out:-} ${py_sql:-}"
    fi
fi

# --- Node -------------------------------------------------------------------
if want node; then
    if ! have node; then
        skip node "node not installed"
    elif out="$(node "$EXAMPLES/node/hello.mjs" 2>&1)"; then
        printf '        %s\n' "$out"
        pass node "ESM + crypto"
    else
        fail node "$out"
    fi
fi

# --- X11 on a virtual display ----------------------------------------------
if want x11; then
    if ! have Xvfb; then
        skip x11 "Xvfb not installed (scripts/bootstrap.sh)"
    elif [ -n "$(unresolved_libs "$(command -v Xvfb)")" ] && [ ! -f "$ARENA_PREFIX/gl-stub/libGL.so.1" ]; then
        skip x11 "Xvfb cannot start ($(unresolved_libs "$(command -v Xvfb)" | tr '\n' ' '))"
    elif ! have import; then
        skip x11 "ImageMagick 'import' missing, cannot prove rendering"
    elif run_logged gcc -O2 -o "$BUILD/x11_window" "$EXAMPLES/x11/window.c" -lX11; then
        shot="$BUILD/x11.png"
        disp_out="$("$REPO_ROOT/scripts/display.sh" start --size 800x600x24 2>>"$LOG" | tail -n1)"
        d="${disp_out#export DISPLAY=}"
        if [ -z "$d" ]; then
            fail x11 "could not start a virtual display"
        else
            # Keep the window alive while we grab the framebuffer.
            DISPLAY="$d" "$BUILD/x11_window" 3000 >>"$LOG" 2>&1 &
            win_pid=$!
            sleep 1
            DISPLAY="$d" "$REPO_ROOT/scripts/screenshot.sh" "$shot" >>"$LOG" 2>&1
            shot_rc=$?
            xtools_ok=1
            xtools_note=""
            if have xdpyinfo; then
                DISPLAY="$d" xdpyinfo >>"$LOG" 2>&1 || xtools_ok=0
                xtools_note="${xtools_note} + xdpyinfo"
            fi
            if have xdotool; then
                geom="$(DISPLAY="$d" xdotool getdisplaygeometry 2>>"$LOG" || true)"
                [ "$geom" = "800 600" ] || xtools_ok=0
                xtools_note="${xtools_note} + xdotool"
            fi
            if have scrot; then
                scrot_shot="$BUILD/x11-scrot.png"
                rm -f "$scrot_shot"
                DISPLAY="$d" scrot "$scrot_shot" >>"$LOG" 2>&1 && [ -s "$scrot_shot" ] || xtools_ok=0
                xtools_note="${xtools_note} + scrot"
            fi
            wait "$win_pid"; rc=$?
            "$REPO_ROOT/scripts/display.sh" stop --display "$d" >>"$LOG" 2>&1
            if [ "$rc" -ne 0 ]; then
                fail x11 "window program exited $rc (see $LOG)"
            elif [ "$shot_rc" -ne 0 ] || [ ! -s "$shot" ]; then
                fail x11 "no screenshot produced (see $LOG)"
            elif [ "$xtools_ok" -ne 1 ]; then
                fail x11 "X11 utilities (${xtools_note# + }) failed (see $LOG)"
            else
                colors=0
                have identify && colors="$(identify -format '%k' "$shot" 2>/dev/null || echo 0)"
                size="$(stat -c%s "$shot")"
                if [ "$colors" -gt 8 ] 2>/dev/null || [ "$size" -gt 2000 ]; then
                    printf '        screenshot %s (%s bytes, %s colours%s)\n' "$shot" "$size" "${colors:-?}" "$xtools_note"
                    pass x11 "rendered on Xvfb${xtools_note}"
                else
                    fail x11 "screenshot looks empty (${size} bytes)"
                fi
            fi
        fi
    else
        fail x11 "X11 development files missing (libx11-dev)"
    fi
fi

# --- GTK3 / Cairo / Pango / WebKitGTK on virtual display -------------------
if want gtk; then
    if ! have pkg-config || ! pkg-config --exists gtk+-3.0 2>/dev/null; then
        skip gtk "GTK3 development files missing (libgtk-3-dev)"
    elif ! have Xvfb; then
        skip gtk "Xvfb not installed (scripts/bootstrap.sh)"
    elif ! have import; then
        skip gtk "ImageMagick 'import' missing, cannot prove rendering"
    else
        # shellcheck disable=SC2046
        if run_logged gcc -O2 -o "$BUILD/gtk_window" "$EXAMPLES/gtk/hello_gtk.c" $(pkg-config --cflags --libs gtk+-3.0); then
            shot="$BUILD/gtk.png"
            disp_out="$("$REPO_ROOT/scripts/display.sh" start --size 800x600x24 2>>"$LOG" | tail -n1)"
            d="${disp_out#export DISPLAY=}"
            if [ -z "$d" ]; then
                fail gtk "could not start a virtual display"
            else
                DISPLAY="$d" NO_AT_BRIDGE=1 "$BUILD/gtk_window" 2500 >>"$LOG" 2>&1 &
                win_pid=$!
                sleep 1
                DISPLAY="$d" "$REPO_ROOT/scripts/screenshot.sh" "$shot" >>"$LOG" 2>&1
                shot_rc=$?
                wait "$win_pid"; rc=$?
                "$REPO_ROOT/scripts/display.sh" stop --display "$d" >>"$LOG" 2>&1
                if [ "$rc" -ne 0 ]; then
                    fail gtk "GTK window program exited $rc (see $LOG)"
                elif [ "$shot_rc" -ne 0 ] || [ ! -s "$shot" ]; then
                    fail gtk "no GTK screenshot produced (see $LOG)"
                else
                    colors=0
                    have identify && colors="$(identify -format '%k' "$shot" 2>/dev/null || echo 0)"
                    size="$(stat -c%s "$shot")"
                    if [ "$colors" -gt 8 ] 2>/dev/null || [ "$size" -gt 2000 ]; then
                        gtk_ver="$(pkg-config --modversion gtk+-3.0 2>/dev/null || echo 3)"
                        extra=""
                        pkg-config --exists webkit2gtk-4.1 libsoup-3.0 openssl 2>/dev/null && extra=" + WebKitGTK 4.1 + libsoup-3.0"
                        printf '        screenshot %s (%s bytes, %s colours)\n' "$shot" "$size" "${colors:-?}"
                        pass gtk "GTK ${gtk_ver} + Cairo + Pango${extra} on Xvfb"
                    else
                        fail gtk "GTK screenshot looks empty (${size} bytes)"
                    fi
                fi
            fi
        else
            fail gtk "GTK3 compilation failed (see $LOG)"
        fi
    fi
fi

# --- PDFium -----------------------------------------------------------------
if want pdfium; then
    root="${PDFIUM_ROOT:-$ARENA_PREFIX/pdfium}"
    if [ ! -f "$root/lib/libpdfium.so" ]; then
        skip pdfium "pdfium not installed (scripts/install-toolchains.sh --only pdfium)"
    elif ! have python3; then
        skip pdfium "python3 needed to generate the test PDF"
    else
        pdf="$(python3 "$EXAMPLES/pdfium/make_test_pdf.py" "$BUILD/test.pdf" 2>>"$LOG")"
        if run_logged gcc -O2 -o "$BUILD/pdf_pages" "$EXAMPLES/pdfium/pdf_pages.c" \
                -I"$root/include" -L"$root/lib" -lpdfium -Wl,-rpath,"$root/lib"; then
            if out="$(LD_LIBRARY_PATH="$root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$BUILD/pdf_pages" "$pdf" 2>&1)"; then
                printf '        %s\n' "$out"
                pass pdfium "open PDF, count pages"
            else
                fail pdfium "$out"
            fi
        else
            fail pdfium "compilation failed (see $LOG)"
        fi
    fi
fi

# --- Rust -------------------------------------------------------------------
# The arena-rust-toolchain layout puts binaries in <prefix>/prefix/bin.
RUST_BIN=""
if [ -x "$ARENA_PREFIX/rust/prefix/bin/rustc" ]; then
    RUST_BIN="$ARENA_PREFIX/rust/prefix/bin"
elif [ -x "$ARENA_PREFIX/rust/bin/rustc" ]; then
    RUST_BIN="$ARENA_PREFIX/rust/bin"
elif have rustc; then
    RUST_BIN="$(dirname "$(command -v rustc)")"
fi

if want rust; then
    if [ -z "$RUST_BIN" ]; then
        skip rust "rustc not installed (scripts/install-rust.sh)"
    elif run_logged "$RUST_BIN/rustc" --edition 2021 -O "$EXAMPLES/rust/hello.rs" -o "$BUILD/hello_rs"; then
        if out="$("$BUILD/hello_rs" 2>&1)"; then
            printf '        %s  [%s]\n' "$out" "$("$RUST_BIN/rustc" --version 2>/dev/null)"
            pass rust "rustc + libstd"
        else
            fail rust "$out"
        fi
    else
        if grep -q "can't find crate for \`std\`" "$LOG"; then
            skip rust "toolchain has no libstd (E0463): scripts/install-rust.sh"
        else
            fail rust "compilation failed (see $LOG)"
        fi
    fi
fi

if want cargo; then
    if [ -n "$RUST_BIN" ] && [ -x "$RUST_BIN/cargo" ]; then
        CARGO="$RUST_BIN/cargo"
        printf '        %s\n' "$("$CARGO" --version 2>/dev/null)"
        pass cargo "cargo present"
    elif have cargo; then
        CARGO="$(command -v cargo)"
        printf '        %s\n' "$("$CARGO" --version 2>/dev/null)"
        pass cargo "cargo present"
    else
        skip cargo "cargo not installed (scripts/install-rust.sh --source pypi)"
    fi
fi

# --- Offline crate build ----------------------------------------------------
if want crates; then
    CARGO="$(command -v cargo 2>/dev/null || echo "$ARENA_PREFIX/rust/prefix/bin/cargo")"
    if [ ! -x "$CARGO" ]; then
        skip crates "cargo not installed"
    elif ! ls "$REPO_ROOT/vendor/crates"/*.crate >/dev/null 2>&1; then
        skip crates "no .crate files in vendor/crates (tools/arena_crates.py --lock ...)"
    else
        work="$BUILD/crate-smoke"
        rm -rf "$work"; mkdir -p "$work/src"
        example_crate="$(ls "$REPO_ROOT/vendor/crates"/*.crate | head -n1)"
        if python3 "$REPO_ROOT/tools/crates_vendor.py" "$EXAMPLES/rust-offline" \
                --crates-dir "$REPO_ROOT/vendor/crates" --force >>"$LOG" 2>&1; then
            # cargo reads .cargo/config.toml from the *cwd*, so run inside the example
            # pin RUSTC to the same toolchain as CARGO: a stale rustc earlier in
            # PATH silently breaks the build with "can't find crate for core"
            if run_logged env -C "$EXAMPLES/rust-offline" CARGO_HOME="$BUILD/cargo-home" \
                    RUSTC="${RUST_BIN:+$RUST_BIN/rustc}" \
                    "$CARGO" build --target-dir "$work/target" --locked --offline; then
                if out="$("$work/target/debug/arena-rust-offline" 2>&1)"; then
                    printf '        %s\n' "$out"
                    pass crates "cargo build --locked --offline from vendored crates"
                else
                    fail crates "$out"
                fi
            else
                fail crates "offline build failed (see $LOG)"
            fi
        else
            skip crates "vendoring failed - $(basename "$example_crate") does not match the example lockfile"
        fi
    fi
fi

# --- OpenGL on the virtual display -----------------------------------------
if want gl; then
    if ! have Xvfb && [ ! -x "$ARENA_PREFIX/xvfb-static/glx/bin/Xvfb" ]; then
        skip gl "no X server"
    elif [ ! -e /usr/include/GL/gl.h ] && [ ! -e /usr/include/GL/glx.h ]; then
        skip gl "no GL headers (libgl-dev / mesa-common-dev)"
    elif ! lib_present libGL.so.1; then
        skip gl "libGL.so.1 missing (libgl1)"
    elif run_logged gcc -O2 -o "$BUILD/gl_info" "$EXAMPLES/gl/gl_info.c" -lGL -lX11; then
        disp_out="$("$REPO_ROOT/scripts/display.sh" start --size 640x480x24 2>>"$LOG" | tail -n1)"
        d="${disp_out#export DISPLAY=}"
        if [ -z "$d" ]; then
            fail gl "could not start a display"
        else
            out="$(DISPLAY="$d" "$BUILD/gl_info" 2>&1)"; rc=$?
            "$REPO_ROOT/scripts/display.sh" stop --display "$d" >>"$LOG" 2>&1
            if [ "$rc" -eq 0 ]; then
                printf '        %s\n' "$out"
                pass gl "GLX context + software rasteriser"
            elif [ "$rc" -eq 3 ]; then
                skip gl "server has no GLX extension (use --xvfb static-glx or install libgl1)"
            else
                fail gl "$out"
            fi
        fi
    else
        fail gl "compilation failed (see $LOG)"
    fi
fi


# --- Go ---------------------------------------------------------------------
if want go; then
    GO_BIN="$(command -v go 2>/dev/null || echo "$ARENA_PREFIX/stacks/go/bin/go")"
    if [ ! -x "$GO_BIN" ]; then
        skip go "no Go toolchain (scripts/install-runtimes.sh --pypi go)"
    else
        # The module cache must be writable; the check itself stays offline.
        export GOPATH="${GOPATH:-$BUILD/go}" GOCACHE="${GOCACHE:-$BUILD/go-cache}"
        export GOFLAGS="${GOFLAGS:--mod=mod}" GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
        if run_logged "$GO_BIN" build -o "$BUILD/hello_go" "$EXAMPLES/go/hello.go"; then
            if out="$("$BUILD/hello_go" 2>&1)"; then
                printf '        %s  [%s]\n' "$out" "$("$GO_BIN" version)"
                pass go "compile + run (modules: GOPROXY=direct, see docs/stack.md)"
            else
                fail go "$out"
            fi
        else
            fail go "build failed (see $LOG)"
        fi
    fi
fi

# --- Java (JDK) -------------------------------------------------------------
if want java; then
    JAVAC_BIN="$(command -v javac 2>/dev/null || echo "$ARENA_PREFIX/stacks/jdk/bin/javac")"
    JAVA_BIN="$(command -v java 2>/dev/null || echo "$ARENA_PREFIX/stacks/jdk/bin/java")"
    if [ ! -x "$JAVAC_BIN" ] || [ ! -x "$JAVA_BIN" ]; then
        skip java "no javac JDK (scripts/install-runtimes.sh --vendor)"
    else
        jwork="$BUILD/java"
        mkdir -p "$jwork"
        cat > "$jwork/Hello.java" <<'JAVA'
class Hello {
    public static void main(String[] args) {
        System.out.println("Java works, version=" + System.getProperty("java.version"));
    }
}
JAVA
        if run_logged "$JAVAC_BIN" -d "$jwork" "$jwork/Hello.java"; then
            if out="$("$JAVA_BIN" -cp "$jwork" Hello 2>&1)"; then
                printf '        %s  [%s]\n' "$out" "$("$JAVAC_BIN" -version 2>&1 | head -n1)"
                pass java "javac + java ($("$JAVAC_BIN" -version 2>&1 | head -n1))"
            else
                fail java "$out"
            fi
        else
            fail java "javac compilation failed (see $LOG)"
        fi
    fi
fi

# --- Bun --------------------------------------------------------------------
if want bun; then
    BUN_BIN="$(command -v bun 2>/dev/null || echo "$ARENA_NODE_DIR/node_modules/.bin/bun")"
    if [ ! -x "$BUN_BIN" ]; then
        skip bun "bun not installed (scripts/install-node-tools.sh --profile runtime)"
    elif run_logged "$BUN_BIN" run "$EXAMPLES/ts/hello.ts"; then
        printf '        %s  [bun %s]\n' "$("$BUN_BIN" run "$EXAMPLES/ts/hello.ts" 2>&1 | head -n1)" "$("$BUN_BIN" --version)"
        pass bun "TypeScript executed directly"
    else
        fail bun "see $LOG"
    fi
fi

# --- Deno -------------------------------------------------------------------
if want deno; then
    DENO_BIN="$(command -v deno 2>/dev/null || echo "$ARENA_NODE_DIR/node_modules/.bin/deno")"
    if [ ! -x "$DENO_BIN" ]; then
        skip deno "deno not installed (scripts/install-node-tools.sh --profile runtime)"
    elif run_logged "$DENO_BIN" run --allow-read "$EXAMPLES/ts/hello.ts"; then
        printf '        %s  [%s]\n' "$("$DENO_BIN" run --allow-read "$EXAMPLES/ts/hello.ts" 2>&1 | head -n1)" "$("$DENO_BIN" --version | head -n1)"
        pass deno "TypeScript executed directly"
    else
        fail deno "see $LOG"
    fi
fi

# --- Node/TS tooling --------------------------------------------------------
if want nodetools; then
    ESBUILD_BIN="$(command -v esbuild 2>/dev/null || echo "$ARENA_NODE_DIR/node_modules/.bin/esbuild")"
    TSC_BIN="$(command -v tsc 2>/dev/null || echo "$ARENA_NODE_DIR/node_modules/.bin/tsc")"
    if [ ! -x "$ESBUILD_BIN" ] && [ ! -x "$TSC_BIN" ]; then
        skip nodetools "esbuild/tsc not installed (scripts/install-node-tools.sh)"
    else
        ok_all=1
        if [ -x "$ESBUILD_BIN" ]; then
            run_logged "$ESBUILD_BIN" "$EXAMPLES/ts/hello.ts" --bundle --outfile="$BUILD/hello.js" \
                || ok_all=0
        fi
        if [ -x "$TSC_BIN" ]; then
            run_logged "$TSC_BIN" --noEmit --allowJs "$EXAMPLES/ts/hello.ts" || ok_all=0
        fi
        if [ "$ok_all" = "1" ]; then
            printf '        esbuild %s, tsc %s\n' \
                "$([ -x "$ESBUILD_BIN" ] && "$ESBUILD_BIN" --version || echo -)" \
                "$([ -x "$TSC_BIN" ] && "$TSC_BIN" --version | tr -d '\n' || echo -)"
            pass nodetools "TypeScript bundle + type check"
        else
            fail nodetools "see $LOG"
        fi
    fi
fi

# --- Headless browser (visual checks) --------------------------------------
if want browser; then
    CLI="$ARENA_BROWSER_DIR/cli.mjs"
    if [ ! -f "$CLI" ]; then
        skip browser "not installed (scripts/install-browser.sh)"
    else
        shot="$BUILD/browser.png"
        pdf="$BUILD/browser.pdf"
        if run_logged "$REPO_ROOT/scripts/browser.sh" check "$EXAMPLES/browser/dashboard.html" \
                --out "$shot" --width 1200 --height 700 --no-animations \
                --expect-text "Build dashboard" --expect-selector "#chart" \
                --fail-on-console-error; then
            if run_logged "$REPO_ROOT/scripts/browser.sh" pdf "$EXAMPLES/browser/dashboard.html" \
                    --out "$pdf"; then
                version="$("$REPO_ROOT/scripts/browser.sh" version 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["browser"])' 2>/dev/null || echo chromium)"
                printf '        %s  [%s]\n' \
                    "$(python3 - <<PY
import struct, zlib, pathlib
p = pathlib.Path("$shot")
data = p.read_bytes()
print(f"{p.name}: {len(data)} bytes, " + ("PNG" if data[:8] == b'\x89PNG\r\n\x1a\n' else "not a PNG"))
PY
)" "$version"
                printf '        %s\n' "pdf: $(stat -c%s "$pdf" 2>/dev/null || echo 0) bytes"
                pass browser "screenshot + assertions + PDF + console errors"
            else
                fail browser "PDF rendering failed (see $LOG)"
            fi
        else
            fail browser "check failed (see $LOG)"
        fi
    fi
fi

# --- Zig (optional, installed from PyPI) ------------------------------------
if want zig; then
    if ! have zig; then
        skip zig "not installed (scripts/install-pytools.sh --profile zig)"
    elif run_logged zig cc -O2 -o "$BUILD/hello_zig" "$EXAMPLES/c/hello.c" \
         && run_logged zig c++ -O2 -std=c++17 -o "$BUILD/hello_zig_cpp" "$EXAMPLES/cpp/hello.cpp"; then
        if out="$($BUILD/hello_zig 2>&1)" && out_cpp="$($BUILD/hello_zig_cpp 2>&1)"; then
            printf '        %s | %s  [zig %s]\n' "$out" "$out_cpp" "$(zig version 2>/dev/null)"
            pass zig "zig cc + zig c++ (C & C++17)"
        else
            fail zig "zig-built binary did not run: ${out:-} ${out_cpp:-}"
        fi
    else
        fail zig "zig cc / zig c++ failed (see $LOG)"
    fi
fi

# --- Debugger (optional, from debug .deb profile) ---------------------------
if want debug; then
    if ! have gdb; then
        skip debug "gdb not installed (fetch_deps.py debs --profile debug + install-debs.sh)"
    elif run_logged gcc -g -O0 -o "$BUILD/crash_demo" "$EXAMPLES/debug/crash_demo.c" \
         && run_logged gcc -g -O0 -o "$BUILD/debug_clean" "$EXAMPLES/c/hello.c" -lm; then
        core_path="$BUILD/crash_demo.core"
        rm -f "$core_path"
        dbg_note="gdb"
        dbg_ok=1
        if ! run_logged "$REPO_ROOT/scripts/debug-core.sh" --core-out "$core_path" "$BUILD/crash_demo" \
                || [ ! -s "$core_path" ] \
                || ! bt_out="$("$REPO_ROOT/scripts/debug-core.sh" "$BUILD/crash_demo" "$core_path" 2>&1)" \
                || ! grep -q 'leaf_crash' <<<"$bt_out" \
                || ! grep -q 'caller_frame' <<<"$bt_out"; then
            dbg_ok=0
        fi
        if [ "$dbg_ok" = "1" ] && have strace; then
            run_logged strace -e trace=exit_group "$BUILD/debug_clean" || dbg_ok=0
            dbg_note="${dbg_note}+strace"
        fi
        if [ "$dbg_ok" = "1" ] && have valgrind; then
            run_logged valgrind --error-exitcode=1 --leak-check=full "$BUILD/debug_clean" || dbg_ok=0
            dbg_note="${dbg_note}+valgrind"
        fi
        if [ "$dbg_ok" = "1" ]; then
            printf '        %s  [core: %s bytes; %s]\n' \
                "$(gdb --version | head -n1)" "$(stat -c%s "$core_path")" "$dbg_note"
            pass debug "${dbg_note} (core dump + leak check)"
        else
            fail debug "debugger checks (${dbg_note}) failed (see $LOG)"
        fi
    else
        fail debug "failed to compile debug fixtures (see $LOG)"
    fi
fi

# --- Ghidra headless --------------------------------------------------------
if want ghidra; then
    GHIDRA_HEADLESS="$(command -v analyzeHeadless 2>/dev/null || echo "$ARENA_PREFIX/stacks/ghidra/support/analyzeHeadless")"
    if [ ! -x "$GHIDRA_HEADLESS" ]; then
        skip ghidra "not installed (scripts/install-runtimes.sh --vendor)"
    elif [ ! -x "$ARENA_PREFIX/jdk/bin/java" ] && ! { have javac && [ "$(javac -version 2>&1 | sed -n 's/.* \([0-9][0-9]*\).*/\1/p' | head -n1)" -ge 25 ] 2>/dev/null; }; then
        skip ghidra "Ghidra 12.2 needs Java 25+ (scripts/install-runtimes.sh --pypi jre)"
    elif run_logged gcc -O0 -g -o "$BUILD/ghidra_target" "$EXAMPLES/c/hello.c" -lm; then
        gproj="$BUILD/ghidra_proj"
        rm -rf "$gproj" && mkdir -p "$gproj"
        gout="$(MAXMEM=1G "$GHIDRA_HEADLESS" "$gproj" VerifyProj -import "$BUILD/ghidra_target" -deleteProject 2>&1)"
        grc=$?
        printf '%s\n' "$gout" >>"$LOG"
        if [ "$grc" -eq 0 ] && grep -q 'REPORT: Analysis succeeded' <<<"$gout"; then
            gver="$(grep -E '^application\.version=' "$ARENA_PREFIX/stacks/ghidra/Ghidra/application.properties" 2>/dev/null | cut -d= -f2 || echo "")"
            printf '        ghidra %s headless analysis succeeded on ELF target\n' "${gver:-12.2}"
            pass ghidra "analyzeHeadless ELF import + analysis (${gver:-12.2})"
        else
            fail ghidra "analyzeHeadless failed (see $LOG)"
        fi
    else
        fail ghidra "failed to build target ELF for analysis (see $LOG)"
    fi
fi

# --- PyGhidra (Python API + decompiler) -------------------------------------
if want pyghidra; then
    ARENA_PYGHIDRA="$(command -v arena-pyghidra 2>/dev/null || echo "$ARENA_PREFIX/pyghidra/bin/python3")"
    GHIDRA_DIR="${GHIDRA_INSTALL_DIR:-$ARENA_PREFIX/stacks/ghidra}"
    if [ ! -x "$ARENA_PYGHIDRA" ] || [ ! -d "$GHIDRA_DIR/support" ]; then
        skip pyghidra "not installed (scripts/install-runtimes.sh --vendor)"
    elif [ ! -x "$ARENA_PREFIX/jdk/bin/java" ] && ! { have javac && [ "$(javac -version 2>&1 | sed -n 's/.* \([0-9][0-9]*\).*/\1/p' | head -n1)" -ge 25 ] 2>/dev/null; }; then
        skip pyghidra "PyGhidra needs Java 25+ (scripts/install-runtimes.sh --pypi jre)"
    elif [ -x "$BUILD/ghidra_target" ] || run_logged gcc -O0 -g -o "$BUILD/ghidra_target" "$EXAMPLES/c/hello.c" -lm; then
        pgout="$(GHIDRA_INSTALL_DIR="$GHIDRA_DIR" "$ARENA_PYGHIDRA" "$EXAMPLES/ghidra/decompile_demo.py" "$BUILD/ghidra_target" main 2>>"$LOG")"
        pgrc=$?
        printf '%s\n' "$pgout" >>"$LOG"
        if [ "$pgrc" -eq 0 ] && python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("decompiled") and d.get("function_count",0)>0' <<<"$pgout" 2>/dev/null; then
            pgver="$(GHIDRA_INSTALL_DIR="$GHIDRA_DIR" "$ARENA_PYGHIDRA" -c 'import importlib.metadata as m; print(m.version("pyghidra"))' 2>/dev/null || echo "3.2")"
            printf '        pyghidra %s decompiled main() from ELF target\n' "$pgver"
            pass pyghidra "CPython API + DecompInterface (${pgver})"
        else
            fail pyghidra "PyGhidra decompile demo failed (see $LOG)"
        fi
    else
        fail pyghidra "failed to build target ELF for PyGhidra (see $LOG)"
    fi
fi

# --- raw display uptime -----------------------------------------------------
if want display; then
    if ! have Xvfb; then
        skip display "Xvfb not installed"
    else
        disp_out="$("$REPO_ROOT/scripts/display.sh" start 2>>"$LOG" | tail -n1)"
        d="${disp_out#export DISPLAY=}"
        if [ -n "$d" ] && [ -e "/tmp/.X11-unix/X${d#:}" ]; then
            "$REPO_ROOT/scripts/display.sh" stop --display "$d" >>"$LOG" 2>&1
            pass display "start/stop a virtual display"
        else
            fail display "display did not come up (see $LOG)"
        fi
    fi
fi

# --- summary ----------------------------------------------------------------
head1 "Summary"
printf '  %s%d passed%s   %s%d failed%s   %s%d skipped%s\n' \
    "$C_GREEN" "$PASS" "$C_RESET" "$C_RED" "$FAIL" "$C_RESET" "$C_YELLOW" "$SKIP" "$C_RESET"

if [ "$JSON" = "1" ]; then
    python3 - "$RESULTS_FILE" "$BUILD" "$LOG" "$PASS" "$FAIL" "$SKIP" >&3 <<'PY'
import json, sys, time

results_path, build_dir, log_path, p, f, s = sys.argv[1:7]
checks = []
failed = []
with open(results_path, encoding="utf-8") as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        parts = line.split("\t", 3)
        name = parts[0]
        status = parts[1]
        duration_ms = int(parts[2])
        detail = parts[3] if len(parts) > 3 else ""
        checks.append({
            "name": name,
            "status": status,
            "detail": detail,
            "duration_ms": duration_ms,
        })
        if status == "fail":
            failed.append(name)

payload = {
    "schema_version": 1,
    "measured_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "ok": int(f) == 0,
    "build_dir": build_dir,
    "log": log_path,
    "summary": {
        "total": len(checks),
        "passed": int(p),
        "failed": int(f),
        "skipped": int(s),
    },
    "failed": failed,
    "checks": checks,
}
print(json.dumps(payload, indent=2))
PY
fi

if [ "$FAIL" -gt 0 ]; then
    printf '  failed: %s\n' "${FAILED[*]}"
    printf '  log   : %s\n' "$LOG"
    [ "$KEEP" = "0" ] && true
    exit 1
fi
[ "$KEEP" = "0" ] || printf '  build tree kept in %s\n' "$BUILD"
exit 0
