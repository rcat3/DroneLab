/*
 * opendir and friends with d_type, which core/ uses and MinGW's haven't, for
 * the virtual unit on Windows
 */
#ifndef RCAT_WIN32_DIRENT_H
#define RCAT_WIN32_DIRENT_H

#include <errno.h>
#include <stdbool.h>
#include <io.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DT_UNKNOWN  0
#define DT_DIR      4
#define DT_REG      8

struct dirent
{
    unsigned char d_type;
    char d_name[260];
};

typedef struct
{
    intptr_t find;
    struct _finddata_t data;
    bool first;             // data's the first entry, not given out yet
    struct dirent entry;
} DIR;

static inline DIR *opendir(const char *path)
{
    char pattern[1024];
    if ((size_t)snprintf(pattern, sizeof(pattern), "%s/*", path) >= sizeof(pattern))
    {
        errno = ENAMETOOLONG;
        return NULL;
    }
    DIR *dir = (DIR *)malloc(sizeof(DIR));
    if (dir == NULL)
    {
        return NULL;
    }
    dir->find = _findfirst(pattern, &dir->data);
    if (dir->find == -1)
    {
        free(dir);
        return NULL;
    }
    dir->first = true;
    return dir;
}

static inline struct dirent *readdir(DIR *dir)
{
    if (!dir->first && _findnext(dir->find, &dir->data) != 0)
    {
        return NULL;
    }
    dir->first = false;
    dir->entry.d_type = (dir->data.attrib & _A_SUBDIR) ? DT_DIR : DT_REG;
    snprintf(dir->entry.d_name, sizeof(dir->entry.d_name), "%s", dir->data.name);
    return &dir->entry;
}

static inline int closedir(DIR *dir)
{
    _findclose(dir->find);
    free(dir);
    return 0;
}

#endif
