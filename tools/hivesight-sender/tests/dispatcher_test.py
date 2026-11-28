"""The cue dispatcher on its own: validation, scheduling, scopes, taps."""
from __future__ import annotations

import asyncio

from dispatcher import GUI, CueError, Dispatcher, Origin, param as P


def run(check):
    asyncio.run(_run(check))


async def _run(check):
    seen = []
    d = Dispatcher()

    async def handler(msg):
        seen.append(msg)

    async def boom(msg):
        raise RuntimeError("no")

    d.register("set", handler, {"path": P("string", required=True), "value": P("any", required=True)},
               cue=True, scope=lambda c: "light_pulse" if str(c.get("path")).startswith("photic.") else None)
    d.register("level", handler, {"n": P("int", min=0, max=10), "mode": P("string", enum=["a", "b"]),
                                  "name": P("string", max_len=3), "spec": P("object", nullable=True)}, cue=True)
    d.register("words", handler, {"layer": P("int", required=True)}, cue=True, extra=True)
    d.register("live", handler)
    d.register("boom", boom, cue=True)
    taps = []
    d.taps.append(taps.append)

    r = await d.apply({"type": "set", "path": "fx.fade", "value": 0.5})
    check("a good cue runs", r["ok"] and seen[-1]["path"] == "fx.fade", str(r))
    for bad, why in (({"type": "nope"}, "an unknown command"),
                     ({"type": "set", "value": 1}, "a missing field"),
                     ({"type": "set", "path": 5, "value": 1}, "the wrong type"),
                     ({"type": "level", "n": 11}, "a number over its maximum"),
                     ({"type": "level", "n": True}, "a bool for an int"),
                     ({"type": "level", "mode": "c"}, "a value outside its list"),
                     ({"type": "level", "name": "long"}, "a string too long"),
                     ({"type": "level", "extra": 1}, "a field it doesn't have"),
                     ({"type": "set", "path": "a", "value": 1, "at": 1, "in": 1}, "at and in together"),
                     ({"type": "live", "in": 1}, "scheduling a live-only command")):
        n = len(seen)
        r = await d.apply(bad)
        check(f"refused: {why}", not r["ok"] and len(seen) == n, r.get("error", ""))
    check("an unknown command says so", (await d.apply({"type": "nope"}))["unknown"], "")
    check("a null where one is allowed", (await d.apply({"type": "level", "spec": None}))["ok"], "")
    check("extra fields pass where a command takes them", (await d.apply({"type": "words", "layer": 1, "size": 2}))["ok"]
          and seen[-1]["size"] == 2, "")

    n = len(taps)
    await d.apply({"type": "live"})
    check("taps hear cues only", len(taps) == n, "a live-only command isn't recorded")
    await d.apply({"type": "set", "path": "a", "value": 1}, Origin("api", "bot"))
    check("a tap gets the cue, when and from whom", taps[-1]["cue"]["path"] == "a" and taps[-1]["origin"].name == "bot"
          and taps[-1]["t"] >= 0, "")
    n = len(taps)
    r = await d.apply({"type": "boom"})
    check("a failing handler is reported and not recorded", not r["ok"] and len(taps) == n, r.get("error", ""))

    # Scopes
    limited = Origin("api", "x", frozenset({"words"}))
    r = await d.apply({"type": "set", "path": "photic.on", "value": True}, limited)
    check("a client without the light pulse scope can't set photic", not r["ok"], r.get("error", ""))
    r = await d.apply({"type": "set", "path": "fx.fade", "value": 1}, limited)
    check("but can set the rest", r["ok"], "")
    r = await d.apply({"type": "set", "path": "photic.on", "value": True}, GUI)
    check("the Guide page has every scope", r["ok"], "")
    d.guards.append(lambda c, f, o: "stop" if f.get("value") == 99 else None)
    check("a guard can refuse", not (await d.apply({"type": "set", "path": "a", "value": 99}))["ok"], "")
    d.guards.clear()

    # Scheduling
    d.reset_clock()
    seen.clear()
    r = await d.apply({"type": "set", "path": "later", "value": 1, "in": 0.15})
    check("a cue with `in` is scheduled", r["ok"] and "id" in r and not seen, str(r))
    r2 = await d.apply({"type": "set", "path": "cancelled", "value": 1, "in": 0.1})
    check("a scheduled cue can be cancelled", d.cancel(r2["id"]) and not d.cancel(r2["id"]), "")
    await d.apply({"type": "set", "path": "at", "value": 1, "at": d.clock() + 0.05})
    check("pending lists what's waiting, soonest first",
          [p["cue"]["path"] for p in d.pending()] == ["at", "later"], str(d.pending()))
    await asyncio.sleep(0.3)
    check("scheduled cues run in order, without `at`/`in` in them",
          [m["path"] for m in seen] == ["at", "later"] and all("in" not in m and "at" not in m for m in seen),
          str(seen))
    check("and their taps get the time they ran", taps[-1]["cue"]["path"] == "later" and taps[-1]["t"] > 0.1, "")
    await d.apply({"type": "set", "path": "late", "value": 1, "in": 5})
    check("resetting the clock (a new session) drops what's waiting", (d.reset_clock(), not d.pending())[1], "")
    seen.clear()
    r = await d.apply({"type": "set", "path": "past", "value": 1, "at": 0})
    check("`at` in the past runs at once", r["ok"] and seen and "id" not in r, "")
    r = await d.apply({"type": "set", "path": "far", "value": 1, "in": 100000})
    check("a cue more than a day away is refused", not r["ok"], "")

    desc = {c["name"]: c for c in d.describe()}
    check("describe lists commands with their fields", desc["set"]["cue"] and desc["set"]["params"]["path"]["required"]
          and not desc["live"]["cue"], "")
    check("the activity log keeps what happened", any(e["type"] == "set" and e["ok"] for e in d.log)
          and any(not e["ok"] for e in d.log), f"{len(d.log)} entries")
    try:
        d.validate({"type": "set"})
        ok = False
    except CueError:
        ok = True
    check("validate raises for bad cues", ok, "")
