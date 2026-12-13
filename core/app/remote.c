/*
 * Phone remote (see remote.h).
 *
 * Two small servers, both on non-blocking BSD sockets and run from
 * remote_poll():
 *
 *   DNS, on port 53, answers every name with the board's own address. Phones
 *   check for a working internet connection when they join a network, by
 *   fetching a known page; when that comes back as something else, they
 *   take it to be a sign-in page and show it. That's how the remote's page
 *   opens by itself.
 *
 *   HTTP, on port 80, serves the page (remote_page.c) and a small JSON API
 *   that it calls:
 *
 *     GET  /api/info      pattern and reaction names: patterns as [slot, name]
 *     GET  /api/state     the toys, their channels and what's playing
 *   For the toys (app/toys.h), c= is channels, a bit for each, V1 the
 *   lowest; left out, it's all of them:
 *     POST /api/level?c=<channels>&v=<level, 0 to 20>[&release=1]
 *     POST /api/play?c=<channels>&p=<pattern, or -1 to stop>
 *     POST /api/react?c=<channels>&m=<mode, 0 to stop>
 *     POST /api/speed?c=<channels>&v=<percent>   patterns' speed, each channel's own
 *     POST /api/scan?on=<1 or 0>
 *     POST /api/autotoys?on=<1 or 0>  whether connected toys come back by themselves
 *     POST /api/releasetoys           let every toy go, still remembered, for the phone to take
 *     POST /api/connect?d=<slot>      connect, or disconnect if connected
 *     POST /api/stop                  everything, as the Stop button
 *     POST /api/show?f=<feature>&p=<page>     bring a page on screen
 *     POST /api/message?append=<1 or 0>&show=<1 or 0>   the body (UTF-8) to
 *                                     the Terminal feature, and show it there
 *     POST /api/clear                 clear the Terminal
 *     POST /api/termsize?s=<0 to fit, or 1 to 6 for 8 to 48 px>   its letter size
 *     POST /api/display?[b=<percent>][&rot=<quarter turns>][&start=<startup choice>]
 *                       [&remote=<1 or 0>]   the brightness, rotation, what's
 *                                     shown at startup, and whether the
 *                                     remote starts at power-up, as in Settings
 *     POST /api/ring?[on=<1 or 0>][&c=<color>]   the voice ring
 *     POST /api/vis?v=<style>[&show=1]  the Sound Visualizer's style, and bring
 *                                     it on screen
 *     GET  /api/tracks    the sound player's tracks: the SD card's, then the
 *                         "sent" sounds others sent, which come and go (the
 *                         state's sound "tracks" changes when they do)
 *     GET  /api/chime     whether a sound for something's playing (POST /api/sound?chime=)
 *     GET  /api/hotspot   (the app only, over Bluetooth) the hotspot: on,
 *                                     its name, password and join text,
 *                                     phones joined, start at power-up
 *     POST /api/hotspot?[on=<1 or 0>][&new=1][&auto=<1 or 0>]   switch it
 *                                     on or off, a new password, at power-up
 *     GET  /api/rules     (the app only, over Bluetooth) the wearer's rules
 *                                     (rules.h): each class's policy, the
 *                                     people, the toys' mappings and the
 *                                     screen's controls, for the app to take on
 *     GET  /api/about     the board: firmware, build, MAC addresses, housing,
 *                                     uptime and battery, for the app's About page
 *     POST /api/voice?[p=<preset>][&speaker=<1 or 0>][&v=<percent>][&loud=<0 off, 1 to 4>]
 *                                     the voice effect, Play on speaker, Effect
 *                                     Volume and Loud room
 *     POST /api/sound?[play=<1 or 0>][&skip=<1 or -1>][&t=<track>][&seek=<ms>][&chime=<track>][&chimestop=1]
 *                     [&v=<percent>][&r=<audio_repeat_t>][&auto=<1 or 0>]   the
 *                                     sound player: play or pause, the next or
 *                                     last track, play a track, move in it,
 *                                     and its options
 *
 *     POST /api/nav?d=<l, r, u or d>  one step as a swipe would: to the next page
 *                                     of the feature, the one before, the feature
 *                                     above or the one below (the app only)
 *     POST /api/picture?f=&p=&del=1   delete a picture others sent, the page
 *                                     the state's "recv" lists (the app only)
 *     GET  /api/screen?p=<piece>      (the app only, over Bluetooth) a snapshot
 *                                     of the screen, 160 px wide, RGB565 as
 *                                     little-endian bytes in base64, in "n"
 *                                     pieces that fit an answer: {"w","h",
 *                                     "n","p","d"}. Piece 0 takes the picture.
 *
 *     GET  /api/shots                 (the app only) the screenshots on the SD
 *                                     card: {"present","shots":[names],"more"}
 *     POST /api/shots?del=<name>      delete one, and answer the same
 *     GET  /api/shot?f=<name>&p=<piece>[&full=1]   one of them: shrunk to
 *                                     160 px wide like /api/screen, or with
 *                                     full=1 a PNG of it, in pieces
 *                                     ("size" is its length)
 *
 *     GET  /api/storage               (the app only) the SD card: {"present",
 *                                     "total_kb", "free_kb", "busy" (a file's coming),
 *                                     "result" (what the last delete came to:
 *                                     save_result_t), "pictures" and "sounds":
 *                                     the files' names, with extensions, and
 *                                     "more" if there's too many to list}
 *     POST /api/storage?kind=<0 pictures, 1 sounds>&del=<name>   delete a file
 *                                     from it, and answer the same
 *
 *   The POSTs answer with the state, so the page shows the change at once.
 *   Each request has its own connection ("Connection: close"), which keeps
 *   this simple, and is quick enough on the board's own network.
 */
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "app/battery.h"
#include "app/comm.h"
#include "app/direct.h"
#include "app/toys.h"
#include "app/others.h"
#include "app/pictures.h"
#include "app/rules.h"
#include "app/screenshot.h"
#include "app/message.h"
#include "app/patterns.h"
#include "app/reactive.h"
#include "app/remote.h"
#include "app/settings.h"
#include "app/storage_save.h"
#include "app/utf8.h"
#include "audio/audio_player.h"
#include "audio/seal_test.h"
#include "audio/speaker.h"
#include "audio/voice_fx.h"
#include "audio/voice_lab.h"
#include "hal.h"
#include "lvgl.h"
#include "ui/ui.h"
#include "ui/ui_internal.h"
#include "ui/voice_ring.h"

#if RCAT_HAVE_NETWORK

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

#ifndef HTTP_PORT
#define HTTP_PORT           80
#endif
#ifndef DNS_PORT
#define DNS_PORT            53
#endif
#define MAX_CLIENTS         4
#define REQUEST_MAX         2048        // headers and body
#define BODY_MAX            8192        // the longest answer: /api/info, with every page's name
#define CLIENT_TIMEOUT_MS   5000
#define SCAN_MS             30000       // a search from the page runs this long
#define MAX_KNOWN           8           // phones that have opened the page
#define PASSWORD_LEN        10

extern const char remote_page[];
extern const size_t remote_page_len;

typedef struct
{
    int fd;                 // -1 when the slot's free
    uint32_t since_ms;
    uint32_t addr;
    size_t in_len;
    char in[REQUEST_MAX + 1];
    const char *request_body;   // within in, once the headers are all there
    size_t request_body_len;
    bool responding;
    char head[256];
    size_t head_len;
    const char *body;
    size_t body_len;
    size_t sent;            // of the head, then the body
    char json[BODY_MAX];
} client_t;

static bool running;
static int http_sock = -1;
static int dns_sock = -1;
static client_t *clients;           // MAX_CLIENTS of them, from LVGL's memory (PSRAM)
static uint32_t known[MAX_KNOWN];   // addresses that have opened the page
static size_t known_next;
static uint32_t scan_until;
static bool scan_ours;              // the page started the search, so it stops it
static const char *notice;          // for the page, after a request that couldn't be done
static uint32_t now;
static char join_text[80];

/* ----- The hotspot's name and password ----- */

static char random_char(const char *alphabet)
{
    size_t n = strlen(alphabet);
    uint32_t limit = UINT32_MAX - UINT32_MAX % n;     // so each one is equally likely
    uint32_t r;
    do
    {
        r = rcat_hal_random();
    } while (r >= limit);
    return alphabet[r % n];
}

/* Letters and numbers that can't be mistaken for one another */
static void make_credentials(bool new_name)
{
    const settings_t *s = settings_get();
    char ssid[SETTINGS_REMOTE_LEN];
    char password[SETTINGS_REMOTE_LEN];
    snprintf(ssid, sizeof(ssid), "%s", s->remote_ssid);
    if (new_name || ssid[0] == '\0')
    {
        static const char prefix[] = "DroneLab-";
        size_t n = sizeof(prefix) - 1;
        memcpy(ssid, prefix, n);
        for (int i = 0; i < 4; i++)
        {
            ssid[n + i] = random_char("ABCDEFGHJKMNPQRSTUVWXYZ23456789");
        }
        ssid[n + 4] = '\0';
    }
    for (int i = 0; i < PASSWORD_LEN; i++)
    {
        password[i] = random_char("abcdefghjkmnpqrstuvwxyz23456789");
    }
    password[PASSWORD_LEN] = '\0';
    settings_set_remote(ssid, password);
}

static void ensure_credentials(void)
{
    if (settings_get()->remote_ssid[0] == '\0' || strlen(settings_get()->remote_password) < 8)
    {
        make_credentials(true);
    }
    snprintf(join_text, sizeof(join_text), "WIFI:T:WPA;S:%s;P:%s;;", settings_get()->remote_ssid,
             settings_get()->remote_password);
}

