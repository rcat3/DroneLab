/*
 * Whole video frames between the sender and its ffmpeg children, for lib/comm/sender/native_frames.dart through
 * dart:ffi (libdronelab_fx; built by app/windows/CMakeLists.txt).
 *
 * Why: a Dart child process's pipes hand over small chunks (about 32 KB) through the isolate's event loop, which
 * at the 3840x1920 frames of a 360 session (11 MB, 30 a second) is more than one thread can do. Here a pipe is
 * made by this library (a named pipe on Windows, a FIFO elsewhere, for the tests), ffmpeg is given its path in
 * place of pipe:0 / pipe:1, and a thread of this library moves whole frames into and out of memory the Dart side
 * only looks at.
 *
 *   dl_src   ffmpeg writes frames, a thread reads them into four buffers; the newest complete one is "ready" and
 *            stays put while a reader holds it (two readers: the program's clock and the preview). One ffmpeg per
 *            source: when it ends the last frame stays.
 *   dl_sink  frames to ffmpeg: dl_sink_begin gives a buffer to fill (NULL if the encoder is behind: drop the
 *            frame), dl_sink_commit hands it to the writing thread.
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define DL_EXPORT __declspec(dllexport)
typedef CRITICAL_SECTION dl_mutex;
typedef CONDITION_VARIABLE dl_cond;
typedef HANDLE dl_thread;
#define THREAD_RET DWORD WINAPI
static void mutex_init(dl_mutex *m) { InitializeCriticalSection(m); }
static void mutex_lock(dl_mutex *m) { EnterCriticalSection(m); }
static void mutex_unlock(dl_mutex *m) { LeaveCriticalSection(m); }
static void mutex_free(dl_mutex *m) { DeleteCriticalSection(m); }
static void cond_init(dl_cond *c) { InitializeConditionVariable(c); }
static void cond_wait(dl_cond *c, dl_mutex *m) { SleepConditionVariableCS(c, m, 200); }
static void cond_signal(dl_cond *c) { WakeConditionVariable(c); }
static int thread_start(dl_thread *t, LPTHREAD_START_ROUTINE fn, void *arg)
{
    *t = CreateThread(NULL, 0, fn, arg, 0, NULL);
    return *t != NULL;
}
static void thread_join(dl_thread t)
{
    WaitForSingleObject(t, INFINITE);
    CloseHandle(t);
}
#else
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#define DL_EXPORT __attribute__((visibility("default")))
typedef pthread_mutex_t dl_mutex;
typedef pthread_cond_t dl_cond;
typedef pthread_t dl_thread;
#define THREAD_RET void *
static void mutex_init(dl_mutex *m) { pthread_mutex_init(m, NULL); }
static void mutex_lock(dl_mutex *m) { pthread_mutex_lock(m); }
static void mutex_unlock(dl_mutex *m) { pthread_mutex_unlock(m); }
static void mutex_free(dl_mutex *m) { pthread_mutex_destroy(m); }
static void cond_init(dl_cond *c) { pthread_cond_init(c, NULL); }
static void cond_wait(dl_cond *c, dl_mutex *m)
{
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_nsec += 200 * 1000000L;
    if (ts.tv_nsec >= 1000000000L) {
        ts.tv_sec++;
        ts.tv_nsec -= 1000000000L;
    }
    pthread_cond_timedwait(c, m, &ts);
}
static void cond_signal(dl_cond *c) { pthread_cond_signal(c); }
static int thread_start(dl_thread *t, void *(*fn)(void *), void *arg) { return pthread_create(t, NULL, fn, arg) == 0; }
static void thread_join(dl_thread t) { pthread_join(t, NULL); }
#endif

/* ------------------------------------------------------------------ the pipe */

typedef struct {
#ifdef _WIN32
    HANDLE h, ev, quit; /* quit: set to cancel a wait at once */
#else
    int fd;
    char path[600];
#endif
    volatile int cancel;
    int reading; /* we read what ffmpeg writes */
} dl_pipe;

#ifdef _WIN32

static int pipe_create(dl_pipe *p, const char *path, int reading, int bufsz)
{
    memset(p, 0, sizeof *p);
    p->reading = reading;
    p->h = CreateNamedPipeA(path,
                            (reading ? PIPE_ACCESS_INBOUND : PIPE_ACCESS_OUTBOUND) | FILE_FLAG_OVERLAPPED |
                                FILE_FLAG_FIRST_PIPE_INSTANCE,
                            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, 1, bufsz,
                            bufsz, 0, NULL);
    if (p->h == INVALID_HANDLE_VALUE) {
        p->h = NULL;
        return 0;
    }
    p->ev = CreateEventA(NULL, TRUE, FALSE, NULL);
    p->quit = CreateEventA(NULL, TRUE, FALSE, NULL);
    return p->ev != NULL && p->quit != NULL;
}

