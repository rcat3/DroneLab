#include "screenshot.h"

#include <stdio.h>
#include <string.h>

#include "lvgl.h"
#include "lvgl_private.h"
#include "src/libs/lodepng/lodepng.h"   // the display's buffer, as it's flushed (LVGL is a pinned submodule)

#include "hal.h"

#if RCAT_HAVE_FILESYSTEM
#include <dirent.h>
#include <sys/stat.h>
#endif

#define POLL_MS         50
#define NOTICE_MS       1500
#define MAX_SHOTS       9999

static const char *storage;

/* The picture being taken, filled in as LVGL flushes each part of the
 * screen */
static uint16_t *frame;
static int32_t frame_w, frame_h;

static void flush_start_cb(lv_event_t *e)
{
    lv_display_t *disp = lv_event_get_target(e);
    const lv_area_t *area = lv_event_get_param(e);
    const lv_draw_buf_t *buf = disp->buf_act;
    if (frame == NULL || area == NULL || buf == NULL)
    {
        return;
    }
    int32_t w = lv_area_get_width(area);
    for (int32_t y = area->y1; y <= area->y2; y++)
    {
        if (y < 0 || y >= frame_h)
        {
            continue;
        }
        const uint16_t *src = (const uint16_t *)(buf->data + (size_t)(y - area->y1) * buf->header.stride);
        for (int32_t x = 0; x < w; x++)
        {
            int32_t fx = area->x1 + x;
            if (fx >= 0 && fx < frame_w)
            {
                frame[(size_t)y * frame_w + fx] = src[x];
            }
        }
    }
}

uint16_t *screenshot_take(int32_t *w, int32_t *h)
{
    lv_display_t *disp = lv_display_get_default();
    if (disp == NULL)
    {
        return NULL;
    }
    // The size as the pages are laid out, after Rotation
    frame_w = lv_display_get_horizontal_resolution(disp);
    frame_h = lv_display_get_vertical_resolution(disp);
    frame = lv_malloc((size_t)frame_w * frame_h * sizeof(uint16_t));
    if (frame == NULL)
    {
        return NULL;
    }
    memset(frame, 0, (size_t)frame_w * frame_h * sizeof(uint16_t));

    // Draw everything again, and catch it on its way out
    lv_display_add_event_cb(disp, flush_start_cb, LV_EVENT_FLUSH_START, NULL);
    lv_obj_invalidate(lv_display_get_screen_active(disp));
    lv_obj_invalidate(lv_display_get_layer_top(disp));
    lv_obj_invalidate(lv_display_get_layer_sys(disp));
    lv_refr_now(disp);
    lv_display_remove_event_cb_with_user_data(disp, flush_start_cb, NULL);

    uint16_t *done = frame;
    frame = NULL;
    *w = frame_w;
    *h = frame_h;
    return done;
}

#if RCAT_HAVE_FILESYSTEM

/* A PNG, which anything can open, and which takes a tenth of a BMP's room */
static bool write_png(const char *path, const uint16_t *px, int32_t w, int32_t h)
{
    uint8_t *rgb = lv_malloc((size_t)w * h * 3);
    if (rgb == NULL)
    {
        return false;
    }
    for (size_t i = 0; i < (size_t)w * h; i++)
    {
        uint16_t c = px[i];
        uint8_t r = (uint8_t)((c >> 11) & 0x1f), g = (uint8_t)((c >> 5) & 0x3f), b = (uint8_t)(c & 0x1f);
        rgb[i * 3 + 0] = (uint8_t)((r << 3) | (r >> 2));
        rgb[i * 3 + 1] = (uint8_t)((g << 2) | (g >> 4));
        rgb[i * 3 + 2] = (uint8_t)((b << 3) | (b >> 2));
    }
    uint8_t *png = NULL;
    size_t len = 0;
    unsigned err = lodepng_encode24(&png, &len, rgb, (unsigned)w, (unsigned)h);
    lv_free(rgb);
    if (err != 0 || png == NULL)
    {
        lv_free(png);
        return false;
    }
    FILE *f = fopen(path, "wb");
    bool ok = f != NULL && fwrite(png, 1, len, f) == len;
    if (f != NULL)
    {
        ok = (fclose(f) == 0) && ok;
    }
    lv_free(png);
    if (!ok)
    {
        remove(path);
    }
    return ok;
}