const char *remote_ssid(void)
{
    ensure_credentials();
    return settings_get()->remote_ssid;
}

const char *remote_password(void)
{
    ensure_credentials();
    return settings_get()->remote_password;
}

const char *remote_join_text(void)
{
    ensure_credentials();
    return join_text;
}

/* ----- Sockets ----- */

static int open_socket(int type, uint16_t port)
{
    int fd = socket(AF_INET, type, 0);
    if (fd < 0)
    {
        return -1;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in addr = { 0 };
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons(port);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0
        || (type == SOCK_STREAM && listen(fd, MAX_CLIENTS) != 0))
    {
        close(fd);
        return -1;
    }
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
    return fd;
}

/* Say once whether a socket opened, or why it didn't. */
static void report_socket(const char *what, int fd)
{
    static int last_errno[2] = { -1, -1 };
    int which = strcmp(what, "DNS") == 0;
    if (fd >= 0)
    {
        printf("remote: %s ready\n", what);
        last_errno[which] = -1;
    }
    else if (errno != last_errno[which])
    {
        printf("remote: %s socket didn't open (errno %d), trying again\n", what, errno);
        last_errno[which] = errno;
    }
}

static void close_client(client_t *c)
{
    if (c->fd >= 0)
    {
        close(c->fd);
    }
    c->fd = -1;
}

static void close_all(void)
{
    if (clients != NULL)
    {
        for (int i = 0; i < MAX_CLIENTS; i++)
        {
            close_client(&clients[i]);
        }
    }
    if (http_sock >= 0)
    {
        close(http_sock);
    }
    if (dns_sock >= 0)
    {
        close(dns_sock);
    }
    http_sock = -1;
    dns_sock = -1;
}

/* ----- DNS: every name is the board ----- */

static int dns_logged;

static void answer_dns(void)
{
    uint8_t buf[512];
    struct sockaddr_in from;
    socklen_t from_len = sizeof(from);
    int len;
    while ((len = recvfrom(dns_sock, buf, sizeof(buf) - 16, MSG_DONTWAIT, (struct sockaddr *)&from, &from_len)) > 0)
    {
        from_len = sizeof(from);
        // A query (QR 0, opcode 0) with at least one question
        if (len < 12 || (buf[2] & 0xF8) != 0 || (buf[4] << 8 | buf[5]) == 0)
        {
            continue;
        }
        // Find the end of the first question: its name, then type and class.
        int at = 12;
        while (at < len && buf[at] != 0)
        {
            at += buf[at] + 1;
        }
        at += 1 + 4;
        if (at > len)
        {
            continue;
        }
        uint16_t type = (uint16_t)(buf[at - 4] << 8 | buf[at - 3]);
        bool is_a = type == 1 && buf[at - 2] == 0 && buf[at - 1] == 1;     // A, IN
        if (dns_logged < 20)
        {
            // The first few, to see what phones look up
            char name[64];
            size_t n = 0;
            for (int i = 12; i < at - 5 && buf[i] != 0 && n < sizeof(name) - 1;)
            {
                int label = buf[i++];
                if (n > 0 && n < sizeof(name) - 1)
                {
                    name[n++] = '.';
                }
                for (int k = 0; k < label && i < at - 5 && n < sizeof(name) - 1; k++)
                {
                    name[n++] = (char)buf[i++];
                }
            }
            name[n] = '\0';
            printf("remote: DNS %s (type %u) from %s\n", name, type, inet_ntoa(from.sin_addr));
            dns_logged++;
        }

        buf[2] = 0x80 | (buf[2] & 0x01);    // a response, keeping RD
        buf[3] = 0x80;                      // RA, no error
        buf[4] = 0;
        buf[5] = 1;                         // the one question
        buf[6] = 0;
        buf[7] = is_a ? 1 : 0;              // an answer, for an address; none for anything else
        memset(buf + 8, 0, 4);
        if (is_a)
        {
            struct in_addr ip;
            inet_aton(RCAT_HAL_HOTSPOT_ADDRESS, &ip);
            const uint8_t answer[12] = {
                0xC0, 0x0C,         // the name in the question
                0, 1, 0, 1,         // A, IN
                0, 0, 0, 10,        // for 10 seconds
                0, 4,
            };
            memcpy(buf + at, answer, sizeof(answer));
            memcpy(buf + at + sizeof(answer), &ip.s_addr, 4);
            at += sizeof(answer) + 4;
        }
        sendto(dns_sock, buf, at, MSG_DONTWAIT, (struct sockaddr *)&from, sizeof(from));
    }
}

/* ----- JSON ----- */

typedef struct
{
    char *p;
    size_t len;
    size_t cap;
} json_t;

static void jprintf(json_t *j, const char *fmt, ...)
{
    if (j->len >= j->cap)
    {
        return;
    }
    va_list args;
    va_start(args, fmt);
    int n = vsnprintf(j->p + j->len, j->cap - j->len, fmt, args);
    va_end(args);
    if (n > 0)
    {
        j->len += (size_t)n;
        if (j->len > j->cap)
        {
            j->len = j->cap;
        }
    }
}

static void jstring(json_t *j, const char *s)
{
    jprintf(j, "\"");
    for (; *s != '\0'; s++)
    {
        unsigned char ch = (unsigned char)*s;
        if (ch == '"' || ch == '\\')
        {
            jprintf(j, "\\%c", ch);
        }
        else if (ch < 0x20)
        {
            jprintf(j, "\\u%04x", ch);
        }
        else
        {
            jprintf(j, "%c", ch);
        }
    }
    jprintf(j, "\"");
}

static const char *state_name(toy_state_t state)
{
    switch (state)
    {
    case TOY_CONNECTING: return "connecting";
    case TOY_CONNECTED: return "connected";
    case TOY_FAILED: return "failed";
    case TOY_LOST: return "lost";
    default: return "found";
    }
}

