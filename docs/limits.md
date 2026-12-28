# VM limits — what no download can fix

This repository is about *fetching* what the VM cannot reach. Hardware and
sandbox limits are a different class of problem: a bundle can bring in a JDK,
but it cannot bring in a GPU. This page records what the machine actually gives
you, measured rather than assumed, and separates

- **hard limits** — no amount of vendoring helps, the workload has to be
  redesigned;
- **soft limits** — real, but fixable in the VM (swap, ulimits, flags).

Numbers below were measured on **2026-12-27** with `scripts/resources.sh` on a
freshly provisioned VM (Debian 12, kernel 6.1, `sudo` + PyPI/npm/GitHub
reachable, ~2.6 GB of toolchains installed). Re-run the script to refresh them;
if a value changed, update this file in the same commit.

```
$ scripts/resources.sh
arena.ai VM - measured resources (2026-12-27T18:58:57Z)
==========================================================================
  os              Debian GNU/Linux 12 (bookworm) (6.1.158+, x86_64)
  cpu             2 vCPU  Intel(R) Xeon(R) Processor @ 2600.01 MHz
  cpu flags       avx avx2 avx512f fma aes sse4_2
  memory          3939 MB total, 3563 MB available, swap 0 MB
  disk            9.4 GB of 20.3 GB used (10.6 GB free) on / [ext4]
  /dev/shm        1969 MB
  gpu             /dev/dri: no   nvidia-smi: no
  opengl renderer no display running (Mesa llvmpipe software rendering)
  /dev/kvm        no
  containers      docker socket: no, docker: no, podman: no, in container: no
  init            systemd
  privileges      uid 1001, passwordless sudo: yes
  ulimits         nofile 1024/524288, max processes 15734, locked memory 8192 KB, stack 8192 KB
  python encoding utf-8 utf-8
--------------------------------------------------------------------------
  verdict         2 vCPU, 3939 MB RAM, 10.6 GB free disk, no GPU (software rendering only)
```

## 1. The budget

| Resource | Measured | Practical meaning |
|---|---|---|
| CPU | **2 vCPU**, Xeon @ 2.6 GHz, AVX2 + AVX-512, AES-NI | a build is ~2× slower than on a 4-core laptop; `-j4` buys nothing |
| RAM | **3.9 GB** total (~3.5 GB available), **no swap by default** | one LLVM/C++ link job or one 3 GB model is the ceiling; three services fit, ten do not |
| Disk | **20.3 GB** root, ~10.6 GB free after provisioning | the OS base takes 3 GB, toolchains 2.6 GB, a bundle 236 MB — a 5 GB dataset does not fit |
| `/dev/shm` | **1969 MB** | enough for Chromium/Postgres defaults |
| GPU | **none** — no `/dev/dri`, no `nvidia-smi`, no CUDA/ROCm | rendering is Mesa **llvmpipe** (CPU), WebGL is SwiftShader |
| Virtualization | **no `/dev/kvm`** | no nested VMs, no Android emulator, no Firecracker |
| Containers | no `docker`/`podman`, **no `/var/run/docker.sock`** | image builds and compose files are out |
| Devices | no `/dev/snd`, no `/dev/video0`; `/dev/fuse`, `/dev/loop0`, `/dev/net/tun`, user namespaces **present** | no audio/video capture; FUSE and loop mounts are possible |
| Privileges | uid 1001 + **passwordless sudo** (root), capabilities via sudo | everything on the box is yours — it is the box that is small |
| ulimits | nofile **1024** soft / 524288 hard, 15734 processes, 8 MB locked memory | a browser or a 500-file project can hit the 1024 fd default |
| Clock/locale | UTC, `LANG` empty, Python UTF-8 | C programs using `setlocale` see the C locale |

Measured throughput (for planning transfers, not for benchmarking the host):

| Operation | Speed |
|---|---|
| disk write (`dd` 512 MB fsync) | ~530 MB/s |
| `registry.npmjs.org` download | ~2.1 MB/s |
| `codeload.github.com` tarball | ~0.4 MB/s |

## 2. Hard limits

These stay true no matter what you install, vendor or configure.

### 2.1 No GPU

There is no `/dev/dri`, no NVIDIA driver and no CUDA/ROCm runtime, and nothing
from PyPI can create one. Concretely:

- **CUDA/ROCm builds of PyTorch, JAX, vLLM, whisper.cpp-gpu** fail at device
  init. `pip install torch` **does** install from PyPI, but it resolves to the
  CUDA-enabled wheel: ~2.5 GB, a dozen `nvidia-*` packages, and
  `torch.cuda.is_available()` still returns `False`. The CPU-only wheel lives on
  `download.pytorch.org`, which is **blocked**, so it has to arrive in a bundle
  (`fetch_deps.py url …`). Realistic CPU targets: numpy/scipy/scikit-learn,
  onnxruntime, llama.cpp with `-march=native`.
