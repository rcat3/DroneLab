"""The recorder: what a live session's cues come to as a timeline."""
from __future__ import annotations

import asyncio

import recording
from dispatcher import GUI, Dispatcher, Origin, param as P
from recorder import Recorder


def run(check):
    asyncio.run(_run(check))


async def _run(check):
    now = [0.0]
    d = Dispatcher(clock=lambda: now[0])
    state = {"fx": {"fade": 1.0}, "photic": {"on": False}, "voice": {"gain_db": 3}, "mix": {"master": 1.0}}
    shown = {2: {"type": "words", "layer": 2, "text": "already here"}}

    async def nop(msg):
        pass

    d.register("set", nop, {"path": P("string", required=True), "value": P("any", required=True)}, cue=True)
    d.register("set_many", nop, {"values": P("object", required=True)}, cue=True)
    d.register("words", nop, {"layer": P("int", required=True)}, cue=True, extra=True)
    d.register("words_clear", nop, {"layers": P("array")}, cue=True)
    d.register("take", nop, {"spec": P("object")})

    async def at(t, cue, origin=GUI):
        now[0] = t
        await d.apply(cue, origin)

    now[0] = 10.0
    r = Recorder(d, state, shown)
    r.start()
    await at(11.0, {"type": "set", "path": "fx.fade", "value": 0.5})
    await at(11.02, {"type": "set", "path": "fx.fade", "value": 0.6})        # too soon after: held
    await at(11.05, {"type": "set", "path": "fx.fade", "value": 0.7})
    await at(11.5, {"type": "set", "path": "voice.gain_db", "value": 9})      # not a recorded section
    await at(12.0, {"type": "set_many", "values": {"mix.master": 0.4, "view.k1": 1.0}})
    await at(12.5, {"type": "words", "layer": 0, "text": "Hello", "size": 0.1})
    await at(13.0, {"type": "take", "spec": {"kind": "black"}})               # live only
    await at(13.5, {"type": "words_clear", "layers": [0]})
    await at(14.0, {"type": "set", "path": "photic.on", "value": True})
    now[0] = 15.0
    tl = r.stop()
    ev = tl["events"]
    paths = [(e["t"], e.get("path")) for e in ev if e["type"] == "set"]
    check("what's showing when it starts is in at 0", ev[0]["t"] == 0 and ev[0]["text"] == "already here", str(ev[0]))
    check("the start state is kept, without the sections a recording can't hold",
          tl["start"]["fx"]["fade"] == 1.0 and "voice" not in tl["start"], str(list(tl["start"])))
    check("times are from the start", (1.0, "fx.fade") in paths, str(paths))
    check("a quick run of values is thinned, and the last is kept",
          [e["value"] for e in ev if e.get("path") == "fx.fade"] == [0.5, 0.7], str(paths))
    check("set_many becomes sets of what a recording can hold",
          [e["value"] for e in ev if e.get("path") == "mix.master"] == [0.4]
          and not [e for e in ev if e.get("path") == "view.k1"], "")
    check("a voice setting isn't recorded", not [e for e in ev if e.get("path") == "voice.gain_db"], "")
    check("words are kept as sent, with their time",
          any(e["type"] == "words" and e["t"] == 2.5 and e["size"] == 0.1 for e in ev), "")
    check("a live-only command isn't recorded", not [e for e in ev if e["type"] == "take"], "")
    check("it ends where it was stopped", ev[-1] == {"t": 5.0, "type": "end"}, str(ev[-1]))
    check("events are in order", [e["t"] for e in ev] == sorted(e["t"] for e in ev), "")
    recording.check_timeline(tl)
    check("it's a timeline a recording can hold", "light_pulse" in recording.features_of(tl), "")
    check("and a Guide-page session isn't marked as scripted", not r.scripted, "")
    check("it stops listening", not d.taps and not r.on, "")

    r.start()
    await at(20.0, {"type": "set", "path": "fx.fade", "value": 0.1}, Origin("api", "bot"))
    r.stop()
    check("a recording with an API client's cues is marked scripted", r.scripted, "")
