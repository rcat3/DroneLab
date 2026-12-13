/*
 * Taking turns (see turns.h). A port of the app's arbiter.dart and
 * share_host.dart: keep them the same, and the shared cases pass on both.
 */
#include "app/turns.h"

#include <string.h>

#define ALL_POOL        TURNS_CLASSES       // the pool for every class, with one rule
#define DIRTY           0x80
#define DIRTY_SNAPSHOT  0x01
#define DIRTY_ECHO      0x02
#define PRESET_DEFAULT  0
#define EFFECT_DEFAULT  128
#define VIBE_STOP       0x40
#define VIBE_SET        0x41
#define ESTIM_STOP      0x50
#define ESTIM_SET       0x51

static const uint8_t class_ids[TURNS_CLASSES] = { TURNS_CLASS_VIBE, TURNS_CLASS_ESTIM, TURNS_CLASS_DISPLAY,
                                                  TURNS_CLASS_SOUNDS };

int turns_class_index(uint8_t cls)
{
    for (int i = 0; i < TURNS_CLASSES; i++)
    {
        if (class_ids[i] == cls)
        {
            return i;
        }
    }
    return -1;
}

uint8_t turns_class_id(int index)
{
    return index >= 0 && index < TURNS_CLASSES ? class_ids[index] : 0;
}

void turns_rules_defaults(turns_rules_t *r)
{
    memset(r, 0, sizeof(*r));
    r->stop_from_others = true;
    r->all = (turns_rule_t){ TURNS_OPEN, 60, 1 };
    for (int i = 0; i < TURNS_CLASSES; i++)
    {
        r->own[i] = (turns_rule_t){ class_ids[i] == TURNS_CLASS_ESTIM ? TURNS_TIMED : TURNS_OPEN, 60, 1 };
    }
}

static bool rule_eq(const turns_rule_t *a, const turns_rule_t *b)
{
    return a->mode == b->mode && a->seconds == b->seconds && a->senders == b->senders;
}

static bool rules_eq(const turns_rules_t *a, const turns_rules_t *b)
{
    if (a->one_rule != b->one_rule || a->stop_from_others != b->stop_from_others || !rule_eq(&a->all, &b->all))
    {
        return false;
    }
    for (int i = 0; i < TURNS_CLASSES; i++)
    {
        if (!rule_eq(&a->own[i], &b->own[i]))
        {
            return false;
        }
    }
    return true;
}

void turns_set_name(char dst[TURNS_NAME_MAX], const char *name)
{
    size_t n = strlen(name);
    if (n > TURNS_NAME_MAX - 1)
    {
        n = TURNS_NAME_MAX - 1;
        while (n > 0 && (((uint8_t)name[n]) & 0xC0) == 0x80)
        {
            n--;
        }
    }
    memcpy(dst, name, n);
    dst[n] = '\0';
}

static bool same_key(const uint8_t *a, const uint8_t *b)
{
    return memcmp(a, b, TURNS_KEY_LEN) == 0;
}

static bool elapsed_ms(uint32_t now, uint32_t since, uint32_t ms)
{
    return (uint32_t)(now - since) >= ms;
}

static bool before(uint32_t until, uint32_t now)     // [until] has come
{
    return (int32_t)(until - now) <= 0;
}

/* ----- The arbiter ----- */

void turns_init(turns_t *t, turns_send_fn send, void *ctx)
{
    memset(t, 0, sizeof(*t));
    turns_rules_defaults(&t->rules);
    t->send = send;
    t->ctx = ctx;
    for (int i = 0; i < TURNS_CLASSES; i++)
    {
        t->rev[i] = 1;
    }
}

static int pool_of(const turns_t *t, int ci)
{
    return t->rules.one_rule ? ALL_POOL : ci;
}

static const turns_rule_t *pool_rule(const turns_t *t, int pool)
{
    return pool == ALL_POOL ? &t->rules.all : &t->rules.own[pool];
}

