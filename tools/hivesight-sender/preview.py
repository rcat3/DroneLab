"""What a recording looks like at a moment: the state worked out from its cues, and a picture of it.

`state_at` is a port of the editor's `previewAt` (app/lib/comm/hivesight_preview_state.dart): settings start
from their defaults and the timeline's `start`, a ramp glides from the value it found, words keep their layer,
a picture change fades out through black and in (or dissolves over the old one), a video has a place in it,
music and voice have theirs. `Renderer` draws one eye of it with numpy and PIL.

The drawing follows the Vessel's renderer where that is cheap to do: a still is placed the way the fragment
shader places it (fit, fill, stretch, zoom, x, y, the layouts), the spiral is the shader's logarithmic spiral,
the picture effects are its `adjust` and vignette, and words are laid out in the same units (a line of text
`size` tall, wrapped 1.3 across, centred at x*0.5, y*0.4). What it can't show: the light pulse (never drawn),
the lens distortion, a word's depth and 3D turning, its distortion effects, the motion of most word modes,
and a video that ffmpeg can't read. It is for checking what is where and when, not the exact look.

Needs numpy and PIL for drawing (not for `state_at`), and ffmpeg for frames of a video.
"""
from __future__ import annotations

import io
import math
import shutil
import subprocess
from pathlib import Path
from typing import Any, Callable

import authoring
from authoring import SETTINGS, toy_summary

FIELD_HALF_H = 1.0          # the eye's half height in the renderer's tan-angle units (uEdge is about this)
EYE_HALF = 0.08             # half the distance between the eyes in the words layer (Words.kt EYE_HALF)
IMAGE_HALF_H = 0.7          # a picture at zoom 1 is 2 * this tall (StereoRenderer halfH)
WORDS_WRAP = 1.3            # words wrap at this many units across
WORDS_X, WORDS_Y = 0.5, 0.4
TYPED_AT_REST = 25.0


# ---------------------------------------------------------------- the state
class _Snd:
    def __init__(self, track, file, start, frm, gain, fade_in):
        self.track, self.file, self.start, self.frm, self.gain, self.fade_in = track, file, start, frm, gain, fade_in
        self.offset = 0.0
        self.held_at: float | None = None
        self.stop_at: float | None = None
        self.stop_fade = 0.0
        self.out_at: float | None = None
        self.out_fade = 0.0

    def position(self, t):
        return self.held_at if self.held_at is not None else self.frm + (t - self.start - self.offset)

    @staticmethod
    def _out(t, at, fade):
        return (0.0 if t >= at else 1.0) if fade <= 0 else 1 - min(1.0, max(0.0, (t - at) / fade))

    def envelope(self, t):
        v = 1.0 if self.fade_in <= 0 else min(1.0, max(0.0, (t - self.start) / self.fade_in))
        if self.stop_at is not None:
            v = min(v, self._out(t, self.stop_at, self.stop_fade))
        if self.out_at is not None:
            v = min(v, self._out(t, self.out_at, self.out_fade))
        return v


class _Words:
    def __init__(self, cue: dict, at: float):
        self.cue, self.at = cue, at
        self.parts: list[tuple[str, bool, float]] = [(str(cue.get("text", "")), False, at)]
        self.last_appear = at + (len(str(cue.get("text", ""))) / max(2.0, float(cue.get("type_speed", TYPED_AT_REST)))
                                 if cue.get("typing") else 0.0)
        self.clear_at: float | None = None
        self.clear_fade = 0.0
        self.prev: "_Words | None" = None
        self.replaced_at = 0.0

    def text(self, t: float) -> str:
        out = ""
        for text, newline, appear in self.parts:
            if appear <= t:
                out += ("\n" if newline and out else "") + text
        if self.cue.get("typing"):
            n = int(max(0.0, t - self.at) * max(2.0, float(self.cue.get("type_speed", TYPED_AT_REST))))
            out = out[:n]
        return out

    def alpha(self, t: float) -> float:
        fade = float(self.cue.get("fade", 1.0))
        a = 1.0 if fade <= 0 else min(1.0, max(0.0, (t - self.at) / fade))
        if self.clear_at is not None:
            out = 0.0 if self.clear_fade <= 0 else 1 - min(1.0, max(0.0, (t - self.clear_at) / self.clear_fade))
            a = min(a, out) if t >= self.clear_at else a
        return a * float(self.cue.get("opacity", 1.0))


def _initial_values(timeline: dict) -> dict[str, Any]:
    values = authoring.defaults()
    for sec, kv in (timeline.get("start") or {}).items():
        for k, v in kv.items():
            if f"{sec}.{k}" in values:
                values[f"{sec}.{k}"] = v
    return values


def path_integral(timeline: dict, path: str, t: float) -> float:
    """The area under a number setting from 0 to [t] (a spiral's turns come from its speed)."""
    v = float(_initial_values(timeline)[path])
    at = 0.0
    total = 0.0
    ramp: tuple[float, float, float, float] | None = None       # from, to, start, seconds

    def advance(to: float):
        nonlocal at, total, v, ramp
        while at < to:
            if ramp:
                f, g, s0, d = ramp
                end = min(to, s0 + d)
                a = f + (g - f) * (at - s0) / d
                b = f + (g - f) * (end - s0) / d
                total += (a + b) / 2 * (end - at)
                at = end
                if at >= s0 + d:
                    v, ramp = g, None
            else:
                total += v * (to - at)
                at = to

    for e in timeline.get("events", []):
        if e["t"] > t:
            break
        if e["type"] in ("set", "ramp") and e["path"] == path:
            advance(e["t"])
            cur = ramp[0] + (ramp[1] - ramp[0]) * (at - ramp[2]) / ramp[3] if ramp else v
            if e["type"] == "set":
                v, ramp = float(e["value"]), None
            else:
                v, ramp = cur, (cur, float(e["to"]), e["t"], float(e["s"]))
    advance(t)
    return total


