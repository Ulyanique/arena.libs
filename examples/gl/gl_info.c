/* Proves real OpenGL works on the virtual display: creates a GLX context,
 * prints vendor/renderer/version, draws a triangle, reads a pixel back.
 * Build: gcc gl_info.c -o gl_info -lGL -lX11
 */
#include <GL/gl.h>
#include <GL/glx.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) { fprintf(stderr, "cannot open display\n"); return 2; }

    int screen = DefaultScreen(dpy);
    int attribs[] = { GLX_RGBA, GLX_DEPTH_SIZE, 24, GLX_DOUBLEBUFFER, None };
    XVisualInfo *vi = glXChooseVisual(dpy, screen, attribs);
    if (!vi) { fprintf(stderr, "no GLX visual (GLX extension unavailable)\n"); return 3; }

    Window root = RootWindow(dpy, screen);
    XSetWindowAttributes swa;
    swa.colormap = XCreateColormap(dpy, root, vi->visual, AllocNone);
    swa.event_mask = ExposureMask | KeyPressMask;
    Window win = XCreateWindow(dpy, root, 0, 0, 320, 240, 0, vi->depth, InputOutput,
                               vi->visual, CWColormap | CWEventMask, &swa);
    XMapWindow(dpy, win);

    GLXContext ctx = glXCreateContext(dpy, vi, NULL, GL_TRUE);
    if (!ctx) { fprintf(stderr, "cannot create GLX context\n"); return 4; }
    glXMakeCurrent(dpy, win, ctx);

    const char *vendor = (const char *)glGetString(GL_VENDOR);
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    const char *version = (const char *)glGetString(GL_VERSION);
    printf("OpenGL works: vendor=%s renderer=%s version=%s\n",
           vendor ? vendor : "?", renderer ? renderer : "?", version ? version : "?");

    glViewport(0, 0, 320, 240);
    glClearColor(0.1f, 0.2f, 0.4f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    glBegin(GL_TRIANGLES);
    glColor3f(1.0f, 0.6f, 0.0f); glVertex2f(-0.8f, -0.8f);
    glColor3f(0.0f, 0.9f, 0.4f); glVertex2f(0.8f, -0.8f);
    glColor3f(0.9f, 0.9f, 1.0f); glVertex2f(0.0f, 0.9f);
    glEnd();
    glFinish();

    unsigned char px[4] = {0, 0, 0, 0};
    glReadPixels(160, 60, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    printf("centre pixel: rgba(%d,%d,%d,%d)\n", px[0], px[1], px[2], px[3]);

    glXMakeCurrent(dpy, None, NULL);
    glXDestroyContext(dpy, ctx);
    XDestroyWindow(dpy, win);
    XCloseDisplay(dpy);

    if (!vendor || !renderer || !version) return 5;
    if (px[0] == 0 && px[1] == 0 && px[2] == 0) {
        fprintf(stderr, "nothing was rendered (black pixel)\n");
        return 6;
    }
    return 0;
}