static turns_turn_t *find_turn(turns_pool_t *p, const uint8_t *key)
{
    for (int i = 0; i < p->n; i++)
    {
        if (same_key(p->t[i].who.key, key))
        {
            return &p->t[i];
        }
    }
    return NULL;
}

static bool mirror_has(const turns_t *t, const uint8_t *key)
{
    for (int i = 0; i < t->mirror_n; i++)
    {
        if (same_key(t->mirror[i].key, key))
        {
            return true;
        }
    }
    return false;
}

/* How many hold a turn on the other side and not here */
static int mirror_only(turns_t *t)
{
    int n = 0;
    for (int i = 0; i < t->mirror_n; i++)
    {
        if (find_turn(&t->pools[ALL_POOL], t->mirror[i].key) == NULL)
        {
            n++;
        }
    }
    return n;
}

static bool is_watching(const turns_t *t, const uint8_t *key, int pool, uint32_t now)
{
    for (int w = 0; w < TURNS_WATCHERS_MAX; w++)
    {
        const turns_watching_t *g = &t->watching[w];
        if (g->live == 0 || !same_key(g->key, key))
        {
            continue;
        }
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            if ((g->live & (1u << ci)) && !before(g->until[ci], now) && (pool == ALL_POOL || pool_of(t, ci) == pool))
            {
                return true;
            }
        }
    }
    return false;
}

static void remove_turn(turns_pool_t *p, int i)
{
    memmove(&p->t[i], &p->t[i + 1], (size_t)(p->n - i - 1) * sizeof(p->t[0]));
    p->n--;
}

void turns_expire(turns_t *t, uint32_t now)
{
    for (int w = 0; w < TURNS_WATCHERS_MAX; w++)
    {
        turns_watching_t *g = &t->watching[w];
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            if ((g->live & (1u << ci)) && before(g->until[ci], now))
            {
                g->live &= (uint8_t)~(1u << ci);
            }
        }
    }
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        const turns_rule_t *r = pool_rule(t, p);
        turns_pool_t *pool = &t->pools[p];
        bool changed = false;
        for (int i = 0; i < pool->n;)
        {
            turns_turn_t *u = &pool->t[i];
            bool gone;
            switch (r->mode)
            {
            case TURNS_OPEN:
                gone = true;
                break;
            case TURNS_TIMED:
                gone = elapsed_ms(now, u->last, (uint32_t)r->seconds * 1000);
                break;
            default:
                if (is_watching(t, u->who.key, p, now))
                {
                    u->watched = true;
                    gone = false;
                }
                else
                {
                    gone = u->watched || elapsed_ms(now, u->last, TURNS_GRACE_MS);
                }
                break;
            }
            if (gone)
            {
                remove_turn(pool, i);
                changed = true;
            }
            else
            {
                i++;
            }
        }
        if (changed)
        {
            t->version++;
        }
    }
    if (t->mirror_n > 0 && before(t->mirror_until, now))
    {
        t->mirror_n = 0;
        t->version++;
    }
}

turns_verdict_t turns_admit(turns_t *t, uint8_t cls, const uint8_t key[TURNS_KEY_LEN], const char *name,
                            uint32_t now, bool stop, bool channel)
{
    int ci = turns_class_index(cls);
    if (ci < 0)
    {
        return TURNS_OK;
    }
    turns_expire(t, now);
    int p = pool_of(t, ci);
    const turns_rule_t *r = pool_rule(t, p);
    if (r->mode == TURNS_OPEN)
    {
        return TURNS_OK;
    }
    turns_pool_t *pool = &t->pools[p];
    turns_turn_t *mine = find_turn(pool, key);
    if (stop)
    {
        // A STOP never takes, ends or refreshes a turn
        if (mine != NULL)
        {
            return TURNS_OK;
        }
        // From a whole channel it doesn't push past others' turns either: it's taken only while a turn is free
        if (!channel)
        {
            return t->rules.stop_from_others ? TURNS_OK : TURNS_LOCKED;
        }
    }
    else if (mine != NULL)
    {
        mine->last = now;
        turns_set_name(mine->who.name, name);
        return TURNS_OK;
    }
    int held = pool->n;
    bool there = false;
    if (p == ALL_POOL)
    {
        // Those holding turns on the other side count, once each
        held += mirror_only(t);
        there = mirror_has(t, key);
    }
    if (there ? held > r->senders : held >= r->senders)
    {
        return TURNS_LOCKED;
    }
    if (channel || stop)
    {
        return TURNS_OK;
    }
    if (pool->n >= TURNS_SENDERS_MAX)
    {
        return TURNS_LOCKED;
    }
    turns_turn_t *u = &pool->t[pool->n++];
    memcpy(u->who.key, key, TURNS_KEY_LEN);
    turns_set_name(u->who.name, name);
    u->last = now;
    u->watched = is_watching(t, key, p, now);
    t->version++;
    return TURNS_OK;
}