def state_at(timeline: dict, t: float) -> dict:
    """The recording at [t], as the editor's preview works it out."""
    values = _initial_values(timeline)
    ramps: dict[str, tuple[float, float, float, float]] = {}
    words: dict[int, _Words] = {}
    picture: dict | None = None
    before: dict | None = None
    snds: list[_Snd] = []
    music = voice = None
    toys = False
    ended = False
    toy_levels = [0] * 6
    toy_pattern: str | None = None
    video_paused_at: float | None = None
    video_offset = 0.0
    video_start: float | None = None
    before_at = 0.0
    before_held = False
    before_look: dict | None = None      # how a still was framed when the picture changed

    def settle(now):
        for p in [p for p, r in ramps.items() if now >= r[2] + r[3]]:
            values[p] = ramps.pop(p)[1]

    def value_now(p, now):
        r = ramps.get(p)
        if r:
            return r[0] + (r[1] - r[0]) * min(1.0, max(0.0, (now - r[2]) / r[3]))
        return values.get(p, 0)

    for e in timeline.get("events", []):
        et = e["t"]
        if et > t:
            break
        settle(et)
        ty = e["type"]
        if ty == "set":
            ramps.pop(e["path"], None)
            values[e["path"]] = e["value"]
        elif ty == "ramp":
            p = e["path"]
            frm = value_now(p, et)
            ramps.pop(p, None)
            values[p] = frm
            ramps[p] = (float(frm), float(e["to"]), et, float(e["s"]))
        elif ty == "words":
            w = _Words(e, et)
            old = words.get(e["layer"])
            if old and not e.get("update"):
                old.prev = None
                w.prev, w.replaced_at = old, et
            words[e["layer"]] = w
        elif ty == "words_append":
            w = words.get(e["layer"])
            if w:
                appear = max(et, w.last_appear) + float(e.get("pause", 2.0))
                w.parts.append((e["text"], e.get("newline", True), appear))
                w.last_appear = appear
        elif ty == "words_clear":
            for layer, w in words.items():
                if e.get("layers") is not None and layer not in e["layers"]:
                    continue
                w.clear_at, w.clear_fade = et, float(e.get("fade", 1.0))
        elif ty == "picture":
            before_look = {"zoom": float(value_now("image.zoom", et)), "x": float(value_now("image.x", et)),
                           "y": float(value_now("image.y", et)), "fit": values.get("image.fit", "fit")}
            before = picture
            old = (picture or {}).get("source") or {}
            before_at = (old.get("from_s", 0) + (video_paused_at if video_paused_at is not None else et - (video_start if video_start is not None else et) - video_offset)) if old.get("kind") == "file" else 0.0
            before_held = video_paused_at is not None
            picture = {**e, "t": et}
            if e["source"]["kind"] == "color":
                ramps.pop("color.rgb", None)
                values["color.rgb"] = e["source"]["rgb"]
            video_offset, video_paused_at, video_start = 0.0, None, et
        elif ty == "video":
            src = (picture or {}).get("source") or {}
            if src.get("kind") == "file":
                now = video_paused_at if video_paused_at is not None else et - (video_start if video_start is not None else et) - video_offset
                if "seek" in e:
                    video_offset = (et - (video_start if video_start is not None else et)) - e["seek"] + src.get("from_s", 0)
                    if video_paused_at is not None:
                        video_paused_at = e["seek"]
                elif e["paused"] is True and video_paused_at is None:
                    video_paused_at = now
                elif e["paused"] is False and video_paused_at is not None:
                    video_offset = (et - (video_start if video_start is not None else et)) - video_paused_at
                    video_paused_at = None
        elif ty == "audio":
            is_voice = e["track"] == "voice"
            old = voice if is_voice else music
            fade = float(e.get("fade_s", 0))
            if old is not None and not is_voice:
                old.out_at, old.out_fade = et, fade
            s = _Snd("voice" if is_voice else "music", e["file"], et, float(e.get("from_s", 0)), float(e.get("gain", 1)), fade)
            snds.append(s)
            if is_voice:
                voice = s
            else:
                music = s
        elif ty == "audio_stop":
            if music:
                music.stop_at, music.stop_fade = et, float(e.get("fade_s", 0))
            music = None
        elif ty == "audio_ctl":
            c = voice if e["track"] == "voice" else music
            if c:
                if "seek" in e:
                    c.offset = (et - c.start) - (e["seek"] - c.frm)
                    if c.held_at is not None:
                        c.held_at = e["seek"]
                elif e["paused"] is True and c.held_at is None:
                    c.held_at = c.position(et)
                elif e["paused"] is False and c.held_at is not None:
                    c.offset = (et - c.start) - (c.held_at - c.frm)
                    c.held_at = None
        elif ty == "toys":
            toys = True
            s = toy_summary(e["v"])
            if s["kind"] == "stop":
                toy_levels, toy_pattern = [0] * 6, None
            elif s["kind"] == "set":
                for k, lv in s["levels"].items():
                    toy_levels[int(k[1]) - 1] = lv
                toy_pattern = s.get("pattern")
        elif ty == "end":
            ended = True
    settle(t)
    gliding = sorted(ramps)
    for p in list(ramps):
        values[p] = round(value_now(p, t), 4)

    shown_words = []
    for layer, w in sorted(words.items()):
        if w.prev is not None:
            fade = float(w.cue.get("fade", 1.0))
            out = 0.0 if fade <= 0 else 1 - min(1.0, max(0.0, (t - w.replaced_at) / fade))
            a = out * w.prev.alpha(w.replaced_at)
            if a > 0:
                shown_words.append({"layer": layer, "cue": w.prev.cue, "text": w.prev.text(t), "alpha": a, "at": w.prev.at,
                                    "leaving": True})
        a = w.alpha(t)
        if w.clear_at is not None and t >= w.clear_at and a <= 0:
            continue
        shown_words.append({"layer": layer, "cue": w.cue, "text": w.text(t), "alpha": a, "at": w.at})

    shown = under = None
    if picture:
        tr = picture.get("transition") or {}
        s = float(tr.get("s", 0))
        fading = tr.get("effect", "cut") != "cut" and s > 0
        p = min(1.0, max(0.0, (t - picture["t"]) / s)) if fading else 1.0
        src = dict(picture["source"])
        old_src = ((before or {}).get("source"))

        def video_at():
            if src["kind"] != "file":
                return 0.0
            return max(0.0, src.get("from_s", 0) + (video_paused_at if video_paused_at is not None else t - picture["t"] - video_offset))

        if tr.get("effect") == "dissolve" and fading:
            shown = {"source": src, "alpha": p, "video_at": video_at(), "held": video_paused_at is not None}
            if p < 1 and old_src:
                under = {"source": dict(old_src), "alpha": 1.0, "held": before_held, "look": before_look,
                         "video_at": before_at if before_held or old_src.get("kind") != "file" else before_at + (t - picture["t"])}
        elif fading and p < 0.5:
            shown = {"source": dict(old_src), "alpha": 1 - p * 2, "video_at": 0.0, "held": True, "look": before_look} if old_src else None
        else:
            shown = {"source": src, "alpha": (p - 0.5) * 2 if fading else 1.0, "video_at": video_at(),
                     "held": video_paused_at is not None}

    sounds = []
    for x in snds:
        env = x.envelope(t)
        if env <= 0 and (x.stop_at is not None or x.out_at is not None) and t >= (x.stop_at if x.stop_at is not None else x.out_at):
            continue
        mix = values["mix.voice_vol"] if x.track == "voice" else values["mix.media_vol"]
        sounds.append({"track": x.track, "file": x.file, "at": round(max(0.0, x.position(t)), 2),
                       "volume": round(x.gain * env * float(mix) * float(values["mix.master"]), 3), "held": x.held_at is not None,
                       "id": id(x), "pos": x.position(t), "gain": x.gain * env * float(mix) * float(values["mix.master"])})
    return {"t": t, "values": values, "words": shown_words, "picture": shown, "under": under, "sounds": sounds,
            "toys": toys, "toy_levels": toy_levels, "toy_pattern": toy_pattern, "ended": ended, "gliding": gliding}


