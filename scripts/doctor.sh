#!/usr/bin/env bash
# Diagnose what this VM can and cannot do right now.
#
#   scripts/doctor.sh            # human report, exit 0 unless a core ability is missing
#   scripts/doctor.sh --strict   # exit 1 if anything advertised is missing
#   scripts/doctor.sh --json     # machine-readable capability map
#
# Read the bottom "Verdict" block first: it answers the only question that
# matters - can I build and run things here, and what exactly is broken.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set +e

STRICT=0
JSON=0
for arg in "$@"; do
    case "$arg" in
        --strict) STRICT=1 ;;
        --json)   JSON=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "unknown argument: $arg" ;;
    esac
done

declare -A CAP=()
missing_core=0

# With --json, stdout must carry nothing but the capability map: the human
# report goes to stderr, the JSON is written back to the real stdout (fd 3).
if [ "$JSON" = "1" ]; then
    exec 3>&1
    exec 1>&2
fi

chip() { # chip <name> <value> <status: ok|warn|bad>
    printf '  %-22s %-42s %s\n' "$1" "${2:--}" "$3"
}

# --- host -------------------------------------------------------------------
if [ "$JSON" = "0" ]; then
head1 "Host"
printf '  %-22s %s\n' "distribution" "$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}")"
printf '  %-22s %s\n' "kernel" "$(uname -r)"
printf '  %-22s %s\n' "architecture" "$(uname -m)"
printf '  %-22s %s\n' "cpu / memory" "$(nproc) vCPU, $(awk '/MemTotal/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
printf '  %-22s %s\n' "free on /" "$(df -h / | awk 'NR==2{print $4}')"
printf '  %-22s %s\n' "user" "$(id -un) (uid $(id -u)), sudo: $(sudo -n true 2>/dev/null && echo yes || echo no)"
printf '  %-22s %s\n' "prefix" "$ARENA_PREFIX"
fi

# --- toolchains -------------------------------------------------------------
head1 "Compilers and build tools"
for t in gcc g++ cpp make ld ar as nm objcopy strip git patch curl wget; do
    if have "$t"; then chip "$t" "$(version_of "$t" --version)" "ok"; else chip "$t" "-" "MISSING"; fi
done
for t in clang clang++ cmake ninja pkg-config meson zig java javac go dotnet; do
    if have "$t"; then
        case "$t" in
            cmake)      v="$(cmake --version | head -n1)" ;;
            ninja)      v="$(ninja --version)" ;;
            pkg-config) v="$(pkg-config --version)" ;;
            meson)      v="$(meson --version 2>/dev/null)" ;;
            zig)        v="$(zig version 2>/dev/null)" ;;
            go)         v="$(go version 2>/dev/null)" ;;
            java)       v="$(java -version 2>&1 | head -n1)" ;;
            javac)      v="$(javac -version 2>&1 | head -n1)" ;;
            *)          v="$("$t" --version 2>&1 | head -n1)" ;;
        esac
        chip "$t" "$v" "ok"
    else
        chip "$t" "-" "MISSING"
    fi
done
have gcc && have make && CAP[build_c]=ok || CAP[build_c]=no
have g++ && CAP[build_cpp]=ok || CAP[build_cpp]=no
have cmake && CAP[build_cmake]=ok || CAP[build_cmake]=no

# --- languages --------------------------------------------------------------
head1 "Language runtimes"
have python3 && chip python3 "$(python3 -V 2>&1)" "ok" || { chip python3 "-" "MISSING"; CAP[python]=no; }
if have pip3; then chip pip "$(pip3 --version 2>/dev/null | awk '{print $2}') registry=$(pip3 config get global.index-url 2>/dev/null || echo pypi)" "ok"; fi
have node && chip node "$(node -v)" "ok" || chip node "-" "MISSING"
have npm  && chip npm "$(npm -v 2>/dev/null)" "ok"
have perl && chip perl "$(perl -e 'print $^V')" "ok"

RUST_BIN=""
for candidate in "$ARENA_PREFIX/rust/prefix/bin" "$ARENA_PREFIX/rust/bin"; do
    [ -x "$candidate/rustc" ] && { RUST_BIN="$candidate"; break; }
