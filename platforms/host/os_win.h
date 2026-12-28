/*
 * What the virtual unit's HAL files need of Windows (os_win.c), where Linux
 * has a call of its own. It brings <sys/socket.h> (win32/compat),
 * whose close() is for sockets alone.
 */
#ifndef RCAT_HOST_OS_WIN_H
#define RCAT_HOST_OS_WIN_H

#include <direct.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/socket.h>
#include <sys/types.h>

// Sockets are set not to block by hand, where it matters
#define SOCK_CLOEXEC    0
#define SOCK_NONBLOCK   0

/* poll(), leaving out the entries whose fd is -1, as poll does */
int host_poll(WSAPOLLFD *fds, unsigned n, int timeout_ms);
#define poll(fds, n, timeout)   host_poll(fds, n, timeout)

ssize_t getrandom(void *buf, size_t len, unsigned flags);
bool host_replace(const char *from, const char *to);       // rename, over what's there
bool host_disk_space(const char *dir, uint64_t *total, uint64_t *free_bytes);
bool host_network_address(char *ip, size_t len);
size_t host_console_read(char *buf, size_t cap);
bool host_restart(void);

#endif
