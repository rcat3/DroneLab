"""Effects on the timeline, written the way the Guide's editor writes them, so that opening a recording made here in the editor
shows a Spiral, a Dim, a Zoom on the Effects track and not a heap of settings.

An effect is a clip that lasts a while with settings of its own and a fade in and out. A recording only holds `set` and `ramp`
cues, so the clip is made into those: its settings are set when it starts (glided in over its fade in, if they fade) and put back
to what they usually are when it ends (glided out over its fade out). The cues carry a tag (`fxg`) and the first carries the whole
clip (`fxclip`), which is what the editor finds. This is app/lib/comm/hivesight_effects.dart (the tables) and
hivesight_clips.dart `_effects` (the cues) in Python: keep them in step (tests/effects_test.py compares the tables).

A picture can also move, as a property of the picture: `motion: {"from": {zoom, x, y}, "to": {zoom, x, y}}` on its cue. The
move lasts as long as the picture shows. It is made into `set` and `ramp` cues of image.zoom/x/y tagged `mg`, which the editor
drops when it reads the file and makes again from `motion` (see `motion_cues`).
"""
from __future__ import annotations

import math

EPS = 0.0005

# kind: n number, w whole, f flag, c choice. (key, kind, default, start, fades, hidden)
EFFECTS: dict[str, dict] = {
    "spiral": {"label": "Spiral", "params": [
        ("spiral.amount", "n", 0.0, 0.6, True, False), ("spiral.speed", "n", 0.25, 0.25, False, False),
        ("spiral.arms", "w", 3, 3, False, False), ("spiral.twist", "n", 6.0, 6.0, False, False),
        ("spiral.sharp", "n", 0.5, 0.5, False, False), ("spiral.hue", "n", 0.0, 0.0, False, False),
        ("spiral.sat", "n", 0.0, 0.0, False, False), ("spiral.zoom_hz", "n", 0.0, 0.0, False, False)]},
    "beats": {"label": "Binaural beats", "params": [
        ("beats.on", "f", False, True, False, True), ("beats.source", "c", "tone", "tone", False, False),
        ("beats.carrier_hz", "n", 200.0, 200.0, False, False), ("beats.beat_hz", "n", 6.0, 6.0, False, False),
        ("beats.glide_s", "n", 4.0, 4.0, False, False), ("beats.noise_bw", "n", 1500.0, 1500.0, False, False),
        ("mix.beats_vol", "n", 0.25, 0.25, True, False)]},
    "noise": {"label": "Background noise", "params": [
        ("mix.noise_vol", "n", 0.0, 0.25, True, False), ("beats.bg_color", "c", "pink", "engine", False, False),
        ("beats.bg_tone", "c", "full", "full", False, False)]},
    "photic": {"label": "Light pulse", "params": [
        ("photic.on", "f", False, True, False, True), ("photic.amount", "n", 0.3, 0.3, True, False),
        ("photic.sync", "f", True, True, False, False), ("photic.hz", "n", 10.0, 10.0, False, False),
        ("photic.depth", "n", 0.5, 0.5, False, False), ("photic.hue", "n", 0.6, 0.6, False, False),
        ("photic.sat", "n", 0.8, 0.8, False, False), ("photic.hue_cycle_s", "n", 0.0, 0.0, False, False),
        ("photic.alternate", "f", False, False, False, False)]},
    "screen": {"label": "Screen look", "params": [
        ("fx.brightness", "n", 0.0, 0.0, True, False), ("fx.contrast", "n", 1.0, 1.0, True, False),
        ("fx.saturation", "n", 1.0, 1.0, True, False), ("fx.tint_r", "n", 1.0, 1.0, True, False),
        ("fx.tint_g", "n", 1.0, 1.0, True, False), ("fx.tint_b", "n", 1.0, 1.0, True, False),
        ("fx.vignette", "n", 0.35, 0.35, True, False), ("fx.invert", "f", False, False, False, False)]},
    "dim": {"label": "Dim or black out", "params": [("fx.fade", "n", 1.0, 0.0, True, False),
                                                 ("mix.master", "n", 1.0, 0.0, True, False)]},
    "levels": {"label": "Volume and pan", "params": [
        ("mix.master", "n", 1.0, 1.0, True, False), ("mix.voice_vol", "n", 0.9, 0.9, True, False),
        ("mix.media_vol", "n", 1.0, 1.0, True, False), ("mix.voice_pan", "n", 0.0, 0.0, True, False),
        ("mix.autopan_hz", "n", 0.0, 0.0, False, False)]},
    "zoom": {"label": "Zoom and pan a picture", "params": [
        ("image.zoom", "n", 1.0, 1.5, True, False), ("image.x", "n", 0.0, 0.0, True, False),
        ("image.y", "n", 0.0, 0.0, True, False)]},
}


def effect_params(effect: str) -> dict[str, tuple]:
    if effect not in EFFECTS:
        raise ValueError(f"unknown effect {effect!r} (one of {', '.join(EFFECTS)})")
    return {p[0]: p for p in EFFECTS[effect]["params"]}


def starts(effect: str) -> dict:
    return {p[0]: p[3] for p in EFFECTS[effect]["params"]}


def _r(v: float) -> float:
    return round(v * 1000) / 1000


