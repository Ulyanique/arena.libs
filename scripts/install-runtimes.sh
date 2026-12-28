#!/usr/bin/env bash
# Install language runtimes beyond C/C++/Rust/Node/Python.
#
# Two independent sources:
#
#   --pypi     packages that ship a real runtime inside a wheel. This works on the
#              VM right now, because pypi.org is reachable:
#                go-bin   -> the Go toolchain (go, gofmt)
#                jdk4py   -> a Temurin JRE (java, jshell - no javac)
#                uv       -> a fast Python package/project manager
#
#   --vendor   archives dropped into vendor/stacks/ (bundled or fetched on Windows):
#                jdk/  ghidra/  go/  dotnet/  php/  debug/  devtools/
#              Supports .tar.gz, .tar.zst, .zip, and split .zip.001..00N parts.
#
#   scripts/install-runtimes.sh --pypi all
#   scripts/install-runtimes.sh --vendor [--force]
#   scripts/install-runtimes.sh --list
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

DO_PYPI=0
DO_VENDOR=0
LIST=0
FORCE=0
PYPI_SET="all"

while [ $# -gt 0 ]; do
    case "$1" in
        --pypi)
            DO_PYPI=1
            if [ $# -ge 2 ] && [ "${2#--}" = "$2" ]; then
                PYPI_SET="$2"; shift
            fi
            shift ;;
        --vendor) DO_VENDOR=1; shift ;;
        --force)  FORCE=1; shift ;;
        --list)   LIST=1; shift ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ "$LIST" = "0" ] && [ "$DO_PYPI" = "0" ] && [ "$DO_VENDOR" = "0" ] && {
    cat >&2 <<EOF
usage: install-runtimes.sh --pypi [go|jre|uv|all] | --vendor [--force] | --list

  --pypi     install runtimes that live inside PyPI wheels (works offline-of-apt)
  --vendor   install archives from vendor/stacks/ (see tools/fetch/README.md)
  --force    re-extract vendored stacks even if already present
  --list     show what is available in both places
EOF
    exit 2
}

have python3 || die "python3 is required"
mkdir_state

RUNTIME_VENV="$ARENA_PREFIX/runtimes"

