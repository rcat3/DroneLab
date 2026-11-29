# HiveSight Guide API examples

In `tools/hivesight-sender/examples/`. Each needs a token from **Scripts** in the
Guide (turn Scripts on, make a token with the scopes the example uses) and a
session started in the Guide. Run them with `/usr/bin/python3`. They read
`HIVESIGHT_TOKEN` (and `HIVESIGHT_URL` / `HIVESIGHT_FINGERPRINT` for the network),
see [the API](hivesight-api.md).

## `breathing_pace.py`

A breathing pace: `fx.fade` rises over the in-breath and falls over the
out-breath, and the breaths a minute glide from `--from` to `--to`. Each half
breath is one `ramp`, so a recording of the run holds two smooth moves a breath,
which the Vessel's player glides itself, not a stream of sets. `--words` adds
Breathe in / Breathe out. Scopes: `settings` (and `words` with `--words`).

    HIVESIGHT_TOKEN=hs_... /usr/bin/python3 examples/breathing_pace.py --minutes 5 --from 6 --to 4

It is written live (a loop with `g.wait`), as a script is meant to be: a
recording being written as it plays. Ctrl-C leaves with a goodbye and the session
as it is. A killed script has dropped, and the session fades out for the Guide to
resume.

## `ai_director.py`

Claude runs a session from a brief. It builds Anthropic tool definitions from
the same `tools_for()` the MCP server uses, so the model sees exactly the
commands the token allows, adds a `wait` tool, and runs a tool-use loop until the
time is up, the model stops, or `--max-calls` is reached. A refused cue goes back
to the model with the Guide's reason. Needs `pip install anthropic` for the
Python you run it with, and `ANTHROPIC_API_KEY`.

    /usr/bin/python3 examples/ai_director.py "a slow ten minute descent, warm colours" --minutes 10

The limits protect the session whatever the model does, so give the token only
the scopes you want it to have (leave out `camera` and `light_pulse`, and
consider leaving out `toys`). This example is not covered by the tests (it needs
the network and a key); its tool-making and calling are the MCP server's, which
are.

## Through an AI client instead

Register `hivesight_mcp.py` (see the MCP section of [the API](hivesight-api.md))
and ask the AI client for the same kind of brief. The client decides when to
look at `get_status` and when to wait, so for something timed, ask it to
schedule cues ahead with `in`, which most tools take.
