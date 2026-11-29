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
        self.toys_for: str | None = None    # the one Vessel whose toys are recorded
        self.media: dict[str, str] = {}     # name in the recording -> the file's path here

    # ----------------------------------------------------------------- state
    def start(self, on_air: dict | None = None, music: dict | None = None, video_paused: bool = False) -> None:
        """[on_air]: what's on the picture now (see picture()), so it starts with it; [music]: what's
        playing now (see music())."""
        if self.on:
            return
        self.on = True
        self.scripted = False
        self.events = []
        self.media = {}
        self.toys_for = None
        self._last, self._held = {}, {}
        self._t0 = self.d.clock()
        self.start_state = {s: copy.deepcopy(self.state[s]) for s in recording.SETTING_SECTIONS if s in self.state}
        # What's showing now starts the recording with it
        for layer in sorted(self.word_cues):
            self.events.append({**self.word_cues[layer], "t": 0.0})
        if on_air:
            self.picture(on_air, cut=True)
        if music:
            self.music({"event": "play", **music})
        if video_paused:
            self.events.append({"t": 0.0, "type": "video", "paused": True})
        self.d.taps.append(self._tap)

    def picture(self, desc: dict, cut: bool = False) -> None:
        """What's now on the picture: {kind: file|image|color|black, path?, layout?, ...}. The
        transition is the switcher's, as it is now; files are named for the recording."""
        if not self.on:
            return
        src = {k: v for k, v in desc.items() if k != "path"}
        if desc.get("path"):
            src["file"] = self._media_name(desc["path"])
        effect, secs = self.state.get("switch", {}).get("effect", "cut"), self.state.get("switch", {}).get("secs", 0)
        effect = effect if effect in ("cut", "fade", "dissolve") else "fade"
        t = 0.0 if cut else self.elapsed()
        self.events.append({"t": round(t, 3), "type": "picture", "source": src,
                            "transition": {"effect": "cut" if cut or effect == "cut" else effect,
                                           "s": 0 if cut or effect == "cut" else round(float(secs), 2)}})

    def music(self, ev: dict) -> None:
        """The music player's doing: {event: play, path, from_s, gain, fade_s} or {event: stop, fade_s}."""
        if not self.on:
            return
        t = round(self.elapsed(), 3)
        fade = round(float(ev.get("fade_s", 0)), 2)
        if ev["event"] == "play":
            self.events.append({"t": t, "type": "audio", "track": "music", "file": self._media_name(ev["path"]),
                                "from_s": round(float(ev.get("from_s", 0)), 2),
                                "gain": round(float(ev.get("gain", 1)), 3), "fade_s": fade})
        elif ev["event"] == "stop":
            self.events.append({"t": t, "type": "audio_stop", "track": "music", "fade_s": fade})

    def voice(self, path: str) -> None:
        """The Guide's voice, recorded in [path], has begun (now, on the recording's clock)."""
        if self.on:
            self.events.append({"t": round(self.elapsed(), 3), "type": "audio", "track": "voice",
                                "file": self._media_name(path), "from_s": 0})

    def _media_name(self, path: str) -> str:
        for name, p in self.media.items():
            if p == path:
                return name
        base = "".join(c if c.isalnum() or c in "._-" else "_" for c in path.rsplit("/", 1)[-1])[:60]
        name = f"media/{len(self.media) + 1:02d}-{base}"
        self.media[name] = path
        return name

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
        elif kind == "ramp" and isinstance(cue.get("to"), (int, float)) and isinstance(cue.get("s"), (int, float)) \
                and str(cue.get("path", "")).split(".")[0] in recording.SETTING_SECTIONS:
            self._held.pop(cue["path"], None)
            self.events.append({"t": round(t, 3), "type": "ramp", "path": cue["path"], "to": cue["to"],
                                "s": cue["s"]})
        elif kind == "media_seek" and isinstance(cue.get("pos"), (int, float)):
            self.events.append({"t": round(t, 3), "type": "video", "seek": float(cue["pos"])})
        elif kind == "music_pause":
            self.events.append({"t": round(t, 3), "type": "audio_ctl", "track": "music", "paused": bool(cue.get("paused"))})
        elif kind == "music_seek" and isinstance(cue.get("pos"), (int, float)):
            self.events.append({"t": round(t, 3), "type": "audio_ctl", "track": "music", "seek": float(cue["pos"])})
        elif kind == "toys":
            # A recording has one Vessel: the first whose toys were driven
            if self.toys_for is None:
                self.toys_for = cue.get("to")
            if cue.get("to") == self.toys_for and isinstance(cue.get("v"), str):
                self.events.append({"t": round(t, 3), "type": "toys", "v": cue["v"]})
        elif kind in ("words", "words_append", "words_clear"):
            self.events.append({**cue, "t": round(t, 3)})

    def _set(self, path, value, t: float) -> None:
        if path == "media.paused" and isinstance(value, bool):
            self.events.append({"t": round(t, 3), "type": "video", "paused": value})
            return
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