static void write_state(json_t *j)
{
    char status[40] = "";
    uint8_t reaction = toys_reaction();
    if (reaction != REACTIVE_OFF)
    {
        reactive_status((reactive_mode_t)reaction, status, sizeof(status));
    }
    jprintf(j, "{\"scan\":%d,\"auto\":%d,\"speed\":%u,\"hold\":%d,\"react\":%d,\"status\":", toys_scanning() ? 1 : 0,
            toys_auto() ? 1 : 0, toys_speed(TOYS_ALL_CHANNELS), settings_get()->toy_release_to_zero ? 0 : 1, (int)reaction);
    jstring(j, status);
    jprintf(j, ",\"notice\":");
    jstring(j, notice != NULL ? notice : "");
    notice = NULL;
    size_t feature, page;
    ui_current(&feature, &page);
    jprintf(j, ",\"screen\":[%u,%u],\"pages\":[", (unsigned)feature, (unsigned)page);
    // How many pages each feature has, for the app to ask for the lists
    // again when they change, and which are pictures others sent
    for (size_t f = 0; f < ui_feature_count(); f++)
    {
        jprintf(j, "%s%u", f ? "," : "", (unsigned)ui_page_count(f));
    }
    jprintf(j, "],\"recv\":[");
    bool first_recv = true;
    for (size_t f = 0; f < ui_feature_count(); f++)
    {
        for (size_t p = 0; p < ui_page_count(f); p++)
        {
            if (pictures_page_kept(ui_page_object(f, p)))
            {
                jprintf(j, "%s[%u,%u]", first_recv ? "" : ",", (unsigned)f, (unsigned)p);
                first_recv = false;
            }
        }
    }
    jprintf(j, "],\"term_size\":%d,\"term_scale\":%d,\"message\":", settings_get()->terminal_size,
            message_scale());
    jstring(j, message_text());
    const settings_t *s = settings_get();
    jprintf(j, ",\"display\":{\"brightness\":%u,\"rotation\":%u,\"startup\":%d,\"remote_auto\":%u,\"uptime\":%lu,"
            "\"speaker\":%u,\"quarter_turns\":%d",
            s->brightness, s->rotation, ui_find_startup_choice(s->startup_image), s->remote_autostart,
            (unsigned long)(now / 1000), s->speaker, settings_quarter_turns_allowed() ? 1 : 0);
    battery_status_t battery;
    if (battery_latest(&battery))
    {
        jprintf(j, ",\"battery\":{\"percent\":%u,\"volts\":%.2f,\"charging\":%d}", battery.percent,
                battery.volts, battery.charging ? 1 : 0);
    }
    jprintf(j, "}");
    if (voice_ring_available())
    {
        jprintf(j, ",\"ring\":{\"on\":%u,\"color\":%u}", s->voice_ring, s->voice_ring_color);
    }
    if (ui_visualizer_count() > 0)
    {
        jprintf(j, ",\"vis\":%u", s->visualizer < ui_visualizer_count() ? s->visualizer : 0);
    }
    if (voice_fx_available())
    {
        // noise: the room in the microphones, as Loud room measures it
        jprintf(j, ",\"voice\":{\"preset\":%u,\"speaker\":%d,\"volume\":%u,\"fitted\":%d,\"loud\":%u,\"noise\":%.0f}",
                s->voice_effect, voice_fx_speaker_on() ? 1 : 0, s->voice_volume, speaker_start() ? 1 : 0,
                s->voice_loud_room, voice_fx_noise_floor_db());
    }
    if (seal_test_available())
    {
        const seal_result_t *r = seal_test_result();
        jprintf(j, ",\"seal\":{\"phase\":%d,\"left\":%d", (int)seal_test_phase(), seal_test_seconds_left());
        if (seal_test_phase() == SEAL_FEEDBACK)
        {
            jprintf(j, ",\"gain\":%.0f", seal_test_feedback_gain_db());
        }
        if (seal_test_phase() == SEAL_DONE)
        {
            jprintf(j, ",\"mode\":%d", (int)r->mode);
            if (r->mode == SEAL_TEST_FEEDBACK)
            {
                // null: it didn't feed back by the top
                if (isnan(r->feedback_db))
                {
                    jprintf(j, ",\"feedback\":null");
                }
                else
                {
                    jprintf(j, ",\"feedback\":%.0f", r->feedback_db);
                }
            }
            else
            {
                // grades: leak, echo, mics, spare
                jprintf(j, ",\"room\":%.1f,\"leak\":%.1f,\"echo\":%.1f,\"mics\":%.1f,\"spare\":%.1f,"
                           "\"grades\":[%d,%d,%d,%d]",
                        r->room_db, r->leak_db, r->cancelled_db, isnan(r->balance_db) ? 0.0f : r->balance_db,
                        r->spare_db, (int)r->leak, (int)r->cancelled, (int)r->balance, (int)r->spare);
            }
            if (r->mode == SEAL_TEST_FULL)
            {
                jprintf(j, ",\"leak_range\":[%.1f,%.1f],\"echo_range\":[%.1f,%.1f],\"loud\":{\"leak\":%.1f,"
                           "\"echo\":%.1f,\"grade\":%d},\"broadband_spare\":%.1f,\"bands\":[",
                        r->leak_min, r->leak_max, r->cancelled_min, r->cancelled_max, r->loud_leak_db,
                        r->loud_cancelled_db, (int)r->loud, r->broadband_spare_db);
                for (int i = 0; i < SEAL_BAND_COUNT; i++)
                {
                    const seal_band_t *b = &r->bands[i];
                    jprintf(j, "%s{\"hz\":%.0f,\"leak\":%.1f,\"echo\":%.1f,\"spare\":%.1f,\"noisy\":%d}",
                            i ? "," : "", b->hz, b->leak_db, b->cancelled_db, b->spare_db, b->noisy ? 1 : 0);
                }
                jprintf(j, "]");
            }
            jprintf(j, ",\"advice\":");
            jstring(j, r->advice);
        }
        jprintf(j, "}");
    }
    if (audio_player_available())
    {
        uint32_t position, length;
        audio_player_progress(&position, &length);
        jprintf(j, ",\"sound\":{\"track\":%u,\"playing\":%d,\"position\":%lu,\"length\":%lu,\"volume\":%u,"
                   "\"repeat\":%u,\"autoplay\":%u,\"chime\":%d,\"tracks\":%lu}",
                (unsigned)audio_player_current(), audio_player_is_playing() ? 1 : 0, (unsigned long)position,
                (unsigned long)length, s->sound_volume, s->sound_repeat, s->sound_autoplay,
                audio_player_chiming() ? 1 : 0, (unsigned long)audio_player_tracks_changes());
    }
    // The toys' channels, V1 first, and the screen's controls
    jprintf(j, ",\"channels\":[");
    for (uint8_t c = 0; c < TOYS_CHANNELS; c++)
    {
        const toy_channel_t *ch = toys_channel(c);
        jprintf(j, "%s{\"level\":%u,\"out\":%u,\"pattern\":%d,\"react\":%d,\"speed\":%u,\"driven\":%d}", c ? "," : "",
                ch->level, ch->out, ch->pattern, ch->react, ch->speed, toys_driven(c) ? 1 : 0);
    }
    toys_control_t controls[TOYS_SCREEN_CONTROLS];
    int control_count = toys_screen_controls(controls);
    jprintf(j, "],\"mapped\":%u,\"controls\":[", toys_channels_mapped());
    for (int i = 0; i < control_count; i++)
    {
        jprintf(j, "%s{\"label\":", i ? "," : "");
        jstring(j, controls[i].label);
        jprintf(j, ",\"channels\":%u}", controls[i].channels);
    }
    jprintf(j, "],\"devices\":[");
    bool first = true;
    for (size_t i = 0; i < TOYS_MAX_DEVICES; i++)
    {
        const toy_t *d = toys_device(i);
        if (d == NULL)
        {
            continue;
        }
        jprintf(j, "%s{\"slot\":%u,\"addr\":\"%02x%02x%02x%02x%02x%02x\",\"name\":", first ? "" : ",",
                (unsigned)i, d->addr[0], d->addr[1], d->addr[2], d->addr[3], d->addr[4], d->addr[5]);
        first = false;
        jstring(j, d->name);
        jprintf(j, ",\"maker\":");
        jstring(j, d->maker != NULL ? d->maker : "");
        jprintf(j, ",\"model\":");
        jstring(j, d->model != NULL ? d->model : d->name);
        jprintf(j, ",\"state\":\"%s\",\"battery\":%d,\"outputs\":[", state_name(d->state), d->battery);
        for (uint8_t o = 0; o < d->output_count; o++)
        {
            const toy_output_t *out = &d->outputs[o];
            jprintf(j, "%s{\"kind\":\"%s\",\"max\":%u,\"level\":%u,\"channel\":%d}", o ? "," : "",
                    toys_output_name(out->kind), out->max, out->level,
                    out->channel < TOYS_CHANNELS ? out->channel : -1);
        }
        jprintf(j, "]}");
    }
    jprintf(j, "]");

    // The favourite patterns' hash, and how much room for them, for the app
    jprintf(j, ",\"favs\":\"%08lx\",\"favmax\":%d", (unsigned long)patterns_favourites_hash(),
            rcat_hal_patterns_available() ? RCAT_HAL_PATTERNS_SIZE : 0);
    // Commands from others in the comm channel, for each kind: the rules'
    // policy, what's ignored, and who sent the last that was done
    jprintf(j, ",\"rules\":\"%08lx\",\"edited\":%d,\"others\":[", (unsigned long)rules_hash(),
            rules_edited() ? 1 : 0);
    for (int k = 0; k < OTHERS_KIND_COUNT; k++)
    {
        uint32_t age = 0;
        const char *last = others_last((others_kind_t)k, now, &age);
        jprintf(j, "%s{\"class\":%d,\"permission\":%d,\"ignore\":%d,\"offered\":%d,\"last\":", k ? "," : "",
                others_class((others_kind_t)k), (int)others_permission((others_kind_t)k),
                (int)others_ignoring((others_kind_t)k), (int)others_offered((others_kind_t)k));
        jstring(j, last != NULL ? last : "");
        jprintf(j, ",\"age\":%lu}", (unsigned long)(age / 1000));
    }
    jprintf(j, "]}");
}

/* Which housing the board's in, for the app to leave out what it hasn't got:
 * "speaker", or "low-profile", which has no speaker. */
static const char *housing_name(void)
{
    return settings_speaker_fitted() ? "speaker" : "low-profile";
}

static void write_mac(json_t *j, const char *name, bool (*read)(uint8_t[6]))
{
    uint8_t mac[6];
    if (read(mac))
    {
        jprintf(j, ",\"%s\":\"%02X:%02X:%02X:%02X:%02X:%02X\"", name, mac[0], mac[1], mac[2], mac[3], mac[4],
                mac[5]);
    }
}

/* Whether a chime's playing (audio_player_chime): small, for the app to
 * ask often while it plays one. */
static void write_chime(json_t *j)
{
    jprintf(j, "{\"chime\":%d}", audio_player_chiming() ? 1 : 0);
}

/* The board, for the app's About page. */
static void write_about(json_t *j)
{
    jprintf(j, "{\"firmware\":");
    jstring(j, rcat_hal_firmware_version());
    jprintf(j, ",\"built\":");
    jstring(j, rcat_hal_firmware_built());
    jprintf(j, ",\"board\":");
    jstring(j, RCAT_BOARD_NAME);
    write_mac(j, "wifi_mac", rcat_hal_mac_address);
    write_mac(j, "bt_mac", rcat_hal_bt_mac_address);
    jprintf(j, ",\"housing\":\"%s\",\"uptime\":%lu", housing_name(), (unsigned long)(rcat_hal_millis() / 1000));
    battery_status_t battery;
    if (battery_latest(&battery))
    {
        jprintf(j, ",\"battery\":{\"percent\":%u,\"volts\":%.2f,\"charging\":%d}", battery.percent,
                battery.volts, battery.charging ? 1 : 0);
    }
    jprintf(j, "}");
}

