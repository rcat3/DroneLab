/*
 * Hardware abstraction layer.
 *
 * Everything in core/ talks to the hardware through these functions only.
 * Each board under platforms/<sdk>/boards/ provides an implementation.
 * Display and touch are exposed to the core through LVGL, so the board is
 * responsible for registering its LVGL display and input drivers.
 *
 * The functions use a project-specific prefix because plain "hal_" names
 * clash with vendor libraries (ESP-IDF's WiFi library has a hal_init()).
 */
#ifndef RCAT_HAL_H
#define RCAT_HAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Bring up clocks, buses, the LCD panel and the touch controller.
 * Returns 0 on success. */
int rcat_hal_init(void);

/* Register the display and input devices with LVGL and start the LVGL tick.
 * Called once, after lv_init(). */
void rcat_hal_lvgl_register(void);

/* Rotate the whole display, touch input included, clockwise in 90 degree
 * steps (0 = normal, 1 = 90, 2 = 180, 3 = 270 degrees). */
void rcat_hal_display_set_rotation(uint8_t quarter_turns);

/* Set the backlight brightness in percent (0-100). */
void rcat_hal_backlight_set(uint8_t percent);

/* Read the battery voltage in volts.
 * Returns false if the board can't measure it. */
bool rcat_hal_battery_voltage(float *volts);

/* What the board's charger is doing. */
typedef enum
{
    RCAT_CHARGER_UNKNOWN,       // the board can't tell
    RCAT_CHARGER_IDLE,          // running on the battery, or not charging it
    RCAT_CHARGER_CHARGING,
    RCAT_CHARGER_FULL,          // it's finished charging the battery
} rcat_charger_t;

/* Read what the board's charger is doing. */
rcat_charger_t rcat_hal_battery_charger(void);

/* One point on a battery's discharge curve. */
typedef struct
{
    float volts;
    uint8_t percent;
} rcat_battery_point_t;

/* The board's own discharge curve, measured with tools/battery_log.py: what
 * rcat_hal_battery_voltage reads at each charge, highest first. Sets *points
 * and returns how many there are, or returns 0 if the board hasn't been
 * measured, and the core uses a typical LiPo's curve instead. */
size_t rcat_hal_battery_curve(const rcat_battery_point_t **points);

/* Read the accelerometer, in g, in the frame of the picture as it's shown
 * (after rcat_hal_display_set_rotation): x to the right, y down, and z out of
 * the screen towards the viewer. At rest it reads the opposite of gravity, so
 * a screen standing upright reads about (0, -1, 0).
 * Returns false if the board has no accelerometer. */
bool rcat_hal_accel_read(float *x, float *y, float *z);

/* Persistent storage for one small block of settings (up to 256 bytes).
 * The caller validates the contents, so the board just stores raw bytes.
 * rcat_hal_settings_read returns false if nothing could be read (no storage,
 * or nothing saved yet). */
bool rcat_hal_settings_read(void *data, size_t len);
bool rcat_hal_settings_write(const void *data, size_t len);

/* Persistent storage for other small blocks, apart from the settings, each by
 * a name of up to 15 characters, such as the lists of who may send this
 * board commands (app/others.h). rcat_hal_store_read returns how
 * many bytes it read, or 0 if nothing's stored (or the board can't store
 * them). The caller validates the contents. */
size_t rcat_hal_store_read(const char *name, void *data, size_t len);
bool rcat_hal_store_write(const char *name, const void *data, size_t len);

/* Storage for the battery log (see app/battery_log.h): one block of up to
 * RCAT_HAL_LOG_SIZE bytes, kept apart from the settings, in a fixed place in
 * flash so tools/battery_log.py can read it straight out over USB. The
 * caller validates the contents. rcat_hal_log_read returns false if the
 * board has nowhere to keep it.
 *
 * rcat_hal_log_write erases the block and writes it from the start, leaving
 * the rest erased (0xFF). rcat_hal_log_program then writes more into the
 * erased part without erasing again, so adding to the log doesn't wear the
 * flash out; it mustn't be given bytes that have already been written. */