def summary(timeline: dict, t: float) -> dict:
    """[state_at], for a person or an AI to read: what differs from the defaults, and what is showing."""
    st = state_at(timeline, t)
    changed = {p: v for p, v in st["values"].items() if v != SETTINGS[p]["default"]}

    def pic(p):
        if not p:
            return None
        src = p["source"]
        d = {"kind": src["kind"], "shows": round(p["alpha"], 3)}
        if src["kind"] in ("image", "file"):
            d["file"] = src["file"]
        if src["kind"] == "color":
            d["rgb"] = f"#{src['rgb']:06x}"
        if src["kind"] == "file":
            d["video_at_s"] = round(p["video_at"], 2)
            d["held"] = p["held"]
        return d
    return {"t": t, "ended": st["ended"], "settings_changed_from_default": changed, "gliding": st["gliding"],
            "picture": pic(st["picture"]) or {"kind": "black"}, "dissolving_from": pic(st["under"]),
            "words": [{"layer": w["layer"], "text": w["text"], "visible": round(w["alpha"], 3)}
                      for w in st["words"] if not w.get("leaving") and w["alpha"] > 0],
            "sounds": st["sounds"],
            "toys": {"levels": dict(zip([f"V{i}" for i in range(1, 7)], st["toy_levels"])), "pattern": st["toy_pattern"]}
            if st["toys"] else None}


# ---------------------------------------------------------------- drawing
try:
    import numpy as np
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
    HAVE_DRAWING = True
except ImportError:               # state_at still works
    HAVE_DRAWING = False

FONT_FILES = {
    "sans": ("DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique", "DejaVuSans-BoldOblique"),
    "serif": ("DejaVuSerif", "DejaVuSerif-Bold", "DejaVuSerif-Italic", "DejaVuSerif-BoldItalic"),
    "mono": ("DejaVuSansMono", "DejaVuSansMono-Bold", "DejaVuSansMono-Oblique", "DejaVuSansMono-BoldOblique"),
    "cursive": ("DejaVuSerif-Italic", "DejaVuSerif-BoldItalic", "DejaVuSerif-Italic", "DejaVuSerif-BoldItalic"),
    "casual": ("DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique", "DejaVuSans-BoldOblique"),
    "condensed": ("DejaVuSansCondensed", "DejaVuSansCondensed-Bold", "DejaVuSansCondensed-Oblique",
                  "DejaVuSansCondensed-BoldOblique"),
}
FONT_DIRS = ("/usr/share/fonts/truetype/dejavu", "/usr/share/fonts/dejavu", "/usr/share/fonts/TTF",
             "/usr/share/fonts/truetype/liberation", "/Library/Fonts", "C:/Windows/Fonts")