static void mark_watched(turns_t *t, const uint8_t *key)
{
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        turns_turn_t *u = find_turn(&t->pools[p], key);
        if (u != NULL)
        {
            u->watched = true;
        }
    }
}

void turns_arb_watch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], const uint8_t *classes, int n, uint32_t now)
{
    turns_watching_t *g = NULL, *spare = NULL;
    for (int w = 0; w < TURNS_WATCHERS_MAX; w++)
    {
        if (t->watching[w].live != 0 && same_key(t->watching[w].key, key))
        {
            g = &t->watching[w];
            break;
        }
        if (t->watching[w].live == 0 && spare == NULL)
        {
            spare = &t->watching[w];
        }
    }
    if (g == NULL)
    {
        if (spare == NULL)
        {
            return;
        }
        g = spare;
        memset(g, 0, sizeof(*g));
        memcpy(g->key, key, TURNS_KEY_LEN);
    }
    for (int i = 0; i < n; i++)
    {
        int ci = turns_class_index(classes[i]);
        if (ci >= 0)
        {
            g->live |= (uint8_t)(1u << ci);
            g->until[ci] = now + TURNS_GRACE_MS;
        }
    }
    mark_watched(t, key);
}

void turns_arb_unwatch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], uint32_t now)
{
    for (int w = 0; w < TURNS_WATCHERS_MAX; w++)
    {
        if (t->watching[w].live != 0 && same_key(t->watching[w].key, key))
        {
            t->watching[w].live = 0;
        }
    }
    mark_watched(t, key);
    turns_expire(t, now);
}

uint8_t turns_remove(turns_t *t, const uint8_t key[TURNS_KEY_LEN])
{
    uint8_t held = 0;
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        turns_pool_t *pool = &t->pools[p];
        for (int i = 0; i < pool->n; i++)
        {
            if (same_key(pool->t[i].who.key, key))
            {
                remove_turn(pool, i);
                held |= p == ALL_POOL ? (uint8_t)((1u << TURNS_CLASSES) - 1) : (uint8_t)(1u << p);
                t->version++;
                break;
            }
        }
    }
    return held;
}

static bool any_turns(const turns_t *t)
{
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        if (t->pools[p].n > 0)
        {
            return true;
        }
    }
    return t->mirror_n > 0;
}

void turns_reset(turns_t *t)
{
    if (!any_turns(t))
    {
        return;
    }
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        t->pools[p].n = 0;
    }
    t->mirror_n = 0;
    t->version++;
}

bool turns_holds(const turns_t *t, const uint8_t key[TURNS_KEY_LEN])
{
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        if (find_turn((turns_pool_t *)&t->pools[p], key) != NULL)
        {
            return true;
        }
    }
    return false;
}

void turns_set_rules(turns_t *t, const turns_rules_t *r)
{
    if (rules_eq(&t->rules, r))
    {
        return;
    }
    t->rules = *r;
    turns_reset(t);
}

void turns_stop_by_wearer(turns_t *t, bool locks)
{
    for (int p = 0; p < TURNS_POOLS; p++)
    {
        t->pools[p].n = 0;
    }
    t->mirror_n = 0;
    t->wearer_stopped = locks;
    t->version++;
}

