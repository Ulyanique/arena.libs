# Virtual display

Goal: run GUI applications and prove what they drew, on a VM with no GPU, no
monitor, no window manager and no `libGL`.

## TL;DR

```bash
./scripts/display.sh start                     # Xvfb on :99, 1280x800x24
eval "$(./scripts/display.sh env)"             # export DISPLAY=:99
./my-app &                                     # your GUI app, headless
./scripts/screenshot.sh /tmp/shot.png --delay 2
./scripts/display.sh stop --all

# one-shot, includes teardown and screenshot:
./scripts/run-in-display.sh --screenshot /tmp/app.png -- ./my-app --selftest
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
| automatic GL stub | Xvfb starts even when `libGL.so.1` is absent |
| `env` subcommand | `eval "$(display.sh env)"` for shells that cannot inherit `DISPLAY` |

## The `libGL.so.1` problem (and the stub)

Debian's `/usr/bin/Xvfb` has a hard `DT_NEEDED` on `libGL.so.1` because it carries
the GLX extension. The `libgl1` package is **not** vendored, so on a pristine VM:

```console
$ Xvfb :99
Xvfb: error while loading shared libraries: libGL.so.1: cannot open shared object file
```

That kills headless UI testing even for purely 2D applications. Two fixes:

**1. Emergency stub (works today, no OpenGL).**

```bash
./scripts/xvfb-gl-stub.sh        # builds /opt/arena/libs/gl-stub/libGL.so.1
./scripts/display.sh start       # picks it up automatically via LD_LIBRARY_PATH
```

The script reads the undefined `gl*` symbols of your `Xvfb` binary (310 of them
on 21.1.7), emits empty bodies, and makes `glXGetProcAddressARB()` return `NULL`
so the GLX extension disables itself cleanly instead of crashing. X11, XRender
and Xft work; OpenGL, GLX and EGL do not exist. The stub is only injected into
the Xvfb process — it is **not** installed system-wide and it cannot be picked up
by your application unless you ask for it.

**2. Proper fix (real GLX, from a networked machine).**

```bash
./scripts/fetch-vendor.sh --add libgl1 libglx0 libegl-mesa0 libgl1-mesa-dri
# commit vendor/ + manifest/, then on the VM:
sudo ./scripts/install-debs.sh --strict && ./scripts/xvfb-gl-stub.sh --force
```

Until then `doctor.sh` reports `virtual X display: PARTIAL` — 2D yes, OpenGL no.

## Gotchas

| Symptom | Cause | Fix |
|---------|-------|-----|
| App starts, screenshot is black/empty | window drawn before the first `Expose` | draw after `Expose` (`ev.xexpose.count == 0`), see `examples/x11/window.c` |
| Screenshot taken too early | capture happens before the UI settles | `--delay N` in `screenshot.sh`, or sleep before the shot in `run-in-display.sh` |
| App exits immediately | no window manager: nothing keeps the loop alive | keep the app in the foreground; use `--timeout` so a hung app still dies |
| GTK/Qt/Tk app fails to configure | **no toolkit libs are vendored at all** | see [languages.md](languages.md); only raw Xlib/Xaw works today |
| Text is huge/tiny | Xvfb DPI defaults to 100 | `-dpi` is not exposed yet; set `Xft.dpi` in a resources file |
| "cannot open display" | `DISPLAY` not inherited in a non-login shell | `eval "$(./scripts/display.sh env)"` |
| Two jobs fight over `:99` | fixed display number | let `display.sh` choose, or pass distinct `--display` |
| Colours are wrong in the screenshot | 8-bit `Gray` PNG from an empty root window | check `identify out.png` — `Gray 2c` means nothing was drawn |

## Fonts

`fonts-dejavu-core` and `fontconfig-config` are in the base image, `xfonts-base`
is vendored but cannot configure itself (`xfonts-utils` is missing). Bitmap
fonts for X11 core text therefore may be unavailable; applications using Xft +
fontconfig (ImageMagick, Xft-based toolkits) still find DejaVu. If you need core
X fonts, add `xfonts-utils` and `xfonts-base` through `fetch-vendor.sh`.

## Interactive look at the display

There is no VNC server installed. To eyeball the display live from the Arena
preview, start a tiny web server that serves fresh screenshots, or add `x11vnc`
through `fetch-vendor.sh`. For most agent workflows a sequence of
`screenshot.sh` calls is enough.

## Capturing without ImageMagick

`screenshot.sh` prefers `import` (ImageMagick, in the base image) and falls back
to `xwd | convert`. If neither exists, it fails loudly instead of writing an
empty file — an empty screenshot that "passes" is worse than no screenshot.