bool screenshot_save(char *name, size_t cap)
{
    if (storage == NULL)
    {
        return false;
    }
    char dir[96], path[128];
    snprintf(dir, sizeof(dir), "%s/screenshots", storage);
    mkdir(dir, 0777);

    // The next number that isn't taken
    int n;
    struct stat st;
    for (n = 1; n <= MAX_SHOTS; n++)
    {
        snprintf(path, sizeof(path), "%s/shot_%04d.png", dir, n);
        if (stat(path, &st) != 0)
        {
            break;
        }
    }
    if (n > MAX_SHOTS)
    {
        return false;
    }

    int32_t w, h;
    uint16_t *px = screenshot_take(&w, &h);
    if (px == NULL)
    {
        return false;
    }
    bool ok = write_png(path, px, w, h);
    lv_free(px);
    printf("screenshot: %s %s\n", path, ok ? "saved" : "couldn't be saved");
    if (ok && name != NULL)
    {
        snprintf(name, cap, "shot_%04d.png", n);
    }
    return ok;
}

#else

bool screenshot_save(char *name, size_t cap)
{
    (void)name;
    (void)cap;
    return false;
}

#endif

/* ----- For the app ----- */

#if RCAT_HAVE_FILESYSTEM

/* "shot_" and four digits, ".png": nothing else is let near a path */
static bool shot_name_ok(const char *n)
{
    if (n == NULL || strlen(n) != 13 || strncmp(n, "shot_", 5) != 0 || strcmp(n + 9, ".png") != 0)
    {
        return false;
    }
    for (int i = 5; i < 9; i++)
    {
        if (n[i] < '0' || n[i] > '9')
        {
            return false;
        }
    }
    return true;
}

static bool shot_path(const char *name, char *path, size_t cap)
{
    if (storage == NULL || !shot_name_ok(name))
    {
        return false;
    }
    snprintf(path, cap, "%s/screenshots/%s", storage, name);
    return true;
}

void screenshot_list(void (*each)(const char *name, void *user), void *user)
{
    if (storage == NULL)
    {
        return;
    }
    // Numbered, so trying each number in turn lists them in order
    char path[128];
    struct stat st;
    int missed = 0;
    for (int n = 1; n <= MAX_SHOTS && missed < 50; n++)
    {
        snprintf(path, sizeof(path), "%s/screenshots/shot_%04d.png", storage, n);
        if (stat(path, &st) == 0)
        {
            char name[16];
            snprintf(name, sizeof(name), "shot_%04d.png", n);
            each(name, user);
            missed = 0;
        }
        else
        {
            missed++;
        }
    }
}

uint32_t screenshot_size(const char *name)
{
    char path[128];
    struct stat st;
    if (!shot_path(name, path, sizeof(path)) || stat(path, &st) != 0)
    {
        return 0;
    }
    return (uint32_t)st.st_size;
}

int screenshot_read(const char *name, uint32_t offset, uint8_t *buf, size_t len)
{
    char path[128];
    if (!shot_path(name, path, sizeof(path)))
    {
        return -1;
    }
    FILE *f = fopen(path, "rb");
    if (f == NULL)
    {
        return -1;
    }
    int got = -1;
    if (fseek(f, (long)offset, SEEK_SET) == 0)
    {
        got = (int)fread(buf, 1, len, f);
    }
    fclose(f);
    return got;
}

