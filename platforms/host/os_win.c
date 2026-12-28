/*
 * What the virtual unit's HAL files need of Windows (os_win.h)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <sys/socket.h>
#include <iphlpapi.h>
#include <windows.h>
#include <bcrypt.h>

#include "host.h"
#include "os_win.h"

int host_poll(WSAPOLLFD *fds, unsigned n, int timeout_ms)
{
    WSAPOLLFD open[8];
    unsigned from[8], count = 0;
    for (unsigned i = 0; i < n && count < 8; i++)
    {
        fds[i].revents = 0;
        if (fds[i].fd != INVALID_SOCKET)    // -1
        {
            from[count] = i;
            open[count++] = fds[i];
        }
    }
    if (count == 0)
    {
        Sleep((DWORD)timeout_ms);
        return 0;
    }
    int ready = WSAPoll(open, count, timeout_ms);
    for (unsigned i = 0; ready > 0 && i < count; i++)
    {
        fds[from[i]].revents = open[i].revents;
    }
    return compat_result(ready);
}

ssize_t getrandom(void *buf, size_t len, unsigned flags)
{
    return BCryptGenRandom(NULL, buf, (ULONG)len, BCRYPT_USE_SYSTEM_PREFERRED_RNG) == 0 ? (ssize_t)len : -1;
}

/* UTF-8, as the manifest says the ANSI calls take, so no wide ones needed */
bool host_replace(const char *from, const char *to)
{
    return MoveFileExA(from, to, MOVEFILE_REPLACE_EXISTING) != 0;
}

bool host_disk_space(const char *dir, uint64_t *total, uint64_t *free_bytes)
{
    ULARGE_INTEGER available, size;
    if (!GetDiskFreeSpaceExA(dir, &available, &size, NULL))
    {
        return false;
    }
    *total = size.QuadPart;
    *free_bytes = available.QuadPart;
    return true;
}

/* The address of the first network that's up and leads somewhere (has a
 * gateway), so not a virtual machine's own network */
bool host_network_address(char *ip, size_t len)
{
    ULONG size = 32 * 1024;
    IP_ADAPTER_ADDRESSES *list = malloc(size);
    if (list == NULL ||
        GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS, NULL, list, &size) != NO_ERROR)
    {
        free(list);
        return false;
    }
    bool found = false;
    for (IP_ADAPTER_ADDRESSES *a = list; a != NULL && !found; a = a->Next)
    {
        if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK ||
            a->FirstGatewayAddress == NULL || a->FirstUnicastAddress == NULL)
        {
            continue;
        }
        const struct sockaddr_in *in = (const struct sockaddr_in *)a->FirstUnicastAddress->Address.lpSockaddr;
        found = inet_ntop(AF_INET, (void *)&in->sin_addr, ip, len) != NULL;
    }
    free(list);
    return found;
}

/* What's typed at the terminal it was started in, if it was: without waiting */
size_t host_console_read(char *buf, size_t cap)
{
    HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
    DWORD got = 0, waiting = 0;
    if (GetFileType(in) == FILE_TYPE_PIPE)
    {
        if (!PeekNamedPipe(in, NULL, 0, NULL, &waiting, NULL) || waiting == 0 ||
            !ReadFile(in, buf, waiting < cap ? waiting : (DWORD)cap, &got, NULL))
        {
            return 0;
        }
        return got;
    }
    // A console: its input is keys, read as they're typed
    INPUT_RECORD record;
    size_t n = 0;
    while (n < cap && PeekConsoleInputA(in, &record, 1, &got) && got == 1)
    {
        if (!ReadConsoleInputA(in, &record, 1, &got) || got != 1)
        {
            break;
        }
        if (record.EventType == KEY_EVENT && record.Event.KeyEvent.bKeyDown && record.Event.KeyEvent.uChar.AsciiChar)
        {
            char c = record.Event.KeyEvent.uChar.AsciiChar;
            buf[n++] = c == '\r' ? '\n' : c;
            putchar(buf[n - 1]);
        }
    }
    return n;
}

/* Start it again, with the same command line */
bool host_restart(void)
{
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(NULL, path, MAX_PATH);
    wchar_t *command = _wcsdup(GetCommandLineW());
    STARTUPINFOW startup = { .cb = sizeof(startup) };
    PROCESS_INFORMATION process;
    bool started = n > 0 && n < MAX_PATH && command != NULL &&
                   CreateProcessW(path, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process);
    free(command);
    return started;
}