#define RCAT_HAL_LOG_SIZE 4096
bool rcat_hal_log_read(void *data, size_t len);
bool rcat_hal_log_write(const void *data, size_t len);
bool rcat_hal_log_program(size_t offset, const void *data, size_t len);

/* Storage for the wearer's favourite patterns (app/patterns.h): one block
 * of up to RCAT_HAL_PATTERNS_SIZE bytes, in a place of its own in flash,
 * kept twice, so a save cut short leaves the last one. The caller
 * validates the contents. rcat_hal_patterns_read returns how many bytes it
 * read, or 0 for none, or if the board has nowhere to keep them (a 1.75"
 * flashed over the air before the partition was added: flash it over USB
 * once). */
#define RCAT_HAL_PATTERNS_SIZE 16384
bool rcat_hal_patterns_available(void);
size_t rcat_hal_patterns_read(void *data, size_t len);
bool rcat_hal_patterns_write(const void *data, size_t len);

/* Called with each block of microphone samples (mono, signed 16-bit). It runs
 * on the board's audio task, not the UI loop, so it has to be quick and must
 * not call LVGL. */
typedef void (*rcat_hal_audio_block_cb_t)(const int16_t *samples, size_t count, void *user_data);

/* Start capturing from the microphone and passing blocks of samples to cb.
 * Returns false if the board has no microphone. */
bool rcat_hal_audio_in_start(uint32_t sample_rate, rcat_hal_audio_block_cb_t cb, void *user_data);

/* Called by the board's speaker task whenever it needs more sound. Fill
 * frames with up to max_frames frames of interleaved stereo (left, right),
 * signed 16-bit, and return how many were written. *sample_rate holds the
 * rate of the last block; set it if this block is at a different rate. Return
 * 0 when there's nothing to play, and the board quietens the speaker. Like
 * the microphone callback, it runs on a board task, not the UI loop, so it
 * must not call LVGL. It can take a few milliseconds, to read and decode
 * files, as the board buffers around a tenth of a second. */
typedef size_t (*rcat_hal_audio_fill_cb_t)(int16_t *frames, size_t max_frames, uint32_t *sample_rate,
                                           void *user_data);

/* Start the speaker, calling cb for sound to play. Returns false if the board
 * has no speaker. */
bool rcat_hal_audio_out_start(rcat_hal_audio_fill_cb_t cb, void *user_data);

/* Sound levels, for the seal test (see core/audio/seal_test.h): each is the
 * mean square of the samples since the last call, as a fraction of full scale
 * squared. Only boards that hear the speaker's own signal alongside the
 * microphones, and cancel its echo, have them. */
typedef struct
{
    float mics;         // the microphones, mixed, before echo cancelling
    float speaker;      // the speaker's own signal
    float cancelled;    // the microphones after echo cancelling
    float mic1;         // each microphone on its own
    float mic2;
    uint32_t samples;   // how many went into them: 0 if the microphone isn't running
} rcat_hal_audio_levels_t;

/* The levels since the last call, which starts the next measurement. Returns
 * false if the board can't measure them. Call it from the UI loop. */
bool rcat_hal_audio_levels(rcat_hal_audio_levels_t *levels);

/* Join a WiFi network, and keep rejoining it if the connection drops, until
 * rcat_hal_wifi_disconnect(). Once connected, the core talks to the network
 * with ordinary BSD sockets. Returns false if the board has no WiFi. */
bool rcat_hal_wifi_connect(const char *ssid, const char *password);
void rcat_hal_wifi_disconnect(void);

/* The board's IP address as text ("192.168.1.23"). Returns false while it
 * isn't connected. */
bool rcat_hal_wifi_address(char *ip, size_t len);