/* The comm channel's settings, as on its Comm Setup page. */
static void write_comm(json_t *j)
{
    const settings_t *s = settings_get();
    // mute_forced: the speaker goes quiet while it sends whatever mute says,
    // as HiveMind has an effect of its own (voice_fx_comm_has_own)
    jprintf(j, "{\"available\":%d,\"mode\":%d,\"mute\":%u,\"mute_forced\":%d,\"show\":%u,\"voice\":%d,"
               "\"talk\":%d,\"talk_now\":%d,\"housing\":\"%s\",\"voices\":[",
            comm_available() ? 1 : 0, (int)comm_mode(), s->comm_mute_speaker,
            settings_speaker_fitted() && voice_fx_comm_has_own() ? 1 : 0, s->comm_auto_show,
            // Without a speaker, HiveMind's effect is the Voice page's, the only one
            settings_speaker_fitted() ? comm_voice_effect() : (int)s->voice_effect,
            (int)comm_talk_to(), (int)comm_talk_now(), housing_name());
    for (size_t i = 0; i < voice_fx_preset_count(); i++)
    {
        jprintf(j, "%s", i ? "," : "");
        jstring(j, voice_fx_preset_name(i));
    }
    jprintf(j, "]");
    if (direct_available())
    {
        jprintf(j, ",\"direct\":{\"on\":%d,\"keyed\":%u,\"group\":", direct_running() ? 1 : 0, s->direct_keyed);
        jstring(j, direct_group_name());
        jprintf(j, ",\"name\":");
        jstring(j, direct_own_name());
        uint8_t id[4];
        direct_group_id(id);
        jprintf(j, ",\"id\":\"%02x%02x%02x%02x\",\"channel\":%u,\"lr\":%d,\"scanning\":%d}", id[0], id[1],
                id[2], id[3], direct_channel(), direct_long_range() ? 1 : 0, direct_scanning() ? 1 : 0);
    }
    jprintf(j, "}");
}

static void write_info(json_t *j)
{
    jprintf(j, "{\"firmware\":");
    jstring(j, rcat_hal_firmware_version());
    jprintf(j, ",\"built\":");
    jstring(j, rcat_hal_firmware_built());
    // Each [its slot, its name], as listed: the favourites, then the built-in ones
    jprintf(j, ",\"patterns\":[");
    for (size_t i = 0; i < patterns_count(); i++)
    {
        jprintf(j, "%s[%d,", i ? "," : "", patterns_listed(i));
        jstring(j, patterns_name((size_t)patterns_listed(i)));
        jprintf(j, "]");
    }
    jprintf(j, "],\"modes\":[");
    bool first = true;
    for (int m = REACTIVE_OFF + 1; m < REACTIVE_COUNT; m++)
    {
        if (reactive_available((reactive_mode_t)m))
        {
            jprintf(j, "%s[%d,", first ? "" : ",", m);
            jstring(j, reactive_name((reactive_mode_t)m));
            jprintf(j, "]");
            first = false;
        }
    }
    jprintf(j, "],\"max_connected\":%d,\"channel_count\":%d,\"screen_controls\":%d,\"message_max\":%d,"
               "\"features\":[",
            TOYS_MAX_CONNECTED, TOYS_CHANNELS, TOYS_SCREEN_CONTROLS, MESSAGE_MAX);
    for (size_t f = 0; f < ui_feature_count(); f++)
    {
        jprintf(j, "%s[", f ? "," : "");
        jstring(j, ui_feature_name(f));
        jprintf(j, ",[");
        for (size_t p = 0; p < ui_page_count(f); p++)
        {
            jprintf(j, "%s", p ? "," : "");
            jstring(j, ui_page_name(f, p));
        }
        jprintf(j, "]]");
    }
    jprintf(j, "],\"presets\":[");
    for (size_t i = 0; voice_fx_available() && i < voice_fx_preset_count(); i++)
    {
        jprintf(j, "%s", i ? "," : "");
        jstring(j, voice_fx_preset_name(i));
    }
    jprintf(j, "],\"startup_choices\":[");
    for (size_t i = 0; i < ui_startup_choice_count(); i++)
    {
        jprintf(j, "%s", i ? "," : "");
        jstring(j, ui_startup_choice_label(i));
    }
    jprintf(j, "],\"ring_colors\":[");
    for (uint8_t i = 0; voice_ring_available() && i < voice_ring_color_count(); i++)
    {
        jprintf(j, "%s[", i ? "," : "");
        jstring(j, voice_ring_color_name(i));
        jprintf(j, ",\"#%06lx\"]", (unsigned long)voice_ring_color_rgb(i));
    }
    jprintf(j, "],\"visualizers\":[");
    for (size_t i = 0; i < ui_visualizer_count(); i++)
    {
        jprintf(j, "%s", i ? "," : "");
        jstring(j, ui_visualizer_name(i));
    }
    jprintf(j, "]}");
}

/* As many track names as fit, so it's always whole JSON */
static void write_tracks(json_t *j)
{
    jprintf(j, "{\"tracks\":[");
    size_t count = audio_player_available() ? audio_player_track_count() : 0;
    size_t i = 0;
    for (; i < count; i++)
    {
        const char *name = audio_player_track_name(i);
        // Room for this one escaped, at worst, and the end
        if (j->len + 6 * strlen(name) + 32 > j->cap)
        {
            break;
        }
        jprintf(j, "%s", i ? "," : "");
        jstring(j, name);
    }
    // The last so many are sounds others sent (sounds.h), not the SD card's
    jprintf(j, "],\"more\":%d,\"sent\":%u}", i < count ? 1 : 0,
            (unsigned)(audio_player_available() ? audio_player_sent_count() : 0));
}

/* ----- The SD card, for the app's saving to it ----- */

static int query_int(const char *query, const char *name, int fallback);
static bool query_str(const char *query, const char *name, char *out, size_t cap);

static int storage_result;      // of the last delete

typedef struct
{
    json_t *j;
    bool first;
    bool full;
} listing_t;

static void list_name(const char *name, void *user)
{
    listing_t *l = user;
    // Room for this one escaped, at worst, and the end
    if (l->full || l->j->len + 6 * strlen(name) + 96 > l->j->cap)
    {
        l->full = true;
        return;
    }
    jprintf(l->j, "%s", l->first ? "" : ",");
    jstring(l->j, name);
    l->first = false;
}

static void write_storage(json_t *j)
{
    uint64_t total = 0, free_bytes = 0;
    bool present = storage_save_present();
    if (present && !storage_save_space(&total, &free_bytes))
    {
        total = free_bytes = 0;
    }
    jprintf(j, "{\"present\":%d,\"total_kb\":%lu,\"free_kb\":%lu,\"busy\":%d,\"result\":%d,\"pictures\":[",
            present ? 1 : 0, (unsigned long)(total / 1024), (unsigned long)(free_bytes / 1024),
            storage_save_busy() ? 1 : 0, storage_result);
    listing_t l = { j, true, false };
    storage_save_list(SAVE_PICTURE, list_name, &l);
    jprintf(j, "],\"sounds\":[");
    l.first = true;
    storage_save_list(SAVE_SOUND, list_name, &l);
    jprintf(j, "],\"more\":%d}", l.full ? 1 : 0);
}

/* POST /api/storage?kind=&del=<name> */
static void set_storage(const char *query)
{
    char name[SAVE_NAME_MAX + 1];
    int kind = query_int(query, "kind", -1);
    if (kind >= 0 && query_str(query, "del", name, sizeof(name)))
    {
        storage_result = storage_save_delete((uint8_t)kind, name);
    }
}

/* ----- Requests ----- */

/* The value of name in a query string ("a=1&b=2"), or fallback. */
static int query_int(const char *query, const char *name, int fallback)
{
    size_t n = strlen(name);
    for (const char *q = query; q != NULL && *q != '\0';)
    {
        if (strncmp(q, name, n) == 0 && q[n] == '=')
        {
            return atoi(q + n + 1);
        }
        q = strchr(q, '&');
        if (q != NULL)
        {
            q++;
        }
    }
    return fallback;
}

/* The first character of name's value, or 0 */
static char query_char(const char *query, const char *name)
{
    size_t n = strlen(name);
    for (const char *q = query; q != NULL && *q != '\0';)
    {
        if (strncmp(q, name, n) == 0 && q[n] == '=')
        {
            return q[n + 1] == '&' ? '\0' : q[n + 1];
        }
        q = strchr(q, '&');
        if (q != NULL)
        {
            q++;
        }
    }
    return '\0';
}

/* Channels, as c= gives them (a bit for each, V1 the lowest), or all of
 * them. */
static uint8_t query_channels(const char *query)
{
    return (uint8_t)(query_int(query, "c", TOYS_ALL_CHANNELS) & TOYS_ALL_CHANNELS);
}

/* Whether any of the channels is driven by a pattern or the reaction. */
static bool any_driven(uint8_t channels)
{
    for (uint8_t c = 0; c < TOYS_CHANNELS; c++)
    {
        if ((channels & (1u << c)) && toys_driven(c))
        {
            return true;
        }
    }
    return false;
}

/* The value of name in a query string, %-decoded into out (cap bytes), or
 * false if it isn't there. */
static bool query_str(const char *query, const char *name, char *out, size_t cap)
{
    size_t n = strlen(name);
    for (const char *q = query; q != NULL && *q != '\0';)
    {
        if (strncmp(q, name, n) == 0 && q[n] == '=')
        {
            size_t len = 0;
            for (const char *v = q + n + 1; *v != '\0' && *v != '&' && len + 1 < cap; v++)
            {
                if (*v == '%' && v[1] != '\0' && v[2] != '\0')
                {
                    char hex[3] = { v[1], v[2], '\0' };
                    out[len++] = (char)strtol(hex, NULL, 16);
                    v += 2;
                }
                else
                {
                    out[len++] = *v == '+' ? ' ' : *v;
                }
            }
            out[len] = '\0';
            utf8_trim(out);     // cut to fit, not partway through a character
            return true;
        }
        q = strchr(q, '&');
        if (q != NULL)
        {
            q++;
        }
    }
    return false;
}