show_list() {
    head1 "Runtimes available from PyPI (no upload needed)"
    cat <<'EOF'
  go       go-bin      the Go toolchain; modules resolve with GOPROXY=direct
  jre      jdk4py      Temurin JRE 25 (no javac - use vendor/stacks/jdk for that)
  uv       uv          fast Python package/project manager
  zig      ziglang     Zig compiler and `zig cc` (also in install-pytools.sh)
EOF
    head1 "Runtimes carried in vendor/stacks/"
    if [ -d "$VENDOR_STACK_DIR" ] && [ -n "$(find "$VENDOR_STACK_DIR" -mindepth 2 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ]; then
        find "$VENDOR_STACK_DIR" -mindepth 1 -maxdepth 2 ! -name '.gitkeep' ! -name '*.md' -printf '  %p\n' 2>/dev/null | sort | sed "s|$VENDOR_STACK_DIR|<vendor/stacks>|"
    else
        cat <<'EOF'
  <vendor/stacks>/jdk       jdk-*.zip.001.. / OpenJDK*.tar.gz   (Temurin JDK)
  <vendor/stacks>/ghidra    ghidra_*.zip.001.. / .zip           (Ghidra reverse-engineering suite)
  <vendor/stacks>/go        go1.x.linux-amd64.tar.gz          (go.dev)
  <vendor/stacks>/dotnet    dotnet-install.sh + packages      (dotnet.microsoft.com)
  <vendor/stacks>/php       php-*-cli-linux-x86_64.tar.gz     (static-php-cli release)
  <vendor/stacks>/debug     gdb-linux-x86_64.tar.gz           (static gdb)
  <vendor/stacks>/devtools  jq, ripgrep, fzf, gh, yq          (single static binaries)

  Get them on Windows:  py -3 tools\fetch\fetch_deps.py stacks --name go
                        py -3 tools\fetch\fetch_deps.py stacks --all
EOF
    fi
    head1 "Already installed here"
    for bin in go java javac uv zig dotnet php gdb analyzeHeadless ghidraRun jq rg fzf gh; do
        if have "$bin"; then printf '  %-16s %s\n' "$bin" "$(command -v "$bin")"; fi
    done
}

[ "$LIST" = "1" ] || { [ "$DO_PYPI" = "0" ] && [ "$DO_VENDOR" = "0" ] && { show_list; exit 0; }; }

# --- PyPI runtimes ----------------------------------------------------------
install_pypi() {
    local set="$1"
    local -a pkgs=()
    case "$set" in
        go)   pkgs=(go-bin) ;;
        jre)  pkgs=(jdk4py) ;;
        uv)   pkgs=(uv) ;;
        zig)  pkgs=(ziglang) ;;
        all)  pkgs=(go-bin jdk4py uv) ;;
        *)    die "unknown --pypi set: $set (go|jre|uv|zig|all)" ;;
    esac

    head1 "PyPI runtimes: ${pkgs[*]}"
    if [ ! -d "$RUNTIME_VENV" ]; then
        as_root python3 -m venv "$RUNTIME_VENV" 2>/dev/null || python3 -m venv "$RUNTIME_VENV"
        [ -w "$RUNTIME_VENV" ] || as_root chown -R "$(id -u):$(id -g)" "$RUNTIME_VENV"
    fi
    "$RUNTIME_VENV/bin/pip" install -q --upgrade pip >/dev/null 2>&1 || true
    if ! "$RUNTIME_VENV/bin/pip" install -q "${pkgs[@]}" 2>&1 | tail -3; then
        die "pip install failed (is pypi.org reachable? scripts/doctor.sh)"
    fi
    ok "installed into $RUNTIME_VENV"

    as_root install -d "$ARENA_BIN_LINK_DIR"
    local linked=0
    for bin in "$RUNTIME_VENV"/bin/*; do
        [ -x "$bin" ] || continue
        case "$(basename "$bin")" in
            pip*|python*|activate|wheel) continue ;;
        esac
        as_root ln -sf "$bin" "$ARENA_BIN_LINK_DIR/$(basename "$bin")" && linked=$((linked + 1))
    done
    ok "$linked binaries linked into $ARENA_BIN_LINK_DIR"

    # jdk4py keeps a Java 25 JRE inside site-packages. Keep $ARENA_PREFIX/jdk
    # pointing to it so Java-25-only tools (Ghidra 12.2) can use it even when a
    # different full JDK (e.g. JDK 21) provides javac/java in $ARENA_STACK_DIR/jdk.
    local jre
    jre="$(find "$RUNTIME_VENV" -maxdepth 6 -type d -name 'java-runtime' 2>/dev/null | head -n1)"
    if [ -n "$jre" ]; then
        as_root ln -sfn "$jre" "$ARENA_PREFIX/jdk"
        if [ -x "$ARENA_STACK_DIR/jdk/bin/javac" ]; then
            ok "Java 25 JRE ready at $ARENA_PREFIX/jdk -> $jre (keeping $ARENA_STACK_DIR/jdk javac/java in $ARENA_BIN_LINK_DIR)"
        else
            for tool in java jshell keytool; do
                [ -x "$jre/bin/$tool" ] && as_root ln -sf "$jre/bin/$tool" "$ARENA_BIN_LINK_DIR/$tool"
            done
            ok "JAVA_HOME candidate: $ARENA_PREFIX/jdk -> $jre (linked java)"
            if [ ! -x "$jre/bin/javac" ]; then
                warn "this JRE has no javac - compile Java with vendor/stacks/jdk (scripts/install-runtimes.sh --vendor)"
            fi
        fi
        if [ -d "$ARENA_STACK_DIR/ghidra/support" ]; then
            configure_ghidra_java_runtime "$ARENA_STACK_DIR/ghidra"
            setup_pyghidra "$ARENA_STACK_DIR/ghidra"
        fi
    fi

    head1 "Versions"
    export PATH="$RUNTIME_VENV/bin:$PATH"
    have go   && printf '  %-8s %s\n' go "$("$RUNTIME_VENV/bin/go" version)"
    have uv   && printf '  %-8s %s\n' uv "$("$RUNTIME_VENV/bin/uv" --version)"
    [ -n "$jre" ] && printf '  %-8s %s\n' java "$("$jre/bin/java" -version 2>&1 | head -n1)"

    if have go; then
        head1 "Go on this VM"
        cat <<'EOF'
  GOPROXY=direct is the only working module source here: proxy.golang.org is
  blocked, but `direct` clones from github.com, which is allowed.

      export GOPATH=/opt/arena/libs/gopath GOPROXY=direct GOSUMDB=off \
             GOTOOLCHAIN=local GOFLAGS=-mod=mod
      go mod tidy && go run .          # works: verified with github.com/google/uuid

  scripts/env.sh already exports those defaults when go is present.
EOF
    fi
}

# --- vendor/stacks helpers --------------------------------------------------
restore_exec_bits() {
    local target="$1"
    python3 - "$target" <<'PY'
import os, stat, sys
root = sys.argv[1]
fixed = 0
for dirpath, _, filenames in os.walk(root, followlinks=False):
    for fn in filenames:
        p = os.path.join(dirpath, fn)
        if os.path.islink(p):
            continue
        try:
            with open(p, "rb") as f:
                head = f.read(4)
        except OSError:
            continue
        if head == b"\x7fELF" or head.startswith(b"#!"):
            st = os.stat(p).st_mode
            if not (st & stat.S_IXUSR):
                os.chmod(p, st | 0o755)
                fixed += 1
print(fixed)
PY
}

flatten_single_wrapper() {
    local dest="$1" marker="$2"
    [ -e "$dest/$marker" ] && return 0
    local subdirs
    subdirs="$(find "$dest" -mindepth 1 -maxdepth 1 -type d)"
    if [ "$(printf '%s\n' "$subdirs" | grep -c . || true)" -eq 1 ] && [ -e "$subdirs/$marker" ]; then
        local tmp="${dest}.flatten.$$"
        rm -rf "$tmp"
        mv "$subdirs" "$tmp"
        rmdir "$dest" 2>/dev/null || true
        mv "$tmp" "$dest"
    fi
}

# Unpack *.zip.001..00N, *.zip, *.tar.zst, or *.tar.gz/*.tgz from <src> into <dest>.
# Returns 0 if freshly unpacked, 10 if already installed (and --force not set), 1 if missing.
unpack_stack_dir() {
    local src="$1" dest="$2" marker="$3" label="$4"
    [ -d "$src" ] || return 1

    local mode="" first=""
    if ls "$src"/*.zip.001 >/dev/null 2>&1; then
        mode="splitzip"; first="$(ls "$src"/*.zip.001 | head -n1)"
    elif ls "$src"/*.zip >/dev/null 2>&1; then
        mode="zip"; first="$(ls "$src"/*.zip | head -n1)"
    elif ls "$src"/*.tar.zst >/dev/null 2>&1; then
        mode="tarzst"; first="$(ls "$src"/*.tar.zst | head -n1)"
    elif ls "$src"/*.tar.gz >/dev/null 2>&1 || ls "$src"/*.tgz >/dev/null 2>&1; then
        mode="targz"; first="$(ls "$src"/*.tar.gz "$src"/*.tgz 2>/dev/null | head -n1)"
    else
        return 1
    fi

    if [ "$FORCE" = "0" ] && [ -e "$dest/$marker" ]; then
        head1 "$label (already unpacked at $dest; --force to reinstall)"
        return 10
    fi

    head1 "$label ($(basename "$first"))"
    if [ -e "$dest" ]; then
        rm -rf "$dest" 2>/dev/null || as_root rm -rf "$dest"
    fi
    mkdir -p "$dest" 2>/dev/null || as_root install -d -o "$(id -u)" -g "$(id -g)" "$dest"

    case "$mode" in
        splitzip)
            have unzip || die "unzip is required to extract $first"
            local base="${first%.001}"
            local joined="$ARENA_STATE_DIR/stack-join.zip"
            rm -f "$joined"
            python3 - "$base" "$joined" <<'PY'
import glob, shutil, sys
parts = sorted(glob.glob(glob.escape(sys.argv[1]) + ".[0-9]*"))
with open(sys.argv[2], "wb") as out:
    for part in parts:
        with open(part, "rb") as src:
            shutil.copyfileobj(src, out, 4 * 1024 * 1024)
PY
            unzip -q "$joined" -d "$dest"
            rm -f "$joined" ;;
        zip)
            have unzip || die "unzip is required to extract $first"
            unzip -q "$first" -d "$dest" ;;
        tarzst)
            python3 "$REPO_ROOT/tools/zstd_decompress.py" "$first" "$ARENA_STATE_DIR/stack.tar" \
                || die "zstd decompression failed for $first"
            tar xf "$ARENA_STATE_DIR/stack.tar" -C "$dest"
            rm -f "$ARENA_STATE_DIR/stack.tar" ;;
        targz)
            tar xzf "$first" -C "$dest" ;;
    esac

    flatten_single_wrapper "$dest" "$marker"
    local fixed
    fixed="$(restore_exec_bits "$dest")"
    [ "${fixed:-0}" -gt 0 ] && ok "restored executable permissions on $fixed ELF/script files"
    return 0
}

patch_ghidra_launch_fallback() {
    local launch_sh="$1"
    [ -f "$launch_sh" ] || return 0
    if grep -q "arena.libs: prefer matching JDK" "$launch_sh" 2>/dev/null; then
        [ -x "$launch_sh" ] || as_root chmod +x "$launch_sh"
        return 0
    fi
    local tmp
    tmp="$(mktemp)"
    python3 - "$launch_sh" "$tmp" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2])
text = p.read_text(encoding="utf-8")
marker = "# arena.libs: prefer matching JDK; fall back to Java 25+ JRE"

old_cmd = """if [ "${JAVA_CMD}" == "" ]; then"""
new_cmd = """if [ "${JAVA_CMD}" == "" ] && [ -x "${ARENA_PREFIX:-/opt/arena/libs}/jdk/bin/java" ]; then
\tJAVA_CMD="${ARENA_PREFIX:-/opt/arena/libs}/jdk/bin/java"
fi

if [ "${JAVA_CMD}" == "" ]; then"""
if old_cmd in text:
    text = text.replace(old_cmd, new_cmd, 1)

old_ls = 'LS_JAVA_HOME="$("${JAVA_CMD}" -cp "${LS_CPATH}" LaunchSupport "${INSTALL_DIR}" ${JAVA_TYPE_ARG} -save)"'
new_ls = f"""{marker}
LS_JAVA_HOME="$("${{JAVA_CMD}}" -cp "${{LS_CPATH}}" LaunchSupport "${{INSTALL_DIR}}" ${{JAVA_TYPE_ARG}} -save 2>/dev/null)"
if [ ! $? -eq 0 ] || [ ! -d "${{LS_JAVA_HOME}}" ]; then
\tARENA_JRE_FALLBACK="${{ARENA_PREFIX:-/opt/arena/libs}}/jdk"
\tif [ -x "${{ARENA_JRE_FALLBACK}}/bin/java" ]; then
\t\tLS_JAVA_HOME="$(JAVA_HOME="${{ARENA_JRE_FALLBACK}}" "${{ARENA_JRE_FALLBACK}}/bin/java" -cp "${{LS_CPATH}}" LaunchSupport "${{INSTALL_DIR}}" -java_home -save 2>/dev/null)"
\t\tif [ $? -eq 0 ] && [ -d "${{LS_JAVA_HOME}}" ]; then
\t\t\texport JAVA_HOME="${{ARENA_JRE_FALLBACK}}"
\t\tfi
\tfi
fi
if [ -z "${{LS_JAVA_HOME}}" ] || [ ! -d "${{LS_JAVA_HOME}}" ]; then
\tLS_JAVA_HOME="$("${{JAVA_CMD}}" -cp "${{LS_CPATH}}" LaunchSupport "${{INSTALL_DIR}}" ${{JAVA_TYPE_ARG}} -save)"
fi"""
if old_ls in text:
    text = text.replace(old_ls, new_ls, 1)
out.write_text(text, encoding="utf-8")
PY
    if [ -w "$launch_sh" ]; then
        cat "$tmp" > "$launch_sh" && chmod +x "$launch_sh"
    else
        as_root cp "$tmp" "$launch_sh" && as_root chmod +x "$launch_sh"
    fi
    rm -f "$tmp"
}

has_java25_jdk() {
    local javac_bin="$ARENA_STACK_DIR/jdk/bin/javac"
    [ -x "$javac_bin" ] || return 1
    local maj
    maj="$("$javac_bin" -version 2>&1 | sed -n 's/.* \([0-9][0-9]*\).*/\1/p' | head -n1)"
    [ -n "$maj" ] && [ "$maj" -ge 25 ] 2>/dev/null
}