done
if [ -n "$RUST_BIN" ]; then
    rst="$("$RUST_BIN/rustc" --version 2>/dev/null)"
    std="$(find "$RUST_BIN/.." "$ARENA_PREFIX/rustc/lib/rustlib" /usr/lib/rustlib \
            -name 'libstd-*.rlib' -print -quit 2>/dev/null)"
    if [ -n "$std" ]; then
        chip rustc "$rst" "ok ($RUST_BIN)"; CAP[build_rust]=ok
    else
        chip rustc "$rst" "NO STD (E0463)"; CAP[build_rust]=partial
    fi
    [ -x "$RUST_BIN/cargo" ] && chip cargo "$("$RUST_BIN/cargo" --version 2>/dev/null)" "ok" \
        || chip cargo "-" "MISSING"
    [ -x "$RUST_BIN/clippy-driver" ] && chip clippy "vendored" "ok" || chip clippy "-" "MISSING"
elif have rustc; then
    rst="$(rustc --version 2>/dev/null)"
    std="$(find "$(rustc --print sysroot 2>/dev/null)/lib/rustlib" -name 'libstd-*.rlib' \
            -print -quit 2>/dev/null || true)"
    if [ -n "$std" ]; then
        chip rustc "$rst" "ok ($(command -v rustc))"; CAP[build_rust]=ok
    else
        chip rustc "$rst" "NO STD (E0463)"; CAP[build_rust]=partial
    fi
else
    chip rustc "-" "MISSING (scripts/install-rust.sh)"; CAP[build_rust]=no
fi

crates_count="$(find "$REPO_ROOT/vendor/crates" -name '*.crate' 2>/dev/null | wc -l)"
if [ "$crates_count" -gt 0 ]; then
    chip crates "$crates_count archives" "vendored, offline builds possible"
else
    chip crates "0 archives" "MISSING (tools/arena_crates.py --lock ...)"
fi

for t in go javac java dotnet ruby php lua zig ghc ocaml swiftc kotlinc; do
    if have "$t"; then
        case "$t" in
            go)    v="$(go version 2>&1 | head -n1)" ;;
            zig)   v="$(zig version 2>&1 | head -n1)" ;;
            java)  v="$(java -version 2>&1 | head -n1)" ;;
            javac) v="$(javac -version 2>&1 | head -n1)" ;;
            *)     v="$($t --version 2>&1 | head -n1)" ;;
        esac
        chip "$t" "$v" "ok"
    else
        chip "$t" "-" "MISSING"
    fi
done
have javac && CAP[build_java]=ok || { have java && CAP[build_java]=partial || CAP[build_java]=no; }

# --- JS/TS toolchain --------------------------------------------------------
if [ -d "$ARENA_NODE_DIR/node_modules/.bin" ]; then
    for tool in bun deno esbuild tsc; do
        if [ -x "$ARENA_NODE_DIR/node_modules/.bin/$tool" ]; then
            chip "$tool" "$("$ARENA_NODE_DIR/node_modules/.bin/$tool" --version 2>&1 | head -n1)" "ok"
        else
            chip "$tool" "-" "MISSING (scripts/install-node-tools.sh)"
        fi
    done
else
    chip "node tools" "-" "MISSING (scripts/install-node-tools.sh --profile full)"
fi

# --- headless browser -------------------------------------------------------
if [ -f "$ARENA_BROWSER_DIR/cli.mjs" ] && [ -d "$ARENA_BROWSER_DIR/node_modules/@sparticuz/chromium" ]; then
    if [ -x "$ARENA_BROWSER_DIR/al2023/lib/libnss3.so" ] || [ -f "$ARENA_BROWSER_DIR/al2023/lib/libnss3.so" ]; then
        chip chromium "vendored (npm)" "ok, visual checks available"; CAP[browser]=ok
    else
        chip chromium "installed" "missing AL2023 libs (re-run install-browser.sh)"; CAP[browser]=partial
    fi
else
    chip chromium "-" "MISSING (scripts/install-browser.sh)"
    CAP[browser]=no
fi