def effect_clip(effect: str, t: float, length: float, params: dict | None = None, fade_in: float = 0.0,
                fade_out: float = 0.0) -> dict:
    """The clip as the editor holds it (without a track)."""
    known = effect_params(effect)
    given = dict(params or {})
    bad = sorted(set(given) - set(known))
    if bad:
        raise ValueError(f"{effect} has no setting {bad[0]!r} (it has {', '.join(k for k, p in known.items() if not p[5])})")
    cue = {"type": "effect", "effect": effect, "params": {**starts(effect), **given}}
    clip = {"kind": "effect", "start": _r(t), "length": _r(length), "cue": cue}
    if fade_out:
        clip["fadeOut"] = _r(fade_out)
    if fade_in:
        clip["inFade"] = _r(fade_in)
    return clip


def effect_cues(clips: list[dict], first_group: int = 1) -> list[dict]:
    """The cues for [clips] (effect_clip results): what the editor's `_effects` makes, so that it reads them back as clips."""
    ops: list[tuple[float, int, int, int]] = []
    live: dict[int, tuple[float, float]] = {}
    n = 0
    for i, c in enumerate(clips):
        length = c.get("length")
        fi = c.get("inFade", 0.0) if length is None else min(c.get("inFade", 0.0), length)
        fo = 0.0 if length is None else min(c.get("fadeOut", 0.0), length - fi)
        live[i] = (max(0.0, fi), max(0.0, fo))
        ops.append((c["start"], 0, n, i)); n += 1
        if length is not None:
            if fo > EPS:
                ops.append((c["start"] + length - fo, 1, n, i)); n += 1
            ops.append((c["start"] + length, 2, n, i)); n += 1
    ops.sort()
    owner: dict[str, int] = {}
    first: set[int] = set()
    out: list[dict] = []

    def emit(t: float, i: int, e: dict):
        cue = {**e, "t": _r(t), "fxg": first_group + i}
        if i not in first:
            first.add(i)
            cue["fxclip"] = dict(clips[i])
        out.append(cue)

    for t, rank, _, i in ops:
        c = clips[i]
        fi, fo = live[i]
        given = c["cue"].get("params") or {}           # as the editor: a setting left out starts as usual
        for key, kind, default, start, fades, _hidden in EFFECTS[c["cue"]["effect"]]["params"]:
            value = given.get(key, start)
            if rank == 0:
                owner[key] = i
                if fades and kind != "f" and fi > EPS:
                    emit(t, i, {"type": "set", "path": key, "value": default})
                    emit(t, i, {"type": "ramp", "path": key, "to": value, "s": _r(fi)})
                else:
                    emit(t, i, {"type": "set", "path": key, "value": value})
            elif owner.get(key) != i:
                continue
            elif rank == 1:
                if fades and kind != "f":
                    emit(t, i, {"type": "ramp", "path": key, "to": default, "s": _r(fo)})
            else:
                owner.pop(key, None)
                emit(t, i, {"type": "set", "path": key, "value": default})
    return out


# ---------------------------------------------------------------- a picture's own move
MOTION_KEYS = ("zoom", "x", "y")
MOTION_REST = {"zoom": 1.0, "x": 0.0, "y": 0.0}
MOTION_RANGE = {"zoom": (0.2, 4.0), "x": (-1.0, 1.0), "y": (-1.0, 1.0)}


def check_motion(m) -> dict:
    """A picture's `motion` as {"from": {...}, "to": {...}} with each of zoom, x, y a number in its range (missing: at rest)."""
    if not isinstance(m, dict) or set(m) - {"from", "to"} or "to" not in m:
        raise ValueError('motion is {"from": {zoom, x, y}, "to": {zoom, x, y}} (from is optional: the picture at rest)')
    out = {}
    for end in ("from", "to"):
        v = m.get(end, {})
        if not isinstance(v, dict) or set(v) - set(MOTION_KEYS):
            raise ValueError(f"motion.{end} holds zoom, x and y")
        full = {}
        for k in MOTION_KEYS:
            x = v.get(k, MOTION_REST[k])
            lo, hi = MOTION_RANGE[k]
            if isinstance(x, bool) or not isinstance(x, (int, float)) or not lo <= x <= hi:
                raise ValueError(f"motion.{end}.{k} is a number from {lo} to {hi}")
            full[k] = float(x)
        out[end] = full
    return out


def motion_cues(pictures: list[tuple[float, float, dict]]) -> list[dict]:
    """[pictures] is (time it shows, time it is replaced or the recording ends, its cue). Each picture with a `motion` gets
    `set` cues for where it starts and a `ramp` to where it ends, lasting as long as it shows. They come just after its
    picture cue, so that a picture going out under a dissolve keeps the framing it had."""
    out: list[dict] = []
    for start, end, cue in pictures:
        m = cue.get("motion")
        if not m or end - start <= EPS:
            continue
        m = check_motion(m)
        for k in MOTION_KEYS:
            path = f"image.{k}"
            out.append({"t": _r(start), "type": "set", "path": path, "value": m["from"][k], "mg": True})
            if abs(m["to"][k] - m["from"][k]) > 1e-6:
                out.append({"t": _r(start), "type": "ramp", "path": path, "to": m["to"][k], "s": _r(end - start), "mg": True})
    return out