uint16_t *screenshot_preview(const char *name, int32_t *w_out, int32_t *h_out)
{
    char path[128];
    if (!shot_path(name, path, sizeof(path)))
    {
        return NULL;
    }
    FILE *f = fopen(path, "rb");
    if (f == NULL)
    {
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *file = size > 0 && size < 4 * 1024 * 1024 ? lv_malloc((size_t)size) : NULL;
    bool read = file != NULL && fread(file, 1, (size_t)size, f) == (size_t)size;
    fclose(f);
    // LVGL's lodepng gives a draw buffer, in ARGB8888 (bytes in the order lodepng writes them: R, G, B, A), not raw pixels
    uint8_t *decoded = NULL;
    unsigned uw = 0, uh = 0;
    if (read && lodepng_decode32(&decoded, &uw, &uh, file, (size_t)size) != 0)
    {
        decoded = NULL;
    }
    lv_free(file);
    lv_draw_buf_t *buf = (lv_draw_buf_t *)decoded;
    if (buf == NULL || uw == 0 || uh == 0)
    {
        if (buf != NULL)
        {
            lv_draw_buf_destroy(buf);
        }
        return NULL;
    }
    const uint8_t *rgb = buf->data;
    const size_t stride = buf->header.stride;
    int32_t w = (int32_t)uw, h = (int32_t)uh;
    int32_t ow = w < SHOT_PREVIEW_W ? w : SHOT_PREVIEW_W;
    int32_t oh = (h * ow + w / 2) / w;
    oh = oh > 0 ? oh : 1;
    uint16_t *out = lv_malloc((size_t)ow * oh * sizeof(uint16_t));
    if (out == NULL)
    {
        lv_draw_buf_destroy(buf);
        return NULL;
    }
    // Each output pixel is the average of the pixels that go into it
    for (int32_t y = 0; y < oh; y++)
    {
        int32_t y0 = y * h / oh, y1 = (y + 1) * h / oh;
        y1 = y1 > y0 ? y1 : y0 + 1;
        for (int32_t x = 0; x < ow; x++)
        {
            int32_t x0 = x * w / ow, x1 = (x + 1) * w / ow;
            x1 = x1 > x0 ? x1 : x0 + 1;
            uint32_t r = 0, g = 0, b = 0, n = 0;
            for (int32_t yy = y0; yy < y1; yy++)
            {
                const uint8_t *px = rgb + (size_t)yy * stride + (size_t)x0 * 4;
                for (int32_t xx = x0; xx < x1; xx++, px += 4, n++)
                {
                    r += px[0];
                    g += px[1];
                    b += px[2];
                }
            }
            r /= n;
            g /= n;
            b /= n;
            out[(size_t)y * ow + x] = (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
        }
    }
    lv_draw_buf_destroy(buf);
    *w_out = ow;
    *h_out = oh;
    return out;
}

bool screenshot_delete(const char *name)
{
    char path[128];
    return shot_path(name, path, sizeof(path)) && remove(path) == 0;
}

#else

void screenshot_list(void (*each)(const char *name, void *user), void *user)
{
    (void)each;
    (void)user;
}

uint32_t screenshot_size(const char *name)
{
    (void)name;
    return 0;
}

int screenshot_read(const char *name, uint32_t offset, uint8_t *buf, size_t len)
{
    (void)name;
    (void)offset;
    (void)buf;
    (void)len;
    return -1;
}

uint16_t *screenshot_preview(const char *name, int32_t *w, int32_t *h)
{
    (void)name;
    (void)w;
    (void)h;
    return NULL;
}

bool screenshot_delete(const char *name)
{
    (void)name;
    return false;
}

#endif

/* ----- The buttons ----- */

static void notice_done_cb(lv_timer_t *t)
{
    lv_obj_delete(lv_timer_get_user_data(t));
}

/* A word on the screen to say how it went, after the picture's taken */
static void notice(const char *text)
{
    lv_obj_t *label = lv_label_create(lv_layer_top());
    lv_label_set_text(label, text);
    lv_obj_set_style_text_color(label, lv_color_white(), 0);
    lv_obj_set_style_bg_color(label, lv_color_black(), 0);
    lv_obj_set_style_bg_opa(label, LV_OPA_80, 0);
    lv_obj_set_style_pad_all(label, 8, 0);
    lv_obj_set_style_radius(label, 8, 0);
    lv_obj_align(label, LV_ALIGN_BOTTOM_MID, 0, -lv_display_get_vertical_resolution(NULL) / 6);
    lv_timer_t *t = lv_timer_create(notice_done_cb, NOTICE_MS, label);
    lv_timer_set_repeat_count(t, 1);
}

static void poll_cb(lv_timer_t *t)
{
    (void)t;
    if (!rcat_hal_screenshot_pressed())
    {
        return;
    }
    char name[24];
    if (storage == NULL)
    {
        notice("No SD card");
    }
    else if (screenshot_save(name, sizeof(name)))
    {
        notice(name);
    }
    else
    {
        notice("Screenshot failed");
    }
}

void screenshot_init(const char *storage_path)
{
    storage = storage_path;
    lv_timer_create(poll_cb, POLL_MS, NULL);
}