# --- virtual display --------------------------------------------------------
head1 "Virtual display and GUI stack"
if have Xvfb; then
    un="$(unresolved_libs "$(command -v Xvfb)")"
    if [ -z "$un" ]; then
        chip Xvfb "$(Xvfb -help 2>&1 | head -n1)" "ok"; CAP[display]=ok
    elif grep -qx 'libGL.so.1' <<<"$un" && [ -f "$ARENA_PREFIX/gl-stub/libGL.so.1" ]; then
        chip Xvfb "$(command -v Xvfb)" "runnable only with GL stub"; CAP[display]=partial
    elif grep -qx 'libGL.so.1' <<<"$un"; then
        chip Xvfb "$(command -v Xvfb)" "cannot start (libGL.so.1 missing)"; CAP[display]=partial
    else
        chip Xvfb "$(command -v Xvfb)" "cannot start: $(echo "$un" | tr '\n' ' ')"; CAP[display]=no
    fi
else
    chip Xvfb "-" "MISSING"; CAP[display]=no
fi
STATIC_GLX="$ARENA_PREFIX/xvfb-static/glx/bin/Xvfb"
STATIC_NOGLX="$ARENA_PREFIX/xvfb-static/noglx/bin/Xvfb"
if [ -x "$STATIC_GLX" ]; then
    chip "Xvfb (static glx)" "$(du -h "$STATIC_GLX" | cut -f1)" "ok, no library dependencies"
    CAP[display]=ok
elif [ -x "$STATIC_NOGLX" ]; then
    chip "Xvfb (static)" "$(du -h "$STATIC_NOGLX" | cut -f1)" "ok, no GLX"
    [ "${CAP[display]:-no}" = "no" ] && CAP[display]=partial
else
    chip "Xvfb (static)" "-" "not installed (scripts/install-xvfb-static.sh)"
fi

for t in xvfb-run xauth xdpyinfo xwininfo xprop xdotool scrot x11vnc xterm import convert identify fc-list; do
    if have "$t"; then chip "$t" "$(command -v "$t")" "ok"; else chip "$t" "-" "MISSING"; fi
done
for lib in libX11.so.6 libxcb.so.1 libXext.so.6 libXrender.so.1 libXft.so.2 libXaw.so.7 \
           libGL.so.1 libEGL.so.1 libGLX.so.0 libxkbcommon.so.0 libfreetype.so.6 libfontconfig.so.1; do
    if lib_present "$lib"; then chip "$lib" "" "ok"; else chip "$lib" "" "MISSING"; fi
done
have import && CAP[screenshots]=ok || CAP[screenshots]=no

# OpenGL needs headers, libGL, a DRI driver and a GLX-capable server.
gl_missing=""
[ -e /usr/include/GL/gl.h ] || gl_missing="$gl_missing headers"
lib_present libGL.so.1 || gl_missing="$gl_missing libGL.so.1"
swrast="$(find /usr/lib/x86_64-linux-gnu/dri -name 'swrast_dri.so' -print -quit 2>/dev/null || true)"
[ -n "$swrast" ] || gl_missing="$gl_missing swrast_dri.so"
[ -x "$STATIC_GLX" ] || [ "${CAP[display]:-no}" = "ok" ] || gl_missing="$gl_missing glx-server"
if [ -z "$gl_missing" ]; then
    chip OpenGL "llvmpipe" "ok (GLX, software rendering)"; CAP[opengl]=ok
else
    chip OpenGL "-" "MISSING:$gl_missing"; CAP[opengl]=no
fi

if lib_present libgtk-3.so.0 && have pkg-config && pkg-config --exists gtk+-3.0 2>/dev/null; then
    chip "GTK3 dev" "$(pkg-config --modversion gtk+-3.0)" "ok (Cairo + Pango)"; CAP[gtk]=ok
elif lib_present libgtk-3.so.0; then
    chip "GTK3 runtime" "present" "partial (libgtk-3-dev missing)"; CAP[gtk]=partial
else
    chip "GTK3 dev" "-" "MISSING (libgtk-3-dev)"; CAP[gtk]=no