void turns_allow(turns_t *t)
{
    if (!t->wearer_stopped)
    {
        return;
    }
    t->wearer_stopped = false;
    t->version++;
}

int turns_holders(turns_t *t, uint8_t cls, turns_holder_t *out, int max)
{
    int ci = turns_class_index(cls);
    if (ci < 0)
    {
        return 0;
    }
    int p = pool_of(t, ci);
    turns_pool_t *pool = &t->pools[p];
    int n = 0;
    for (int i = 0; i < pool->n && n < max; i++)
    {
        out[n++] = pool->t[i].who;
    }
    if (p == ALL_POOL)
    {
        for (int i = 0; i < t->mirror_n && n < max; i++)
        {
            if (find_turn(pool, t->mirror[i].key) == NULL)
            {
                out[n++] = t->mirror[i];
            }
        }
    }
    return n;
}

turns_standing_t turns_standing(turns_t *t, uint8_t cls, const uint8_t key[TURNS_KEY_LEN], uint32_t now)
{
    int ci = turns_class_index(cls);
    turns_expire(t, now);
    if (t->wearer_stopped)
    {
        return TURNS_STANDING_STOPPED;
    }
    if (ci < 0)
    {
        return TURNS_STANDING_OPEN;
    }
    int p = pool_of(t, ci);
    const turns_rule_t *r = pool_rule(t, p);
    if (r->mode == TURNS_OPEN)
    {
        return TURNS_STANDING_OPEN;
    }
    turns_pool_t *pool = &t->pools[p];
    if (find_turn(pool, key) != NULL)
    {
        return TURNS_STANDING_YOURS;
    }
    int held = pool->n;
    if (p == ALL_POOL)
    {
        if (mirror_has(t, key))
        {
            return TURNS_STANDING_YOURS;
        }
        held += mirror_only(t);
    }
    return held < r->senders ? TURNS_STANDING_FREE : TURNS_STANDING_LOCKED;
}

int turns_local_holders(const turns_t *t, turns_holder_t *out, int max)
{
    if (!t->rules.one_rule)
    {
        return 0;
    }
    const turns_pool_t *pool = &t->pools[ALL_POOL];
    int n = 0;
    for (int i = 0; i < pool->n && n < max; i++)
    {
        out[n++] = pool->t[i].who;
    }
    return n;
}

int turns_set_mirror(turns_t *t, const turns_holder_t *list, int n, uint32_t now, turns_holder_t *evicted, int max)
{
    if (n > TURNS_SENDERS_MAX)
    {
        n = TURNS_SENDERS_MAX;
    }
    bool changed = n != t->mirror_n;
    for (int i = 0; i < n && !changed; i++)
    {
        changed = !mirror_has(t, list[i].key);
    }
    memcpy(t->mirror, list, (size_t)n * sizeof(list[0]));
    t->mirror_n = (uint8_t)n;
    t->mirror_until = now + TURNS_GRACE_MS;
    if (changed)
    {
        t->version++;
    }
    int ended = 0;
    const turns_rule_t *r = &t->rules.all;
    if (t->yields && t->rules.one_rule && r->mode != TURNS_OPEN)
    {
        turns_pool_t *pool = &t->pools[ALL_POOL];
        while (pool->n + mirror_only(t) > r->senders)
        {
            int last = -1;
            for (int i = pool->n - 1; i >= 0; i--)
            {
                if (!mirror_has(t, pool->t[i].who.key))
                {
                    last = i;
                    break;
                }
            }
            if (last < 0)
            {
                break;
            }
            if (ended < max && evicted != NULL)
            {
                evicted[ended] = pool->t[last].who;
            }
            ended++;
            remove_turn(pool, last);
            t->version++;
        }
    }
    return ended < max ? ended : max;
}

/* ----- Sharing state ----- */

static turns_watcher_t *find_watcher(turns_t *t, const uint8_t *key)
{
    for (int i = 0; i < t->watcher_n; i++)
    {
        if (same_key(t->watchers[i].key, key))
        {
            return &t->watchers[i];
        }
    }
    return NULL;
}

