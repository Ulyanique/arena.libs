#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# resources.sh - what this machine actually gives you.
#
# Prints the CPU, RAM, disk, GPU, virtualization and ulimit facts for the
# arena.ai VM in one screen, so "can this run here?" has a measured answer and
# docs/limits.md can be re-checked instead of trusted.
#
#   scripts/resources.sh            human readable
#   scripts/resources.sh --json     machine readable (for tooling/CI)
#   scripts/resources.sh --net      also probe a few hosts (slower, ~10 s)
#   scripts/resources.sh --bench    also run a small CPU/disk benchmark
#
# Read-only apart from --bench (which writes one file under $TMPDIR).
# ---------------------------------------------------------------------------
set -uo pipefail

JSON=0
NET=0
BENCH=0
for arg in "$@"; do
    case "$arg" in
        --json) JSON=1 ;;
        --net) NET=1 ;;
        --bench) BENCH=1 ;;
        -h|--help)
            sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "unknown argument: $arg (try --help)" >&2; exit 2 ;;
    esac
done

# ------------------------------------------------------------------ helpers --
have() { command -v "$1" >/dev/null 2>&1; }

mb() {              # kb -> "1234 MB"
    local kb="${1:-0}"
    printf '%d MB' $(( kb / 1024 ))
}

gb1() {             # 1k-block count -> "12.3 GB"
    awk -v k="${1:-0}" 'BEGIN{printf "%.1f GB", k/1048576}'
}

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# -------------------------------------------------------------------- facts --
CPU_CORES=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 0)
CPU_MODEL=$(awk -F: '/model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null)
[ -n "$CPU_MODEL" ] || CPU_MODEL=$(awk -F: '/^Model/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null)
CPU_MHZ=$(awk -F: '/cpu MHz/ {gsub(/^[ \t]+/, "", $2); printf "%.2f", $2; exit}' /proc/cpuinfo 2>/dev/null)
# "Xeon(R) CPU @ 2.60GHz" already states the clock - do not repeat it.
CPU_MODEL=${CPU_MODEL%% @ *}
CPU_FLAGS=""
for flag in avx avx2 avx512f fma aes sse4_2; do
    if grep -qw "$flag" /proc/cpuinfo 2>/dev/null; then
        CPU_FLAGS="${CPU_FLAGS}${CPU_FLAGS:+ }${flag}"
    fi
done

meminfo() { awk -v k="$1" '$1 == k":" {print $2; exit}' /proc/meminfo 2>/dev/null; }
MEM_TOTAL=$(meminfo MemTotal); MEM_TOTAL=${MEM_TOTAL:-0}
MEM_AVAIL=$(meminfo MemAvailable); MEM_AVAIL=${MEM_AVAIL:-0}
SWAP_TOTAL=$(meminfo SwapTotal); SWAP_TOTAL=${SWAP_TOTAL:-0}

read -r DISK_TOTAL DISK_USED DISK_AVAIL DISK_MOUNT DISK_FS < <(
    df -Pk / 2>/dev/null | awk 'NR==2 {print $2, $3, $4, $6, $1}'
)
DISK_TOTAL=${DISK_TOTAL:-0}; DISK_USED=${DISK_USED:-0}; DISK_AVAIL=${DISK_AVAIL:-0}
DISK_MOUNT=${DISK_MOUNT:-/}; DISK_FS=${DISK_FS:-unknown}
DISK_TYPE=$(findmnt -no FSTYPE / 2>/dev/null || echo "unknown")

read -r SHM_TOTAL _ _ _ _ < <(df -Pk /dev/shm 2>/dev/null | awk 'NR==2 {print $2, $3, $4, $5, $6}')
SHM_TOTAL=${SHM_TOTAL:-0}

GPU_DEV="no"; [ -e /dev/dri ] && GPU_DEV="yes"
GPU_CARDS=""
if [ -d /dev/dri ]; then
    GPU_CARDS=$(ls /dev/dri 2>/dev/null | tr '\n' ' ')
fi
GPU_NVIDIA="no"; have nvidia-smi && GPU_NVIDIA="yes"
GL_RENDERER=$(glxinfo -B 2>/dev/null | awk -F: '/OpenGL renderer string/ {gsub(/^[ \t]+/, "", $2); print $2; exit}')
[ -n "$GL_RENDERER" ] || GL_RENDERER="no display running (Mesa llvmpipe software rendering)"

KVM="no"; [ -e /dev/kvm ] && KVM="yes"
DOCKER_SOCK="no"; [ -S /var/run/docker.sock ] && DOCKER_SOCK="yes"
DOCKER_BIN="no"; have docker && DOCKER_BIN="yes"
PODMAN_BIN="no"; have podman && PODMAN_BIN="yes"

PID1=$(ps -p 1 -o comm= 2>/dev/null | tr -d ' ')
[ -n "$PID1" ] || PID1="unknown"
IN_CONTAINER="no"; [ -e /.dockerenv ] && IN_CONTAINER="yes"

SUDO="no"; sudo -n true 2>/dev/null && SUDO="yes"

NOFILE_SOFT=$(ulimit -Sn 2>/dev/null || echo "?"); NOFILE_HARD=$(ulimit -Hn 2>/dev/null || echo "?")
NPROC_LIMIT=$(ulimit -Su 2>/dev/null || echo "?")
MEMLOCK=$(ulimit -l 2>/dev/null || echo "?")
STACK=$(ulimit -s 2>/dev/null || echo "?")

KERNEL=$(uname -r 2>/dev/null || echo "unknown")
ARCH=$(uname -m 2>/dev/null || echo "unknown")
OS=$( (. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME") || echo "unknown" )
NOW=$(date -u '+%Y-%m-%dT%H:%M:%SZ')

PY_ENCODING="n/a"
have python3 && PY_ENCODING=$(python3 -c 'import sys,locale;print((sys.stdout.encoding or "?"), locale.getpreferredencoding())' 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
[ -n "$PY_ENCODING" ] || PY_ENCODING="n/a"

# ------------------------------------------------------------------- report --
if [ "$JSON" = "1" ]; then
    cat <<JSON
{
  "measured_at": "$NOW",
  "os": "$(json_escape "$OS")",
  "kernel": "$KERNEL",
  "arch": "$ARCH",
  "cpu": {
    "cores": $CPU_CORES,
    "model": "$(json_escape "$CPU_MODEL")",
    "mhz": "${CPU_MHZ:-0}",
    "flags": "$CPU_FLAGS"
  },
  "memory": {
    "total_kb": $MEM_TOTAL,
    "available_kb": $MEM_AVAIL,
    "swap_kb": $SWAP_TOTAL
  },
  "disk": {
    "mount": "$DISK_MOUNT",
    "filesystem": "$DISK_FS",
    "type": "$DISK_TYPE",
    "total_kb": $DISK_TOTAL,
    "used_kb": $DISK_USED,
    "avail_kb": $DISK_AVAIL
  },
  "dev_shm_kb": $SHM_TOTAL,
  "gpu": {
    "dri_device": "$GPU_DEV",
    "cards": "$(json_escape "$GPU_CARDS")",
    "nvidia_smi": "$GPU_NVIDIA",
    "gl_renderer": "$(json_escape "$GL_RENDERER")"
  },
  "virtualization": {
    "kvm": "$KVM",
    "docker_socket": "$DOCKER_SOCK",
    "docker_binary": "$DOCKER_BIN",
    "podman_binary": "$PODMAN_BIN",
    "in_container": "$IN_CONTAINER",
    "pid1": "$PID1"
  },
  "privileges": {
    "uid": $(id -u),
    "sudo_passwordless": "$SUDO",
    "nofile_soft": $NOFILE_SOFT,
    "nofile_hard": $NOFILE_HARD,
    "max_user_processes": $NPROC_LIMIT,
    "max_locked_memory_kb": $MEMLOCK,
    "stack_kb": $STACK
  },
  "python_encoding": "$(json_escape "$PY_ENCODING")"
}
JSON
    exit 0
fi

echo
echo "arena.ai VM - measured resources ($NOW)"
echo "=========================================================================="
printf '  os              %s (%s, %s)\n' "$OS" "$KERNEL" "$ARCH"
printf '  cpu             %s vCPU  %s @ %s MHz\n' "$CPU_CORES" "${CPU_MODEL:-unknown}" "${CPU_MHZ:-?}"
printf '  cpu flags       %s\n' "${CPU_FLAGS:-none of avx/avx2/avx512f/fma/aes/sse4_2}"
printf '  memory          %s total, %s available, swap %s\n' \
    "$(mb "$MEM_TOTAL")" "$(mb "$MEM_AVAIL")" "$(mb "$SWAP_TOTAL")"
printf '  disk            %s of %s used (%s free) on %s [%s]\n' \
    "$(gb1 "$DISK_USED")" "$(gb1 "$DISK_TOTAL")" "$(gb1 "$DISK_AVAIL")" "$DISK_MOUNT" "$DISK_TYPE"
printf '  /dev/shm        %s\n' "$(mb "$SHM_TOTAL")"
printf '  gpu             /dev/dri: %s%s   nvidia-smi: %s\n' "$GPU_DEV" \
    "${GPU_CARDS:+ ($GPU_CARDS)}" "$GPU_NVIDIA"
printf '  opengl renderer %s\n' "$GL_RENDERER"
printf '  /dev/kvm        %s\n' "$KVM"
printf '  containers      docker socket: %s, docker: %s, podman: %s, in container: %s\n' \
    "$DOCKER_SOCK" "$DOCKER_BIN" "$PODMAN_BIN" "$IN_CONTAINER"
printf '  init            %s\n' "$PID1"
printf '  privileges      uid %s, passwordless sudo: %s\n' "$(id -u)" "$SUDO"
printf '  ulimits         nofile %s/%s, max processes %s, locked memory %s KB, stack %s KB\n' \
    "$NOFILE_SOFT" "$NOFILE_HARD" "$NPROC_LIMIT" "$MEMLOCK" "$STACK"
printf '  python encoding %s\n' "$PY_ENCODING"
echo "--------------------------------------------------------------------------"
printf '  verdict         %s vCPU, %s RAM, %s free disk, %s\n' "$CPU_CORES" \
    "$(mb "$MEM_TOTAL")" "$(gb1 "$DISK_AVAIL")" \
    "$( [ "$GPU_DEV" = "yes" ] && echo "GPU present" || echo "no GPU (software rendering only)" )"
echo "  docs            docs/limits.md explains what none of this can be fixed by"
echo "                  downloading, and what can (swap, ulimits, /dev/shm)."
echo

# -------------------------------------------------------------------- probes --
if [ "$NET" = "1" ]; then
    echo "network (allow-listed hosts only)"
    for url in https://pypi.org/simple/ https://registry.npmjs.org/ \
               https://api.github.com/ https://codeload.github.com/; do
        code=$(curl -sS -m 8 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null)
        printf '  %-32s %s\n' "$url" "${code:-unreachable}"
    done
    echo
fi

if [ "$BENCH" = "1" ]; then
    echo "benchmark"
    tmp=$(mktemp -d 2>/dev/null || echo /tmp)
    if have python3; then
        python3 - "$tmp" <<'PY'
import subprocess, sys, time, os, shutil
tmp = sys.argv[1]
# single-core arithmetic + allocation
t = time.time()
total = 0
for i in range(3_000_000):
    total += i * i % 7
print("  cpu     3M loop            %.2fs" % (time.time() - t))
# parallel: how much does the 2nd core help
t = time.time()
procs = [subprocess.Popen([sys.executable, "-c",
         "s=0\nfor i in range(1500000):\n s+=i*i%7"]) for _ in range(2)]
for p in procs:
    p.wait()
print("  cpu     2x1.5M loop par    %.2fs (2 cores)" % (time.time() - t))
# disk write speed
path = os.path.join(tmp, "bench.bin")
t = time.time()
with open(path, "wb") as fh:
    chunk = b"0" * (1 << 20)
    for _ in range(512):
        fh.write(chunk)
    fh.flush()
    os.fsync(fh.fileno())
size = os.path.getsize(path)
dt = time.time() - t
print("  disk    512 MB write       %.2fs -> %.0f MB/s" % (dt, size / dt / (1 << 20)))
os.remove(path)
PY
    else
        echo "  python3 missing - skipped"
    fi
    echo
fi
