# The HiveSight Guide API

Scripts, programs and AIs can drive a session. A script sends the same cues the
Guide page does, through the sender's [cue dispatcher](hivesight-dispatcher.md),
so a recording is a log of cues and a script is a recording being written live
(and a recorded run of a script is marked `scripted`).

> **Keep adult content away from hosted AI services.**  Sessions and recordings are often intimate or explicit.  Mainstream
> hosted AI services forbid sexually explicit material in their acceptable-use policies, and the AI client you connect to this
> API (or its MCP server) sends everything it sees (cue text, a session's picture if the token may preview it) to its provider,
> which can get an account restricted or closed.  Use a locally run AI for adult material.  See
> [AI guides](../hivesight/ai-guides.md).

To make a recording from nothing, with no session at all, see [the authoring server](hivesight-authoring.md).

Code: `tools/hivesight-sender/api.py` (service, tokens, limits),
`hivesight_client.py` (Python client and the `hivesight` command), `hivesight_mcp.py` (MCP server, below),
`tests/api_test.py`, `tests/mcp_test.py`; examples in [hivesight-examples.md](hivesight-examples.md). The Guide's side is `app/lib/comm/hivesight_api.dart` and
`app/lib/ui/guide/scripts_dialog.dart` (the top bar's SCRIPTS button).

## Who may connect

The Guide's **Scripts** setting, off every time the sender starts:

| Mode | Listens on | Needs |
| --- | --- | --- |
| Off | nothing | |
| This computer | `127.0.0.1:8765`, plain | a token |
| Network | also `0.0.0.0:8766`, TLS | a token, and the certificate's SHA-256 fingerprint (the Guide shows it; the client pins it) |

Turning it on asks once. Turning it off, or deleting a token, sends the clients
away at once (no fade), drops the cues they had waiting, and forgets what was
held. Requests carrying an `Origin` header (web pages) are refused, and an
address that sends ten wrong tokens in a minute is turned away for a minute.
Beyond the local network, tunnel or port-forward: the TLS and token still apply.

## Tokens

Made in the Guide (name, scopes, optional expiry), shown once, kept by the
sender as a SHA-256 hash in `api-tokens.json` (mode 0600, in the Guide's
`hivesight` folder). Sent as `Authorization: Bearer hs_...`. Each token has
scopes:

- `settings`: `set`, `set_many`, `ramp` (not `photic.*`, and never `view.*`,
  `preview.*`, `video.*`, `stream.*`, `media.file`, `media.source`)
- `words`: `words`, `words_append`, `words_clear`
- `picture`: `take`, `cue`, `next`, the queue, `media_play`, `media_seek`
  (files are named by their place in the media folder, never absolute or
  with `..`)
- `camera`: putting the Guide's camera on air (`media_camera`, or a `camera`
  source in `take`, `cue` and the queue). Not in a new token's defaults;
  choosing the device (`capture`) stays the Guide page's.
- `music`: the `music_*` commands
- `toys`: `toys`, at full range (the Vessel's own Permissions apply)
- `light_pulse`: `photic.*`. Not in a new token's defaults.
- `preview`: `GET /api/preview`, a look at the picture being sent. Read only, and
  not in a new token's defaults. A camera on air is shown only to a token that
  also has `camera`.

Everything with no scope (the session, kick, recording, scenes, the camera, the
API's own controls) is the Guide page's alone.

## Limits

In `api.LIMITS`, held to when a cue runs (so a cue scheduled ahead is held to
them at its time, through `Dispatcher.run_guards`):

- 20 cues a second, in bursts of 50
- the look of the picture (`fx`, `spiral`, `color`, `image`, `photic`) changes
  at most 6 times a second, so a script can't strobe. A `ramp` counts as one
  change, however long it glides.
- a light pulse never above 3 Hz (it follows `beats.beat_hz` when `photic.sync`
  is on, so a beat that would push it past 3 Hz is refused whatever the scope)
- 2000 cues waiting per client
- `preview`: 2 looks a second per token, in bursts of 4 (apart from the cue
  rate), and a picture of at most 150000 bytes

## Ramps

`{"type": "ramp", "path": "fx.fade", "to": 0, "s": 8}` glides a number setting
from where it is to `to` over `s` seconds (0.05 to 3600). The sender steps it 20
times a second and the Vessels get those as ordinary sets; a `set` of the same
setting, another ramp of it, the end of the session, or the script being
dropped or sent away ends it. At most 16 run at once. It is a recorded cue
(the recording format's `ramp`, which the Vessel's player glides itself), so a
script's smooth moves are kept as ramps, not as hundreds of sets. A ramp to a
light pulse faster than the limit is refused like a set.

## HTTP

All JSON, all with the token.

- `GET /api/describe`: the commands a script may use, with fields and scopes,
  the scopes and the limits.
- `GET /api/state`: `{state, status}`, the settings tree and the status.
- `GET /api/preview`: a JPEG (1280x360, both eyes side by side) of the picture
  being sent to the Vessels now, with `X-HiveSight-Shows: {"on_air": spec, "to": spec}`
  saying what it is (`to` is set during a transition). It is the picture only:
  the Vessels draw the spiral, words and light pulse over it, so those are read
  from `state`. Needs the `preview` scope. Refused (JSON `{ok, error}`): 403
  without the scope, with the camera on air and no `camera` scope, or with a file
  the Guide chose from outside the media folder on air (a script couldn't have
  put that there); 409 when no session is on or no picture has come yet; 429
  over the limit. Where it comes from: `program_desc` tees the compositor's
  output into an appsink (`psnap`) that keeps only the newest picture, so while
  streaming the cost is one buffer reference a frame, and the JPEG is made
  (`Switcher.program_jpeg`, in an executor thread) only when someone asks, less
  sharp if it would pass the size limit. The cue previews the Guide shows
  (binary 0x02) are a different thing: the cued source, not the program.
- `POST /api/cue`: one cue, or `{"cues": [up to 500]}`; the answer is
  `{ok, error}` (or `{results: [...]}`), status 422 when any was refused.
  A cue may carry `at` (session clock, seconds) or `in` (from now).

## WebSocket `/api/ws`

Cues in, one JSON object each (`ref` is echoed back):

- any command: answered by `{"type": "result", "ref", "ok", "error"}`
- `{"type": "describe"}`, `{"type": "state"}`, `{"type": "ping"}`
- `{"type": "resume"}`: after a drop (below)
- `{"type": "bye"}`: leave on purpose

And out: `hello` (name, scopes, limits, status), `status` each second when it
changes (`clock`, `session`, `vessels` with their toy state, `on_air`, `held`),
and `held` when the token reconnects with something to resume.

## When a client drops

A client that has run a cue over a WebSocket and then goes without `bye`
leaves the session faded out: the sender sets `fx.fade` and `mix.master` to 0,
stops the toys it had been driving (twice, as STOP TOYS does), and drops its
waiting cues. It keeps the two levels and the last toy command per Vessel. The
Guide shows "dropped" with **Resume** and **Leave it**. If the same token
reconnects it is told (`held`) and may send `resume` (levels back, toys back as
they were, rising over the picture's fade time; subject to the Scripts switch and its scopes) or simply send new
cues, which discard what was held (the fade stays as it left it). A client that
only watched, or said `bye`, leaves nothing behind. `hivesight_client.Guide`
says `bye` when its `with` ends.

Resumed toys ramp up rather than jump: for each Vessel the sender decodes the
saved Vibe command and sends copies with every level scaled from 0 up to its
own (one step per changed rounded level, at most every 0.3 s, over
`fx.fade_s`, at least 0.5 s). Speed, react and pattern bytes are untouched, so
built-in and custom patterns scale too (a level is how high a pattern goes). A
command the sender can't read goes out whole at the end. The script's own toy
command to that Vessel, a new drop, Leave it, revoke or Scripts off ends the
ramp. Each step still passes the Vessel's own Permissions.

## MCP server

`tools/hivesight-sender/hivesight_mcp.py` lets an AI client drive a session.
The client launches it over stdio; it connects to the Guide with a token, the
same as `hivesight_client` (`HIVESIGHT_URL`, `HIVESIGHT_TOKEN`,
`HIVESIGHT_FINGERPRINT`), so it works on this computer or over the network with
the pinned fingerprint. Claude Code:

    claude mcp add hivesight -e HIVESIGHT_TOKEN=hs_... -- /usr/bin/python3 /path/to/hivesight_mcp.py

The tools are made from `describe()` when it starts: one for each command the
token's scopes allow (a command with several scopes, like `set`, is offered if
any of them is), each with its fields as a JSON Schema (type, range, enum, length,
required; `at` and `in` on the commands that can be scheduled; extra fields
allowed where the command takes them, like `words`). Three more are always
there: `get_state`, `get_status` (clock, session, Vessels, on air, held) and
`resume`; and `get_preview` for a token with the `preview` scope, which returns
the picture as MCP image content (`image/jpeg`) with a line of text saying it is
the picture only and what is on air. Because the list follows the scopes, a token without `camera` or
`light_pulse` simply gives the AI no way to ask for them, and the limits (rate,
picture changes, 3 Hz) still hold: a refused cue is a tool error carrying the
Guide's reason. A new command in the dispatcher shows up as a tool with no change
here, after the server is restarted.

It speaks the protocol's tools part itself (newline-delimited JSON-RPC, about
150 lines) instead of using the `mcp` package: the package's server API changed
between 1.x and 2.x, and this way the server runs on the system Python with only
`aiohttp`. The server is a client of the Guide, so closing the AI client closes
the WebSocket; if it didn't say goodbye the session fades out and the Guide
offers Resume, as for any dropped script. Tests: `tests/mcp_test.py` (schema
mapping, protocol messages, and calls through a real `ApiService`).

## Not yet


