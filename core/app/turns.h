#ifndef RCAT_TURNS_H
#define RCAT_TURNS_H

/*
 * Taking turns: how several senders share one wearer's toys. The wearer's
 * rules (a rule for each class of toy, or one for all of them) say who may
 * send while others can; this keeps the turns, and tells the senders
 * watching (the Toys page open) what the toys do and who holds them. It's
 * the unit's side of what the app does for the phone's own toys
 * (app/lib/toys/arbiter.dart and share_host.dart), and the two must stay
 * the same: app/test/share_cases.json and share_host_cases.json are run by
 * both (platforms/host/tests/turns_test.py runs them on this).
 *
 * Pure logic: no hardware, no LVGL, the clock passed in (ms, may wrap),
 * and the caller makes the state (turns_t, about 4 KB) wherever it likes.
 * The messages it makes are docs/development/shared-toy-control.md's:
 *   0x58 WATCH   a sender's: the classes it watches and the revision it has
 *                of each (none: it has left)
 *   0x59 STATE   what a class's toys are doing, with a revision
 *   0x5A ACCESS  who may send, and who holds turns
 *
 * With "one rule for all", the turns are one set across the classes, and
 * the phone and the unit each keep the classes they run, so each tells the
 * other who holds turns (turns_local_holders, turns_set_mirror). If they
 * disagree on the number of turns, the unit wins: the phone (which
 * "yields") ends its own newest.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define TURNS_KEY_LEN       32
#define TURNS_NAME_MAX      16      // with its '\0': names are cut to 15 bytes, on a letter
#define TURNS_CLASSES       4
#define TURNS_POOLS         (TURNS_CLASSES + 1)     // each class's own, and the one for all
#define TURNS_SENDERS_MAX   8
#define TURNS_WATCHERS_MAX  8
#define TURNS_BODY_MAX      128
#define TURNS_GRACE_MS      90000   // a watch lasts this long without a keepalive
#define TURNS_PUSH_MS       1000    // a watcher's pushes are held to about one in this
#define TURNS_VIBE_ROOM     100     // the most bytes of Vibe sets one state carries

/* Classes, by the capabilities' ids (the same as RULES_CLASS_*) */
#define TURNS_CLASS_DISPLAY 1
#define TURNS_CLASS_VIBE    2
#define TURNS_CLASS_ESTIM   3
#define TURNS_CLASS_SOUNDS  6

#define TURNS_WATCH         0x58
#define TURNS_STATE         0x59
#define TURNS_ACCESS        0x5A

/* A rule's mode */
#define TURNS_OPEN          0       // nobody's kept out
#define TURNS_LEAVE         1       // a turn lasts until its holder leaves the control page
#define TURNS_TIMED         2       // for [seconds] after the holder's last command

typedef struct
{
    uint8_t mode;
    uint16_t seconds;
    uint8_t senders;        // how many hold a turn at once
} turns_rule_t;

typedef struct
{
    bool one_rule;          // one rule, and one set of turns, for every class
    bool stop_from_others;  // a STOP from anyone allowed is done, whatever turns are held
    turns_rule_t all;
    turns_rule_t own[TURNS_CLASSES];    // by turns_class_index()
} turns_rules_t;

/* What a watcher's told about its standing in a class (the order is on the wire) */
typedef enum
{
    TURNS_STANDING_OPEN,
    TURNS_STANDING_YOURS,
    TURNS_STANDING_FREE,
    TURNS_STANDING_LOCKED,
    TURNS_STANDING_STOPPED,
    TURNS_STANDING_DENIED,      // the wearer hasn't allowed them this class at all
} turns_standing_t;

typedef enum
{
    TURNS_OK,
    TURNS_LOCKED,
} turns_verdict_t;

typedef struct
{
    uint8_t key[TURNS_KEY_LEN];
    char name[TURNS_NAME_MAX];
} turns_holder_t;

typedef struct
{
    turns_holder_t who;
    uint32_t last;
    bool watched;           // has watched, so leaving the page ends the turn
} turns_turn_t;

typedef struct
{
    turns_turn_t t[TURNS_SENDERS_MAX];
    uint8_t n;
} turns_pool_t;

typedef struct
{
    uint8_t key[TURNS_KEY_LEN];
    uint32_t until[TURNS_CLASSES];
    uint8_t live;           // a bit for each class with a watch
} turns_watching_t;

typedef struct
{
    uint8_t key[TURNS_KEY_LEN];
    char name[TURNS_NAME_MAX];
    uint8_t classes;        // a bit for each
    uint32_t keepalive;
    uint32_t last_send;
    bool sent;
    uint8_t dirty[TURNS_CLASSES];   // 0 nothing to say; else bit 7, bit 0 a snapshot, bit 1 only that it changed
} turns_watcher_t;

/* Puts [what] on its way to the sender with [key]. */
typedef void (*turns_send_fn)(void *ctx, const uint8_t key[TURNS_KEY_LEN], const uint8_t *what, size_t len);

typedef struct
{
    turns_rules_t rules;
    /* The phone yields to the unit when the two disagree about turns for all */
    bool yields;

    turns_pool_t pools[TURNS_POOLS];
    turns_watching_t watching[TURNS_WATCHERS_MAX];
    turns_holder_t mirror[TURNS_SENDERS_MAX];   // who holds turns on the other side
    uint8_t mirror_n;
    uint32_t mirror_until;

    /* Goes up whenever a turn's taken, ended or changed, or the wearer's STOP changes */
    uint32_t version;
    bool wearer_stopped;

    uint32_t rev[TURNS_CLASSES];
    uint8_t body[TURNS_CLASSES][TURNS_BODY_MAX];
    uint8_t body_len[TURNS_CLASSES];
    turns_watcher_t watchers[TURNS_WATCHERS_MAX];
    uint8_t watcher_n;
    uint32_t synced_version;

    turns_send_fn send;
    void *ctx;
} turns_t;