/* Turns changed (or the wearer stopped): every revision goes up and every watcher is told. */
static void sync(turns_t *t, uint32_t now)
{
    turns_expire(t, now);
    if (t->version == t->synced_version)
    {
        return;
    }
    t->synced_version = t->version;
    for (int ci = 0; ci < TURNS_CLASSES; ci++)
    {
        t->rev[ci]++;
    }
    for (int i = 0; i < t->watcher_n; i++)
    {
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            if ((t->watchers[i].classes & (1u << ci)) && t->watchers[i].dirty[ci] == 0)
            {
                t->watchers[i].dirty[ci] = DIRTY | DIRTY_ECHO;
            }
        }
    }
}

static void flush(turns_t *t, uint32_t now)
{
    for (int i = 0; i < t->watcher_n; i++)
    {
        turns_watcher_t *w = &t->watchers[i];
        bool any = false;
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            any = any || w->dirty[ci] != 0;
        }
        if (!any || (w->sent && !elapsed_ms(now, w->last_send, TURNS_PUSH_MS)))
        {
            continue;
        }
        w->last_send = now;
        w->sent = true;
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            uint8_t d = w->dirty[ci];
            if (d == 0)
            {
                continue;
            }
            w->dirty[ci] = 0;
            uint8_t cls = class_ids[ci];
            bool snapshot = (d & DIRTY_SNAPSHOT) != 0;
            bool echo = (d & DIRTY_ECHO) != 0 && !snapshot;
            uint8_t msg[7 + TURNS_BODY_MAX + 8 * TURNS_NAME_MAX + 16];
            size_t n = turns_encode_state(cls, t->rev[ci], snapshot, echo, t->body[ci], t->body_len[ci], msg);
            t->send(t->ctx, w->key, msg, n);
            turns_holder_t who[TURNS_SENDERS_MAX];
            int h = turns_holders(t, cls, who, TURNS_SENDERS_MAX);
            n = turns_encode_access(cls, t->rev[ci], turns_standing(t, cls, w->key, now), who, h, msg);
            t->send(t->ctx, w->key, msg, n);
        }
    }
}

static void tell_denied(turns_t *t, const uint8_t key[TURNS_KEY_LEN], uint8_t denied)
{
    for (int ci = 0; ci < TURNS_CLASSES; ci++)
    {
        if (denied & (1u << ci))
        {
            uint8_t msg[16];
            size_t len = turns_encode_access(class_ids[ci], 0, TURNS_STANDING_DENIED, NULL, 0, msg);
            t->send(t->ctx, key, msg, len);
        }
    }
}

void turns_host_watch(turns_t *t, const uint8_t key[TURNS_KEY_LEN], const char *name, const uint8_t *classes,
                      const uint32_t *have, int n, uint8_t allowed, uint8_t answers, uint32_t now)
{
    uint8_t want = 0, denied = 0;
    uint8_t ids[TURNS_CLASSES];
    int ids_n = 0;
    for (int i = 0; i < n; i++)
    {
        int ci = turns_class_index(classes[i]);
        if (ci < 0)
        {
            continue;
        }
        if ((allowed & (1u << ci)) && !(want & (1u << ci)))
        {
            want |= (uint8_t)(1u << ci);
            ids[ids_n++] = classes[i];
        }
        else if (!(allowed & (1u << ci)) && (answers & (1u << ci)))
        {
            denied |= (uint8_t)(1u << ci);
        }
    }
    turns_watcher_t *w = find_watcher(t, key);
    if (want == 0)
    {
        if (w != NULL)
        {
            int at = (int)(w - t->watchers);
            memmove(w, w + 1, (size_t)(t->watcher_n - at - 1) * sizeof(*w));
            t->watcher_n--;
            turns_arb_unwatch(t, key, now);
        }
        sync(t, now);
        tell_denied(t, key, denied);
        return;
    }
    bool fresh = w == NULL;
    if (fresh)
    {
        if (t->watcher_n >= TURNS_WATCHERS_MAX)
        {
            return;
        }
        w = &t->watchers[t->watcher_n++];
        memset(w, 0, sizeof(*w));
        memcpy(w->key, key, TURNS_KEY_LEN);
    }
    turns_set_name(w->name, name);
    w->keepalive = now;
    w->classes = want;
    turns_arb_watch(t, key, ids, ids_n, now);
    for (int i = 0; i < n; i++)
    {
        int ci = turns_class_index(classes[i]);
        if (ci >= 0 && (want & (1u << ci)) && (fresh || have[i] != t->rev[ci]))
        {
            w->dirty[ci] = DIRTY | DIRTY_SNAPSHOT;
        }
    }
    if (fresh)
    {
        for (int ci = 0; ci < TURNS_CLASSES; ci++)
        {
            if ((want & (1u << ci)) && w->dirty[ci] == 0)
            {
                w->dirty[ci] = DIRTY | DIRTY_SNAPSHOT;
            }
        }
    }
    sync(t, now);
    flush(t, now);
    tell_denied(t, key, denied);
}