- **WebGL/WebGPU** work only through SwiftShader (CPU). Fine for correctness
  checks and screenshots, hopeless for frame-rate measurements.
- **OpenGL** works through llvmpipe: GL 4.5 compatibility, shaders compile, but
  a 1080p scene that renders at 300 fps on a GPU can sit at 5–20 fps here.
- Anything phrased as "train", "fine-tune", "render a frame in <1 s" or
  "capture at 60 fps" is out of scope. Small CPU inference (llama.cpp with
  AVX2, ONNX Runtime CPU, scikit-learn) is realistic.

### 2.2 No nested virtualization

`/dev/kvm` does not exist, so `/dev/kvm`-dependent tools cannot work even with
root:

- Android emulator, KVM-based CI, Firecracker/gVisor, "run another arena VM
  inside this one" — all dead.
- `qemu-system-*` would have to run in TCG mode (no acceleration), and there is
  no qemu binary in the image anyway; `qemu-user` cross-arch execution is also
  absent.
- What is **not** blocked: our own virtual *display* (`Xvfb`), which is not
  virtualization but a userspace X server, and `chroot`/`unshare` sandboxes
  (user namespaces work).

### 2.3 No container engine

No `docker`, no `podman`, no socket. `docker build`, `docker compose`, testcontainers,
and anything that expects `/var/run/docker.sock` are unavailable, and a static
podman/buildah binary cannot be fetched either — release assets of those
projects live on `github.com/.../releases/download/…`, which redirects to a
blocked host (see [inventory.md](inventory.md)).

Closest legal substitutes, all awkward:

- `chroot` + the vendored `.deb` set for a fixed Debian 12 userland;
- `unshare --user --map-root-user --mount` for a namespaced sandbox (verified
  working);
- a separate process tree with `env -i` and its own `HOME`/`PATH`.

If a task says "docker", the answer is "no" and the plan should be rewritten —
not worked around for an hour.

### 2.4 2 vCPU and 3.9 GB RAM

The box is deliberately small. What breaks first:

| Workload | What happens | Do instead |
|---|---|---|
| `cargo build` on a big workspace | linker at `-j16` OOM-kills the session | `-j2`, `CARGO_PROFILE_DEV_DEBUG=0`, `split-debuginfo=unpacked` |
| C++ template-heavy build (LLVM, Chromium, Qt) | 30–90 min, then OOM at link | build only the pieces needed; `ld.lld`/`-gsplit-dwarf`; expect hours |
| `npm install` of a huge tree | several GB of `node_modules` | install what you need, `--omit=dev`, `rm -rf node_modules` afterwards |
| Postgres + Redis + JVM + Node together | swap thrash | start one service at a time; cap `shared_buffers`, `-Xmx512m` |
| A 4 GB model or dataset | cannot be held in RAM | stream it, subsample it, or move the work off the VM |

CPU *features* are not the problem — AVX2 and even AVX-512 are present, so
SIMD-heavy CPU code (numpy, llama.cpp, simdjson, ffmpeg) is fast per core; there
are just two cores.

### 2.5 ~20 GB disk, shared with everything

`/`, `/tmp`, `/opt/arena/libs`, `/usr/local` and your repository all live on the
same 20.3 GB filesystem (9.4 GB used on a provisioned box, ~10.6 GB free).

| Item | Size |
|---|---|
| Debian 12 base + packages | ~3 GB |
| `/opt/arena/libs` (rust 0.9 GB, pytools 0.6 GB, runtimes 0.4 GB, node 0.3 GB, cmake 0.2 GB, browser 0.1 GB) | ~2.6 GB |
| repository with `vendor/` (439 `.deb` + toolchains + Rust wheels + JDK 21/Ghidra 12.2 + crates) | ~1.4 GB (~1.9 GB with `.git`) |
| one `dist/arena-libs-bundle-*.zip` | ~236 MB |
| Rust toolchain wheels, if kept | ~283 MB |

So a full JDK (~0.3 GB) or .NET SDK (~1 GB) fits; a dataset, a model or a
conda-style environment stack does not. `make clean` drops build directories; delete `dist/` after transferring a
bundle (`dist/` is gitignored).

### 2.6 Files outside the repository do not survive

The workspace is snapshot-based: **only the repository directory is preserved**
between sessions. `/opt/arena/libs`, installed `.deb` files, `/usr/local/bin`
links, running processes and `/tmp` are recreated from scratch. Practical
consequences:

- every new session starts by re-running `sudo scripts/bootstrap.sh` (≈2 min,
  no network needed) and, if you need them, `sudo scripts/provision-online.sh`
  (Rust, Go, Node tools, Chromium; ≈10 min, network needed);
- never leave the only copy of an artefact in `/tmp` — put it in the repo (and
  keep it out of Git if it is large);
- `git status` is the source of truth for "what will still exist tomorrow".

### 2.7 The agent harness caps

Not properties of the machine, but they bound what an agent can do on it:

