/*
 * The picture's changeovers, for lib/comm/sender/video_mix.dart through dart:ffi: a blend of two raw frames
 * (the sender's I420 program, 2560x720), so Dart doesn't loop over 2.7 MB a frame. libdronelab_fx; built by
 * app/windows/CMakeLists.txt.
 *
 * Every byte of the frame is blended alike, which is right for I420: a fade to black is a blend with a black
 * frame (Y 16, U and V 128), and the chroma goes to neutral as the luma goes down.
 */
#include <stdint.h>

#ifdef _WIN32
#define DL_EXPORT __declspec(dllexport)
#else
#define DL_EXPORT __attribute__((visibility("default")))
#endif

/* dst = a + (b - a) * w / 256, w 0..256 (0 is all [a], 256 all [b]); [n] bytes. */
DL_EXPORT void dl_mix_blend(uint8_t *dst, const uint8_t *a, const uint8_t *b, int32_t w, int32_t n)
{
    if (w < 0)
        w = 0;
    if (w > 256)
        w = 256;
    const int32_t v = 256 - w;
    for (int32_t i = 0; i < n; i++)
        dst[i] = (uint8_t)((a[i] * v + b[i] * w + 128) >> 8);
}