/* Change them: m the mode, mute 0 or 1, show SETTINGS_SHOW_* bits. */
static void set_comm(const char *query)
{
    const settings_t *s = settings_get();
    int mode = query_int(query, "m", -1);
    if (mode >= 0 && mode < COMM_MODE_COUNT)
    {
        comm_set_mode((comm_mode_t)mode);
    }
    // From apps before COMM_VERSION 11: the channel to talk to
    int talk = query_int(query, "talk", -1);
    if (talk >= 0 && talk < COMM_TALK_COUNT)
    {
        comm_talk_to_channel((comm_transport_t)talk);
    }
    int voice = query_int(query, "voice", -2);
    if (voice >= -1)
    {
        comm_set_voice_effect(voice);
    }
    int mute = query_int(query, "mute", s->comm_mute_speaker);
    int show = query_int(query, "show", s->comm_auto_show);
    if (mute != s->comm_mute_speaker || show != s->comm_auto_show)
    {
        settings_set_comm_options(mute != 0, (uint8_t)show);
    }

    // Direct comms: direct=0 or 1, and its group: key=32 hex digits (or
    // empty for the open group), group=its name, name=this board's; or
    // name= on its own
    int direct = query_int(query, "direct", -1);
    if (direct == 1)
    {
        direct_start();
    }
    else if (direct == 0)
    {
        direct_stop();
    }
    if (query_int(query, "scan", 0))
    {
        direct_scan();
    }
    char hex[40], group[SETTINGS_DIRECT_NAME_LEN], name[SETTINGS_DIRECT_NAME_LEN];
    if (query_str(query, "key", hex, sizeof(hex)))
    {
        uint8_t key[SETTINGS_DIRECT_KEY_LEN];
        bool keyed = strlen(hex) == 2 * sizeof(key);
        for (size_t i = 0; keyed && i < sizeof(key); i++)
        {
            char byte[3] = { hex[2 * i], hex[2 * i + 1], '\0' };
            char *end;
            key[i] = (uint8_t)strtol(byte, &end, 16);
            keyed = *end == '\0';
        }
        if (!query_str(query, "group", group, sizeof(group)))
        {
            group[0] = '\0';
        }
        if (!query_str(query, "name", name, sizeof(name)))
        {
            name[0] = '\0';
        }
        int channel = query_int(query, "ch", DIRECT_CHANNEL_DEFAULT);
        int lr = query_int(query, "lr", 0);
        direct_set_group(keyed ? key : NULL, group, name, (uint8_t)channel, lr != 0);
    }
    else if (query_str(query, "name", name, sizeof(name)))
    {
        // Just this board's name, in the group it's in
        const settings_t *s = settings_get();
        if (strcmp(name, s->direct_name) != 0)
        {
            uint8_t key[SETTINGS_DIRECT_KEY_LEN];
            memcpy(key, s->direct_key, sizeof(key));
            snprintf(group, sizeof(group), "%s", s->direct_group);
            direct_set_group(s->direct_keyed ? key : NULL, group, name, s->direct_channel, s->direct_long_range != 0);
        }
    }
}

/* Carry out an API command. Returns false if there's no such command. */
/* The feature called name, or -1 */
static int find_feature(const char *name)
{
    for (size_t f = 0; f < ui_feature_count(); f++)
    {
        if (strcmp(ui_feature_name(f), name) == 0)
        {
            return (int)f;
        }
    }
    return -1;
}

static bool run_command(const char *name, const char *query, const char *body, size_t body_len)
{
    if (strcmp(name, "level") == 0)
    {
        // c= the channels, together; v= the level
        uint8_t channels = query_channels(query);
        int level = query_int(query, "v", 0);
        if (level >= 0)
        {
            // Let go, with Hold off: back to 0, as on the screen
            if (query_int(query, "release", 0) && settings_get()->toy_release_to_zero && !any_driven(channels))
            {
                level = 0;
            }
            toys_set_level(channels, (uint8_t)(level > TOYS_LEVEL_TOP ? TOYS_LEVEL_TOP : level));
        }
    }
    else if (strcmp(name, "play") == 0)
    {
        int pattern = query_int(query, "p", -1);
        if (pattern >= 0 && toys_connected_count() == 0)
        {
            notice = "Connect a toy first";
        }
        toys_play(query_channels(query), pattern);
    }
    else if (strcmp(name, "react") == 0)
    {
        int mode = query_int(query, "m", REACTIVE_OFF);
        if (mode < 0 || mode >= REACTIVE_COUNT || !reactive_available((reactive_mode_t)mode))
        {
            mode = REACTIVE_OFF;
        }
        toys_react(query_channels(query), (uint8_t)mode);
    }
    else if (strcmp(name, "speed") == 0)
    {
        toys_set_speed(query_channels(query), (uint16_t)LV_CLAMP(TOYS_SPEED_MIN, query_int(query, "v", 100), TOYS_SPEED_MAX));
    }
    else if (strcmp(name, "scan") == 0)
    {
        if (query_int(query, "on", 1))
        {
            if (!toys_scanning())
            {
                if (toys_scan_start())
                {
                    scan_ours = true;
                }
                else
                {
                    notice = "No Bluetooth";
                }
            }
            scan_until = now + SCAN_MS;
        }
        else if (scan_ours)
        {
            toys_scan_stop();
            scan_ours = false;
            scan_until = 0;
        }
    }
    else if (strcmp(name, "releasetoys") == 0)
    {
        toys_release_all();
    }
    else if (strcmp(name, "autotoys") == 0)
    {
        toys_set_auto(query_int(query, "on", 1) != 0);
    }
    else if (strcmp(name, "connect") == 0)
    {
        int slot = query_int(query, "d", -1);
        const toy_t *d = slot >= 0 ? toys_device((size_t)slot) : NULL;
        if (d != NULL)
        {
            bool connecting = d->state != TOY_CONNECTING && d->state != TOY_CONNECTED;
            if (!toys_toggle((size_t)slot) && connecting)
            {
                notice = toys_connected_count() >= TOYS_MAX_CONNECTED ? "Only 3 at once" : "Wait for the other one";
            }
        }
    }
    else if (strcmp(name, "stop") == 0)
    {
        others_stop_by_wearer(true);
    }
    else if (strcmp(name, "allow") == 0)
    {
        others_allow();
    }
    else if (strcmp(name, "show") == 0)
    {
        int f = query_int(query, "f", -1), p = query_int(query, "p", 0);
        if (f >= 0 && p >= 0)
        {
            ui_show((size_t)f, (size_t)p);
        }
    }
    else if (strcmp(name, "nav") == 0)
    {
        char d = query_char(query, "d");
        ui_step(d == 'r' ? 1 : d == 'l' ? -1 : 0, d == 'd' ? 1 : d == 'u' ? -1 : 0);
    }
    else if (strcmp(name, "picture") == 0)
    {
        int f = query_int(query, "f", -1), p = query_int(query, "p", -1);
        void *page = f >= 0 && p >= 0 ? ui_page_object((size_t)f, (size_t)p) : NULL;
        if (page != NULL && query_int(query, "del", 0) == 1 && pictures_page_kept(page))
        {
            pictures_delete_page(page);
        }
    }
    else if (strcmp(name, "message") == 0)
    {
        message_set(body, body_len, query_int(query, "append", 0) != 0);
        int terminal = find_feature("Terminal");
        if (query_int(query, "show", 1) && terminal >= 0)
        {
            ui_show((size_t)terminal, 0);
        }
    }
    else if (strcmp(name, "clear") == 0)
    {
        message_clear();
    }
    else if (strcmp(name, "termsize") == 0)
    {
        int size = query_int(query, "s", 0);
        settings_set_terminal_size((uint8_t)(size >= 0 && size <= 6 ? size : 0));
    }
    else if (strcmp(name, "display") == 0)
    {
        // As the Settings pages do
        int brightness = query_int(query, "b", -1);
        if (brightness >= 0)
        {
            brightness = brightness < 1 ? 1 : brightness > 100 ? 100 : brightness;
            rcat_hal_backlight_set((uint8_t)brightness);
            settings_set_brightness((uint8_t)brightness);
        }
        int rotation = query_int(query, "rot", -1);
        if (rotation >= 0 && rotation <= 3)
        {
            rotation = settings_allowed_rotation((uint8_t)rotation);
        }
        if (rotation >= 0 && rotation <= 3 && rotation != settings_get()->rotation)
        {
            rcat_hal_display_set_rotation((uint8_t)rotation);
            settings_set_rotation((uint8_t)rotation);
        }
        int startup = query_int(query, "start", -1);
        if (startup >= 0 && (size_t)startup < ui_startup_choice_count())
        {
            settings_set_startup_image(ui_startup_choice_value((size_t)startup));
        }
        int autostart = query_int(query, "remote", -1);
        if (autostart >= 0)
        {
            settings_set_remote_autostart(autostart != 0);
        }
        // The model (SETTINGS_SPEAKER_*), as Settings' Model page: it takes
        // a restart, which restart=1 does. 3 asks again at the next start.
        int speaker = query_int(query, "speaker", -1);
        if (speaker >= SETTINGS_SPEAKER_FITTED && speaker <= SETTINGS_SPEAKER_ASK)
        {
            settings_set_speaker((uint8_t)speaker);
        }
#if RCAT_FEATURE_LEVEL
        // The Level, over the whole screen, as Setup's Level button
        int level = query_int(query, "level", -1);
        if (level == 1)
        {
            level_open();
        }
        else if (level == 0)
        {
            level_close();
        }
#endif
        if (query_int(query, "restart", 0) == 1)
        {
            settings_save_now();
            rcat_hal_restart();
        }
    }
    else if (strcmp(name, "ring") == 0 && voice_ring_available())
    {
        // As the Voice Ring page does; the page catches up and shows it
        const settings_t *s = settings_get();
        int on = query_int(query, "on", s->voice_ring);
        int color = query_int(query, "c", s->voice_ring_color);
        if (color < 0 || color >= voice_ring_color_count())
        {
            color = s->voice_ring_color;
        }
        settings_set_voice_ring(on != 0, (uint8_t)color);
    }
    else if (strcmp(name, "vis") == 0 && ui_visualizer_count() > 0)
    {
        // As the Sound Visualizer's own page does; it catches up and shows it
        int style = query_int(query, "v", -1);
        if (style >= 0 && (size_t)style < ui_visualizer_count())
        {
            settings_set_visualizer((uint8_t)style);
        }
        for (size_t f = 0; query_int(query, "show", 0) && f < ui_feature_count(); f++)
        {
            if (strcmp(ui_feature_name(f), UI_SOUND_VISUALIZER) == 0)
            {
                ui_show(f, 0);
            }
        }
    }
    else if (strcmp(name, "voice") == 0 && voice_fx_available())
    {
        // As the Voice Effect and Effect Volume pages do
        int preset = query_int(query, "p", -1);
        if (preset >= 0 && (size_t)preset < voice_fx_preset_count())
        {
            voice_fx_set_preset((size_t)preset);
            settings_set_voice_effect((uint8_t)preset);
        }
        int speaker = query_int(query, "speaker", -1);
        if (speaker >= 0)
        {
            voice_fx_set_speaker(speaker != 0);
        }
        int volume = query_int(query, "v", -1);
        if (volume >= 0)
        {
            volume = volume > 100 ? 100 : volume;
            voice_fx_set_volume((uint8_t)volume);
            settings_set_voice_volume((uint8_t)volume);
        }
        int loud = query_int(query, "loud", -1);
        if (loud >= 0 && loud <= VOICE_FX_LOUD_LEVELS)
        {
            voice_fx_set_loud_room(loud);
            settings_set_voice_loud_room((uint8_t)loud);
        }
    }
    else if (strcmp(name, "seal") == 0 && seal_test_available())
    {
        // start=2 runs the full seal test and 3 the feedback check (1 was
        // the quick test, gone); start=0 stops it
        int start = query_int(query, "start", -1);
        if (start == SEAL_TEST_FULL + 1 || start == SEAL_TEST_FEEDBACK + 1)
        {
            seal_test_start((seal_mode_t)(start - 1));
        }
        else if (query_int(query, "start", -1) == 0)
        {
            seal_test_cancel();
        }
    }
    else if (strcmp(name, "sound") == 0 && audio_player_available())
    {
        // As the Sound feature's pages do
        size_t count = audio_player_track_count();
        int track = query_int(query, "t", -1);
        int skip = query_int(query, "skip", 0);
        // A short sound for something that happened, over what's playing
        int chime = query_int(query, "chime", -1);
        if (chime >= 0)
        {
            audio_player_chime((size_t)chime);
        }
        if (query_int(query, "chimestop", 0) == 1)
        {
            audio_player_chime_stop();
        }
        if (track >= 0 && (size_t)track < count)
        {
            audio_player_play((size_t)track);
        }
        else if (skip != 0 && count > 0)
        {
            size_t index = (audio_player_current() + count + (skip > 0 ? 1 : count - 1)) % count;
            if (audio_player_is_playing())
            {
                audio_player_play(index);
            }
            else
            {
                audio_player_cue(index);
            }
        }
        int play = query_int(query, "play", -1);
        if (play == 1 && count > 0)
        {
            audio_player_resume();
        }
        else if (play == 0)
        {
            audio_player_pause();
        }
        int seek = query_int(query, "seek", -1);
        if (seek >= 0)
        {
            audio_player_seek((uint32_t)seek);
        }
        int volume = query_int(query, "v", -1);
        if (volume >= 0)
        {
            volume = volume > 100 ? 100 : volume;
            audio_player_set_volume((uint8_t)volume);
            settings_set_sound_volume((uint8_t)volume);
        }
        int repeat = query_int(query, "r", -1);
        if (repeat >= 0 && repeat < AUDIO_REPEAT_COUNT)
        {
            audio_player_set_repeat((audio_repeat_t)repeat);
            settings_set_sound_repeat((uint8_t)repeat);
        }
        int autoplay = query_int(query, "auto", -1);
        if (autoplay >= 0)
        {
            settings_set_sound_autoplay(autoplay != 0);
        }
    }
    else
    {
        return false;
    }
    return true;
}

