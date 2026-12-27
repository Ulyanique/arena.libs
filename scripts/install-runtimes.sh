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
#   --vendor   archives dropped into vendor/stacks/ by the Windows fetcher:
#                go/  jdk/  dotnet/  php/  debug/  devtools/
#              (GitHub release assets and the Go/Microsoft CDNs are blocked on
#               the VM, so these have to be carried over.)
#
#   scripts/install-runtimes.sh --pypi all
#   scripts/install-runtimes.sh --vendor
#   scripts/install-runtimes.sh --list
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

DO_PYPI=0
DO_VENDOR=0
LIST=0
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
        --list)   LIST=1; shift ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ "$LIST" = "0" ] && [ "$DO_PYPI" = "0" ] && [ "$DO_VENDOR" = "0" ] && {
    cat >&2 <<EOF
usage: install-runtimes.sh --pypi [go|jre|uv|all] | --vendor | --list

  --pypi     install runtimes that live inside PyPI wheels (works offline-of-apt)
  --vendor   install archives from vendor/stacks/ (see tools/fetch/README.md)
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
    head1 "Runtimes that must be carried over (vendor/stacks/)"
    if [ -d "$VENDOR_STACK_DIR" ] && [ -n "$(ls -A "$VENDOR_STACK_DIR" 2>/dev/null)" ]; then
        find "$VENDOR_STACK_DIR" -mindepth 1 -maxdepth 2 -printf '  %p\n' 2>/dev/null | sed "s|$VENDOR_STACK_DIR|<vendor/stacks>|"
    else
        cat <<'EOF'
  <vendor/stacks>/go        go1.x.linux-amd64.tar.gz          (go.dev)
  <vendor/stacks>/jdk       OpenJDK*temurin*jdk*tar.gz        (adoptium GitHub release)
  <vendor/stacks>/dotnet    dotnet-install.sh + packages      (dotnet.microsoft.com)
  <vendor/stacks>/php       php-*-cli-linux-x86_64.tar.gz     (static-php-cli release)
  <vendor/stacks>/debug     gdb-linux-x86_64.tar.gz           (static gdb)
  <vendor/stacks>/devtools  jq, ripgrep, fzf, gh, yq          (single static binaries)

  Get them on Windows:  py -3 tools\fetch\fetch_deps.py stacks --name go
                        py -3 tools\fetch\fetch_deps.py stacks --all
EOF
    fi
    head1 "Already installed here"
    for bin in go java javac uv zig dotnet php gdb jq rg fzf gh; do
        if have "$bin"; then printf '  %-8s %s\n' "$bin" "$(command -v "$bin")"; fi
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

    # jdk4py keeps the JRE inside site-packages
    local jre
    jre="$(find "$RUNTIME_VENV" -maxdepth 6 -type d -name 'java-runtime' 2>/dev/null | head -n1)"
    if [ -n "$jre" ]; then
        as_root ln -sfn "$jre" "$ARENA_PREFIX/jdk"
        for tool in java jshell keytool; do
            [ -x "$jre/bin/$tool" ] && as_root ln -sf "$jre/bin/$tool" "$ARENA_BIN_LINK_DIR/$tool"
        done
        ok "JAVA_HOME candidate: $ARENA_PREFIX/jdk -> $jre (linked java)"
        if [ ! -x "$jre/bin/javac" ]; then
            warn "this JRE has no javac - compile Java with vendor/stacks/jdk (scripts/install-runtimes.sh --vendor)"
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

# --- vendor/stacks ----------------------------------------------------------
install_vendor() {
    if [ ! -d "$VENDOR_STACK_DIR" ] || [ -z "$(ls -A "$VENDOR_STACK_DIR" 2>/dev/null)" ]; then
        warn "vendor/stacks/ is empty - nothing to install"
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

    local found=0
    # Go
    if ls "$VENDOR_STACK_DIR"/go/go*.linux-amd64.tar.gz >/dev/null 2>&1; then
        local archive; archive="$(ls "$VENDOR_STACK_DIR"/go/go*.linux-amd64.tar.gz | head -n1)"
        head1 "Go ($(basename "$archive"))"
        rm -rf "$ARENA_STACK_DIR/go"
        mkdir -p "$ARENA_STACK_DIR"
        tar xzf "$archive" -C "$ARENA_STACK_DIR"
        # the official tarball unpacks to go/bin/go; do not assume it
        local gobin
        gobin="$(find "$ARENA_STACK_DIR" -maxdepth 4 -type f -path '*/bin/go' -perm -u+x | head -n1)"
        if [ -n "$gobin" ]; then
            as_root ln -sf "$gobin" "$ARENA_BIN_LINK_DIR/go"
            ok "go -> $gobin ($("$gobin" version))"
            found=1
        else
            warn "no bin/go found after unpacking $archive"
        fi
    fi

    # JDK
    if ls "$VENDOR_STACK_DIR"/jdk/*.tar.gz >/dev/null 2>&1; then
        local archive; archive="$(ls "$VENDOR_STACK_DIR"/jdk/*.tar.gz | head -n1)"
        head1 "JDK ($(basename "$archive"))"
        rm -rf "$ARENA_STACK_DIR/jdk"
        mkdir -p "$ARENA_STACK_DIR/jdk"
        tar xzf "$archive" -C "$ARENA_STACK_DIR/jdk" --strip-components=1
        for tool in java javac jar jshell; do
            [ -x "$ARENA_STACK_DIR/jdk/bin/$tool" ] && as_root ln -sf "$ARENA_STACK_DIR/jdk/bin/$tool" "$ARENA_BIN_LINK_DIR/$tool"
        done
        if [ -x "$ARENA_STACK_DIR/jdk/bin/javac" ]; then
            ok "javac -> $ARENA_STACK_DIR/jdk/bin ($("$ARENA_STACK_DIR/jdk/bin/javac" -version 2>&1))"
        else
            warn "archive has no javac (JRE only?)"
        fi
        found=1
    fi

    # .NET
    if ls "$VENDOR_STACK_DIR"/dotnet/*.tar.gz >/dev/null 2>&1; then
        head1 ".NET SDK"
        rm -rf "$ARENA_STACK_DIR/dotnet"
        mkdir -p "$ARENA_STACK_DIR/dotnet"
        tar xzf "$(ls "$VENDOR_STACK_DIR"/dotnet/*.tar.gz | head -n1)" \
            -C "$ARENA_STACK_DIR/dotnet" --strip-components=1
        if [ -x "$ARENA_STACK_DIR/dotnet/dotnet" ]; then
            ok "dotnet $("$ARENA_STACK_DIR/dotnet/dotnet" --version 2>&1 | head -n1)"
            found=1
        fi
    fi

    # PHP (shivammathur/php-builder ships php_<ver>+debian12.tar.zst)
    local php_archive=""
    for candidate in "$VENDOR_STACK_DIR"/php/*.tar.zst "$VENDOR_STACK_DIR"/php/*.tar.gz; do
        [ -e "$candidate" ] && { php_archive="$candidate"; break; }
    done
    if [ -n "$php_archive" ]; then
        head1 "PHP ($(basename "$php_archive"))"
        rm -rf "$ARENA_STACK_DIR/php"
        mkdir -p "$ARENA_STACK_DIR/php"
        case "$php_archive" in
            *.tar.zst)
                # no zstd binary in the base image: libzstd through ctypes
                python3 "$REPO_ROOT/tools/zstd_decompress.py" "$php_archive" \
                    "$ARENA_STATE_DIR/php.tar" || die "zstd decompression failed"
                tar xf "$ARENA_STATE_DIR/php.tar" -C "$ARENA_STACK_DIR/php"
                rm -f "$ARENA_STATE_DIR/php.tar" ;;
            *)
                tar xzf "$php_archive" -C "$ARENA_STACK_DIR/php" ;;
        esac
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

    # static debug tools (optional: `debs --profile debug` is the reliable route)
    if [ -d "$VENDOR_STACK_DIR/debug" ] && [ -n "$(ls -A "$VENDOR_STACK_DIR/debug" 2>/dev/null)" ]; then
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
    if [ -d "$VENDOR_STACK_DIR/devtools" ]; then
        head1 "Dev tools"
        mkdir -p "$ARENA_STACK_DIR/devtools"
        for file in "$VENDOR_STACK_DIR"/devtools/*; do
            [ -f "$file" ] || continue
            local name; name="$(basename "$file")"
            case "$name" in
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
  source $ARENA_PREFIX/env.sh     # PATH, JAVA_HOME, GOPROXY=direct, ...
  go version && go run .          # modules resolve through git (GOPROXY=direct)
  javac -version && java -version
EOF
}

[ "$DO_PYPI" = "1" ]   && install_pypi "$PYPI_SET"
[ "$DO_VENDOR" = "1" ] && install_vendor
exit 0