/* Waits for the transfer in [ov]: 1 when it is done, 0 when cancelled (and the transfer is cancelled). */
static int pipe_wait(dl_pipe *p, OVERLAPPED *ov)
{
    HANDLE hs[2] = {p->ev, p->quit};
    DWORD n;
    if (WaitForMultipleObjects(2, hs, FALSE, INFINITE) == WAIT_OBJECT_0)
        return 1;
    CancelIoEx(p->h, ov);
    GetOverlappedResult(p->h, ov, &n, TRUE);
    return 0;
}

static void pipe_cancel(dl_pipe *p)
{
    p->cancel = 1;
    if (p->quit)
        SetEvent(p->quit);
}

/* Waits for the other end; 1 when it has connected, 0 if cancelled or failed. */
static int pipe_accept(dl_pipe *p)
{
    OVERLAPPED ov;
    DWORD n;
    memset(&ov, 0, sizeof ov);
    ov.hEvent = p->ev;
    ResetEvent(p->ev);
    if (ConnectNamedPipe(p->h, &ov))
        return 1;
    DWORD e = GetLastError();
    if (e == ERROR_PIPE_CONNECTED)
        return 1;
    if (e != ERROR_IO_PENDING)
        return 0;
    if (!pipe_wait(p, &ov))
        return 0;
    return GetOverlappedResult(p->h, &ov, &n, FALSE) ? 1 : 0;
}

/* One overlapped transfer of up to [n] bytes: the bytes moved, 0 at the end of the pipe, -1 if cancelled or failed. */
static int64_t pipe_io(dl_pipe *p, uint8_t *buf, int64_t want, int out)
{
    OVERLAPPED ov;
    DWORD got = 0, n = (DWORD)(want > (1 << 24) ? (1 << 24) : want);
    memset(&ov, 0, sizeof ov);
    ov.hEvent = p->ev;
    ResetEvent(p->ev);
    BOOL ok = out ? WriteFile(p->h, buf, n, &got, &ov) : ReadFile(p->h, buf, n, &got, &ov);
    if (!ok) {
        DWORD e = GetLastError();
        if (e != ERROR_IO_PENDING)
            return (e == ERROR_BROKEN_PIPE || e == ERROR_PIPE_NOT_CONNECTED || e == ERROR_NO_DATA) ? 0 : -1;
        if (!pipe_wait(p, &ov))
            return -1;
        if (!GetOverlappedResult(p->h, &ov, &got, FALSE)) {
            e = GetLastError();
            return (e == ERROR_BROKEN_PIPE || e == ERROR_NO_DATA) ? 0 : -1;
        }
    }
    return got;
}

static void pipe_close(dl_pipe *p)
{
    if (p->h)
        CloseHandle(p->h);
    if (p->ev)
        CloseHandle(p->ev);
    if (p->quit)
        CloseHandle(p->quit);
    p->h = NULL;
    p->ev = NULL;
    p->quit = NULL;
}

#else /* a FIFO, for the tests on Linux */

static int pipe_create(dl_pipe *p, const char *path, int reading, int bufsz)
{
    (void)bufsz;
    memset(p, 0, sizeof *p);
    p->fd = -1;
    p->reading = reading;
    strncpy(p->path, path, sizeof p->path - 1);
    signal(SIGPIPE, SIG_IGN);
    unlink(path);
    if (mkfifo(path, 0600) != 0)
        return 0;
    if (reading) {
        p->fd = open(path, O_RDONLY | O_NONBLOCK);
        if (p->fd < 0)
            return 0;
    }
    return 1;
}

static int pipe_accept(dl_pipe *p)
{
    if (p->reading)
        return 1; /* poll() waits for the writer to turn up */
    for (;;) {
        p->fd = open(p->path, O_WRONLY | O_NONBLOCK);
        if (p->fd >= 0)
            return 1;
        if (errno != ENXIO || p->cancel)
            return 0;
        usleep(20000);
    }
}

