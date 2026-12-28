/*
 * Included ahead of every file of core/ for the virtual unit on Windows, for
 * what MinGW has under another shape
 */
#ifndef RCAT_WIN32_COMPAT_H
#define RCAT_WIN32_COMPAT_H

#include <direct.h>
#include <io.h>
#include <sys/stat.h>

#define mkdir(path, mode)   _mkdir(path)

#endif
