/*
 * The unit's turns (core/app/turns.c) as plain functions for turns_test.py to call through ctypes, with senders
 * named by a string (their key is the name, padded with zeros) and what the host sends kept in a list.
 */
#include <stdio.h>
#include <string.h>

#include "app/turns.h"

#define SENT_MAX 256

typedef struct
{
    char who[TURNS_NAME_MAX];
    uint8_t len;
    uint8_t what[TURNS_BODY_MAX + 64];
} sent_t;

static turns_t T;
static sent_t sent[SENT_MAX];
static int sent_n;

static void key_of(const char *name, uint8_t key[TURNS_KEY_LEN])
{
    memset(key, 0, TURNS_KEY_LEN);
    memcpy(key, name, strnlen(name, TURNS_NAME_MAX - 1));
}

static void name_of(const uint8_t key[TURNS_KEY_LEN], char out[TURNS_NAME_MAX])
{
    memset(out, 0, TURNS_NAME_MAX);
    memcpy(out, key, strnlen((const char *)key, TURNS_NAME_MAX - 1));
}

static void on_send(void *ctx, const uint8_t key[TURNS_KEY_LEN], const uint8_t *what, size_t len)
{
    (void)ctx;
    if (sent_n < SENT_MAX)
    {
        name_of(key, sent[sent_n].who);
        sent[sent_n].len = (uint8_t)len;
        memcpy(sent[sent_n].what, what, len);
        sent_n++;
    }
}

void s_init(void)
{
    turns_init(&T, on_send, NULL);
    sent_n = 0;
}

void s_rule(int cls, int mode, int seconds, int senders)
{
    int ci = turns_class_index((uint8_t)cls);
    T.rules.own[ci] = (turns_rule_t){ (uint8_t)mode, (uint16_t)seconds, (uint8_t)senders };
}

void s_all(int mode, int seconds, int senders)
{
    T.rules.all = (turns_rule_t){ (uint8_t)mode, (uint16_t)seconds, (uint8_t)senders };
}

void s_onerule(int on)
{
    T.rules.one_rule = on != 0;
    turns_reset(&T);
}

void s_stopfrom(int on)
{
    T.rules.stop_from_others = on != 0;
}

void s_yields(int on)
{
    T.yields = on != 0;
}

int s_cmd(const char *who, int cls, int stop, int channel, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    return turns_admit(&T, (uint8_t)cls, key, who, now, stop != 0, channel != 0);
}

void s_arb_watch(const char *who, const uint8_t *classes, int n, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    turns_arb_watch(&T, key, classes, n, now);
}

void s_arb_unwatch(const char *who, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    turns_arb_unwatch(&T, key, now);
}

void s_wearerstop(void)
{
    turns_stop_by_wearer(&T, true);
}

void s_allow(void)
{
    turns_allow(&T);
}

void s_remove(const char *who)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    turns_remove(&T, key);
}

static void join(const turns_holder_t *h, int n, char *out)
{
    out[0] = '\0';
    for (int i = 0; i < n; i++)
    {
        strcat(out, i ? "," : "");
        strcat(out, h[i].name);
    }
    if (n == 0)
    {
        strcpy(out, "-");
    }
}

void s_holders(int cls, uint32_t now, char *out)
{
    turns_holder_t h[TURNS_SENDERS_MAX * 2];
    turns_expire(&T, now);
    join(h, turns_holders(&T, (uint8_t)cls, h, TURNS_SENDERS_MAX * 2), out);
}

int s_standing(const char *who, int cls, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    return turns_standing(&T, (uint8_t)cls, key, now);
}

void s_local(char *out)
{
    turns_holder_t h[TURNS_SENDERS_MAX];
    join(h, turns_local_holders(&T, h, TURNS_SENDERS_MAX), out);
}

/* [csv]: names, or "-" for none. The ones this ended, by name, in [out]. */
void s_mirror(const char *csv, uint32_t now, char *out)
{
    turns_holder_t list[TURNS_SENDERS_MAX], ended[TURNS_SENDERS_MAX];
    int n = 0;
    char copy[128];
    snprintf(copy, sizeof(copy), "%s", csv);
    if (strcmp(copy, "-") != 0)
    {
        for (char *tok = strtok(copy, ","); tok != NULL && n < TURNS_SENDERS_MAX; tok = strtok(NULL, ","))
        {
            key_of(tok, list[n].key);
            snprintf(list[n].name, TURNS_NAME_MAX, "%s", tok);
            n++;
        }
    }
    int e = turns_set_mirror(&T, list, n, now, ended, TURNS_SENDERS_MAX);
    join(ended, e, out);
}

/* The host */

static uint8_t mask_of(const uint8_t *classes, int n)
{
    uint8_t mask = 0;
    for (int i = 0; i < n; i++)
    {
        int ci = turns_class_index(classes[i]);
        if (ci >= 0)
        {
            mask |= (uint8_t)(1u << ci);
        }
    }
    return mask;
}

void s_host_watch(const char *who, const uint8_t *classes, const uint32_t *have, int n, const uint8_t *allowed,
                  int allowed_n, const uint8_t *answers, int answers_n, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    key_of(who, key);
    turns_host_watch(&T, key, who, classes, have, n, mask_of(allowed, allowed_n), mask_of(answers, answers_n), now);
}

void s_record(int cls, const uint8_t *body, int len, const char *from, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    if (from != NULL)
    {
        key_of(from, key);
    }
    turns_host_record(&T, (uint8_t)cls, body, (size_t)len, from != NULL ? key : NULL, now);
}

void s_apply(int cls, const uint8_t *what, int len, const char *from, uint32_t now)
{
    uint8_t key[TURNS_KEY_LEN];
    if (from != NULL)
    {
        key_of(from, key);
    }
    turns_host_apply(&T, (uint8_t)cls, what, (size_t)len, from != NULL ? key : NULL, now);
}

void s_tick(uint32_t now)
{
    turns_host_tick(&T, now);
}

void s_clear_sent(void)
{
    sent_n = 0;
}

int s_sent_n(void)
{
    return sent_n;
}

int s_sent(int i, char *who, uint8_t *what)
{
    snprintf(who, TURNS_NAME_MAX, "%s", sent[i].who);
    memcpy(what, sent[i].what, sent[i].len);
    return sent[i].len;
}

int s_estim_body(const uint8_t *prev, int prev_len, const uint8_t *what, int len, uint8_t *out)
{
    return (int)turns_estim_body(prev, (size_t)prev_len, what, (size_t)len, out);
}

int s_vibe_body(const uint8_t *prev, int prev_len, const uint8_t *what, int len, uint8_t *out)
{
    return (int)turns_vibe_body(prev, (size_t)prev_len, what, (size_t)len, out);
}
