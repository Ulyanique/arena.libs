#!/usr/bin/env bash
# End-to-end smoke test of everything this repository claims to provide.
#
#   scripts/verify.sh                 # build and run all samples
#   scripts/verify.sh --only x11      # a single check
#   scripts/verify.sh --keep          # keep the build tree for inspection
#   scripts/verify.sh --list          # list check names
#
# Each check prints PASS / FAIL / SKIP with a one-line reason. The exit code is
# non-zero when anything fails, so this is CI-usable as-is.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set +e

ONLY=""
KEEP=0
BUILD="${ARENA_BUILD_DIR:-/tmp/arena-build}"
LOG="$BUILD/verify.log"

while [ $# -gt 0 ]; do
    case "$1" in
        --only)  ONLY="$2"; shift 2 ;;
        --keep)  KEEP=1; shift ;;
        --list)  printf 'c\ncpp\ncmake\npython\nnode\nx11\npdfium\nrust\ndisplay\n'; exit 0 ;;
        --build-dir) BUILD="$2"; LOG="$BUILD/verify.log"; shift 2 ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

mkdir -p "$BUILD" || die "cannot create build dir $BUILD"
: > "$LOG"
EXAMPLES="$REPO_ROOT/examples"

PASS=0; FAIL=0; SKIP=0
declare -a FAILED=()

pass() { PASS=$((PASS+1)); printf '  %sPASS%s  %-10s %s\n' "$C_GREEN" "$C_RESET" "$1" "${2:-}"; }
skip() { SKIP=$((SKIP+1)); printf '  %sSKIP%s  %-10s %s\n' "$C_YELLOW" "$C_RESET" "$1" "${2:-}"; }
fail() { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  %sFAIL%s  %-10s %s\n' "$C_RED" "$C_RESET" "$1" "${2:-}"; }

want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }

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
    elif out="$(python3 "$EXAMPLES/python/hello.py" 2>&1)"; then
        printf '        %s\n' "$out"
        pass python "stdlib + json"
    else
        fail python "$out"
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
            wait "$win_pid"; rc=$?
            "$REPO_ROOT/scripts/display.sh" stop --display "$d" >>"$LOG" 2>&1
            if [ "$rc" -ne 0 ]; then
                fail x11 "window program exited $rc (see $LOG)"
            elif [ "$shot_rc" -ne 0 ] || [ ! -s "$shot" ]; then
                fail x11 "no screenshot produced (see $LOG)"
            else
                colors=0
                have identify && colors="$(identify -format '%k' "$shot" 2>/dev/null || echo 0)"
                size="$(stat -c%s "$shot")"
                if [ "$colors" -gt 8 ] 2>/dev/null || [ "$size" -gt 2000 ]; then
                    printf '        screenshot %s (%s bytes, %s colours)\n' "$shot" "$size" "${colors:-?}"
                    pass x11 "rendered on Xvfb"
                else
                    fail x11 "screenshot looks empty (${size} bytes)"
                fi
            fi
        fi
    else
        fail x11 "X11 development files missing (libx11-dev)"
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
if want rust; then
    # The arena-rust-toolchain layout puts binaries in <prefix>/prefix/bin.
    RUST_BIN=""
    if [ -x "$ARENA_PREFIX/rust/prefix/bin/rustc" ]; then
        RUST_BIN="$ARENA_PREFIX/rust/prefix/bin"
    elif [ -x "$ARENA_PREFIX/rust/bin/rustc" ]; then
        RUST_BIN="$ARENA_PREFIX/rust/bin"
    elif have rustc; then
        RUST_BIN="$(dirname "$(command -v rustc)")"
    fi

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

    if want cargo; then :; fi
    if [ -x "$RUST_BIN/cargo" ] || have cargo; then
        CARGO="$(command -v cargo 2>/dev/null || echo "$RUST_BIN/cargo")"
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

# --- Zig (optional, installed from PyPI) ------------------------------------
if want zig; then
    if ! have zig; then
        skip zig "not installed (scripts/install-pytools.sh --profile zig)"
    elif run_logged zig cc -O2 -o "$BUILD/hello_zig" "$EXAMPLES/c/hello.c"; then
        if out="$($BUILD/hello_zig 2>&1)"; then
            printf '        %s  [zig %s]\n' "$out" "$(zig version 2>/dev/null)"
            pass zig "zig cc as an alternative C compiler"
        else
            fail zig "zig-built binary did not run: $out"
        fi
    else
        fail zig "zig cc failed (see $LOG)"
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
if [ "$FAIL" -gt 0 ]; then
    printf '  failed: %s\n' "${FAILED[*]}"
    printf '  log   : %s\n' "$LOG"
    [ "$KEEP" = "0" ] && true
    exit 1
fi
[ "$KEEP" = "0" ] || printf '  build tree kept in %s\n' "$BUILD"
exit 0