def _smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def hsv(h: float, s: float, v: float = 1.0) -> tuple[float, float, float]:
    hh = (h % 1.0) * 6.0
    i = int(hh)
    f = hh - i
    p, q, t = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
    return [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][min(i, 5)]


def half_edge(width: int) -> "np.ndarray":
    """How much of a 180 picture shows across its width: 1, falling to 0 over the last 3% of a turn (6% of the width) at each
    edge (the viewer's shader fades the same way)."""
    d = np.minimum(np.arange(width) + 0.5, width - np.arange(width) - 0.5) / width / 2    # turns from the nearer edge
    t = np.clip(d / 0.03, 0, 1)
    return (t * t * (3 - 2 * t)).astype(np.float32)


def layout_aspect(layout: str, w: int, h: int) -> float:
    """One eye's aspect in a file of w x h laid out as [layout] (the renderer's Geo)."""
    return {"sbs": w * 0.5 / h, "tb": w / (h * 0.5)}.get(layout, w / h)


def eye_box(layout: str, w: int, h: int, eye: str = "left") -> tuple[int, int, int, int]:
    """One eye's part of the file, as a crop box."""
    right = eye == "right"
    if layout in ("sbs", "hsbs", "eqsbs", "eq180sbs"):
        return (w // 2, 0, w // 2 * 2, h) if right else (0, 0, w // 2, h)
    if layout in ("tb", "htb", "eqtb", "eq180tb"):
        return (0, h // 2, w, h // 2 * 2) if right else (0, 0, w, h // 2)
    return (0, 0, w, h)


class Renderer:
    """Draws one eye of a recording. [media] maps a cue's file name (media/x.png) to where the file is."""

    def __init__(self, media: dict[str, Path | str], size: tuple[int, int] = (640, 576),
                 video_frame: Callable[[Path, float], "Image.Image | None"] | None = None,
                 field_half_h: float = FIELD_HALF_H, eye: str = "left", stereo: bool = False):
        if not HAVE_DRAWING:
            raise RuntimeError("drawing needs numpy and PIL (pip install numpy pillow)")
        self.media = {k: Path(v) for k, v in media.items()}
        self.w, self.h = size
        self.field = field_half_h      # the eye's half height in tan units: smaller shows less, so everything is bigger
        self.eye = eye                 # which eye of a stereo picture (left, right) this draws
        self.stereo = stereo           # one of two eyes seen together: words get the Vessel's depth offset, fx.swap and fx.mono apply
        self._pic_eye = eye
        self.view = (0.0, 0.0)         # where a 360 picture is looked into: yaw (right) and pitch (up), degrees; the Vessel's head sets this
        self._eq_maps: dict[tuple, tuple] = {}
        # For a 360 export, a frame is drawn in two parts: "sphere" is the 360 pictures alone, filling the frame as they are
        # (no words, spiral, vignette or fade); "front" is all the rest, a flat view, over [bg] (0 or 1) where nothing is
        # drawn, so two draws (over black and over white) give what covers what. "all" is the usual one view.
        self.part = "all"
        self.bg = 0.0
        self.last_fade = 1.0
        self.video_frame = video_frame or ffmpeg_frame
        self._stills: dict[str, Image.Image] = {}
        self._durations: dict[Path, float] = {}
        self._fonts: dict[tuple, Any] = {}
        yy, xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        self.qx = (xx + 0.5 - self.w / 2) / (self.h / 2) * self.field
        self.qy = -(yy + 0.5 - self.h / 2) / (self.h / 2) * self.field

    @property
    def px_per_unit(self) -> float:
        return self.h / 2 / self.field

    # ---- one picture
    def _picture(self, p: dict, values: dict, notes: list[str], frozen: bool):
        """(rgb h*w*3 float 0..1, mask h*w) of one picture before the effects."""
        src = p["source"]
        kind = src["kind"]
        black = np.zeros((self.h, self.w, 3), np.float32)
        none = np.zeros((self.h, self.w), np.float32)
        if kind == "black" or (kind == "color" and self.part == "sphere"):
            return black, none
        look = p.get("look")        # a picture going out keeps the framing it had when it started to go
        zoom = look["zoom"] if look else (1.0 if frozen else float(values["image.zoom"]))
        if kind == "color":
            rgb = src["rgb"] if frozen else values["color.rgb"]
            col = np.array([(rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255], np.float32) / 255
            # a colour fills the picture's rect
            return self._color_rect(col)
        file = src.get("file")
        path = self.media.get(file)
        layout = src.get("layout", "mono")
        if (self.part == "front" and layout.startswith("eq")) or (self.part == "sphere" and not layout.startswith("eq")):
            return black, none
        if kind == "image":
            if path is None or not path.is_file():
                notes.append(f"{file}: file not found")
                return black, none
            img = self._stills.get(file)
            if img is None:
                img = Image.open(path).convert("RGB")
                img.thumbnail((2400, 2400))
                self._stills[file] = img
            if look:
                fit, x, y = look["fit"], look["x"], look["y"]
            else:
                fit, x, y = (values["image.fit"], values["image.x"], values["image.y"]) if not frozen else ("fit", 0.0, 0.0)
            if layout.startswith("eq"):
                region = img.crop(eye_box(layout, *img.size, self._pic_eye))
                return self._sphere(region, src) if self.part == "sphere" else self._equirect(region, src)
            return self._still(img, layout, fit, zoom, x, y)
        at, ended = p["video_at"], False
        if path and path.is_file() and at > 0:
            dur = self._duration(path)
            if dur:                                  # a loop wraps round; a film that has ended holds its last frame
                if src.get("loop"):
                    at = at % dur
                elif at >= dur - 0.25:
                    ended = True
        frame = None
        if path and path.is_file():
            frame = ffmpeg_last_frame(path) if ended else self.video_frame(path, at)
        if frame is None:
            notes.append(f"{file}: no frame (ffmpeg missing or the file isn't readable): drawn as a card")
            card = Image.new("RGB", (self.w, self.h), (20, 32, 44))
            d = ImageDraw.Draw(card)
            d.text((self.w / 2, self.h / 2), f"{str(file).split('/')[-1]}\n{p['video_at']:.1f} s in", fill=(150, 160, 170), anchor="mm",
                   font=self.font("sans", 22, False, False), align="center")
            return np.asarray(card, np.float32) / 255, np.ones((self.h, self.w), np.float32)
        if layout.startswith("eq"):
            region = frame.crop(eye_box(layout, *frame.size, self._pic_eye))
            return self._sphere(region, src) if self.part == "sphere" else self._equirect(region, src)
        return self._video(frame, layout)

    def _sphere(self, img: "Image.Image", src: dict | None = None):
        """A 360 picture as the frame itself (a 360 export): it is the frame, so only its size changes, and it is turned about
        the vertical axis so that its action (heading_yaw) is in the middle of the frame, where the viewer faces at first (its
        heading_pitch is not used: a file has no pitch to aim)."""
        if (src or {}).get("layout", "").startswith("eq180"):
            # a 180 picture is the middle half of the sphere: the rest of the frame is black, and the edge fades out
            half = Image.new("RGB", (self.w, self.h))
            part = img.resize((self.w // 2, self.h), Image.Resampling.LANCZOS)
            a = np.asarray(part, np.float32) * half_edge(part.size[0])[None, :, None]
            half.paste(Image.fromarray(a.astype(np.uint8)), (self.w // 4, 0))
            img = half
        elif img.size != (self.w, self.h):
            img = img.resize((self.w, self.h), Image.Resampling.LANCZOS)
        hy = float((src or {}).get("heading_yaw", 0.0))
        if hy:
            img = Image.fromarray(np.roll(np.asarray(img), -int(round(hy / 360 * self.w)), axis=1))
        return np.asarray(img.convert("RGB"), np.float32) / 255, np.ones((self.h, self.w), np.float32)

    def _equirect(self, img: "Image.Image", src: dict | None = None):
        """A 360 picture (equirectangular) seen through the eye's field: each pixel's direction (the Vessel's shader does the
        same from the lens's tan-angle position) looked up in the sphere, turned by [view] and the picture's heading (where its
        action is: the viewer facing straight ahead sees that)."""
        half = (src or {}).get("layout", "").startswith("eq180")
        key = (self.view[0] + float((src or {}).get("heading_yaw", 0.0)), self.view[1] + float((src or {}).get("heading_pitch", 0.0)), half)
        if key not in self._eq_maps:
            yaw, pitch = np.radians(key[0]), np.radians(key[1])
            x, y, z = self.qx, np.ones_like(self.qx), self.qy
            n = np.sqrt(x * x + y * y + z * z)
            x, y, z = x / n, y / n, z / n
            cp, sp = np.cos(pitch), np.sin(pitch)
            y, z = y * cp - z * sp, y * sp + z * cp
            cy, sy = np.cos(yaw), np.sin(yaw)
            x, y = x * cy + y * sy, -x * sy + y * cy
            u = (np.arctan2(x, y) / (2 * np.pi) + 0.5) % 1.0
            edge = None
            if half:     # the frame holds the quarter turn either side of straight ahead; the edge fades over 3% of a turn
                d = 0.25 - np.abs(u - 0.5)
                edge = (np.clip(d / 0.03, 0, 1) ** 2 * (3 - 2 * np.clip(d / 0.03, 0, 1)))[..., None].astype(np.float32)
                u = 0.5 + (u - 0.5) * 2
            v = 0.5 - np.arcsin(np.clip(z, -1, 1)) / np.pi        # row from the top, 0..1
            self._eq_maps[key] = (u.astype(np.float32), v.astype(np.float32), edge)
        u, v, edge = self._eq_maps[key]
        a = np.asarray(img.convert("RGB"), np.float32) / 255
        h, w = a.shape[:2]
        fx, fy = u * w - 0.5, np.clip(v * h - 0.5, 0, h - 1)
        x0, y0 = np.floor(fx).astype(np.int32), np.floor(fy).astype(np.int32)
        tx, ty = (fx - x0)[..., None], (fy - y0)[..., None]
        if half:
            x0, x1 = np.clip(x0, 0, w - 1), np.clip(x0 + 1, 0, w - 1)
        else:
            x1 = (x0 + 1) % w
            x0 %= w
        y1 = np.minimum(y0 + 1, h - 1)
        rgb = (a[y0, x0] * (1 - tx) + a[y0, x1] * tx) * (1 - ty) + (a[y1, x0] * (1 - tx) + a[y1, x1] * tx) * ty
        if edge is not None:
            rgb = rgb * edge
        return rgb, np.ones((self.h, self.w), np.float32)

    def _duration(self, path: Path) -> float:
        if path not in self._durations:
            self._durations[path] = float(authoring.probe(path).get("duration_s") or 0)
        return self._durations[path]

    def _affine(self, region: "Image.Image", a: float, b: float, c: float, d: float, e: float, f: float):
        """Canvas -> region by the affine (x, y) -> (a x + b y + c, d x + e y + f)."""
        rgb = region.transform((self.w, self.h), Image.Transform.AFFINE, (a, b, c, d, e, f), Image.Resampling.BILINEAR)
        m = Image.new("L", region.size, 255).transform((self.w, self.h), Image.Transform.AFFINE, (a, b, c, d, e, f),
                                                       Image.Resampling.BILINEAR, fillcolor=0)
        return np.asarray(rgb, np.float32) / 255, np.asarray(m, np.float32) / 255

    def _rect_uv(self, aspect: float):
        """Where a canvas pixel falls in the picture's rect: u = ux*Xc + u0 and v_down = uy*Yc + v0, with
        Xc, Yc the pixel's centre (what PIL's affine transform takes)."""
        half_w, half_h = IMAGE_HALF_H * aspect, IMAGE_HALF_H
        s = self.field / (self.h / 2)          # tan units per pixel
        ux, uy = s / (2 * half_w), s / (2 * half_h)
        return ux, uy, -self.w / 2 * s / (2 * half_w) + 0.5, -self.h / 2 * s / (2 * half_h) + 0.5

    def _video(self, frame: "Image.Image", layout: str):
        w, h = frame.size
        region = frame.crop(eye_box(layout, w, h, self._pic_eye))
        aspect = layout_aspect(layout, w, h)
        ux, uy, u0, v0 = self._rect_uv(aspect)
        rw, rh = region.size
        return self._affine(region, ux * rw, 0, u0 * rw, 0, uy * rh, v0 * rh)

    def _still(self, img: "Image.Image", layout: str, fit: str, zoom: float, px: float, py: float):
        w, h = img.size
        region = img.crop(eye_box(layout, w, h, self._pic_eye))
        rw, rh = region.size
        aspect = layout_aspect(layout, w, h)
        ux, uy, u0, v0 = self._rect_uv(aspect)
        eye_x, eye_y = 1280.0, 720.0
        if fit == "stretch" or layout in ("hsbs", "htb"):
            sx, sy = eye_x / rw, eye_y / rh
        elif fit == "fill":
            sx = sy = max(eye_x / rw, eye_y / rh)
        else:
            sx = sy = min(eye_x / rw, eye_y / rh)
        sx, sy = sx * zoom, sy * zoom
        dx, dy = rw * sx, rh * sy
        tx = (eye_x - dx) / 2 + px * abs(dx - eye_x) / 2
        ty = (eye_y - dy) / 2 + py * abs(dy - eye_y) / 2
        # eyepx = (u*1280, v_down*720); src = (eyepx - t) / s; the shader's v is up, its src.y = (1 - v) * 720 - t
        # Here v_down = uy*Y + v0, so src.y = (v_down*720 - ty)/sy
        a, c = ux * eye_x / sx, (u0 * eye_x - tx) / sx
        e, f = uy * eye_y / sy, (v0 * eye_y - ty) / sy
        return self._affine(region, a, 0, c, 0, e, f)

    def _color_rect(self, col):
        """A colour fills the rect of a 16:9 picture."""
        ux, uy, u0, v0 = self._rect_uv(16 / 9)
        X = (np.arange(self.w, dtype=np.float32) + 0.5)[None, :]
        Y = (np.arange(self.h, dtype=np.float32) + 0.5)[:, None]
        u, v = ux * X + u0, uy * Y + v0
        mask = ((u >= 0) & (u <= 1) & (v >= 0) & (v <= 1)).astype(np.float32)
        return np.broadcast_to(col, (self.h, self.w, 3)) * mask[..., None], mask

    # ---- effects
    def _adjust(self, c, v):
        c = (c - 0.5) * v["fx.contrast"] + 0.5 + v["fx.brightness"]
        lum = (c * np.array([0.299, 0.587, 0.114], np.float32)).sum(-1, keepdims=True)
        c = (lum + (c - lum) * v["fx.saturation"]) * np.array([v["fx.tint_r"], v["fx.tint_g"], v["fx.tint_b"]], np.float32)
        return 1.0 - c if v["fx.invert"] else c

    def font(self, family: str, px: int, bold: bool, italic: bool):
        key = (family, px, bold, italic)
        if key in self._fonts:
            return self._fonts[key]
        names = FONT_FILES.get(family, FONT_FILES["sans"])
        name = names[(1 if bold else 0) + (2 if italic else 0)]
        font = None
        for d in FONT_DIRS:
            f = Path(d) / f"{name}.ttf"
            if f.is_file():
                font = ImageFont.truetype(str(f), px)
                break
        self._fonts[key] = font or ImageFont.load_default(px)
        return self._fonts[key]

    def render(self, timeline: dict, t: float) -> tuple["Image.Image", list[str]]:
        st = state_at(timeline, t)
        v = st["values"]
        notes: list[str] = []
        self._pic_eye = self.eye
        if self.stereo:                # the Vessel's renderer: swap flips which half of a stereo picture an eye shows, mono shows the left to both
            if v["fx.swap"]:
                self._pic_eye = "right" if self.eye == "left" else "left"
            if v["fx.mono"]:
                self._pic_eye = "left"
        c = np.full((self.h, self.w, 3), self.bg, np.float32)
        pic, under = st["picture"], st["under"]
        sphere = self.part == "sphere"
        if pic:
            rgb, m = self._picture(pic, v, notes, False)
            new = self._adjust(rgb, v) * m[..., None] + self.bg * (1 - m[..., None])
            if under:
                rgb_u, m_u = self._picture(under, v, notes, True)
                old = self._adjust(rgb_u, v) * m_u[..., None] + self.bg * (1 - m_u[..., None])
                c = old * (1 - pic["alpha"]) + new * pic["alpha"]
            else:
                c = new * pic["alpha"] + self.bg * (1 - pic["alpha"])
            if v["fx.rotate180"] and not sphere:
                c = c[::-1, ::-1]
            if v["fx.mirror"]:
                c = c[:, ::-1]
        c = c.copy()
        amount = float(np.clip(v["spiral.amount"], 0, 1))
        if amount > 0.001 and not sphere:
            spin = (2 * math.pi * path_integral(timeline, "spiral.speed", t)) % (2 * math.pi)
            zoom_phase = path_integral(timeline, "spiral.zoom_hz", t) % 1.0
            r = np.maximum(np.hypot(self.qx, self.qy), 1e-4)
            th = np.arctan2(self.qy, self.qx)
            val = np.sin(v["spiral.arms"] * (th - spin) + v["spiral.twist"] * np.log(r) - 2 * math.pi * zoom_phase)
            soft = 1.0 - 0.97 * float(np.clip(v["spiral.sharp"], 0, 1))
            s = _smooth(-soft, soft, val)
            s = 0.5 + (s - 0.5) * _smooth(0.0, 0.08, r)
            col = np.array(hsv(v["spiral.hue"], v["spiral.sat"]), np.float32)
            c = c * (1 - amount) + (col * s[..., None]) * amount
        if v["photic.on"]:
            notes.append("the light pulse is on here; it is never drawn in a preview")
        edge = np.hypot(self.qx, self.qy) / self.field
        if not sphere:
            c = c * (1.0 - float(v["fx.vignette"]) * _smooth(0.55, 1.05, edge))[..., None]
        self.last_fade = float(np.clip(v["fx.fade"], 0, 1))
        fade = self.last_fade if self.part == "all" else 1.0       # a 360 export fades the whole frame at the end
        c = np.clip(c, 0, 1) * fade
        img = Image.fromarray((c * 255 + 0.5).astype(np.uint8), "RGB")
        for w in ([] if sphere else st["words"]):
            if w["alpha"] > 0 and w["text"]:
                self._words(img, w, t, v, fade, notes, timeline)
        if st["ended"] and not sphere:
            ImageDraw.Draw(img).text((self.w / 2, self.h / 2), "End of Recording", fill=(150, 160, 170), anchor="mm",
                                     font=self.font("sans", 26, False, False))
        return img, notes

    # ---- words
    def _words(self, img: "Image.Image", w: dict, t: float, v: dict, fade: float, notes: list[str], timeline: dict):
        cue = w["cue"]
        ppu = self.px_per_unit
        px = max(6, round(float(cue.get("size", 0.12)) * ppu))
        font = self.font(cue.get("font", "sans"), px, bool(cue.get("bold")), bool(cue.get("italic")))
        wrap = WORDS_WRAP * ppu
        lines: list[str] = []
        for para in (w["text"] + (" ▌" if cue.get("cursor") and not cue.get("typing") else "")).split("\n"):
            cur = ""
            for word in para.split(" "):
                trial = f"{cur} {word}" if cur else word
                if cur and font.getlength(trial) > wrap:
                    lines.append(cur)
                    cur = word
                else:
                    cur = trial
            lines.append(cur)
        line_h = px * 1.25
        width = max((font.getlength(x) for x in lines), default=0)
        height = line_h * len(lines)
        phase = 2 * math.pi * float(cue.get("speed", 0.5)) * 0.25 * max(0.0, t - w["at"])
        ox = oy = 0.0
        alpha = w["alpha"]
        mode = cue.get("mode", "still")
        if mode == "breathe":
            alpha *= 0.5 + 0.5 * math.sin(phase)
        elif mode == "drift":
            ox = 0.22 * math.sin(phase * 0.7) + 0.08 * math.sin(phase * 1.9 + 1.0)
            oy = 0.12 * math.sin(phase * 1.1 + 2.0) + 0.04 * math.sin(phase * 2.3)
        elif mode == "orbit":
            ox = 0.3 * math.sin(phase)
        elif mode == "sway":
            ox = 0.06 * math.sin(phase * 0.5)
        elif mode == "spiral":
            arms = int(np.clip(v["spiral.arms"], 1, 12))
            r = 0.32 + 0.12 * math.sin(phase * 0.5)
            spin = (2 * math.pi * path_integral(timeline, "spiral.speed", t)) % (2 * math.pi)
            zoom_phase = path_integral(timeline, "spiral.zoom_hz", t) % 1.0
            th = spin + (math.pi / 2 + 2 * math.pi * zoom_phase - v["spiral.twist"] * math.log(r)) / arms
            ox, oy = r * math.cos(th), r * math.sin(th)
        cx = float(cue.get("x", 0)) * WORDS_X + ox
        cy = float(cue.get("y", 0)) * WORDS_Y + oy
        mid_x = self.w / 2 + cx * ppu
        if self.stereo:                # the words' depth: the plane at 1/nearness, seen from eyes EYE_HALF either side, so the left eye sees it to the right
            mid_x += (1 if self.eye == "left" else -1) * EYE_HALF * max(float(cue.get("depth", 0.0)), 0.01) * ppu
        mid_y = self.h / 2 - cy * ppu
        pad = px
        layer = Image.new("RGBA", (int(width + 2 * pad) + 2, int(height + 2 * pad) + 2), (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        rgb = tuple(int(cue.get("color", "#ffffff").lstrip("#")[i:i + 2], 16) for i in (0, 2, 4)) if isinstance(cue.get("color"), str) else (255, 255, 255)
        for i, line in enumerate(lines):
            x = layer.width / 2 if not cue.get("crt") else pad
            y = pad + i * line_h
            anchor = "ma" if not cue.get("crt") else "la"
            d.text((x, y), line, font=font, fill=rgb + (255,), anchor=anchor,
                   stroke_width=max(1, round(px * 0.07)) if cue.get("outline") else 0, stroke_fill=(0, 0, 0, 255))
            if cue.get("underline") and line:
                lw = font.getlength(line)
                x0 = x - lw / 2 if not cue.get("crt") else x
                d.line((x0, y + px * 1.05, x0 + lw, y + px * 1.05), fill=rgb + (255,), width=max(1, px // 14))
        shadow = Image.new("RGBA", layer.size, (0, 0, 0, 0))
        shadow.putalpha(layer.getchannel("A").filter(ImageFilter.GaussianBlur(max(1, px * 0.08))).point(lambda a: int(a * 0.8)))
        a = max(0.0, min(1.0, alpha * fade))
        for part in (shadow, layer):
            part.putalpha(part.getchannel("A").point(lambda x, a=a: int(x * a)))
        left, top = int(mid_x - layer.width / 2), int(mid_y - layer.height / 2)
        img.paste(shadow, (left, top), shadow)
        img.paste(layer, (left, top), layer)
        if mid_x - width / 2 < 0 or mid_x + width / 2 > self.w or mid_y - height / 2 < 0 or mid_y + height / 2 > self.h:
            notes.append(f"words layer {w['layer']} runs past the edge of the preview's field of view: {w['text'][:30]!r}")
        if len(lines) > 1 and "\n" not in w["text"] and not w.get("leaving"):
            notes.append(f"words layer {w['layer']} wraps onto {len(lines)} lines")


_frame_cache: dict[tuple[str, int], "Image.Image | None"] = {}


def ffmpeg_frame(path: Path, at: float) -> "Image.Image | None":
    """One frame of a video at [at] seconds, as an image (None if ffmpeg can't)."""
    key = (str(path), round(at * 5))
    if key in _frame_cache:
        return _frame_cache[key]
    img = None
    if shutil.which("ffmpeg"):
        try:
            out = subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{max(0.0, at):.3f}", "-i", str(path), "-frames:v", "1",
                                  "-vf", "scale='min(1920,iw)':-2", "-f", "image2pipe", "-vcodec", "png", "-"],
                                 capture_output=True, timeout=30).stdout
            if out:
                img = Image.open(io.BytesIO(out)).convert("RGB")
        except (OSError, subprocess.SubprocessError):
            img = None
    if len(_frame_cache) > 64:
        _frame_cache.clear()
    _frame_cache[key] = img
    return img


def ffmpeg_last_frame(path: Path) -> "Image.Image | None":
    """The last frame of a video: the end of it is read and reversed (a seek to the very end finds nothing)."""
    key = (str(path), -1)
    if key in _frame_cache:
        return _frame_cache[key]
    img = None
    dur = float(authoring.probe(path).get("duration_s") or 0)
    if shutil.which("ffmpeg"):
        try:
            out = subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{max(0.0, dur - 1.0):.3f}", "-i", str(path), "-vf", "reverse,scale='min(1920,iw)':-2",
                                  "-frames:v", "1", "-f", "image2pipe", "-vcodec", "png", "-"], capture_output=True, timeout=60).stdout
            if out:
                img = Image.open(io.BytesIO(out)).convert("RGB")
        except (OSError, subprocess.SubprocessError):
            img = None
    _frame_cache[key] = img
    return img


def contact_sheet(frames: list["Image.Image"], labels: list[str], cols: int = 3, cell: tuple[int, int] = (400, 360)) -> "Image.Image":
    """The frames in a grid, each with its time."""
    rows = (len(frames) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * cell[0], rows * cell[1]), (24, 24, 28))
    font = ImageFont.load_default(15)
    for i, (f, label) in enumerate(zip(frames, labels)):
        small = f.resize(cell, Image.Resampling.LANCZOS)
        d = ImageDraw.Draw(small)
        d.rectangle((0, 0, font.getlength(label) + 12, 22), fill=(0, 0, 0))
        d.text((6, 3), label, fill=(255, 255, 255), font=font)
        sheet.paste(small, ((i % cols) * cell[0], (i // cols) * cell[1]))
    return sheet


def jpeg(img: "Image.Image", quality: int = 85) -> bytes:
    out = io.BytesIO()
    img.save(out, "JPEG", quality=quality)
    return out.getvalue()