static void respond(client_t *c, const char *status, const char *type, const char *body, size_t body_len,
                    const char *extra_header)
{
    c->head_len = (size_t)snprintf(c->head, sizeof(c->head),
                                   "HTTP/1.1 %s\r\n"
                                   "Content-Type: %s\r\n"
                                   "Content-Length: %u\r\n"
                                   "Cache-Control: no-store\r\n"
                                   "Connection: close\r\n"
                                   "%s\r\n",
                                   status, type, (unsigned)body_len, extra_header != NULL ? extra_header : "");
    if (c->head_len >= sizeof(c->head))
    {
        c->head_len = sizeof(c->head) - 1;
    }
    c->body = body;
    c->body_len = body_len;
    c->sent = 0;
    c->responding = true;
}

static void respond_json(client_t *c, void (*write)(json_t *))
{
    json_t j = { c->json, 0, sizeof(c->json) };
    write(&j);
    respond(c, "200 OK", "application/json", c->json, j.len, NULL);
}

/* The wearer's rules, as they are on the unit, for the app to take on (over
 * Bluetooth only): each class's policy and what it ignores, and everyone in
 * them, by their whole key. */
static void write_rules(json_t *j)
{
    static const uint8_t classes[] = { RULES_CLASS_DISPLAY, RULES_CLASS_VIBE,     RULES_CLASS_ESTIM,
                                       RULES_CLASS_MACHINE,  RULES_CLASS_PICTURES, RULES_CLASS_SOUNDS };
    jprintf(j, "{\"hash\":\"%08lx\",\"edited\":%d,\"classes\":[", (unsigned long)rules_hash(),
            rules_edited() ? 1 : 0);
    for (size_t i = 0; i < sizeof(classes); i++)
    {
        jprintf(j, "%s{\"id\":%u,\"policy\":%u,\"ignore\":%u}", i ? "," : "", classes[i],
                rules_policy(classes[i]), rules_ignoring(classes[i]));
    }
    jprintf(j, "],\"people\":[");
    for (int i = 0; i < rules_people_count(); i++)
    {
        const rules_person_t *p = rules_person_at(i);
        jprintf(j, "%s{\"key\":\"", i ? "," : "");
        for (int b = 0; b < RULES_KEY_LEN; b++)
        {
            jprintf(j, "%02x", p->key[b]);
        }
        jprintf(j, "\",\"name\":");
        jstring(j, p->name);
        jprintf(j, ",\"flags\":%u,\"allowed\":%u}", p->flags, p->allowed);
    }
    const toys_map_t *maps;
    int map_count = toys_maps(&maps);
    jprintf(j, "],\"toys\":[");
    for (int i = 0; i < map_count; i++)
    {
        const toys_map_t *m = &maps[i];
        jprintf(j, "%s{\"addr\":\"%02x%02x%02x%02x%02x%02x\",\"channels\":[", i ? "," : "", m->addr[0], m->addr[1],
                m->addr[2], m->addr[3], m->addr[4], m->addr[5]);
        for (int o = 0; o < TOYS_MAX_OUTPUTS; o++)
        {
            jprintf(j, "%s%d", o ? "," : "", m->channels[o] < TOYS_CHANNELS ? m->channels[o] : -1);
        }
        jprintf(j, "]}");
    }
    toys_control_t controls[TOYS_SCREEN_CONTROLS];
    int control_count = toys_custom_controls(controls);
    jprintf(j, "],\"controls\":[");
    for (int i = 0; i < control_count; i++)
    {
        jprintf(j, "%s{\"label\":", i ? "," : "");
        jstring(j, controls[i].label);
        jprintf(j, ",\"channels\":%u}", controls[i].channels);
    }
    jprintf(j, "]}");
}

/* The hotspot itself, for the app (over Bluetooth only: a phone on the
 * hotspot can't switch it off under itself): whether it's on, its name and
 * password, what a phone's camera needs to join it, how many phones have,
 * and whether it starts at power-up. hotspot_failed: the last start didn't. */
static bool hotspot_failed;

static void write_hotspot(json_t *j)
{
    jprintf(j, "{\"on\":%d,\"failed\":%d,\"phones\":%d,\"auto\":%u,\"ssid\":", remote_running() ? 1 : 0,
            hotspot_failed ? 1 : 0, remote_phones(), settings_get()->remote_autostart);
    jstring(j, remote_ssid());
    jprintf(j, ",\"password\":");
    jstring(j, remote_password());
    jprintf(j, ",\"join\":");
    jstring(j, remote_join_text());
    jprintf(j, "}");
}

/* POST /api/hotspot?[on=<1 or 0>][&new=1][&auto=<1 or 0>]: as the WiFi
 * Hotspot Remote page's switch, New password and At power-up. */
static void set_hotspot(const char *query)
{
    int autostart = query_int(query, "auto", -1);
    if (autostart >= 0)
    {
        settings_set_remote_autostart(autostart != 0);
    }
    if (query_int(query, "new", 0) == 1)
    {
        remote_new_password();
    }
    int on = query_int(query, "on", -1);
    if (on == 1)
    {
        hotspot_failed = !remote_start();
    }
    else if (on == 0)
    {
        remote_stop();
        hotspot_failed = false;
    }
}

