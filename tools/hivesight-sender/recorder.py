"""Records a live session as a timeline: a tap on the cue dispatcher.

    rec = Recorder(dispatcher, state, word_cues)
    rec.start()      # snapshots what's set and showing now
    ...              # every recordable cue that runs is logged, with its time
    timeline = rec.stop()

The result is recording.py's timeline (docs/development/hivesight-recordings.md).
The Guide page names it, signs it and writes the file. Only what a recording
may hold is kept (recording.SETTING_SECTIONS); a slider dragged is thinned to
about ten values a second, and its last value always kept.
"""
from __future__ import annotations

import asyncio
import copy

import recording

MIN_GAP_S = 0.1     # between recorded values of one setting


class Recorder:
    def __init__(self, dispatcher, state: dict, word_cues: dict):
        self.d = dispatcher
        self.state = state
        self.word_cues = word_cues
        self.on = False
        self.events: list[dict] = []
        self.start_state: dict = {}
        self.scripted = False       # a cue came from something other than the Guide page
        self._t0 = 0.0
        self._last: dict[str, float] = {}
        self._held: dict[str, tuple[float, object]] = {}
        self._timers: dict[str, asyncio.TimerHandle] = {}

    # ----------------------------------------------------------------- state
    def start(self) -> None:
        if self.on:
            return
        self.on = True
        self.scripted = False
        self.events = []
        self._last, self._held = {}, {}
        self._t0 = self.d.clock()
        self.start_state = {s: copy.deepcopy(self.state[s]) for s in recording.SETTING_SECTIONS if s in self.state}
        # What's showing now starts the recording with it
        for layer in sorted(self.word_cues):
            self.events.append({**self.word_cues[layer], "t": 0.0})
        self.d.taps.append(self._tap)

    def stop(self) -> dict:
        """Ends it and returns the timeline (with an `end` after the last cue)."""
        if not self.on:
            return {}
        self.on = False
        if self._tap in self.d.taps:
            self.d.taps.remove(self._tap)
        for h in self._timers.values():
            h.cancel()
        self._timers.clear()
        t = self.elapsed()
        for key in list(self._held):
            self._emit_held(key, t)
        self.events.sort(key=lambda e: e["t"])     # held values are late by up to MIN_GAP_S
        self.events.append({"t": round(t, 3), "type": "end"})
        return {"format": recording.FORMAT, "start": self.start_state, "events": self.events}

    def elapsed(self) -> float:
        return max(0.0, self.d.clock() - self._t0)

    def status(self) -> dict:
        return {"on": self.on, "elapsed": round(self.elapsed(), 1) if self.on else 0.0,
                "events": len(self.events)}

    # ------------------------------------------------------------------- tap
    def _tap(self, event: dict) -> None:
        cue, t = event["cue"], max(0.0, event["t"] - self._t0)
        if event["origin"].kind != "gui":
            self.scripted = True
        kind = cue.get("type")
        if kind == "set":
            self._set(cue.get("path"), cue.get("value"), t)
        elif kind == "set_many":
            for path, value in (cue.get("values") or {}).items():
                self._set(path, value, t)
        elif kind in ("words", "words_append", "words_clear"):
            self.events.append({**cue, "t": round(t, 3)})

    def _set(self, path, value, t: float) -> None:
        if not isinstance(path, str) or path.split(".")[0] not in recording.SETTING_SECTIONS:
            return
        if isinstance(value, (dict, list)) or value is None:
            return
        if t - self._last.get(path, -1e9) >= MIN_GAP_S:
            self._put(path, value, t)
            return
        # Too soon after the last: keep it, and put it down shortly if nothing newer comes
        self._held[path] = (t, value)
        if path not in self._timers:
            try:
                self._timers[path] = asyncio.get_running_loop().call_later(
                    MIN_GAP_S, lambda p=path: self._release(p))
            except RuntimeError:
                pass

    def _release(self, path: str) -> None:
        self._timers.pop(path, None)
        if self.on:
            self._emit_held(path, self.elapsed())

    def _emit_held(self, path: str, now: float) -> None:
        held = self._held.pop(path, None)
        if held:
            self._put(path, held[1], max(held[0], min(now, held[0] + MIN_GAP_S)))

    def _put(self, path: str, value, t: float) -> None:
        self._held.pop(path, None)
        self._last[path] = t
        self.events.append({"t": round(t, 3), "type": "set", "path": path, "value": value})