fi
if have pkg-config && pkg-config --exists webkit2gtk-4.1 libsoup-3.0 2>/dev/null; then
    chip "WebKitGTK 4.1" "$(pkg-config --modversion webkit2gtk-4.1) (libsoup $(pkg-config --modversion libsoup-3.0))" "ok"
else
    chip "WebKitGTK 4.1" "-" "MISSING (libwebkit2gtk-4.1-dev)"
fi

# --- debug / test -----------------------------------------------------------
head1 "Debugging and testing"
for t in gdb lldb strace ltrace valgrind perf addr2line readelf objdump ldd file \
         make patch diff python3 pytest sqlite3 sqlite-utils patchelf maturin scons fzf jq tree ripgrep analyzeHeadless ghidraRun pyghidra arena-pyghidra pyghidraRun; do
    if have "$t"; then chip "$t" "$(command -v "$t")" "ok"; else chip "$t" "-" "MISSING"; fi
done
have gdb && CAP[debugger]=ok || CAP[debugger]=no
if have analyzeHeadless; then
    if [ -x "$ARENA_PREFIX/jdk/bin/java" ] || (have javac && [ "$(javac -version 2>&1 | sed -n 's/.* \([0-9][0-9]*\).*/\1/p' | head -n1)" -ge 25 ] 2>/dev/null); then
        CAP[ghidra]=ok
    else
        CAP[ghidra]=partial
    fi
else
    CAP[ghidra]=no
fi
if { have arena-pyghidra || [ -x "$ARENA_PREFIX/pyghidra/bin/python3" ]; } && [ "${CAP[ghidra]:-no}" = "ok" ]; then
    CAP[pyghidra]=ok
else
    CAP[pyghidra]=no
fi

# --- vendored set -----------------------------------------------------------
head1 "Vendored package set"
if [ -f "$REPO_ROOT/tools/vendor-audit.py" ]; then
    AJ="$(audit_json)"
    if [ -n "$AJ" ]; then
        printf '%s' "$AJ" | python3 -c '
import json, sys
d = json.load(sys.stdin)
fmt = "  %-22s %-42s %s"
print(fmt % ("vendored packages", d["vendor_total"], "ok"))
print(fmt % ("distinct versions", d["selected"], "ok"))
print(fmt % ("installable now", len(d["installable"]), "ok"))
blocked = len(d.get("blocked") or [])
print(fmt % ("blocked by deps", blocked, "ok" if blocked == 0 else "warn"))
missing = d.get("missing_names") or []
if missing:
    print(fmt % ("missing from VM", len(missing), "warn"))
    print("      " + " ".join(missing))
drift = d.get("version_drift") or {}
if drift:
    print(fmt % ("version drift", len(drift), "warn"))
    for name, info in sorted(drift.items()):
        print("      %s: have %s" % (name, info["installed"]))
'
    else
        warn "could not run the vendor audit"
    fi
else
    warn "tools/vendor-audit.py not found"
fi

# --- network ----------------------------------------------------------------
head1 "Network reachability (agent mode)"
probe() {
    local url="$1" code
    code="$(curl -sI -o /dev/null -m 8 -w '%{http_code}' "$url" 2>/dev/null)"
    case "$code" in 2*|3*|403) return 0 ;; *) return 1 ;; esac
}
for entry in "pypi:https://pypi.org/simple/" "npm:https://registry.npmjs.org/" \
             "github:https://github.com/" "crates.io:https://static.crates.io/" \
             "golang proxy:https://proxy.golang.org/" "rustup:https://sh.rustup.rs/" \
             "github releases:https://release-assets.githubusercontent.com/" \
             "go.dev:https://go.dev/dl/" "nodejs.org:https://nodejs.org/dist/" \
             "dotnet CDN:https://builds.dotnet.microsoft.com/" \
             "debian apt:http://deb.debian.org/debian/"; do
    name="${entry%%:*}"; url="${entry#*:}"
    if probe "$url"; then chip "$name" "$url" "reachable"; else chip "$name" "$url" "BLOCKED"; fi
done