void turns_host_record(turns_t *t, uint8_t cls, const uint8_t *body, size_t len, const uint8_t *from, uint32_t now)
{
    int ci = turns_class_index(cls);
    if (ci < 0 || len > TURNS_BODY_MAX)
    {
        return;
    }
    // Said again, as a sender does in case it was lost: nothing changed
    if (len == t->body_len[ci] && memcmp(t->body[ci], body, len) == 0)
    {
        sync(t, now);
        flush(t, now);
        return;
    }
    memcpy(t->body[ci], body, len);
    t->body_len[ci] = (uint8_t)len;
    t->rev[ci]++;
    for (int i = 0; i < t->watcher_n; i++)
    {
        turns_watcher_t *w = &t->watchers[i];
        if (!(w->classes & (1u << ci)))
        {
            continue;
        }
        bool sender = from != NULL && same_key(w->key, from);
        if (w->dirty[ci] == 0)
        {
            w->dirty[ci] = (uint8_t)(DIRTY | (sender ? DIRTY_ECHO : 0));
        }
        else if (!sender)
        {
            w->dirty[ci] &= (uint8_t)~DIRTY_ECHO;
        }
    }
    sync(t, now);
    flush(t, now);
}

void turns_host_apply(turns_t *t, uint8_t cls, const uint8_t *what, size_t len, const uint8_t *from, uint32_t now)
{
    int ci = turns_class_index(cls);
    if (ci < 0)
    {
        return;
    }
    uint8_t body[TURNS_BODY_MAX + 8];
    size_t n;
    if (cls == TURNS_CLASS_ESTIM)
    {
        n = turns_estim_body(t->body[ci], t->body_len[ci], what, len, body);
    }
    else if (cls == TURNS_CLASS_VIBE)
    {
        n = turns_vibe_body(t->body[ci], t->body_len[ci], what, len, body);
    }
    else
    {
        return;
    }
    turns_host_record(t, cls, body, n, from, now);
}

void turns_host_tick(turns_t *t, uint32_t now)
{
    turns_expire(t, now);
    for (int i = 0; i < t->watcher_n;)
    {
        if (elapsed_ms(now, t->watchers[i].keepalive, TURNS_GRACE_MS))
        {
            uint8_t key[TURNS_KEY_LEN];
            memcpy(key, t->watchers[i].key, TURNS_KEY_LEN);
            memmove(&t->watchers[i], &t->watchers[i + 1], (size_t)(t->watcher_n - i - 1) * sizeof(t->watchers[0]));
            t->watcher_n--;
            turns_arb_unwatch(t, key, now);
        }
        else
        {
            i++;
        }
    }
    sync(t, now);
    flush(t, now);
}

uint32_t turns_host_rev(const turns_t *t, uint8_t cls)
{
    int ci = turns_class_index(cls);
    return ci >= 0 ? t->rev[ci] : 0;
}

/* ----- What a class is doing, from the commands ----- */