/* Run a WiFi hotspot of the board's own for phones to join, secured with WPA2
 * and password (8 to 63 characters). The board is at RCAT_HAL_HOTSPOT_ADDRESS
 * on it, hands out addresses to what joins, and tells it to use the board for
 * DNS. As with rcat_hal_wifi_connect(), the core then uses BSD sockets. The
 * board can't do both at once: starting either one stops the other. Returns
 * false if the board has no WiFi. */
#define RCAT_HAL_HOTSPOT_ADDRESS "192.168.4.1"
bool rcat_hal_hotspot_start(const char *ssid, const char *password);
void rcat_hal_hotspot_stop(void);

/* How many phones (or anything else) have joined the hotspot. */
int rcat_hal_hotspot_clients(void);

/*
 * Direct radio: short broadcasts to other boards nearby, with no network
 * (ESP-NOW on the ESP32 boards), for direct comms (see app/direct.h). It
 * shares the WiFi radio, and keeps to the hotspot's channel, so the hotspot
 * can run at the same time; joining a network on another channel (the voice
 * lab) takes it off the others' channel while it lasts. Start returns false
 * on boards without it.
 */
#define RCAT_HAL_DIRECT_MAX     250     // the longest broadcast
bool rcat_hal_direct_start(void);
void rcat_hal_direct_stop(void);

/* The channel it's on (1, 6 or 11) and whether it sends in Long Range mode
 * (ESP-NOW at 500 kb/s, Espressif's own, reaching further). It always hears
 * both, so boards in either can share a channel. The hotspot, if it's on,
 * moves to the channel too. Can be called before rcat_hal_direct_start(). */
void rcat_hal_direct_set_radio(uint8_t channel, bool long_range);

/* Listen on another channel for a moment, to hear what's there, without
 * moving the hotspot: false if it can't, as while the hotspot's on or a
 * network's joined. rcat_hal_direct_set_radio()'s channel goes back with
 * channel 0. */
bool rcat_hal_direct_listen_on(uint8_t channel);

/* Broadcast data to every board in range. False if it couldn't go. */
bool rcat_hal_direct_send(const void *data, size_t len);

/* Take the oldest broadcast heard (the board keeps a few dozen), and how
 * strong it was, in dBm. Returns its length, or 0 if there isn't one. Safe
 * from any one task. */
size_t rcat_hal_direct_receive(void *data, size_t max, int8_t *rssi);

/* A random number, as good as the board can make, for passwords. */
uint32_t rcat_hal_random(void);

/* The firmware's version: where in the code's history it was built from, as
 * `git describe` puts it, like "v0.2-96-g9881203" (96 commits after the v0.2
 * tag, at commit 9881203), with "-dirty" if it had changes not committed. */
const char *rcat_hal_firmware_version(void);

/* The board's own WiFi MAC address, set at the factory and different on every
 * board, to tell boards apart by, like a serial number. Returns false if it
 * has none. */
bool rcat_hal_mac_address(uint8_t mac[6]);

/* The board's Bluetooth MAC address, as phones see it. Returns false if it
 * has none. */
bool rcat_hal_bt_mac_address(uint8_t mac[6]);

/* When the firmware was built, as the compiler puts it: "Nov 15 2026 01:30:12". */
const char *rcat_hal_firmware_built(void);

/* Mount removable storage (the SD card). On success, *path is set to where
 * it's mounted, e.g. "/sdcard", for use with fopen() and friends. Returns
 * false if the board has no card slot or no readable card. */
bool rcat_hal_storage_mount(const char **path);

/* How much room the mounted storage has, in bytes: its size and what's
 * free. Returns false if it can't tell. */
bool rcat_hal_storage_space(uint64_t *total, uint64_t *free_bytes);

