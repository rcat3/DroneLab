/*
 * Built against glibc 2.43 or newer, a few float math functions are bound to symbol versions (GLIBC_2.43) that an
 * older system (Ubuntu 24.04 has 2.39) doesn't have. This binds them to the versions every glibc has, so a build
 * made here runs there. Force-included (-include) by linux/CMakeLists.txt; does nothing on any other system.
 */
#ifndef DL_GLIBC_COMPAT_H
#define DL_GLIBC_COMPAT_H
#include <features.h>
#if defined(__x86_64__) && defined(__GLIBC__) && __GLIBC_PREREQ(2, 43)
__asm__(".symver sqrtf, sqrtf@GLIBC_2.2.5");
__asm__(".symver atan2f, atan2f@GLIBC_2.2.5");
__asm__(".symver log10f, log10f@GLIBC_2.2.5");
__asm__(".symver acosf, acosf@GLIBC_2.2.5");
#endif
#endif
