/*
 * The window the virtual unit's screen is shown in: window_x11.c on Linux,
 * window_win.c on Windows. hal_display.c draws the unit's screen into its
 * frame, and toys_panel.c draws the panel beside it with the gfx_ functions.
 */
#ifndef RCAT_HOST_WINDOW_H
#define RCAT_HOST_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

/* Open the window, its screen part size pixels square, with the panel
 * beside it if shown. The frame to draw the screen into (0x00RRGGBB, size
 * to a row), or NULL if it can't be opened. */
uint32_t *window_open(const char *title, int size, bool panel);

/* Show part of the frame */
void window_show(int x, int y, int w, int h);

/* Show or hide the panel */
void window_set_panel(bool shown);

/* Handle what's happened to the window, calling the display_ functions */
void window_poll(void);

/* Drawing in the panel, from its top left. Colours are 0xRRGGBB; text is
 * fixed width, its baseline at y. */
void gfx_fill(uint32_t color, int x, int y, int w, int h);
void gfx_text(uint32_t color, int x, int y, const char *s);
int gfx_text_width(const char *s);
void gfx_present(void);        // the panel's finished: show it

/* What the window tells hal_display.c, in frame pixels */
void display_press(int x, int y);
void display_release(int x, int y);
void display_motion(int x, int y);
void display_key(int key);     // 'b', 't', or KEY_SCREENSHOT
void display_exposed(void);

#define KEY_SCREENSHOT  0x100

#endif