- a single foreground command is cut off after ~30 minutes — long builds, test
  suites and dev servers must be started as background processes and their logs
  read separately;
- outbound traffic is filtered to an allow-list (`pypi.org`,
  `registry.npmjs.org`, `github.com`, `api.github.com`, `codeload.github.com`) —
  see [inventory.md](inventory.md) for the measured list;
- a server is only reachable by the user through the preview proxy, and only if
  it binds `0.0.0.0`; the user's browser is not the VM, so page code must use
  relative URLs rather than `http://localhost:3000`;
- transport caps: **GitHub rejects any file over 100 MB**, and a bundle with the
  Rust wheels plus the extra `.deb` set is 500–600 MB, so it travels as
  `--split 95` parts that are joined on the VM; a release asset is useless in
  this direction anyway (§2.7).

### 2.8 No audio, no camera, no real display

`/dev/snd`, `/dev/video0`, `/dev/dri` and any physical framebuffer are absent.
Sounds and cameras cannot be captured or played; a GUI is only visible as
Xvfb pixels, obtained with `scripts/screenshot.sh` or
`scripts/browser.sh screenshot`. Keyboard/mouse input is synthetic
(`xdotool` is not installed by default; `python-xlib` from PyPI works).

## 3. Soft limits — fixable here

All of these were exercised on the VM.

| Limit | Fix | Command |
|---|---|---|
| no swap | add a swapfile (tested with 512 MB; disk-backed, so not free) | `sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile` |
| `nofile` 1024 | raise the soft limit (hard limit is 524288) | `ulimit -n 65535` before heavy jobs |
| 2 cores | keep parallelism honest | `MAKEFLAGS=-j2`, `CARGO_BUILD_JOBS=2`, `npm_config_jobs=2`, `GOFLAGS=-p=2` |
| big `node_modules`/`target` | clean | `make clean`, `rm -rf dist/` |
| `/dev/shm` too small for a job | mount a bigger tmpfs (root) or avoid shm | `sudo mount -t tmpfs -o size=4g tmpfs /mnt/shm`; Chromium: `--disable-dev-shm-usage` |
| long jobs | run in the background, log to a file | `nohup ./job >/tmp/job.log 2>&1 &`, or the harness process tools |
| C locale | export a UTF-8 locale | `export LANG=C.UTF-8 LC_ALL=C.UTF-8` |
| GPU-less ML | CPU wheels | `pip install numpy scipy scikit-learn onnxruntime`; `llama.cpp` builds fine with `-march=native` (AVX-512 present) |
| no display | Xvfb + llvmpipe (already provisioned) | `scripts/display.sh start`, `scripts/run-in-display.sh` |
| lean bundle arrived, but the VM turned out to have no egress | the bundle omits the Rust wheels (282 MB) because PyPI is normally reachable | fetch again without `--lean` (`-Full` in the .ps1), or scp the wheels into `vendor/toolchains/rust-pypi/` |
| no browser | headless Chromium from npm (already provisioned) | `scripts/browser.sh screenshot <url>` |

## 4. "Can I run X here?"

| Task | Verdict | Notes |
|---|---|---|
| C, C++, Rust, Go, Zig, Node builds | **yes** | keep `-j2`; big C++ is slow but works |
| Python with numpy/scipy/pandas | **yes** | 3.9 GB RAM is the limit, not the CPU |
| Native GUI (GTK/Qt/X11) | **yes** | on Xvfb + llvmpipe, screenshots available |
| Web UI development and E2E checks | **yes** | headless Chromium, `scripts/browser.sh check` |
| Serving an app to the user | **yes** | bind `0.0.0.0`, preview proxy on the mapped port |
| Postgres/Redis/SQLite | **yes** | one at a time, small caches; SQLite is the safe default |
| Docker / compose / testcontainers | **no** | no engine, no socket, no KVM |
| Android emulator, nested VM, KVM CI | **no** | no `/dev/kvm` |
| CUDA/ROCm training, fine-tuning | **no** | no GPU |
| Large-model inference (>4 GB) | **no** | RAM; small CPU inference is fine |
| Video encoding (ffmpeg) | **mostly yes** | CPU-only (no NVENC); 2 cores make it slow |
| Audio/camera capture | **no** | no such devices |
| 60 fps graphics benchmarking | **no** | SwiftShader/llvmpipe are software renderers |
| Anything running >30 min in one command | **only in the background** | harness cap |

## 5. Keeping this page honest

```bash
scripts/resources.sh            # the table at the top
scripts/resources.sh --json     # same facts, for tooling or CI
scripts/resources.sh --net      # + allow-list probe
scripts/resources.sh --bench    # + CPU/disk benchmark
```

`scripts/doctor.sh` reports what *works* (toolchains, display, browser);
`scripts/resources.sh` reports what you *have*. If a measurement here disagrees
with a run, the run wins — update this file in the same commit as the fix.