const char *remote_page_html(size_t *len)
{
    *len = remote_page_len;
    return remote_page;
}

/* ----- The screen's snapshot, for the app ----- */

#define SNAP_W          160
#define SNAP_PIECE      5376            // bytes of the picture to an answer, a multiple of 3

static uint16_t *snap;                  // the last one, RGB565, from LVGL's memory (PSRAM)
static int32_t snap_w, snap_h;
static const char *screen_query;

/* Take the screen and shrink it to SNAP_W wide, averaging the pixels that
 * go into each one */
static void take_snap(void)
{
    lv_free(snap);
    snap = NULL;
    int32_t w, h;
    uint16_t *full = screenshot_take(&w, &h);
    if (full == NULL)
    {
        return;
    }
    snap_w = SNAP_W;
    snap_h = (h * SNAP_W + w / 2) / w;
    snap = lv_malloc((size_t)snap_w * snap_h * sizeof(uint16_t));
    for (int32_t y = 0; snap != NULL && y < snap_h; y++)
    {
        int32_t y0 = y * h / snap_h, y1 = (y + 1) * h / snap_h;
        y1 = y1 > y0 ? y1 : y0 + 1;
        for (int32_t x = 0; x < snap_w; x++)
        {
            int32_t x0 = x * w / snap_w, x1 = (x + 1) * w / snap_w;
            x1 = x1 > x0 ? x1 : x0 + 1;
            uint32_t r = 0, g = 0, b = 0, n = 0;
            for (int32_t yy = y0; yy < y1; yy++)
            {
                for (int32_t xx = x0; xx < x1; xx++)
                {
                    uint16_t c = full[(size_t)yy * w + xx];
                    r += (c >> 11) & 0x1f;
                    g += (c >> 5) & 0x3f;
                    b += c & 0x1f;
                    n++;
                }
            }
            snap[(size_t)y * snap_w + x] = (uint16_t)(((r / n) << 11) | ((g / n) << 5) | (b / n));
        }
    }
    lv_free(full);
}

/* One piece of bytes as base64 in {"w","h","n","p","d"}, the pieces that
 * fit an answer ("size" too, if it isn't 0, for a file) */
static void write_piece(json_t *j, const uint8_t *bytes, size_t total, int w, int h, int piece, uint32_t file_size)
{
    static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t room = j->cap > 190 ? (j->cap - 190) / 4 * 3 : 0;
    size_t size = room < SNAP_PIECE ? room : SNAP_PIECE;
    size_t pieces = size > 0 ? (total + size - 1) / size : 0;
    jprintf(j, "{\"w\":%d,\"h\":%d,\"n\":%u,\"p\":%d,\"size\":%u,\"d\":\"", w, h, (unsigned)pieces, piece,
            (unsigned)file_size);
    size_t from = piece > 0 ? (size_t)piece * size : 0;
    size_t to = from + size < total ? from + size : total;
    for (size_t i = from; bytes != NULL && i < to; i += 3)
    {
        uint32_t v = (uint32_t)bytes[i - from] << 16;
        v |= i + 1 < to ? (uint32_t)bytes[i + 1 - from] << 8 : 0;
        v |= i + 2 < to ? bytes[i + 2 - from] : 0;
        char out[5] = { digits[v >> 18], digits[(v >> 12) & 63], i + 1 < to ? digits[(v >> 6) & 63] : '=',
                        i + 2 < to ? digits[v & 63] : '=', '\0' };
        jprintf(j, "%s", out);
    }
    jprintf(j, "\"}");
}

static void write_screen(json_t *j)
{
    int piece = query_int(screen_query, "p", 0);
    if (piece == 0)
    {
        take_snap();
    }
    size_t total = snap != NULL ? (size_t)snap_w * snap_h * 2 : 0;
    size_t room = j->cap > 190 ? (j->cap - 190) / 4 * 3 : 0;
    size_t size = room < SNAP_PIECE ? room : SNAP_PIECE;
    size_t from = piece > 0 ? (size_t)piece * size : 0;
    write_piece(j, snap != NULL && from < total ? (const uint8_t *)snap + from : NULL, total, (int)snap_w, (int)snap_h,
                piece, 0);
    if (from + size >= total)
    {
        lv_free(snap);      // the last piece: no need to keep it
        snap = NULL;
    }
}

/* ----- The card's screenshots, for the app ----- */

static uint16_t *shot_snap;             // the one being looked at, shrunk
static int32_t shot_w, shot_h;
static char shot_name[24];
static const char *shot_query;

static void write_shots(json_t *j)
{
    jprintf(j, "{\"present\":%d,\"shots\":[", storage_save_present() ? 1 : 0);
    listing_t l = { j, true, false };
    screenshot_list(list_name, &l);
    jprintf(j, "],\"more\":%d}", l.full ? 1 : 0);
}

/* GET /api/shot?f=<name>&p=<piece>[&full=1]: the preview (like /api/screen's
 * pieces), or the file itself in pieces */
static void write_shot(json_t *j)
{
    char name[24];
    int piece = query_int(shot_query, "p", 0);
    if (!query_str(shot_query, "f", name, sizeof(name)))
    {
        jprintf(j, "{\"w\":0,\"h\":0,\"n\":0,\"p\":0,\"size\":0,\"d\":\"\"}");
        return;
    }
    size_t room = j->cap > 190 ? (j->cap - 190) / 4 * 3 : 0;
    size_t size = room < SNAP_PIECE ? room : SNAP_PIECE;
    if (query_int(shot_query, "full", 0) == 1)
    {
        uint32_t file = screenshot_size(name);
        size_t from = piece > 0 ? (size_t)piece * size : 0;
        uint8_t *chunk = file > 0 && from < file ? lv_malloc(size) : NULL;
        int got = chunk != NULL ? screenshot_read(name, (uint32_t)from, chunk, size) : 0;
        write_piece(j, got > 0 ? chunk : NULL, file, 0, 0, piece, file);
        lv_free(chunk);
        return;
    }
    if (piece == 0)
    {
        lv_free(shot_snap);
        shot_snap = screenshot_preview(name, &shot_w, &shot_h);
        snprintf(shot_name, sizeof(shot_name), "%s", name);
    }
    else if (shot_snap == NULL || strcmp(name, shot_name) != 0)
    {
        // A later piece of one that's been replaced by another's: say so, and
        // leave the other's alone, which mixing them up wouldn't
        write_piece(j, NULL, 0, 0, 0, piece, 0);
        return;
    }
    size_t total = shot_snap != NULL ? (size_t)shot_w * shot_h * 2 : 0;
    size_t from = piece > 0 ? (size_t)piece * size : 0;
    write_piece(j, shot_snap != NULL && from < total ? (const uint8_t *)shot_snap + from : NULL, total, (int)shot_w,
                (int)shot_h, piece, 0);
    if (from + size >= total)
    {
        lv_free(shot_snap);
        shot_snap = NULL;
        shot_name[0] = '\0';
    }
}

int remote_api(const char *method, const char *target, const char *body, size_t body_len, char *out, size_t cap)
{
    char path[200];
    snprintf(path, sizeof(path), "%s", target);
    char *query = strchr(path, '?');
    if (query != NULL)
    {
        *query++ = '\0';
    }
    void (*write)(json_t *) = NULL;
    if (strcmp(path, "/api/info") == 0)
    {
        write = write_info;
    }
    else if (strcmp(path, "/api/state") == 0)
    {
        write = write_state;
    }
    else if (strcmp(path, "/api/tracks") == 0)
    {
        write = write_tracks;
    }
    else if (strcmp(path, "/api/about") == 0)
    {
        write = write_about;
    }
    else if (strcmp(path, "/api/chime") == 0)
    {
        write = write_chime;
    }
    else if (strcmp(path, "/api/rules") == 0)
    {
        write = write_rules;
    }
    else if (strcmp(path, "/api/screen") == 0)
    {
        screen_query = query;
        write = write_screen;
    }
    else if (strcmp(path, "/api/hotspot") == 0)
    {
        if (strcmp(method, "POST") == 0)
        {
            set_hotspot(query);
        }
        write = write_hotspot;
    }
    else if (strcmp(path, "/api/shot") == 0)
    {
        shot_query = query;
        write = write_shot;
    }
    else if (strcmp(path, "/api/shots") == 0)
    {
        char name[24];
        if (strcmp(method, "POST") == 0 && query_str(query, "del", name, sizeof(name)))
        {
            screenshot_delete(name);
        }
        write = write_shots;
    }
    else if (strcmp(path, "/api/storage") == 0)
    {
        if (strcmp(method, "POST") == 0)
        {
            set_storage(query);
        }
        write = write_storage;
    }
    else if (strcmp(path, "/api/comm") == 0)
    {
        // GET for the comm channel's settings, POST to change them
        if (strcmp(method, "POST") == 0)
        {
            set_comm(query);
        }
        write = write_comm;
    }
    else if (strncmp(path, "/api/", 5) == 0 && strcmp(method, "POST") == 0)
    {
        printf("remote: app %s %s\n", method, path);
        if (run_command(path + 5, query, body, body_len))
        {
            write = write_state;
        }
    }
    if (write == NULL)
    {
        return -1;
    }
    json_t j = { out, 0, cap };
    write(&j);
    return (int)j.len;
}

static void redirect_to_page(client_t *c)
{
    respond(c, "302 Found", "text/html", "", 0, "Location: http://" RCAT_HAL_HOTSPOT_ADDRESS "/\r\n");
}

