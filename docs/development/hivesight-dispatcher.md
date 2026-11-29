# HiveSight's cue dispatcher

Every command the Guide gives the sender goes through one place,
`Dispatcher.apply(cue, origin)` (`tools/hivesight-sender/dispatcher.py`),
whether it came from the Guide page, a script or an AI, or a recording being
played. A recording is a log of cues; an API client is a recording being
written live, so they share one vocabulary.

```
 Guide page ─┐
 API client ─┼─► apply(cue, origin) ─► validate ─► scopes, guards ─► scheduled? ─► handler ─► taps
 recording  ─┘
```

## A command

Registered in `Sender._register_commands` with a handler, a schema and a
line of help. A schema field has a type (`string`, `int`, `number`, `bool`,
`object`, `array`, `any`) and optionally `required`, `min`/`max`, `enum`,
`max_len`, `nullable`. Unknown fields are refused, except for commands that
pass more on (`words` carries font, size, colour...). To add one: write
`async def _cmd_x(self, msg)` and register it. `describe()` lists them all
with their fields: the docs, client library and MCP server are made from it.

A command marked `cue=True` is part of the recorded vocabulary: `set`,
`set_many`, `words`, `words_append`, `words_clear`. The rest (taking a
source, the queues, music, the session, scenes, toys) are live-only and have
no recorded form yet.

## Time

A cue may carry `at` (seconds on the session clock) or `in` (seconds from
now), not both, and the dispatcher runs it then. Only cues can wait. The
session clock starts at 0 when a session opens; ending or replacing a
session drops what's waiting. `at` in the past runs at once; the furthest is
24 hours, and at most 10 000 cues wait. `pending()` lists them, `cancel(id)`
and `cancel_all()` drop them.

## Who, and what they may do

`Origin(kind, name, scopes)`: `GUI` may do anything. A command can name the
scope it needs (`set` of `photic.*` needs `light_pulse`; `toys` needs
`toys`), and an origin with a scope list lacking it is refused. `guards`
are extra checks when a cue is sent; `run_guards` are checked when it runs, so
a cue scheduled ahead meets rates and budgets at its time. A command with no
scope is the Guide page's alone as far as the API goes. The Vessel's own
Permissions still apply on its side. The API is described in
[hivesight-api.md](hivesight-api.md).

## Taps

`dispatcher.taps` are called with `{t, cue, origin}` after a cue has run (the
time is the session clock, when it ran, not when it was sent). The recorder
will be one; the activity log (`dispatcher.log`, the last 200 outcomes) is
kept already. Live-only commands don't reach taps.

`apply` returns `{"ok": true}` (with `id` and `at` for a scheduled cue) or
`{"ok": false, "error": ...}`. The Guide page doesn't look at it: a refused
cue is only logged.
