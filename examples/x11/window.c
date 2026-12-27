/* Opens an X11 window, draws a gradient and a crosshair, waits, then exits.
 * Used by scripts/verify.sh to prove the virtual display actually renders.
 * Build: gcc window.c -o window -lX11
 */
#include <X11/Xlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static unsigned long rgb(Display *dpy, Colormap cmap, int r, int g, int b) {
    XColor c;
    c.red = (unsigned short)(r * 257);
    c.green = (unsigned short)(g * 257);
    c.blue = (unsigned short)(b * 257);
    c.flags = DoRed | DoGreen | DoBlue;
    if (!XAllocColor(dpy, cmap, &c)) return BlackPixel(dpy, DefaultScreen(dpy));
    return c.pixel;
}

int main(int argc, char **argv) {
    int hold_ms = 1500;
    if (argc > 1) hold_ms = atoi(argv[1]);
    const char *title = getenv("ARENA_WINDOW_TITLE");
    if (!title) title = "arena.libs X11 smoke test";

    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "cannot open display (is DISPLAY set?)\n");
        return 2;
    }
    int screen = DefaultScreen(dpy);
    int width = 640, height = 400;

    Window win = XCreateSimpleWindow(dpy, RootWindow(dpy, screen), 40, 40,
                                     (unsigned)width, (unsigned)height, 1,
                                     BlackPixel(dpy, screen), WhitePixel(dpy, screen));
    XStoreName(dpy, win, title);
    XSelectInput(dpy, win, ExposureMask | KeyPressMask | StructureNotifyMask);
    XMapWindow(dpy, win);

    GC gc = XCreateGC(dpy, win, 0, NULL);
    Colormap cmap = DefaultColormap(dpy, screen);

    /* Wait for the first Expose: painting before the window is visible is
     * discarded by the server (and would make screenshot tests flaky). */
    for (;;) {
        XEvent ev;
        XNextEvent(dpy, &ev);
        if (ev.type == Expose && ev.xexpose.count == 0) break;
    }

    for (int i = 0; i < 64; ++i) {
        XSetForeground(dpy, gc, rgb(dpy, cmap, i * 4, 60 + i * 2, 200 - i * 3));
        XFillRectangle(dpy, win, gc, i * width / 64, 0, (unsigned)width / 64 + 1,
                       (unsigned)height);
    }
    XSetForeground(dpy, gc, WhitePixel(dpy, screen));
    XDrawLine(dpy, win, gc, 0, height / 2, width, height / 2);
    XDrawLine(dpy, win, gc, width / 2, 0, width / 2, height);
    XDrawString(dpy, win, gc, 16, 24, "X11 + Xvfb  OK", (int)strlen("X11 + Xvfb  OK"));
    XFlush(dpy);

    printf("window mapped on %s (%dx%d), vendor=%s, protocol=%d\n", DisplayString(dpy),
           width, height, ServerVendor(dpy), XProtocolVersion(dpy));
    fflush(stdout);

    usleep((useconds_t)hold_ms * 1000);
    XFreeGC(dpy, gc);
    XDestroyWindow(dpy, win);
    XCloseDisplay(dpy);
    return 0;
}
