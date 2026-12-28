/*
 * The virtual unit's window on the X11 desktop (XWayland will do)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>

#include "host.h"
#include "toys_panel.h"
#include "window.h"

#define BEZEL   0x161616    // behind the screen until it's drawn

static Display *x;
static Window window;
static GC gc, panel_gc;
static XImage *image;
static XFontStruct *font;
static Pixmap pixmap;               // the panel, drawn off screen
static int size;                    // the screen's part of the window, each way
static Atom wm_delete;

/* The window's one size: the screen, and the panel if it's shown */
static void fix_size(bool panel)
{
    int width = size + (panel ? TOYS_PANEL_WIDTH : 0);
    XSizeHints *hints = XAllocSizeHints();
    hints->flags = PMinSize | PMaxSize;
    hints->min_width = hints->max_width = width;
    hints->min_height = hints->max_height = size;
    XSetWMNormalHints(x, window, hints);
    XFree(hints);
    XResizeWindow(x, window, (unsigned)width, (unsigned)size);
}

uint32_t *window_open(const char *title, int screen_size, bool panel)
{
    x = XOpenDisplay(NULL);
    if (x == NULL)
    {
        fprintf(stderr, "Can't open the display: the virtual unit needs a desktop (X11 or XWayland)\n");
        return NULL;
    }
    size = screen_size;
    int screen = DefaultScreen(x);
    Visual *visual = DefaultVisual(x, screen);
    int depth = DefaultDepth(x, screen);
    if (depth < 24)
    {
        fprintf(stderr, "The display needs to be in 24-bit colour\n");
        return NULL;
    }

    window = XCreateSimpleWindow(x, RootWindow(x, screen), 0, 0, size, size, 0, 0, BEZEL);
    XStoreName(x, window, title);
    XClassHint class_hint = { .res_name = "dronelab-unit", .res_class = "DroneLab" };
    XSetClassHint(x, window, &class_hint);
    fix_size(panel);
    wm_delete = XInternAtom(x, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(x, window, &wm_delete, 1);
    XSelectInput(x, window, ExposureMask | ButtonPressMask | ButtonReleaseMask | PointerMotionMask | KeyPressMask);
    gc = XCreateGC(x, window, 0, NULL);

    uint32_t *frame = calloc((size_t)size * size, sizeof(uint32_t));
    image = XCreateImage(x, visual, depth, ZPixmap, 0, (char *)frame, size, size, 32, 0);
    if (frame == NULL || image == NULL)
    {
        return NULL;
    }

    panel_gc = XCreateGC(x, window, 0, NULL);
    font = XLoadQueryFont(x, "6x13");
    if (font == NULL)
    {
        font = XLoadQueryFont(x, "fixed");
    }
    XSetFont(x, panel_gc, font->fid);
    pixmap = XCreatePixmap(x, window, TOYS_PANEL_WIDTH, (unsigned)size, (unsigned)depth);

    XMapWindow(x, window);
    XFlush(x);
    return frame;
}

void window_show(int sx, int sy, int w, int h)
{
    XPutImage(x, window, gc, image, sx, sy, sx, sy, w, h);
    XFlush(x);
}

void window_set_panel(bool shown)
{
    fix_size(shown);
}

void window_poll(void)
{
    while (XPending(x) > 0)
    {
        XEvent e;
        XNextEvent(x, &e);
        switch (e.type)
        {
            case Expose:
                if (e.xexpose.count == 0)
                {
                    display_exposed();
                }
                break;
            case ButtonPress:
            case ButtonRelease:
                if (e.xbutton.button != Button1)
                {
                    break;
                }
                if (e.type == ButtonPress)
                {
                    display_press(e.xbutton.x, e.xbutton.y);
                }
                else
                {
                    display_release(e.xbutton.x, e.xbutton.y);
                }
                break;
            case MotionNotify:
                display_motion(e.xmotion.x, e.xmotion.y);
                break;
            case KeyPress:
            {
                KeySym key = XLookupKeysym(&e.xkey, 0);
                if (key == XK_b || key == XK_t)
                {
                    display_key(key == XK_b ? 'b' : 't');
                }
                else if (key == XK_F12)
                {
                    display_key(KEY_SCREENSHOT);
                }
                break;
            }
            case ClientMessage:
                if ((Atom)e.xclient.data.l[0] == wm_delete)
                {
                    host_peer_close();
                    exit(0);
                }
                break;
        }
    }
}

void gfx_fill(uint32_t color, int rx, int ry, int w, int h)
{
    XSetForeground(x, panel_gc, color);
    XFillRectangle(x, pixmap, panel_gc, rx, ry, (unsigned)w, (unsigned)h);
}

void gfx_text(uint32_t color, int tx, int ty, const char *s)
{
    XSetForeground(x, panel_gc, color);
    XDrawString(x, pixmap, panel_gc, tx, ty, s, (int)strlen(s));
}

int gfx_text_width(const char *s)
{
    return XTextWidth(font, s, (int)strlen(s));
}

void gfx_present(void)
{
    XCopyArea(x, pixmap, window, panel_gc, 0, 0, TOYS_PANEL_WIDTH, (unsigned)size, size, 0);
    XFlush(x);
}