/*
 * Bluetooth LE, as a central that talks to a few devices at once, each over
 * a serial-style link: a service with a characteristic it writes to and one
 * it gets notifications from. The Bluetooth stack starts the first time it's
 * needed. Everything here is safe to call from the UI loop and returns
 * straight away; poll rcat_hal_ble_link_state() to follow what's happening.
 */
#define RCAT_HAL_BLE_MAX_LINKS  3

typedef struct
{
    uint8_t addr[6];
    uint8_t addr_type;
    int8_t rssi;            // signal strength of the last advertisement, in dBm
    char name[32];          // advertised name
} rcat_hal_ble_device_t;

typedef enum
{
    RCAT_HAL_BLE_IDLE,
    RCAT_HAL_BLE_CONNECTING,    // connecting, or finding the link's characteristics
    RCAT_HAL_BLE_CONNECTED,     // the link is ready for rcat_hal_ble_send()
} rcat_hal_ble_state_t;

/* Picks the service to use as the link. uuid is the service's 128-bit UUID in
 * the order it's written as text (16-bit UUIDs are expanded with the
 * Bluetooth base UUID). Called on the Bluetooth task, so it must not call
 * LVGL or block. */
typedef bool (*rcat_hal_ble_service_match_t)(const uint8_t uuid[16]);

/* What a characteristic of the service is used for, for devices whose
 * service has more than the two: RCAT_HAL_BLE_CHR_TX carries what's sent,
 * RCAT_HAL_BLE_CHR_RX what's received, RCAT_HAL_BLE_CHR_ANY either (as it
 * can), and RCAT_HAL_BLE_CHR_SKIP neither. Called on the Bluetooth task,
 * like the service match. */
typedef enum
{
    RCAT_HAL_BLE_CHR_ANY,
    RCAT_HAL_BLE_CHR_TX,
    RCAT_HAL_BLE_CHR_RX,
    RCAT_HAL_BLE_CHR_SKIP,
} rcat_hal_ble_chr_use_t;

typedef rcat_hal_ble_chr_use_t (*rcat_hal_ble_chr_match_t)(const uint8_t uuid[16]);

/* Start looking for devices, forgetting the ones found before. Only devices
 * that advertise a name are kept. It carries on while links are connected,
 * pausing while one connects. Returns false if the board has no Bluetooth. */
bool rcat_hal_ble_scan_start(void);
void rcat_hal_ble_scan_stop(void);

/* Copy up to max of the devices found so far. Returns how many were copied. */
size_t rcat_hal_ble_scan_results(rcat_hal_ble_device_t *devices, size_t max);

/* Connect to a device, using the first service that match accepts. In that
 * service, the first characteristic that can be written to carries what's
 * sent, and the first that notifies carries what's received, of those that
 * chr_match allows (NULL allows any). Returns the link's number (0 to
 * RCAT_HAL_BLE_MAX_LINKS - 1), or -1 if there's no free link or another one
 * is still connecting. If the connection fails, or there's no such service,
 * the link goes back to idle. */
int rcat_hal_ble_connect(const rcat_hal_ble_device_t *device, rcat_hal_ble_service_match_t match,
                         rcat_hal_ble_chr_match_t chr_match);
void rcat_hal_ble_disconnect(int link);

rcat_hal_ble_state_t rcat_hal_ble_link_state(int link);

/* Send bytes over a link. Returns false if it isn't connected or the write
 * couldn't be queued. */
bool rcat_hal_ble_send(int link, const void *data, size_t len);

/* Take up to max of the bytes received on a link since the last call (the
 * board keeps about 256 per link). Returns how many were copied. */
size_t rcat_hal_ble_receive(int link, void *data, size_t max);

/*
 * A Bluetooth LE button: a HID remote, like a camera shutter remote, paired
 * with the board. To the board it's a keyboard, and any key held down counts.
 * Once it's in use, the board connects whenever the button's awake (a press
 * wakes it), and keeps the pairing from one startup to the next. Safe to call
 * from the UI loop; everything returns straight away.
 */