/* ----- Rules ----- */

/* E-stim is one turn of 60 s; the rest are open; STOP from others is on. */
void turns_rules_defaults(turns_rules_t *r);

/* A class's place in the rules and the state, or -1 for one that has none. */
int turns_class_index(uint8_t cls);
uint8_t turns_class_id(int index);

/* ----- The arbiter ----- */

void turns_init(turns_t *t, turns_send_fn send, void *ctx);

/* The wearer's rules changed, to [r]: if they're not what they were, every turn ends. */
void turns_set_rules(turns_t *t, const turns_rules_t *r);

/* Ends turns that have run out. */
void turns_expire(turns_t *t, uint32_t now);

/* A command for [cls] from [key], already allowed by the rules; [stop] is a STOP. One to a whole [channel] never
 * takes a turn: it plays if the sender holds one or a turn is free, and not if others hold them all. */
turns_verdict_t turns_admit(turns_t *t, uint8_t cls, const uint8_t key[TURNS_KEY_LEN], const char *name,
                            uint32_t now, bool stop, bool channel);

/* [key] has a page open for these classes, until TURNS_GRACE_MS from now or the next keepalive;
 * and has left (all its pages). */
void turns_arb_watch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], const uint8_t *classes, int n, uint32_t now);
void turns_arb_unwatch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], uint32_t now);

/* Ends [key]'s turns now; returns the classes they held a turn in, a bit for each (turns_class_index). */
uint8_t turns_remove(turns_t *t, const uint8_t key[TURNS_KEY_LEN]);

/* Every turn ends. */
void turns_reset(turns_t *t);

bool turns_holds(const turns_t *t, const uint8_t key[TURNS_KEY_LEN]);

/* The wearer's own STOP: every turn ends, and with [locks] nobody sends until turns_allow(). */
void turns_stop_by_wearer(turns_t *t, bool locks);
void turns_allow(turns_t *t);

/* Who holds turns in [cls] (those on the other side too), in the order they took them; how many. */
int turns_holders(turns_t *t, uint8_t cls, turns_holder_t *out, int max);

turns_standing_t turns_standing(turns_t *t, uint8_t cls, const uint8_t key[TURNS_KEY_LEN], uint32_t now);

/* With one rule for all, who holds turns here (to tell the other side), and who does there: the list
 * replaces the last, and lasts TURNS_GRACE_MS. A phone that yields ends its own newest turns past the
 * senders allowed, and says whom in [evicted] (how many, at most [max]). */
int turns_local_holders(const turns_t *t, turns_holder_t *out, int max);
int turns_set_mirror(turns_t *t, const turns_holder_t *list, int n, uint32_t now, turns_holder_t *evicted, int max);

/* ----- Sharing state with the senders watching ----- */

/* A sender's watch ([have]: the revision it has of each of [classes], [n] of them; none, it has left).
 * [allowed] is a bit for each class it may have. A class it asked for and may not have is told to it as
 * denied, if it's one this side [answers] for (a bit for each; the phone answers for E-stim). */
void turns_host_watch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], const char *name, const uint8_t *classes,
                      const uint32_t *have, int n, uint8_t allowed, uint8_t answers, uint32_t now);

/* [cls]'s toys are now as [body] says; [from] is the sender of the command, who's told only that it
 * happened (NULL for the wearer's own). */
void turns_host_record(turns_t *t, uint8_t cls, const uint8_t *body, size_t len, const uint8_t *from, uint32_t now);

/* A command ([what]: what to do and its arguments, others.h) was done: updates the class's state from it. */
void turns_host_apply(turns_t *t, uint8_t cls, const uint8_t *what, size_t len, const uint8_t *from, uint32_t now);

/* Time passes: turns run out, watchers that stopped saying so are forgotten, and what's waiting goes out. */
void turns_host_tick(turns_t *t, uint32_t now);

uint32_t turns_host_rev(const turns_t *t, uint8_t cls);

/* The body of E-stim's or Vibe's state after a command, from the body before it; the length. */
size_t turns_estim_body(const uint8_t *prev, size_t prev_len, const uint8_t *what, size_t len, uint8_t *out);
size_t turns_vibe_body(const uint8_t *prev, size_t prev_len, const uint8_t *what, size_t len, uint8_t *out);

/* ----- On the wire ----- */

size_t turns_encode_state(uint8_t cls, uint32_t rev, bool snapshot, bool echo, const uint8_t *body, size_t len,
                          uint8_t *out);
size_t turns_encode_access(uint8_t cls, uint32_t rev, turns_standing_t standing, const turns_holder_t *holders,
                           int n, uint8_t *out);
/* A watch: its classes and revisions (at most [max]); the count, or -1 if it isn't one. */
int turns_parse_watch(const uint8_t *what, size_t len, uint8_t *classes, uint32_t *have, int max);

/* Whether revision [a] is newer than [b], counted round the 32 bits. */
bool turns_rev_newer(uint32_t a, uint32_t b);

/* A name, cut to what it can carry, on a letter. */
void turns_set_name(char dst[TURNS_NAME_MAX], const char *name);

#endif