static int64_t pipe_io(dl_pipe *p, uint8_t *buf, int64_t want, int out)
{
    for (;;) {
        struct pollfd pf = {p->fd, (short)(out ? POLLOUT : POLLIN), 0};
        int r = poll(&pf, 1, 100);
        if (p->cancel)
            return -1;
        if (r < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        if (r == 0)
            continue;
        if (out ? (pf.revents & (POLLERR | POLLHUP)) : !(pf.revents & POLLIN))
            return (pf.revents & (POLLHUP | POLLERR)) ? 0 : -1;
        ssize_t k = out ? write(p->fd, buf, (size_t)want) : read(p->fd, buf, (size_t)want);
        if (k < 0) {
            if (errno == EAGAIN || errno == EINTR)
                continue;
            return errno == EPIPE ? 0 : -1;
        }
        return k;
    }
}

static void pipe_cancel(dl_pipe *p) { p->cancel = 1; }

static void pipe_close(dl_pipe *p)
{
    if (p->fd >= 0)
        close(p->fd);
    p->fd = -1;
    if (p->path[0])
        unlink(p->path);
}

#endif

/* Exactly [n] bytes, or fewer if the pipe ends or is cancelled: the number moved. */
static int64_t pipe_full(dl_pipe *p, uint8_t *buf, int64_t n, int out)
{
    int64_t done = 0;
    while (done < n) {
        int64_t k = pipe_io(p, buf + done, n - done, out);
        if (k <= 0)
            break;
        done += k;
    }
    return done;
}

/* ------------------------------------------------------------------ a source of frames */

#define SRC_BUFFERS 4
#define SRC_SLOTS 2

typedef void (*dl_frame_cb)(int64_t generation); /* from the reading thread; -1 when the pipe has ended */

typedef struct {
    dl_pipe pipe;
    int64_t size;
    uint8_t *buf[SRC_BUFFERS];
    int ready;              /* the newest complete frame, -1 before the first */
    int held[SRC_SLOTS];    /* what each reader is looking at, -1 none */
    int64_t gen;            /* frames completed */
    volatile int state;     /* 0 waiting for ffmpeg, 1 running, 2 ended */
    dl_mutex m;
    dl_thread thread;
    int started;
    dl_frame_cb cb;
} dl_src;

static THREAD_RET src_main(void *arg)
{
    dl_src *s = (dl_src *)arg;
    if (!pipe_accept(&s->pipe)) {
        s->state = 2;
        if (s->cb)
            s->cb(-1);
        return 0;
    }
    s->state = 1;
    for (;;) {
        /* A buffer that is neither the ready one nor held by a reader */
        int back = -1;
        mutex_lock(&s->m);
        for (int i = 0; i < SRC_BUFFERS && back < 0; i++) {
            int used = i == s->ready;
            for (int k = 0; k < SRC_SLOTS; k++)
                used |= i == s->held[k];
            if (!used)
                back = i;
        }
        mutex_unlock(&s->m);
        if (back < 0 || pipe_full(&s->pipe, s->buf[back], s->size, 0) != s->size)
            break;
        mutex_lock(&s->m);
        s->ready = back;
        s->gen++;
        int64_t g = s->gen;
        mutex_unlock(&s->m);
        if (s->cb)
            s->cb(g);
    }
    s->state = 2;
    if (s->cb)
        s->cb(-1);
    return 0;
}

/* A source reading frames of [size] bytes from the pipe [path] (which this makes: start ffmpeg with it as its output
 * file after this returns). NULL if the pipe or the memory can't be had. [cb] may be NULL. */
DL_EXPORT dl_src *dl_src_open(const char *path, int64_t size, dl_frame_cb cb)
{
    dl_src *s = (dl_src *)calloc(1, sizeof *s);
    if (!s)
        return NULL;
    s->size = size;
    s->ready = -1;
    s->cb = cb;
    for (int k = 0; k < SRC_SLOTS; k++)
        s->held[k] = -1;
    mutex_init(&s->m);
    for (int i = 0; i < SRC_BUFFERS; i++) {
        s->buf[i] = (uint8_t *)malloc((size_t)size);
        if (!s->buf[i])
            goto fail;
    }
    if (!pipe_create(&s->pipe, path, 1, 4 << 20))
        goto fail;
    if (!thread_start(&s->thread, src_main, s)) {
        pipe_close(&s->pipe);
        goto fail;
    }
    s->started = 1;
    return s;
fail:
    for (int i = 0; i < SRC_BUFFERS; i++)
        free(s->buf[i]);
    mutex_free(&s->m);
    free(s);
    return NULL;
}

DL_EXPORT int64_t dl_src_generation(dl_src *s)
{
    mutex_lock(&s->m);
    int64_t g = s->gen;
    mutex_unlock(&s->m);
    return g;
}

/* 0 waiting for ffmpeg to connect, 1 running, 2 ended (the last frame is still there). */
DL_EXPORT int32_t dl_src_state(dl_src *s) { return s->state; }

/* The newest complete frame, held for reader [slot] (0 or 1) until it takes another; NULL before the first. */
DL_EXPORT const uint8_t *dl_src_take(dl_src *s, int32_t slot)
{
    if (slot < 0 || slot >= SRC_SLOTS)
        return NULL;
    mutex_lock(&s->m);
    s->held[slot] = s->ready;
    const uint8_t *p = s->ready < 0 ? NULL : s->buf[s->ready];
    mutex_unlock(&s->m);
    return p;
}

/* Stops the thread (a blocked read is cancelled) and frees it all. The callback is not called after this returns. */
DL_EXPORT void dl_src_close(dl_src *s)
{
    if (!s)
        return;
    s->cb = NULL;
    pipe_cancel(&s->pipe);
    if (s->started)
        thread_join(s->thread);
    pipe_close(&s->pipe);
    for (int i = 0; i < SRC_BUFFERS; i++)
        free(s->buf[i]);
    mutex_free(&s->m);
    free(s);
}

/* ------------------------------------------------------------------ a sink of frames */

typedef struct {
    dl_pipe pipe;
    int64_t size;
    uint8_t *buf[2];
    int filling, pending, writing; /* buffer indexes, -1 none */
    int64_t written;
    volatile int state; /* 0 waiting for ffmpeg, 1 running, 2 ended */
    volatile int stop;
    dl_mutex m;
    dl_cond c;
    dl_thread thread;
    int started;
} dl_sink;

static THREAD_RET sink_main(void *arg)
{
    dl_sink *s = (dl_sink *)arg;
    if (!pipe_accept(&s->pipe)) {
        s->state = 2;
        return 0;
    }
    s->state = 1;
    for (;;) {
        mutex_lock(&s->m);
        while (s->pending < 0 && !s->stop)
            cond_wait(&s->c, &s->m);
        if (s->stop) {
            mutex_unlock(&s->m);
            break;
        }
        s->writing = s->pending;
        s->pending = -1;
        int w = s->writing;
        mutex_unlock(&s->m);
        int64_t n = pipe_full(&s->pipe, s->buf[w], s->size, 1);
        mutex_lock(&s->m);
        s->writing = -1;
        if (n == s->size)
            s->written++;
        mutex_unlock(&s->m);
        if (n != s->size)
            break;
    }
    s->state = 2;
    return 0;
}

/* A sink writing frames of [size] bytes to the pipe [path] (which this makes: start ffmpeg with it as an input file
 * after this returns). NULL if the pipe or the memory can't be had. */
DL_EXPORT dl_sink *dl_sink_open(const char *path, int64_t size)
{
    dl_sink *s = (dl_sink *)calloc(1, sizeof *s);
    if (!s)
        return NULL;
    s->size = size;
    s->filling = s->pending = s->writing = -1;
    mutex_init(&s->m);
    cond_init(&s->c);
    for (int i = 0; i < 2; i++) {
        s->buf[i] = (uint8_t *)malloc((size_t)size);
        if (!s->buf[i])
            goto fail;
    }
    if (!pipe_create(&s->pipe, path, 0, 4 << 20))
        goto fail;
    if (!thread_start(&s->thread, sink_main, s)) {
        pipe_close(&s->pipe);
        goto fail;
    }
    s->started = 1;
    return s;
fail:
    for (int i = 0; i < 2; i++)
        free(s->buf[i]);
    mutex_free(&s->m);
    free(s);
    return NULL;
}

/* A buffer of [size] bytes to fill with the next frame, or NULL if the one before is still waiting to be written
 * (the encoder is behind: drop this frame). */
DL_EXPORT uint8_t *dl_sink_begin(dl_sink *s)
{
    uint8_t *p = NULL;
    mutex_lock(&s->m);
    if (s->filling >= 0) {
        p = s->buf[s->filling];
    } else if (s->pending < 0) {
        int i = s->writing == 0 ? 1 : 0;
        s->filling = i;
        p = s->buf[i];
    }
    mutex_unlock(&s->m);
    return p;
}

/* Hands the buffer from dl_sink_begin to the writing thread. */
DL_EXPORT void dl_sink_commit(dl_sink *s)
{
    mutex_lock(&s->m);
    if (s->filling >= 0) {
        s->pending = s->filling;
        s->filling = -1;
        cond_signal(&s->c);
    }
    mutex_unlock(&s->m);
}

DL_EXPORT int32_t dl_sink_state(dl_sink *s) { return s->state; }

/* Frames written whole. */
DL_EXPORT int64_t dl_sink_written(dl_sink *s)
{
    mutex_lock(&s->m);
    int64_t n = s->written;
    mutex_unlock(&s->m);
    return n;
}

/* Stops the thread (a blocked write is cancelled) and frees it all. */
DL_EXPORT void dl_sink_close(dl_sink *s)
{
    if (!s)
        return;
    s->stop = 1;
    pipe_cancel(&s->pipe);
    mutex_lock(&s->m);
    cond_signal(&s->c);
    mutex_unlock(&s->m);
    if (s->started)
        thread_join(s->thread);
    pipe_close(&s->pipe);
    for (int i = 0; i < 2; i++)
        free(s->buf[i]);
    mutex_free(&s->m);
    free(s);
}