typedef enum
{
    RCAT_HAL_BLE_BUTTON_OFF,            // not in use
    RCAT_HAL_BLE_BUTTON_WAITING,        // in use, waiting for it to wake up
    RCAT_HAL_BLE_BUTTON_CONNECTING,     // connecting, pairing or finding its keys
    RCAT_HAL_BLE_BUTTON_CONNECTED,
} rcat_hal_ble_button_state_t;

/* Look for HID devices in pairing mode, forgetting those found before.
 * Returns false if the board has no Bluetooth, or can't pair. */
bool rcat_hal_ble_button_find(void);
void rcat_hal_ble_button_find_stop(void);
size_t rcat_hal_ble_button_found(rcat_hal_ble_device_t *devices, size_t max);

/* Use this button: pair with it the first time, then connect whenever it's
 * awake, until rcat_hal_ble_button_stop(). connect_now, for one that's just
 * been found, connects without waiting to see it advertise. */
bool rcat_hal_ble_button_use(const rcat_hal_ble_device_t *device, bool connect_now);
void rcat_hal_ble_button_stop(void);

/* Forget a button's pairing, stopping it if it's in use. */
void rcat_hal_ble_button_forget(const rcat_hal_ble_device_t *device);

rcat_hal_ble_button_state_t rcat_hal_ble_button_state(void);

/* A bit for each of the button's reports with a key down: 0 when nothing's
 * held. Safe to call from any task. */
uint32_t rcat_hal_ble_button_held(void);

/* Which key is down, as a number that is the same each time that key is
 * pressed (never 0), or 0 when nothing's held. Safe to call from any task. */
uint32_t rcat_hal_ble_button_key(void);

/*
 * Bluetooth LE, as a peripheral that one phone connects to, alongside the
 * central links above. The board offers one service with two
 * characteristics: one it notifies the phone on, and one the phone writes
 * to. Each notification and each write is a message of its own.
 */
typedef struct
{
    uint8_t service[16];        // 128-bit UUIDs, in the order they're written as text
    uint8_t to_phone[16];       // notify
    uint8_t from_phone[16];     // write, with or without a response
} rcat_hal_ble_peer_service_t;

/* Say which service the board offers. Call it once, before anything else
 * that uses Bluetooth, as the service is added when the stack starts. The
 * board keeps the pointer. */
void rcat_hal_ble_peer_setup(const rcat_hal_ble_peer_service_t *service);

/* Advertise the service, under name, until a phone connects, and again
 * whenever it disconnects, until rcat_hal_ble_peer_stop(), which also drops
 * the phone. Returns false if the board has no Bluetooth or can't be a
 * peripheral. Safe to call from the UI loop. */
bool rcat_hal_ble_peer_start(const char *name);
void rcat_hal_ble_peer_stop(void);

/* True while a phone is connected, paired, and has turned notifications on.
 * On boards with pairing, a phone has to pair before anything goes through:
 * the board makes up a 6-digit code for the phone to type in, and remembers
 * the phone after that. */
bool rcat_hal_ble_peer_connected(void);

/* The code for a phone that's pairing to type in, to show on the screen, or
 * -1 when no phone's pairing. */
int32_t rcat_hal_ble_peer_passkey(void);

/* How many phones are paired, leaving out keep (the talk button), or -1 if
 * Bluetooth hasn't started yet, so it can't tell. */
int rcat_hal_ble_peer_paired(const rcat_hal_ble_device_t *keep);

/* Forget every phone's pairing, keeping keep's (the talk button). A phone
 * that's connected is dropped, and has to pair again with a new code. */
void rcat_hal_ble_peer_forget_all(const rcat_hal_ble_device_t *keep);

/* Let a new phone pair, or not. While it's shut, which it is at startup,
 * only phones paired already can connect: one that isn't is dropped before
 * a code's shown, as the screen faces outward while the mask is worn. */
