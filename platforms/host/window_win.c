/*
 * The virtual unit's window on Windows: Win32 and GDI, scaled with the
 * display's scaling, so it's the same size as other programs' windows
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <winsock2.h>
#include <windows.h>
#include <windowsx.h>
#include <mmsystem.h>

#include "host.h"
#include "toys_panel.h"
#include "window.h"

static HWND window;
static HDC frame_dc, panel_dc;      // the screen and the panel, drawn off screen
static int size;                    // the screen's part of the window, each way, unscaled
static int dpi = 96;
static bool panel_shown;

/* Unscaled pixels to the window's, and back */
static int up(int v)
{
    return MulDiv(v, dpi, 96);
}

static int down(int v)
{
    return MulDiv(v, 96, dpi);
}

static int width(void)
{
    return size + (panel_shown ? TOYS_PANEL_WIDTH : 0);
}

/* Copy part of an off-screen picture to the window, at left across */
static void copy(HDC to, HDC from, int left, int x, int y, int w, int h)
{
    if (dpi == 96)
    {
        BitBlt(to, left + x, y, w, h, from, x, y, SRCCOPY);
    }
    else
    {
        // The whole of it, clipped, so parts meet without seams
        int saved = SaveDC(to);
        IntersectClipRect(to, up(left + x), up(y), up(left + x + w), up(y + h));
        SetStretchBltMode(to, HALFTONE);
        SetBrushOrgEx(to, 0, 0, NULL);
        int full = from == frame_dc ? size : TOYS_PANEL_WIDTH;
        StretchBlt(to, up(left), 0, up(full), up(size), from, 0, 0, full, size, SRCCOPY);
        RestoreDC(to, saved);
    }
}

static LRESULT CALLBACK window_proc(HWND w, UINT message, WPARAM wp, LPARAM lp)
{
    switch (message)
    {
        case WM_PAINT:
        {
            PAINTSTRUCT ps;
            HDC dc = BeginPaint(w, &ps);
            copy(dc, frame_dc, 0, 0, 0, size, size);
            if (panel_shown)
            {
                copy(dc, panel_dc, size, 0, 0, TOYS_PANEL_WIDTH, size);
            }
            EndPaint(w, &ps);
            return 0;
        }
        case WM_LBUTTONDOWN:
            SetCapture(w);      // to hear it let go outside the window
            display_press(down(GET_X_LPARAM(lp)), down(GET_Y_LPARAM(lp)));
            return 0;
        case WM_LBUTTONUP:
            ReleaseCapture();
            display_release(down(GET_X_LPARAM(lp)), down(GET_Y_LPARAM(lp)));
            return 0;
        case WM_MOUSEMOVE:
            display_motion(down(GET_X_LPARAM(lp)), down(GET_Y_LPARAM(lp)));
            return 0;
        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:     // F12 and F10 can come as these
            if (wp == 'B' || wp == 'T')
            {
                display_key(wp == 'B' ? 'b' : 't');
                return 0;
            }
            if (wp == VK_F12)
            {
                display_key(KEY_SCREENSHOT);
                return 0;
            }
            break;
        case WM_CLOSE:
            host_peer_close();
            exit(0);
    }
    return DefWindowProcW(w, message, wp, lp);
}

#define STYLE (WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX)

static void fit(void)
{
    RECT r = { 0, 0, up(width()), up(size) };
    AdjustWindowRect(&r, STYLE, FALSE);
    SetWindowPos(window, NULL, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

/* A 32-bit picture to draw in off screen */
static HDC off_screen(int w, int h, uint32_t **bits)
{
    BITMAPINFO info = { .bmiHeader = { .biSize = sizeof(BITMAPINFOHEADER), .biWidth = w, .biHeight = -h,
                                       .biPlanes = 1, .biBitCount = 32, .biCompression = BI_RGB } };
    void *pixels = NULL;
    HDC dc = CreateCompatibleDC(NULL);
    HBITMAP bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &pixels, NULL, 0);
    if (dc == NULL || bitmap == NULL)
    {
        return NULL;
    }
    SelectObject(dc, bitmap);
    if (bits != NULL)
    {
        *bits = pixels;
    }
    return dc;
}

uint32_t *window_open(const char *title, int screen_size, bool panel)
{
    size = screen_size;
    panel_shown = panel;
    timeBeginPeriod(1);     // or short waits last 15 ms, and the screen stutters
    SetProcessDPIAware();
    HDC screen = GetDC(NULL);
    dpi = GetDeviceCaps(screen, LOGPIXELSX);
    ReleaseDC(NULL, screen);

    uint32_t *frame = NULL;
    frame_dc = off_screen(size, size, &frame);
    panel_dc = off_screen(TOYS_PANEL_WIDTH, size, NULL);
    if (frame_dc == NULL || panel_dc == NULL)
    {
        return NULL;
    }
    SelectObject(panel_dc, CreateFontW(13, 6, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, NONANTIALIASED_QUALITY,
                                       FIXED_PITCH | FF_MODERN, L"Consolas"));
    SetBkMode(panel_dc, TRANSPARENT);
    SetTextAlign(panel_dc, TA_BASELINE);

    WNDCLASSW cls = { .lpfnWndProc = window_proc, .hInstance = GetModuleHandleW(NULL),
                      .hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW),
                      .hIcon = LoadIconW(NULL, (LPCWSTR)IDI_APPLICATION), .lpszClassName = L"dronelab-unit" };
    RegisterClassW(&cls);
    wchar_t wide[64];
    MultiByteToWideChar(CP_UTF8, 0, title, -1, wide, 64);
    window = CreateWindowW(cls.lpszClassName, wide, STYLE, CW_USEDEFAULT, CW_USEDEFAULT, 100, 100, NULL, NULL,
                           cls.hInstance, NULL);
    if (window == NULL)
    {
        fprintf(stderr, "Can't open a window\n");
        return NULL;
    }
    fit();
    ShowWindow(window, SW_SHOWNORMAL);
    return frame;
}

void window_show(int x, int y, int w, int h)
{
    HDC dc = GetDC(window);
    copy(dc, frame_dc, 0, x, y, w, h);
    ReleaseDC(window, dc);
}

void window_set_panel(bool shown)
{
    panel_shown = shown;
    fit();
    InvalidateRect(window, NULL, FALSE);
}

void window_poll(void)
{
    MSG message;
    while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE))
    {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

static COLORREF color_ref(uint32_t color)
{
    return RGB(color >> 16, (color >> 8) & 0xFF, color & 0xFF);
}

void gfx_fill(uint32_t color, int x, int y, int w, int h)
{
    RECT r = { x, y, x + w, y + h };
    SetDCBrushColor(panel_dc, color_ref(color));
    FillRect(panel_dc, &r, (HBRUSH)GetStockObject(DC_BRUSH));
}

void gfx_text(uint32_t color, int x, int y, const char *s)
{
    SetTextColor(panel_dc, color_ref(color));
    TextOutA(panel_dc, x, y, s, (int)strlen(s));
}

int gfx_text_width(const char *s)
{
    SIZE extent = { 0 };
    GetTextExtentPoint32A(panel_dc, s, (int)strlen(s), &extent);
    return extent.cx;
}

void gfx_present(void)
{
    HDC dc = GetDC(window);
    copy(dc, panel_dc, size, 0, 0, TOYS_PANEL_WIDTH, size);
    ReleaseDC(window, dc);
}