size_t turns_estim_body(const uint8_t *prev, size_t prev_len, const uint8_t *what, size_t len, uint8_t *out)
{
    uint8_t preset = prev_len >= 4 ? prev[2] : PRESET_DEFAULT;
    uint8_t effect = prev_len >= 4 ? prev[3] : EFFECT_DEFAULT;
    if (len >= 1 && what[0] == ESTIM_STOP)
    {
        out[0] = 0;
        out[1] = 0;
        out[2] = preset;
        out[3] = effect;
        return 4;
    }
    if (len < 5 || what[0] != ESTIM_SET)
    {
        memcpy(out, prev, prev_len);
        return prev_len;
    }
    out[0] = what[1];
    out[1] = what[2];
    out[2] = what[3] != 0 ? what[3] : preset;
    out[3] = what[4];
    return 4;
}

size_t turns_vibe_body(const uint8_t *prev, size_t prev_len, const uint8_t *what, size_t len, uint8_t *out)
{
    if (len >= 1 && what[0] == VIBE_STOP)
    {
        return 0;
    }
    if (len < 2 || what[0] != VIBE_SET || len > TURNS_BODY_MAX - 1)
    {
        memcpy(out, prev, prev_len);
        return prev_len;
    }
    // The sets kept (those with a channel not in this one), then this one
    const uint8_t *sets[40];
    size_t lens[40];
    int count = 0;
    size_t size = 0;
    for (size_t at = 0; at < prev_len && at + 1 + prev[at] <= prev_len && prev[at] >= 2 && count < 39;
         at += 1 + prev[at])
    {
        if (prev[at + 2] & (uint8_t)~what[1])
        {
            sets[count] = prev + at + 1;
            lens[count] = prev[at];
            size += 1 + lens[count];
            count++;
        }
    }
    sets[count] = what;
    lens[count] = len;
    size += 1 + len;
    count++;
    int first = 0;
    while (count - first > 1 && size > TURNS_VIBE_ROOM)
    {
        size -= 1 + lens[first++];
    }
    size_t n = 0;
    for (int i = first; i < count; i++)
    {
        out[n++] = (uint8_t)lens[i];
        memcpy(out + n, sets[i], lens[i]);
        n += lens[i];
    }
    return n;
}

/* ----- On the wire ----- */

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}

static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

size_t turns_encode_state(uint8_t cls, uint32_t rev, bool snapshot, bool echo, const uint8_t *body, size_t len,
                          uint8_t *out)
{
    out[0] = TURNS_STATE;
    out[1] = cls;
    put32(out + 2, rev);
    out[6] = (uint8_t)((snapshot ? 1 : 0) | (echo ? 2 : 0));
    if (echo)
    {
        return 7;
    }
    memcpy(out + 7, body, len);
    return 7 + len;
}

size_t turns_encode_access(uint8_t cls, uint32_t rev, turns_standing_t standing, const turns_holder_t *holders,
                           int n, uint8_t *out)
{
    if (n > 8)
    {
        n = 8;
    }
    out[0] = TURNS_ACCESS;
    out[1] = cls;
    put32(out + 2, rev);
    out[6] = (uint8_t)standing;
    out[7] = (uint8_t)n;
    size_t at = 8;
    for (int i = 0; i < n; i++)
    {
        size_t l = strlen(holders[i].name);
        out[at++] = (uint8_t)l;
        memcpy(out + at, holders[i].name, l);
        at += l;
    }
    return at;
}

int turns_parse_watch(const uint8_t *what, size_t len, uint8_t *classes, uint32_t *have, int max)
{
    if (len < 2 || what[0] != TURNS_WATCH)
    {
        return -1;
    }
    int n = what[1];
    if (len < 2 + (size_t)n * 5 || n > max)
    {
        return -1;
    }
    for (int i = 0; i < n; i++)
    {
        classes[i] = what[2 + i * 5];
        have[i] = get32(what + 3 + i * 5);
    }
    return n;
}

bool turns_rev_newer(uint32_t a, uint32_t b)
{
    uint32_t d = a - b;
    return d != 0 && d < 0x80000000u;
}