void rcat_hal_ble_peer_allow_pairing(bool allow);

/* The biggest message rcat_hal_ble_peer_send() can take, which depends on
 * what the phone agreed to. 0 while nothing's connected. */
size_t rcat_hal_ble_peer_max_send(void);

/* Notify the phone with one message. Safe to call from any task. Returns
 * false if it isn't connected, the message is too big, or the stack has no
 * room for it just now (try again in a few milliseconds). */
bool rcat_hal_ble_peer_send(const void *data, size_t len);

/* Take the oldest message the phone has written (the board keeps
 * RCAT_HAL_BLE_PEER_MSGS, of up to RCAT_HAL_BLE_PEER_MSG_MAX bytes each, and
 * drops the oldest if more come). Returns its length, or 0 if there isn't
 * one. */
#define RCAT_HAL_BLE_PEER_MSG_MAX   244
#define RCAT_HAL_BLE_PEER_MSGS      64
size_t rcat_hal_ble_peer_receive(void *data, size_t max);

/* Ask for the fastest link the phone will give, for a while (a firmware
 * update), or go back to the usual one, which spares the battery and keeps
 * its range. */
void rcat_hal_ble_peer_fast(bool fast);

/* While the phone's asking for things (the remote's screen and jumps), ask for
 * a link whose events the board doesn't skip: each message of an answer would
 * otherwise wait for the next one it's awake for. Back to the usual one when
 * it's off. Unlike rcat_hal_ble_peer_fast() it leaves the radio's rate alone. */
void rcat_hal_ble_peer_responsive(bool on);

/* Run fn(arg) on a task of its own, for work that mustn't hold up the UI loop
 * or the audio, such as encoding sound. stack_size is in bytes; the board may
 * put the stack in slower memory. fn can call rcat_hal_delay_ms() to wait,
 * and must not call LVGL. It runs for as long as the board does, so it must
 * never return. Returns false if the task couldn't be started. */
bool rcat_hal_task_start(const char *name, void (*fn)(void *arg), void *arg, size_t stack_size);

/* Firmware updates (see app/updater.h). The new firmware is written beside
 * the running one: begin, then write it in order, in pieces of any size, then
 * finish, which checks it and makes it the one to start next time. abort
 * throws away an update that didn't finish. rcat_hal_update_supported
 * returns false if the board can't update itself this way. */
bool rcat_hal_update_supported(void);
bool rcat_hal_update_begin(void);
bool rcat_hal_update_write(const void *data, size_t len);
bool rcat_hal_update_finish(void);
void rcat_hal_update_abort(void);

/* Called once the firmware has been running long enough to show it works.
 * Until then, after an update, the board goes back to the firmware it had
 * before if it's restarted. */
void rcat_hal_update_confirm(void);

/* Restart the board. */
void rcat_hal_restart(void);

/* True once for each press of the board's spare button (BOOT, on the ESP32-S3
 * boards) since the last call. Call it often, every 50 ms or so. Always false
 * on boards without one. */
bool rcat_hal_button_pressed(void);

/* True once each time BOOT is pressed while PWR is held down: the screenshot
 * buttons. That press doesn't count for rcat_hal_button_pressed(), and holding
 * PWR doesn't turn the board off while it's used like this. Call it often,
 * every 50 ms or so. Always false on boards without both buttons. */
bool rcat_hal_screenshot_pressed(void);

/* Whatever's arrived on the USB serial port since the last call, without
 * waiting: up to cap bytes, returning how many. For the development console
 * (core/app/console.h), which only builds with RCAT_SERIAL_CONSOLE; the port
 * isn't read until this is first called. 0 on boards without it. */
size_t rcat_hal_console_read(char *buf, size_t cap);

void rcat_hal_delay_ms(uint32_t ms);

/* Milliseconds since the board started, from any task. Wraps after 49 days. */
uint32_t rcat_hal_millis(void);

#endif