# --- verdict ----------------------------------------------------------------
head1 "Verdict"
verdict() { # verdict <name> <state: ok|partial|no> <hint>
    local name="$1" state="$2" hint="${3:-}"
    case "$state" in
        ok)      printf '  %-26s %-9s %s\n' "$name" "YES" "$hint" ;;
        partial) printf '  %-26s %-9s %s\n' "$name" "PARTIAL" "$hint" ;;
        *)       printf '  %-26s %-9s %s\n' "$name" "NO" "$hint"; missing_core=$((missing_core+1)) ;;
    esac
}

verdict "compile C"           "${CAP[build_c]:-no}"
verdict "compile C++"         "${CAP[build_cpp]:-no}"
verdict "CMake projects"      "${CAP[build_cmake]:-no}" "$([ "${CAP[build_cmake]:-no}" = no ] && echo 'run scripts/install-toolchains.sh')"
verdict "compile Go"          "$(have go && echo ok || echo no)" "$(have go || echo 'scripts/install-runtimes.sh --pypi go')"
verdict "compile Java"        "${CAP[build_java]:-no}" "$([ "${CAP[build_java]:-no}" = partial ] && echo 'JRE only: run install-runtimes.sh --vendor')"
verdict "compile Rust"        "${CAP[build_rust]:-no}"  "$([ "${CAP[build_rust]:-no}" = partial ] && echo 'libstd missing: only no_std works')"
verdict "run Python"          "$(have python3 && echo ok || echo no)"
verdict "run Node.js"         "$(have node && echo ok || echo no)"
verdict "virtual X display"   "${CAP[display]:-no}" "$([ "${CAP[display]:-no}" = partial ] && echo '2D only')"
verdict "OpenGL rendering"    "${CAP[opengl]:-no}"  "$([ "${CAP[opengl]:-no}" = no ] && echo 'install the GL/mesa .deb set')"
verdict "GTK3 / WebKitGTK"    "${CAP[gtk]:-no}"     "$([ "${CAP[gtk]:-no}" != ok ] && echo 'scripts/install-debs.sh')"
verdict "web visual checks"   "${CAP[browser]:-no}" "$([ "${CAP[browser]:-no}" != ok ] && echo 'scripts/install-browser.sh')"
verdict "screenshots"         "${CAP[screenshots]:-no}"
verdict "debug with gdb"      "${CAP[debugger]:-no}" "$([ "${CAP[debugger]:-no}" = no ] && echo 'fetch_deps.py debs --profile debug')"
verdict "Ghidra headless"     "${CAP[ghidra]:-no}" "$([ "${CAP[ghidra]:-no}" = partial ] && echo 'needs Java 25+ (install-runtimes.sh --pypi jre)')"
verdict "PyGhidra Python API" "${CAP[pyghidra]:-no}" "$([ "${CAP[pyghidra]:-no}" = no ] && echo 'scripts/install-runtimes.sh --vendor')"

cat >&2 <<EOF

${C_DIM}Legend: YES = usable now, PARTIAL = usable with caveats, NO = blocked.
Re-run after changes:  scripts/doctor.sh
Provision or repair:   scripts/bootstrap.sh${C_RESET}
EOF

if [ "$JSON" = "1" ]; then
    python3 - >&3 <<PY
import json
print(json.dumps({
    "prefix": "$ARENA_PREFIX",
    "capabilities": {"build_c": "${CAP[build_c]:-no}", "build_cpp": "${CAP[build_cpp]:-no}",
                     "build_cmake": "${CAP[build_cmake]:-no}", "build_java": "${CAP[build_java]:-no}",
                     "build_rust": "${CAP[build_rust]:-no}", "opengl": "${CAP[opengl]:-no}",
                     "gtk": "${CAP[gtk]:-no}", "browser": "${CAP[browser]:-no}", "display": "${CAP[display]:-no}",
                     "screenshots": "${CAP[screenshots]:-no}", "debugger": "${CAP[debugger]:-no}",
                     "ghidra": "${CAP[ghidra]:-no}", "pyghidra": "${CAP[pyghidra]:-no}"},
}, indent=2))
PY
fi

[ "$STRICT" = "1" ] && [ "$missing_core" -gt 0 ] && exit 1
exit 0
