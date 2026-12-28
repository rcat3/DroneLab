/*
 * The BSD sockets core/ and the HAL use, on Winsock, for the virtual unit on
 * Windows. Errors come back in errno, MSG_DONTWAIT and fcntl's O_NONBLOCK
 * work, and close() closes a socket: a file that includes this mustn't
 * close() anything else.
 */
#ifndef RCAT_WIN32_SYS_SOCKET_H
#define RCAT_WIN32_SYS_SOCKET_H

#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <stdbool.h>
#include <stdlib.h>
#include <unistd.h>
#include <winsock2.h>
#include <ws2tcpip.h>

#ifndef MSG_DONTWAIT
#define MSG_DONTWAIT    0x40000000
#endif
#define MSG_NOSIGNAL    0
#define F_GETFL         3
#define F_SETFL         4
#define O_NONBLOCK      0x4000
#define SHUT_RDWR       SD_BOTH

static inline int compat_result(int n)
{
    if (n == SOCKET_ERROR)
    {
        int e = WSAGetLastError();
        errno = e == WSAEWOULDBLOCK ? EAGAIN : e == WSAEINTR ? EINTR : e == WSAEADDRINUSE ? EADDRINUSE : EIO;
        return -1;
    }
    return n;
}

static inline void compat_nonblocking(int fd, bool on)
{
    u_long mode = on;
    ioctlsocket((SOCKET)fd, FIONBIO, &mode);
}

/* Winsock has no per-call "don't wait": the socket's set not to */
static inline int compat_flags(int fd, int flags)
{
    if (flags & MSG_DONTWAIT)
    {
        compat_nonblocking(fd, true);
    }
    return flags & ~MSG_DONTWAIT;
}

static inline int compat_socket(int family, int type, int protocol)
{
    static bool started;
    if (!started)
    {
        WSADATA data;
        WSAStartup(MAKEWORD(2, 2), &data);
        started = true;
    }
    SOCKET s = socket(family, type, protocol);
    return s == INVALID_SOCKET ? -1 : (int)s;
}

static inline int compat_accept(int fd, struct sockaddr *addr, int *len)
{
    SOCKET s = accept((SOCKET)fd, addr, len);
    return s == INVALID_SOCKET ? compat_result(SOCKET_ERROR) : (int)s;
}

static inline int compat_recv(int fd, void *buf, size_t len, int flags)
{
    flags = compat_flags(fd, flags);
    return compat_result(recv((SOCKET)fd, (char *)buf, (int)len, flags));
}

static inline int compat_recvfrom(int fd, void *buf, size_t len, int flags, struct sockaddr *from, int *from_len)
{
    flags = compat_flags(fd, flags);
    return compat_result(recvfrom((SOCKET)fd, (char *)buf, (int)len, flags, from, from_len));
}

static inline int compat_send(int fd, const void *buf, size_t len, int flags)
{
    flags = compat_flags(fd, flags);
    return compat_result(send((SOCKET)fd, (const char *)buf, (int)len, flags));
}

static inline int compat_sendto(int fd, const void *buf, size_t len, int flags, const struct sockaddr *to, int to_len)
{
    flags = compat_flags(fd, flags);
    return compat_result(sendto((SOCKET)fd, (const char *)buf, (int)len, flags, to, to_len));
}

static inline int compat_setsockopt(int fd, int level, int option, const void *value, int len)
{
    return compat_result(setsockopt((SOCKET)fd, level, option, (const char *)value, len));
}

static inline int compat_fcntl(int fd, int command, int flags)
{
    if (command == F_SETFL)
    {
        compat_nonblocking(fd, (flags & O_NONBLOCK) != 0);
    }
    return 0;
}

static inline int compat_close(int fd)
{
    return compat_result(closesocket((SOCKET)fd));
}

static inline int inet_aton(const char *text, struct in_addr *addr)
{
    return inet_pton(AF_INET, text, addr) == 1;
}

#define socklen_t   int
#define socket      compat_socket
#define accept      compat_accept
#define recv        compat_recv
#define recvfrom    compat_recvfrom
#define send        compat_send
#define sendto      compat_sendto
#define setsockopt  compat_setsockopt
#define fcntl       compat_fcntl
#define close       compat_close

#endif
