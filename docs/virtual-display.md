# Virtual display

Goal: run GUI applications and prove what they drew, on a VM with no GPU, no
monitor and no window manager — including **OpenGL**, through Mesa llvmpipe.

## TL;DR

```bash
./scripts/display.sh start                     # Xvfb on :99, 1280x800x24
./scripts/display.sh start --xvfb static-glx   # dependency-free server + OpenGL
eval "$(./scripts/display.sh env)"             # export DISPLAY=:99
./my-app &                                     # your GUI app, headless
./scripts/screenshot.sh /tmp/shot.png --delay 2
./scripts/display.sh stop --all

# one-shot, includes teardown and screenshot (captured while GUI is running):
./scripts/run-in-display.sh --screenshot /tmp/app.png --while-running -- ./my-app
./scripts/screenshot.sh --in /tmp/app.png --compare-with /tmp/baseline.png --diff-out /tmp/diff.png --json
```

## What is actually running

`Xvfb` is a normal X server with a memory framebuffer instead of a screen. It has
no window manager: windows are mapped where the application asks, they are never
decorated, focus is never assigned automatically, and no resize events are
synthesised for you. That single fact explains most "my GUI test hangs" reports —
see [Gotchas](#gotchas).

`scripts/display.sh` adds, on top of plain `Xvfb`:

| Feature | Why |
|---------|-----|
| pid files in `/tmp/arena-libs` | `status`/`stop` work without guessing pids |
| free-display selection | `:99` busy → `:100`, no collisions between parallel jobs |
| socket wait loop | returns only when the display is *really* up |
| `-ac` + optional `xauth` cookie | local clients connect without Xauthority hassle |
| server selection (`--xvfb auto\|system\|static-glx\|static-noglx`) | pick the packaged server, a self-contained one, or none at all |
| automatic GL stub | last resort: Xvfb starts even when `libGL.so.1` is absent |
| `env` subcommand | `eval "$(display.sh env)"` for shells that cannot inherit `DISPLAY` |

## Three servers, one selector

| `--xvfb` | Binary | Size | Needs packages | GLX / OpenGL |
|----------|--------|------|----------------|--------------|
| `system` | `/usr/bin/Xvfb` 21.1.7 (vendored `.deb`) | — | yes (`libGL.so.1`, `libxfont2`, `libaudit1`, …) | yes, with the Mesa `.deb` set |
| `static-glx` | `vendor/toolchains/xvfb-static-glx-llvmpipe-*.tar.gz` (`shkolnik/xvfb-static` `v21.1.24-r3`) | 34 MB | **no**, static binary | yes, llvmpipe GL 4.5 |
| `static-noglx` | `vendor/toolchains/xvfb-static-no-glx-*.tar.gz` (`shkolnik/xvfb-static` `v21.1.24-r3`) | 4 MB | **no**, static binary | no (X11 + screenshots only) |
| `auto` (default) | best available, in that order | | | |

The static builds are the answer to "the VM cannot install packages at all":
they are a single self-contained binary plus licenses, no `dpkg`, no root, no
`ldd` dependencies.

```bash
scripts/install-xvfb-static.sh              # unpack both
scripts/install-xvfb-static.sh --flavor glx # or just the OpenGL one
./scripts/display.sh start --xvfb static-glx
```

## OpenGL

Verified on a pristine VM with `examples/gl/gl_info.c`:

```console
$ ./scripts/display.sh start --xvfb static-glx
$ gcc -O2 examples/gl/gl_info.c -o /tmp/gl_info -lGL -lX11 && /tmp/gl_info
OpenGL works: vendor=Mesa/X.org renderer=llvmpipe (LLVM 15.0.6, 256 bits)
              version=4.5 (Compatibility Profile) Mesa 22.3.6
centre pixel: rgba(145,198,88,255)
```

What makes it work: `libgl1`, `libglx0`, `libglx-mesa0`, `libglapi-mesa`,
`libgl1-mesa-dri` (the `swrast`/`llvmpipe` driver), `libdrm2` and `llvm15` are
all in the vendor set, and `libgl-dev`/`mesa-common-dev` provide `/usr/include/GL`.
It is **software** rendering: no Vulkan, no hardware acceleration, and heavy
scenes are slow — but shaders, FBOs, and GL 4.5 core work.

`doctor.sh` reports this as a separate capability:
`OpenGL rendering: YES` (`CAP[opengl]`).

## The old `libGL.so.1` problem (and the stub)

`libgl1` used to be missing, and Debian's `/usr/bin/Xvfb` has a hard
`DT_NEEDED` on `libGL.so.1`, so even 2D UI tests could not start:

```console
$ Xvfb :99
Xvfb: error while loading shared libraries: libGL.so.1: cannot open shared object file
```

That is fixed now (the GL packages are vendored). The stub remains as a last
resort for machines where `dpkg` cannot be used:

```bash
./scripts/xvfb-gl-stub.sh        # builds /opt/arena/libs/gl-stub/libGL.so.1
./scripts/display.sh start       # picks it up automatically
```

It reads the undefined `gl*` symbols of `Xvfb` (310 on 21.1.7), emits empty
bodies, and makes `glXGetProcAddressARB()` return `NULL` so the GLX extension
disables itself instead of crashing. **It is not OpenGL** — it only unblocks the
loader. Prefer `--xvfb static-noglx` when you have no packages at all, and the
Mesa `.deb` set when you need real GL.

## Gotchas

| Symptom | Cause | Fix |
|---------|-------|-----|
| App starts, screenshot is black/empty | window drawn before the first `Expose` | draw after `Expose` (`ev.xexpose.count == 0`), see `examples/x11/window.c` |
| Screenshot taken too early | capture happens before the UI settles | `--delay N` in `screenshot.sh`, or `--while-running --shot-delay N` in `run-in-display.sh` |
| App exits immediately | no window manager: nothing keeps the loop alive | keep the app in the foreground; use `--timeout` so a hung app still dies |
| GTK/Qt/Tk app fails to configure | GTK3 / WebKitGTK 4.1 / Cairo / Pango are vendored (`examples/gtk/hello_gtk.c`); Qt/Tk are not | use GTK3/WebKitGTK, or fetch `python-ext`/Qt via `fetch_deps.py` |
| Text is huge/tiny | Xvfb DPI defaults to 100 | pass `--dpi 96` (or `144`) to `display.sh start` / `run-in-display.sh` |
| "cannot open display" | `DISPLAY` not inherited in a non-login shell | `eval "$(./scripts/display.sh env)"` |
| Two jobs fight over `:99` | fixed display number | let `display.sh` choose, or pass distinct `--display` |
| Colours are wrong in the screenshot | 8-bit `Gray` PNG from an empty root window | check `identify out.png` — `Gray 2c` means nothing was drawn |

## Fonts

`fonts-dejavu-core` and `fontconfig-config` are in the base image; `xfonts-base`,
`xfonts-utils`, `xfonts-encodings`, and `fonts-urw-base35` are now vendored too,
and applications using Xft + fontconfig also find DejaVu and URW fonts.

## Interactive look at the display

`x11vnc` is vendored in `vendor/deb/`. For most agent workflows a sequence of
`screenshot.sh` calls is enough, or you can start `x11vnc` against `$DISPLAY`
when needed.

## Capturing without ImageMagick

`screenshot.sh` prefers `import` (ImageMagick, in the base image) and falls back
to `xwd | convert`. If neither exists, it fails loudly instead of writing an
empty file — an empty screenshot that "passes" is worse than no screenshot.