configure_ghidra_java_runtime() {
    local gdir="$1"
    local props="$gdir/support/launch.properties"
    [ -f "$props" ] || return 0
    if has_java25_jdk; then
        return 0
    fi
    [ -x "$ARENA_PREFIX/jdk/bin/java" ] || return 0
    local desired="JAVA_HOME_OVERRIDE=$ARENA_PREFIX/jdk"
    if grep -qxF "$desired" "$props" 2>/dev/null; then
        return 0
    fi
    local tmp
    tmp="$(mktemp)"
    python3 - "$props" "$tmp" "$desired" <<'PY'
import pathlib, re, sys
src, dst, desired = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
text = src.read_text(encoding="utf-8")
if re.search(r"^JAVA_HOME_OVERRIDE=.*$", text, flags=re.M):
    text = re.sub(r"^JAVA_HOME_OVERRIDE=.*$", desired, text, count=1, flags=re.M)
else:
    text = desired + "\n" + text
dst.write_text(text, encoding="utf-8")
PY
    if [ -w "$props" ]; then
        cat "$tmp" > "$props"
    else
        as_root cp "$tmp" "$props" && as_root chmod a+r "$props"
    fi
    rm -f "$tmp"
}

setup_pyghidra() {
    local gdir="$1"
    local dist_dir="$gdir/Ghidra/Features/PyGhidra/pypkg/dist"
    local pvenv="$ARENA_PREFIX/pyghidra"
    [ -d "$dist_dir" ] || return 0
    if ! has_java25_jdk && [ ! -x "$ARENA_PREFIX/jdk/bin/java" ]; then
        return 0
    fi
    if [ "$FORCE" = "1" ] || [ ! -x "$pvenv/bin/python3" ] || ! "$pvenv/bin/python3" -c 'import pyghidra' >/dev/null 2>&1; then
        head1 "PyGhidra (offline wheels from Ghidra)"
        if [ ! -x "$pvenv/bin/pip" ]; then
            as_root install -d -o "$(id -u)" -g "$(id -g)" "$pvenv" 2>/dev/null \
                || as_root install -d "$pvenv"
            python3 -m venv "$pvenv" 2>/dev/null \
                || { as_root python3 -m venv "$pvenv" && as_root chown -R "$(id -u):$(id -g)" "$pvenv"; }
        fi
        "$pvenv/bin/pip" install --no-input --disable-pip-version-check -q \
            --no-index --find-links "$dist_dir" pyghidra \
            || die "offline pyghidra wheel install failed"
        as_root chmod -R a+rX "$pvenv"
    fi

    as_root install -d "$ARENA_BIN_LINK_DIR"
    [ -x "$pvenv/bin/pyghidra" ] && as_root ln -sf "$pvenv/bin/pyghidra" "$ARENA_BIN_LINK_DIR/pyghidra"

    local tmp
    tmp="$(mktemp)"
    cat > "$tmp" <<EOF
#!/usr/bin/env bash
export GHIDRA_INSTALL_DIR="\${GHIDRA_INSTALL_DIR:-$gdir}"
exec "$pvenv/bin/python3" "\$@"
EOF
    chmod 0755 "$tmp"
    as_root cp "$tmp" "$ARENA_BIN_LINK_DIR/arena-pyghidra" && as_root chmod 0755 "$ARENA_BIN_LINK_DIR/arena-pyghidra"

    cat > "$tmp" <<EOF
#!/usr/bin/env bash
export GHIDRA_INSTALL_DIR="\${GHIDRA_INSTALL_DIR:-$gdir}"
export PATH="$pvenv/bin:\$PATH"
exec "$gdir/support/pyghidraRun" "\$@"
EOF
    chmod 0755 "$tmp"
    as_root cp "$tmp" "$ARENA_BIN_LINK_DIR/pyghidraRun" && as_root chmod 0755 "$ARENA_BIN_LINK_DIR/pyghidraRun"
    rm -f "$tmp"

    local pgver
    pgver="$("$pvenv/bin/python3" -c 'import importlib.metadata as m; print(m.version("pyghidra"))' 2>/dev/null || echo 'ok')"
    ok "pyghidra $pgver -> $pvenv (linked arena-pyghidra, pyghidra, pyghidraRun)"
}