static bool is_known(uint32_t addr)
{
    for (size_t i = 0; i < MAX_KNOWN; i++)
    {
        if (known[i] == addr)
        {
            return true;
        }
    }
    return false;
}

/* The value of a header, or "" */
static void header_value(const char *request, const char *name, char *out, size_t len)
{
    out[0] = '\0';
    size_t n = strlen(name);
    for (const char *line = strstr(request, "\r\n"); line != NULL; line = strstr(line + 2, "\r\n"))
    {
        const char *h = line + 2;
        if (h[0] == '\r' && h[1] == '\n')
        {
            return;     // the end of the headers
        }
        if (strncasecmp(h, name, n) == 0 && h[n] == ':')
        {
            h += n + 1;
            while (*h == ' ')
            {
                h++;
            }
            size_t vlen = strcspn(h, "\r\n");
            snprintf(out, len, "%.*s", (int)vlen, h);
            return;
        }
    }
}

static void handle_request(client_t *c)
{
    // "GET /path?query HTTP/1.1"
    char method[8], target[200];
    if (sscanf(c->in, "%7s %199s", method, target) != 2)
    {
        respond(c, "400 Bad Request", "text/plain", "", 0, NULL);
        return;
    }
    char host[64];
    header_value(c->in, "Host", host, sizeof(host));
    host[strcspn(host, ":")] = '\0';
    char *query = strchr(target, '?');
    if (query != NULL)
    {
        *query++ = '\0';
    }
    if (strcmp(target, "/api/state") != 0)     // the page asks for that every 0.4 s
    {
        struct in_addr from = { .s_addr = c->addr };
        printf("remote: %s %s %s (host %s)\n", inet_ntoa(from), method, target, host[0] ? host : "none");
    }

    if (host[0] != '\0' && strcmp(host, RCAT_HAL_HOTSPOT_ADDRESS) != 0)
    {
        // A phone checking for the internet, or something else that isn't
        // the page. An iPhone that has seen the page is told it worked, or it
        // offers to leave the network; anything else is sent to the page.
        static const char success[] = "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>";
        if (strcmp(target, "/hotspot-detect.html") == 0 && is_known(c->addr))
        {
            respond(c, "200 OK", "text/html", success, sizeof(success) - 1, NULL);
        }
        else
        {
            redirect_to_page(c);
        }
        return;
    }

    if (strcmp(target, "/") == 0 || strcmp(target, "/index.html") == 0)
    {
        if (!is_known(c->addr))
        {
            known[known_next] = c->addr;
            known_next = (known_next + 1) % MAX_KNOWN;
        }
        respond(c, "200 OK", "text/html; charset=utf-8", remote_page, remote_page_len, NULL);
    }
    else if (strcmp(target, "/api/info") == 0)
    {
        respond_json(c, write_info);
    }
    else if (strcmp(target, "/api/state") == 0)
    {
        respond_json(c, write_state);
    }
    else if (strcmp(target, "/api/tracks") == 0)
    {
        respond_json(c, write_tracks);
    }
    else if (strncmp(target, "/api/", 5) == 0 && strcmp(method, "POST") == 0 && run_command(target + 5, query, c->request_body, c->request_body_len))
    {
        respond_json(c, write_state);
    }
    else if (strncmp(target, "/api/", 5) == 0)
    {
        respond(c, "404 Not Found", "text/plain", "", 0, NULL);
    }
    else
    {
        redirect_to_page(c);
    }
}

/* Read what's arrived, answer once the request is all there, and send as
 * much of the answer as the connection takes. */
static void serve_client(client_t *c)
{
    if (!c->responding)
    {
        int n = recv(c->fd, c->in + c->in_len, REQUEST_MAX - c->in_len, MSG_DONTWAIT);
        if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK))
        {
            close_client(c);
            return;
        }
        if (n > 0)
        {
            c->in_len += (size_t)n;
            c->in[c->in_len] = '\0';
        }
        const char *end = strstr(c->in, "\r\n\r\n");
        if (end != NULL)
        {
            // Wait for the body too, if there is one
            char length[16];
            header_value(c->in, "Content-Length", length, sizeof(length));
            size_t body_len = (size_t)strtoul(length, NULL, 10);
            size_t head_len = (size_t)(end + 4 - c->in);
            if (head_len + body_len > REQUEST_MAX)
            {
                respond(c, "413 Content Too Large", "text/plain", "", 0, NULL);
            }
            else if (c->in_len < head_len + body_len)
            {
                return;
            }
            else
            {
                c->request_body = c->in + head_len;
                c->request_body_len = body_len;
                handle_request(c);
            }
        }
        else if (c->in_len >= REQUEST_MAX)
        {
            respond(c, "431 Request Header Fields Too Large", "text/plain", "", 0, NULL);
        }
        else
        {
            return;
        }
    }

    while (c->sent < c->head_len + c->body_len)
    {
        const char *from;
        size_t len;
        if (c->sent < c->head_len)
        {
            from = c->head + c->sent;
            len = c->head_len - c->sent;
        }
        else
        {
            from = c->body + (c->sent - c->head_len);
            len = c->head_len + c->body_len - c->sent;
        }
        int n = send(c->fd, from, len, MSG_DONTWAIT);
        if (n < 0)
        {
            if (errno != EAGAIN && errno != EWOULDBLOCK)
            {
                close_client(c);
            }
            return;     // full for now: carry on next time
        }
        c->sent += (size_t)n;
    }
    close_client(c);    // all sent
}

static int accepted_logged;

static void accept_clients(void)
{
    for (int i = 0; i < MAX_CLIENTS; i++)
    {
        client_t *c = &clients[i];
        if (c->fd >= 0)
        {
            continue;
        }
        struct sockaddr_in from;
        socklen_t from_len = sizeof(from);
        int fd = accept(http_sock, (struct sockaddr *)&from, &from_len);
        if (fd < 0)
        {
            return;     // nobody waiting
        }
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
        if (accepted_logged < 5)
        {
            printf("remote: connection from %s\n", inet_ntoa(from.sin_addr));
            accepted_logged++;
        }
        c->fd = fd;
        c->addr = from.sin_addr.s_addr;
        c->since_ms = now;
        c->in_len = 0;
        c->in[0] = '\0';
        c->responding = false;
        c->request_body = NULL;
        c->request_body_len = 0;
    }
}

/* ----- Running it ----- */

bool remote_available(void)
{
    return true;
}

bool remote_start(void)
{
    if (running)
    {
        return true;
    }
    if (clients == NULL)
    {
        clients = lv_malloc(MAX_CLIENTS * sizeof(client_t));
        if (clients == NULL)
        {
            return false;
        }
        for (int i = 0; i < MAX_CLIENTS; i++)
        {
            clients[i].fd = -1;
        }
    }
    ensure_credentials();
    if (voice_lab_running())
    {
        voice_lab_stop();   // it uses the WiFi too
    }
    if (!rcat_hal_hotspot_start(settings_get()->remote_ssid, settings_get()->remote_password))
    {
        return false;
    }
    running = true;
    return true;
}

void remote_stop(void)
{
    if (!running)
    {
        return;
    }
    close_all();
    rcat_hal_hotspot_stop();
    running = false;
    printf("remote: off\n");
    memset(known, 0, sizeof(known));
    if (scan_ours)
    {
        toys_scan_stop();
        scan_ours = false;
    }
    scan_until = 0;
}

bool remote_running(void)
{
    return running;
}

void remote_new_password(void)
{
    bool was_running = running;
    remote_stop();
    make_credentials(false);
    ensure_credentials();
    if (was_running)
    {
        remote_start();
    }
}

int remote_phones(void)
{
    return running ? rcat_hal_hotspot_clients() : 0;
}

void remote_poll(uint32_t now_ms)
{
    now = now_ms;
    if (scan_until != 0 && (int32_t)(now - scan_until) >= 0)
    {
        scan_until = 0;
        if (scan_ours)
        {
            toys_scan_stop();
            scan_ours = false;
        }
    }
    if (!running)
    {
        return;
    }
    // The sockets can only be opened once the network's up.
    if (http_sock < 0)
    {
        http_sock = open_socket(SOCK_STREAM, HTTP_PORT);
        report_socket("web page", http_sock);
    }
    if (dns_sock < 0)
    {
        dns_sock = open_socket(SOCK_DGRAM, DNS_PORT);
        report_socket("DNS", dns_sock);
    }
    if (dns_sock >= 0)
    {
        answer_dns();
    }
    if (http_sock < 0)
    {
        return;
    }
    accept_clients();
    for (int i = 0; i < MAX_CLIENTS; i++)
    {
        client_t *c = &clients[i];
        if (c->fd < 0)
        {
            continue;
        }
        if (now - c->since_ms > CLIENT_TIMEOUT_MS)
        {
            close_client(c);
            continue;
        }
        serve_client(c);
    }
}

#else   // no network

bool remote_available(void) { return false; }
bool remote_start(void) { return false; }
void remote_stop(void) {}
bool remote_running(void) { return false; }
const char *remote_ssid(void) { return ""; }
const char *remote_password(void) { return ""; }
const char *remote_join_text(void) { return ""; }
void remote_new_password(void) {}
int remote_phones(void) { return 0; }
void remote_poll(uint32_t now_ms) { (void)now_ms; }
int remote_api(const char *method, const char *target, const char *body, size_t body_len, char *out, size_t cap)
{
    return -1;
}
const char *remote_page_html(size_t *len)
{
    *len = 0;
    return NULL;
}

#endif