# --- vendor/stacks ----------------------------------------------------------
install_vendor() {
    if [ ! -d "$VENDOR_STACK_DIR" ] \
       || [ -z "$(find "$VENDOR_STACK_DIR" -mindepth 2 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ]; then
        warn "vendor/stacks/ has no stack archives - nothing to install"
        cat >&2 <<'EOF'

  On Windows:
    py -3 tools\fetch\fetch_deps.py stacks --all
    py -3 tools\fetch\fetch_deps.py bundle
  Then unzip on the VM and re-run: scripts/install-runtimes.sh --vendor
EOF
        return 1
    fi

    as_root install -d -o "$(id -u)" -g "$(id -g)" "$ARENA_STACK_DIR" 2>/dev/null \
        || as_root install -d "$ARENA_STACK_DIR"
    as_root install -d "$ARENA_BIN_LINK_DIR"

    local found=0 rc=0
    # Go
    if ls "$VENDOR_STACK_DIR"/go/go*.linux-amd64.tar.gz >/dev/null 2>&1; then
        rc=0; unpack_stack_dir "$VENDOR_STACK_DIR/go" "$ARENA_STACK_DIR/go" "bin/go" "Go" || rc=$?
        if [ "$rc" = "0" ] || [ "$rc" = "10" ]; then
            if [ -x "$ARENA_STACK_DIR/go/bin/go" ]; then
                as_root ln -sf "$ARENA_STACK_DIR/go/bin/go" "$ARENA_BIN_LINK_DIR/go"
                [ -x "$ARENA_STACK_DIR/go/bin/gofmt" ] && as_root ln -sf "$ARENA_STACK_DIR/go/bin/gofmt" "$ARENA_BIN_LINK_DIR/gofmt"
                ok "go -> $ARENA_STACK_DIR/go/bin/go ($("$ARENA_STACK_DIR/go/bin/go" version))"
                found=1
            else
                warn "no bin/go found after unpacking"
            fi
        fi
    fi

    # JDK (.tar.gz, .zip, or split .zip.001..00N)
    if [ -d "$VENDOR_STACK_DIR/jdk" ]; then
        rc=0; unpack_stack_dir "$VENDOR_STACK_DIR/jdk" "$ARENA_STACK_DIR/jdk" "bin/java" "JDK" || rc=$?
        if [ "$rc" = "0" ] || [ "$rc" = "10" ]; then
            for tool in java javac jar javadoc javap jcmd jshell keytool; do
                [ -x "$ARENA_STACK_DIR/jdk/bin/$tool" ] && as_root ln -sf "$ARENA_STACK_DIR/jdk/bin/$tool" "$ARENA_BIN_LINK_DIR/$tool"
            done
            if [ -x "$ARENA_STACK_DIR/jdk/bin/javac" ]; then
                ok "javac -> $ARENA_STACK_DIR/jdk/bin ($("$ARENA_STACK_DIR/jdk/bin/javac" -version 2>&1))"
            else
                warn "archive has no javac (JRE only?)"
            fi
            found=1
        fi
    fi

    # Ghidra (.zip, split .zip.001..00N, or .tar.gz)
    if [ -d "$VENDOR_STACK_DIR/ghidra" ]; then
        rc=0; unpack_stack_dir "$VENDOR_STACK_DIR/ghidra" "$ARENA_STACK_DIR/ghidra" "support/analyzeHeadless" "Ghidra" || rc=$?
        if [ "$rc" = "0" ] || [ "$rc" = "10" ]; then
            patch_ghidra_launch_fallback "$ARENA_STACK_DIR/ghidra/support/launch.sh"
            [ -x "$ARENA_STACK_DIR/ghidra/ghidraRun" ] && as_root ln -sf "$ARENA_STACK_DIR/ghidra/ghidraRun" "$ARENA_BIN_LINK_DIR/ghidraRun"
            [ -x "$ARENA_STACK_DIR/ghidra/support/analyzeHeadless" ] && as_root ln -sf "$ARENA_STACK_DIR/ghidra/support/analyzeHeadless" "$ARENA_BIN_LINK_DIR/analyzeHeadless"
            configure_ghidra_java_runtime "$ARENA_STACK_DIR/ghidra"
            setup_pyghidra "$ARENA_STACK_DIR/ghidra"
            local gver=""
            [ -f "$ARENA_STACK_DIR/ghidra/Ghidra/application.properties" ] && gver="$(awk -F= '/^application\.version=/{print $2; exit}' "$ARENA_STACK_DIR/ghidra/Ghidra/application.properties")"
            local gmin=""
            [ -f "$ARENA_STACK_DIR/ghidra/Ghidra/application.properties" ] && gmin="$(awk -F= '/^application\.java\.min=/{print $2; exit}' "$ARENA_STACK_DIR/ghidra/Ghidra/application.properties")"
            ok "ghidra ${gver:-installed} -> $ARENA_STACK_DIR/ghidra (linked analyzeHeadless, ghidraRun)"
            if [ -n "$gmin" ] && [ "$gmin" -ge 25 ] 2>/dev/null && ! has_java25_jdk && [ ! -x "$ARENA_PREFIX/jdk/bin/java" ]; then
                warn "Ghidra $gver requires Java $gmin+; install Java 25 JRE via: scripts/install-runtimes.sh --pypi jre"
            fi
            found=1
        fi
    fi

    # .NET
    if ls "$VENDOR_STACK_DIR"/dotnet/*.tar.gz >/dev/null 2>&1; then
        rc=0; unpack_stack_dir "$VENDOR_STACK_DIR/dotnet" "$ARENA_STACK_DIR/dotnet" "dotnet" ".NET SDK" || rc=$?
        if { [ "$rc" = "0" ] || [ "$rc" = "10" ]; } && [ -x "$ARENA_STACK_DIR/dotnet/dotnet" ]; then
            as_root ln -sf "$ARENA_STACK_DIR/dotnet/dotnet" "$ARENA_BIN_LINK_DIR/dotnet"
            ok "dotnet $("$ARENA_STACK_DIR/dotnet/dotnet" --version 2>&1 | head -n1)"
            found=1
        fi
    fi

    # PHP (shivammathur/php-builder ships php_<ver>+debian12.tar.zst)
    if ls "$VENDOR_STACK_DIR"/php/*.tar.zst >/dev/null 2>&1 || ls "$VENDOR_STACK_DIR"/php/*.tar.gz >/dev/null 2>&1; then
        rc=0; unpack_stack_dir "$VENDOR_STACK_DIR/php" "$ARENA_STACK_DIR/php" "bin/php" "PHP" || rc=$?
        if [ "$rc" = "0" ] || [ "$rc" = "10" ]; then
            local phpbin
            phpbin="$(find "$ARENA_STACK_DIR/php" -maxdepth 4 -type f -name 'php*' -perm -u+x \
                      ! -name '*.so' | head -n1)"
            if [ -n "$phpbin" ]; then
                as_root ln -sf "$phpbin" "$ARENA_BIN_LINK_DIR/php"
                ok "php $("$phpbin" -v 2>&1 | head -n1)"
                found=1
            else
                warn "no php binary found after unpacking"
            fi
        fi
    fi

    # static debug tools (optional: `debs --profile debug` is the reliable route)
    if [ -d "$VENDOR_STACK_DIR/debug" ] && [ -n "$(find "$VENDOR_STACK_DIR/debug" -maxdepth 1 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ]; then
        head1 "Debug tools"
        mkdir -p "$ARENA_STACK_DIR/debug"
        for archive in "$VENDOR_STACK_DIR"/debug/*.tar.gz; do
            [ -e "$archive" ] || continue
            tar xzf "$archive" -C "$ARENA_STACK_DIR/debug" 2>/dev/null || true
        done
        local gdb; gdb="$(find "$ARENA_STACK_DIR/debug" -maxdepth 3 -type f -name gdb -perm -u+x | head -n1)"
        [ -n "$gdb" ] && { as_root ln -sf "$gdb" "$ARENA_BIN_LINK_DIR/gdb"; ok "gdb $("$gdb" --version | head -n1)"; found=1; }
    fi

    # single-binary dev tools
    if [ -d "$VENDOR_STACK_DIR/devtools" ] && [ -n "$(find "$VENDOR_STACK_DIR/devtools" -maxdepth 1 -type f ! -name '.gitkeep' ! -name '*.md' -print -quit 2>/dev/null)" ]; then
        head1 "Dev tools"
        mkdir -p "$ARENA_STACK_DIR/devtools"
        for file in "$VENDOR_STACK_DIR"/devtools/*; do
            [ -f "$file" ] || continue
            local name; name="$(basename "$file")"
            case "$name" in
                .gitkeep|*.md) continue ;;
                *.tar.gz)
                    tar xzf "$file" -C "$ARENA_STACK_DIR/devtools" 2>/dev/null || true ;;
                *)
                    cp "$file" "$ARENA_STACK_DIR/devtools/$name" && chmod +x "$ARENA_STACK_DIR/devtools/$name" ;;
            esac
        done
        # flatten nested directories (ripgrep/fzf/gh ship one dir deep)
        find "$ARENA_STACK_DIR/devtools" -mindepth 2 -maxdepth 3 -type f -perm -u+x \
            -exec cp {} "$ARENA_STACK_DIR/devtools/" \; 2>/dev/null || true
        for name in jq rg fzf gh yq; do
            local bin; bin="$(find "$ARENA_STACK_DIR/devtools" -maxdepth 3 -type f -name "$name" -perm -u+x | head -n1)"
            [ -n "$bin" ] && { as_root ln -sf "$bin" "$ARENA_BIN_LINK_DIR/$name"; ok "$name installed"; found=1; }
        done
    fi

    [ "$found" = "1" ] || { warn "no recognised archives in $VENDOR_STACK_DIR"; return 1; }

    head1 "Use it"
    cat <<EOF
  source $ARENA_PREFIX/env.sh     # PATH, JAVA_HOME, GHIDRA_INSTALL_DIR, GOPROXY=direct, ...
  go version && go run .          # modules resolve through git (GOPROXY=direct)
  javac -version && java -version
  analyzeHeadless -help           # Ghidra headless analyzer (uses Java 25+ if available)
EOF
}

[ "$DO_PYPI" = "1" ]   && install_pypi "$PYPI_SET"
[ "$DO_VENDOR" = "1" ] && install_vendor
exit 0
