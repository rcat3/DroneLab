"""Putting a HiveSight recording together offline: no session, no Vessel, no clock.

A `Draft` is a timeline being built (a start state, timed events, and the media
files they point at). Everything an AI or a script adds is checked as it goes
in, with a reason in words it can act on; `Draft.save` signs the recording with
the Guide's own key (the same person, the same file as one made in the Guide's
editor: `origin` is `hand`) and checks the file it wrote.

Nothing here needs GStreamer or the network, so the tests run anywhere. The
server that offers it to an AI is `hivesight_author_mcp.py`. The format is in
docs/development/hivesight-recordings.md, and this is what that server's
`reference` tool says.
"""
from __future__ import annotations

import base64
import json
import math
import os
import re
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import effects
import recording
import story as storymod
from recording import EVENT_TYPES, STORY_EVENT_TYPES, LAYOUTS, TRANSITIONS, RecordingError

# ---------------------------------------------------------------- the vocabulary
# What a recording may set (path -> kind, default, range or choices). The sections
# and defaults follow the sender's DEFAULT_STATE (a test checks it), the ranges the
# Guide page's sliders. Left out on purpose: the live-only knobs (mix.jitter_ms, fx.delay_ms).
def _n(default, lo, hi, doc=""):
    return {"kind": "number", "default": default, "min": lo, "max": hi, "doc": doc}


def _i(default, lo, hi, doc=""):
    return {"kind": "integer", "default": default, "min": lo, "max": hi, "doc": doc}


def _b(default, doc=""):
    return {"kind": "bool", "default": default, "doc": doc}


def _c(default, choices, doc=""):
    return {"kind": "choice", "default": default, "choices": list(choices), "doc": doc}


SETTINGS: dict[str, dict] = {
    "mix.master": _n(1.0, 0, 1, "overall sound level"),
    "mix.voice_vol": _n(0.9, 0, 1.5, "the recorded voice track"),
    "mix.voice_pan": _n(0.0, -1, 1, "voice left (-1) to right (1)"),
    "mix.autopan_hz": _n(0.0, 0, 2, "voice swinging left and right"),
    "mix.beats_vol": _n(0.25, 0, 1, "binaural beats level"),
    "mix.noise_vol": _n(0.0, 0, 1, "background noise level"),
    "mix.media_vol": _n(1.0, 0, 1.5, "video and music level"),
    "mix.type_vol": _n(0.5, 0, 1, "the sound of words being typed"),
    "beats.on": _b(False, "binaural beats on"),
    "beats.source": _c("tone", ("tone", "pink", "white"), "made of tones or noise"),
    "beats.carrier_hz": _n(200.0, 60, 600, "pitch the beat rides on"),
    "beats.beat_hz": _n(6.0, 0.5, 40, "the beat frequency"),
    "beats.glide_s": _n(4.0, 0, 30, "seconds a change of beat takes"),
    "beats.noise_bw": _n(1500.0, 100, 6000, "noise width, for noise beats"),
    "beats.bg_color": _c("pink", ("engine", "brown", "pink", "white"), "the background noise (its level: mix.noise_vol)"),
    "beats.bg_tone": _c("full", ("full", "soft", "dull", "deep"), "how much of the background noise's top is taken off"),
    "fx.fade": _n(1.0, 0, 1, "the whole picture's level: 0 is black, 1 is full"),
    "fx.fade_s": _n(1.5, 0, 10, "seconds a fade of the picture takes"),
    "fx.screen": _n(0.0, 0, 1, "screen brightness"),
    "fx.swap": _b(False, "swap the eyes"),
    "fx.mirror": _b(False),
    "fx.rotate180": _b(False),
    "fx.mono": _b(False, "left eye only"),
    "fx.brightness": _n(0.0, -0.5, 0.5, "picture lift"),
    "fx.contrast": _n(1.0, 0, 2),
    "fx.saturation": _n(1.0, 0, 2),
    "fx.tint_r": _n(1.0, 0, 1.5),
    "fx.tint_g": _n(1.0, 0, 1.5),
    "fx.tint_b": _n(1.0, 0, 1.5),
    "fx.invert": _b(False),
    "fx.vignette": _n(0.35, 0, 1),
    "spiral.amount": _n(0.0, 0, 1, "how strong the spiral is (0 is off)"),
    "spiral.speed": _n(0.25, -2, 2, "turns a second"),
    "spiral.arms": _i(3, 1, 12),
    "spiral.twist": _n(6.0, -20, 20),
    "spiral.sharp": _n(0.5, 0, 1),
    "spiral.hue": _n(0.0, 0, 1),
    "spiral.sat": _n(0.0, 0, 1, "0 is white"),
    "spiral.zoom_hz": _n(0.0, -2, 2, "zoom flow"),
    "photic.on": _b(False, "LIGHT PULSE: off unless the server allows it"),
    "photic.sync": _b(True, "follow beats.beat_hz"),
    "photic.hz": _n(10.0, 0.5, 30),
    "photic.depth": _n(0.5, 0, 1),
    "photic.amount": _n(0.3, 0, 1),
    "photic.hue": _n(0.6, 0, 1),
    "photic.sat": _n(0.8, 0, 1),
    "photic.hue_cycle_s": _n(0.0, 0, 120),
    "photic.alternate": _b(False),
    "image.layout": _c("auto", ("auto",) + tuple(LAYOUTS), "how a still is laid out for the eyes (auto: guessed in a 360 session)"),
    "image.fit": _c("fit", ("fit", "fill", "stretch")),
    "image.zoom": _n(1.0, 0.2, 8),
    "image.x": _n(0.0, -1, 1),
    "image.y": _n(0.0, -1, 1),
    "image.heading_yaw": _n(0.0, -180, 180, "a 360 picture: where its action is, degrees to the right of the file's middle; live sessions only (a recording puts heading_yaw in the picture's source)"),
    "image.heading_pitch": _n(0.0, -90, 90, "a 360 picture: where its action is, degrees up"),
    "image.carry_yaw": _b(False, "a 360 picture keeps the viewer's sideways place from the last one instead of facing its action"),
    "image.carry_pitch": _b(True, "a 360 picture keeps the viewer's up/down place from the last one (looking up is never taken as straight ahead)"),
    "color.rgb": {"kind": "color", "default": 0x202020, "doc": "the colour picture: 0xRRGGBB, or \"#rrggbb\""},
}
LIVE_ONLY = ("mix.jitter_ms", "fx.delay_ms")

WORD_LAYERS = 8
WORD_FONTS = ("sans", "serif", "mono", "cursive", "casual", "condensed")
WORD_MODES = ("still", "breathe", "drift", "pulse", "spiral", "orbit", "approach", "tumble", "sway")
WORD_DISTORT = ("none", "wave", "ripple", "wobble", "glitch")
WORD_NUM = {"size": (0.01, 0.4), "opacity": (0, 1), "fade": (0, 120), "speed": (0, 4), "depth": (0, 1),
            "x": (-1, 1), "y": (-1, 1), "yaw": (-180, 180), "pitch": (-180, 180), "roll": (-180, 180),
            "dist_amount": (0, 1), "dist_freq": (0, 1), "dist_speed": (0, 4), "type_speed": (2, 120)}
WORD_BOOL = ("bold", "italic", "underline", "outline", "crt", "cursor", "typing", "update")
WORD_FIELDS = {"layer", "text", "font", "color", "mode", "distort", "type_sound", *WORD_NUM, *WORD_BOOL}

BUILTIN_PATTERNS = ("Wave", "Pulse", "Heartbeat", "Climb", "Surge", "Wander")   # patterns.dart
TOY_CHANNELS = 6
TOY_TOP = 20
VIBE_STOP, VIBE_SET, PATTERN_NONE, PATTERN_BUILTIN = 0x40, 0x41, 0, 1

IMAGE_EXTS = {"png", "jpg", "jpeg", "webp", "gif", "bmp"}
VIDEO_EXTS = {"mp4", "m4v", "mov", "mkv", "webm", "3gp"}
SOUND_EXTS = {"ogg", "opus", "mp3", "m4a", "aac", "wav", "flac"}

# What a script is held to when it drives a live session (api.LIMITS), held to here too
VISUAL_PREFIXES = ("fx.", "spiral.", "color.", "image.", "photic.")
VISUAL_PER_S = 6
PHOTIC_MAX_HZ = 3.0
RAMP_MIN_S, RAMP_MAX_S = 0.05, 3600
MAX_EVENTS = 20000


def media_kind(name: str) -> str | None:
    ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
    return "image" if ext in IMAGE_EXTS else "video" if ext in VIDEO_EXTS else "sound" if ext in SOUND_EXTS else None


def _num(v: Any) -> float | None:
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
        return None
    return float(v)


def parse_color(v: Any) -> int | None:
    if isinstance(v, str) and re.fullmatch(r"#?[0-9a-fA-F]{6}", v):
        return int(v.lstrip("#"), 16)
    n = _num(v)
    return int(n) if n is not None and n == int(n) and 0 <= n <= 0xFFFFFF else None


def check_setting(path: str, value: Any) -> Any:
    """The value as a recording keeps it, or RecordingError saying what is wrong."""
    spec = SETTINGS.get(path)
    if spec is None:
        near = [p for p in SETTINGS if p.split(".")[0] == path.split(".")[0]]
        hint = f" (settings in {path.split('.')[0]}: {', '.join(p.split('.')[1] for p in near)})" if near else ""
        raise RecordingError(f"{path!r} isn't a setting a recording can set{hint}")
    kind = spec["kind"]
    if kind == "bool":
        if not isinstance(value, bool):
            raise RecordingError(f"{path} is true or false")
        return value
    if kind == "choice":
        if value not in spec["choices"]:
            raise RecordingError(f"{path} is one of {', '.join(spec['choices'])}")
        return value
    if kind == "color":
        c = parse_color(value)
        if c is None:
            raise RecordingError(f"{path} is a colour: a whole number up to 16777215 or \"#rrggbb\"")
        return c
    n = _num(value)
    if n is None or not spec["min"] <= n <= spec["max"]:
        raise RecordingError(f"{path} is a number from {spec['min']:g} to {spec['max']:g}")
    if kind == "integer":
        if n != int(n):
            raise RecordingError(f"{path} is a whole number")
        return int(n)
    return round(n, 4)


# ---------------------------------------------------------------- toys
def toy_command(e: dict) -> str:
    """The base64 others.h Vibe command for a friendly toys cue (`stop`, or `levels`, `pattern`,
    `speed`), the way the Guide's own sliders make it."""
    if e.get("stop"):
        return base64.b64encode(bytes([VIBE_STOP])).decode()
    levels = e.get("levels")
    if isinstance(levels, dict):
        by = {}
        for k, v in levels.items():
            m = re.fullmatch(r"[Vv]?([1-6])", str(k))
            if not m:
                raise RecordingError(f"toys levels name channels V1 to V6, not {k!r}")
            by[int(m.group(1)) - 1] = v
    elif isinstance(levels, list) and 0 < len(levels) <= TOY_CHANNELS:
        by = dict(enumerate(levels))
    else:
        raise RecordingError("a toys cue needs `levels` (a list for V1.. or {\"V1\": 10}), or `stop`: true, or `v`")
    mask, body = 0, []
    for c in sorted(by):
        n = _num(by[c])
        if n is None or n != int(n) or not 0 <= n <= TOY_TOP:
            raise RecordingError(f"a toy level is a whole number from 0 to {TOY_TOP}")
        mask |= 1 << c
        body.append(int(n))
    speed = _num(e.get("speed", 100))
    if speed is None or not 25 <= speed <= 300:
        raise RecordingError("a toys pattern's speed is 25 to 300 (percent)")
    speed = int(speed)
    pattern = e.get("pattern")
    out = [VIBE_SET, mask, *body, speed & 0xFF, speed >> 8, 0]
    if pattern is None:
        out.append(PATTERN_NONE)
    else:
        by_name = {p.lower(): p for p in BUILTIN_PATTERNS}
        name = by_name.get(str(pattern).lower())
        if name is None:
            raise RecordingError(f"toys pattern is one of {', '.join(BUILTIN_PATTERNS)}")
        out += [PATTERN_BUILTIN, *name.encode()]
    return base64.b64encode(bytes(out)).decode()


# the E-stim presets by name -> MK-312 mode number (app/lib/toys/estim_presets.json)
ESTIM_PRESETS = {"waves": 118, "stroke": 119, "climb": 120, "combo": 121, "intense": 122, "rhythm": 123,
                 "random1": 128, "random2": 129, "toggle": 130, "orgasm": 131, "torment": 132}


def estim_command(e: dict) -> str:
    """The base64 E-stim command for a friendly cue: `estim_stop: true`, or `estim: {a, b, preset?, effect?}`
    (levels 0..100, a share of what the wearer accepts; preset a name or a mode number, none keeps the one playing)."""
    if e.get("estim_stop"):
        return base64.b64encode(bytes([0x50])).decode()
    x = e.get("estim")
    if not isinstance(x, dict) or set(x) - {"a", "b", "preset", "effect"}:
        raise RecordingError("an E-stim cue is `estim_stop: true` or `estim: {a, b, preset?, effect?}`")
    out = []
    for k in ("a", "b"):
        n = _num(x.get(k, 0))
        if n is None or n != int(n) or not 0 <= n <= 100:
            raise RecordingError("E-stim levels a and b are whole numbers from 0 to 100 (a share of what the wearer accepts)")
        out.append(int(n))
    p = x.get("preset", 0)
    if isinstance(p, str):
        if p.lower() not in ESTIM_PRESETS:
            raise RecordingError(f"E-stim preset is one of {', '.join(ESTIM_PRESETS)} or a mode number")
        p = ESTIM_PRESETS[p.lower()]
    eff = _num(x.get("effect", 128))
    if _num(p) is None or not 0 <= p <= 255 or eff is None or eff != int(eff) or not 0 <= eff <= 255:
        raise RecordingError("E-stim preset is a name or 0..255, effect is 0..255")
    return base64.b64encode(bytes([0x51, *out, int(p), int(eff)])).decode()


def toy_summary(v: str) -> dict:
    """What a toys cue's `v` says, for listings."""
    try:
        b = base64.b64decode(v)
    except Exception:
        return {"kind": "unreadable"}
    if not b:
        return {"kind": "unreadable"}
    if b[0] == VIBE_STOP:
        return {"kind": "stop"}
    if b[0] == 0x50:
        return {"kind": "estim_stop"}
    if b[0] == 0x51 and len(b) == 5:
        return {"kind": "estim", "level_a": b[1], "level_b": b[2], "preset": b[3], "effect": b[4]}
    if b[0] != VIBE_SET or len(b) < 2:
        return {"kind": "other"}
    mask, at, levels = b[1], 2, {}
    for c in range(TOY_CHANNELS):
        if mask & (1 << c):
            if at >= len(b):
                return {"kind": "other"}
            levels[f"V{c + 1}"] = b[at]
            at += 1
    out: dict[str, Any] = {"kind": "set", "levels": levels}
    if at + 3 < len(b) and b[at + 3] == PATTERN_BUILTIN:
        out["pattern"] = b[at + 4:].decode(errors="replace")
        out["speed"] = b[at] | (b[at + 1] << 8)
    return out


def toys_left_on(events: list) -> bool:
    """Whether the cues leave Vibe toys or the E-stim box running at the end (each is stopped by its own stop cue)."""
    vibe = estim = False
    for e in events:
        if e["type"] != "toys":
            continue
        k = toy_summary(e["v"])
        if k["kind"] == "estim_stop":
            estim = False
        elif k["kind"] == "estim":
            estim = k["level_a"] > 0 or k["level_b"] > 0
        else:
            vibe = k["kind"] != "stop"
    return vibe or estim


# ---------------------------------------------------------------- options
@dataclass
class Options:
    """What the server allows and where things are. `from_env` reads the environment."""
    light_pulse: bool = False                 # photic.* in a recording: off unless asked for
    toys: bool = True
    media_dirs: list[Path] = field(default_factory=list)
    builtin_dir: Path | None = None
    out_dir: Path = field(default_factory=lambda: Path.home() / "Documents" / "HiveSight")
    work_dir: Path = field(default_factory=lambda: Path.home() / ".local" / "share" / "hivesight-author")
    identity: Path = field(default_factory=lambda: Path.home() / ".local" / "share" / "io.github.rcat3.dronelab" / "identity-seed")
    author_name: str = ""
    tts: str = ""                             # a Wyoming Piper server: host:port ("" = no speech)
    tts_voice: str = ""                       # its default voice ("" = the server's own)
    generators: Path | None = None            # a file of generator commands (assets.py)

    @classmethod
    def from_env(cls, env=os.environ) -> "Options":
        o = cls()
        o.light_pulse = env.get("HIVESIGHT_LIGHT_PULSE", "0").lower() in ("1", "true", "yes", "on")
        o.toys = env.get("HIVESIGHT_TOYS", "1").lower() not in ("0", "false", "no", "off")
        o.media_dirs = [Path(p).expanduser() for p in env.get("HIVESIGHT_MEDIA", "~/Documents/HiveSight/media").split(os.pathsep) if p]
        o.builtin_dir = Path(__file__).resolve().parent / "builtin"
        for var, attr in (("HIVESIGHT_OUT", "out_dir"), ("HIVESIGHT_AUTHOR_DIR", "work_dir"),
                          ("HIVESIGHT_IDENTITY", "identity")):
            if env.get(var):
                setattr(o, attr, Path(env[var]).expanduser())
        o.author_name = env.get("HIVESIGHT_AUTHOR_NAME") or guide_name(o.identity)
        o.tts = env.get("HIVESIGHT_TTS", "")
        o.tts_voice = env.get("HIVESIGHT_TTS_VOICE", "")
        o.generators = Path(env["HIVESIGHT_GENERATORS"]).expanduser() if env.get("HIVESIGHT_GENERATORS") else None
        return o


def guide_name(identity: Path) -> str:
    """The name the Guide signs with (its Setup username), from the app's settings file beside the
    identity seed. Empty if it can't be found."""
    try:
        prefs = json.loads((Path(identity).parent / "shared_preferences.json").read_text())
        return str(prefs.get("flutter.username") or "")
    except (OSError, ValueError):
        return ""


def load_key(path: Path) -> Ed25519PrivateKey:
    """The Guide's identity: the 32-byte seed the app keeps (base64) makes the Ed25519 key."""
    try:
        seed = base64.b64decode(Path(path).read_text().strip())
    except (OSError, ValueError) as e:
        raise RecordingError(f"can't read the Guide's identity at {path} ({e}); set HIVESIGHT_IDENTITY") from e
    if len(seed) != 32:
        raise RecordingError(f"{path} isn't an identity seed")
    return Ed25519PrivateKey.from_private_bytes(seed)


def probe(path: Path) -> dict:
    """Length, size and the like from ffprobe, if it's there (nothing otherwise)."""
    if not shutil.which("ffprobe"):
        return {}
    try:
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration:stream=width,height",
                              "-of", "json", str(path)], capture_output=True, text=True, timeout=20).stdout
        j = json.loads(out or "{}")
    except (OSError, subprocess.SubprocessError, ValueError):
        return {}
    res: dict[str, Any] = {}
    try:
        res["duration_s"] = round(float(j["format"]["duration"]), 2)
    except (KeyError, TypeError, ValueError):
        pass
    for s in j.get("streams", []):
        if "width" in s:
            res["width"], res["height"] = s["width"], s["height"]
            break
    return res


# ---------------------------------------------------------------- the library of media files
class Library:
    """The files an author may bring in: the media folder(s) and the built-in videos, by name."""

    def __init__(self, o: Options):
        self.o = o

    def roots(self) -> list[tuple[str, Path]]:
        out = [(f"{d}", d) for d in self.o.media_dirs if d.is_dir()]
        if self.o.builtin_dir and self.o.builtin_dir.is_dir():
            out.append(("builtin", self.o.builtin_dir))
        return out

    def listing(self) -> list[dict]:
        out = []
        for label, root in self.roots():
            for p in sorted(root.rglob("*"), key=lambda p: str(p).lower()):
                if p.is_file() and not p.name.startswith(".") and media_kind(p.name):
                    rel = p.relative_to(root).as_posix()
                    out.append({"file": f"builtin/{rel}" if label == "builtin" else rel, "kind": media_kind(p.name),
                                "size": p.stat().st_size})
        return out

    def resolve(self, name: str) -> Path:
        """A file named as the listing names it. Never outside the folders, never absolute."""
        if not isinstance(name, str) or not name or name.startswith(("/", "\\")) or ".." in Path(name).parts \
                or re.match(r"^[A-Za-z]:", name):
            raise RecordingError(f"{name!r} isn't a name in the media library (see list_library)")
        candidates = []
        if name.startswith("builtin/") and self.o.builtin_dir:
            candidates.append(self.o.builtin_dir / name[len("builtin/"):])
        candidates += [d / name for d in self.o.media_dirs]
        for c in candidates:
            try:
                real = c.resolve()
            except OSError:
                continue
            roots = [d.resolve() for d in self.o.media_dirs] + ([self.o.builtin_dir.resolve()] if self.o.builtin_dir else [])
            if real.is_file() and any(real.is_relative_to(r) for r in roots):
                if not media_kind(real.name):
                    raise RecordingError(f"{name} isn't a picture, video or sound the phone can play")
                return real
        raise RecordingError(f"{name!r} isn't in the media library (see list_library)")


# ---------------------------------------------------------------- state at a time
def defaults() -> dict[str, Any]:
    return {p: s["default"] for p, s in SETTINGS.items()}


# ---------------------------------------------------------------- the draft
class Draft:
    def __init__(self, name: str, o: Options, title: str = "", description: str = ""):
        self.name, self.o = name, o
        self.title, self.description = title or name, description
        self.on_end = "stop"                 # "loop": it begins again at once when it ends
        self.start: dict[str, dict[str, Any]] = {}
        self.events: list[dict] = []
        self.effects: list[dict] = []        # effect clips (effects.effect_clip): made into cues by all_events()
        self.media: dict[str, str] = {}      # "media/x.mp4" -> the file it comes from
        self.lib = Library(o)
        self.story = False                   # one scene of a story (StoryDraft): the story cues are allowed

    # ---- keeping a draft between runs
    def path(self) -> Path:
        return self.o.work_dir / f"{re.sub(r'[^A-Za-z0-9._-]', '_', self.name)}.draft.json"

    def keep(self) -> None:
        self.o.work_dir.mkdir(parents=True, exist_ok=True)
        tmp = self.path().with_suffix(".part")
        tmp.write_text(json.dumps({"title": self.title, "description": self.description, "on_end": self.on_end, "start": self.start,
                                   "events": self.events, "effects": self.effects, "media": self.media}, indent=1))
        tmp.replace(self.path())

    @classmethod
    def load(cls, name: str, o: Options) -> "Draft":
        d = cls(name, o)
        j = json.loads(d.path().read_text())
        d.title, d.description, d.on_end = j["title"], j.get("description", ""), j.get("on_end", "stop")
        d.start, d.events, d.media = j["start"], j["events"], j.get("media", {})
        d.effects = j.get("effects", [])
        return d

    @staticmethod
    def names(o: Options) -> list[str]:
        return sorted(p.name[:-len(".draft.json")] for p in o.work_dir.glob("*.draft.json")) if o.work_dir.is_dir() else []

    # ---- the pieces
    def set_info(self, title: str | None = None, description: str | None = None, on_end: str | None = None) -> None:
        if title is not None:
            if not isinstance(title, str) or not title.strip() or len(title) > 120:
                raise RecordingError("the title is some words, up to 120 characters")
            self.title = title.strip()
        if description is not None:
            if not isinstance(description, str) or len(description) > recording.MAX_DESCRIPTION:
                raise RecordingError(f"the description is text up to {recording.MAX_DESCRIPTION} characters")
            self.description = description
        if on_end is not None:
            if on_end not in recording.ON_END:
                raise RecordingError(f"on_end is one of {', '.join(recording.ON_END)}")
            self.on_end = on_end
        self.keep()

    def gate(self, path: str) -> None:
        if path.startswith("photic.") and not self.o.light_pulse:
            raise RecordingError("the light pulse is switched off on this server (photic.* can't be used)")

    def set_start(self, values: dict) -> dict:
        if not isinstance(values, dict):
            raise RecordingError("values is {section.key: value}")
        new: dict[str, dict] = {s: dict(kv) for s, kv in self.start.items()}
        for path, v in values.items():
            self.gate(path)
            sec, _, key = path.partition(".")
            new.setdefault(sec, {})[key] = check_setting(path, v)
        self.start = new
        self.keep()
        return self.start

    def add_media(self, file: str, name: str | None = None) -> dict:
        if isinstance(file, str):                        # already in the draft (a make_* with add_to_draft): nothing to do
            key = file if file.startswith("media/") else f"media/{file}"
            if key in self.media:
                src = Path(self.media[key])
                return {"name": key, "kind": media_kind(key), "size": src.stat().st_size, "already_in_draft": True, **probe(src)}
        try:
            src = self.lib.resolve(file)
        except RecordingError:                           # a draft-style name for a generated file
            if not (isinstance(file, str) and file.startswith("media/")):
                raise
            src = self.lib.resolve("generated/" + file[len("media/"):])
        base = re.sub(r"[^A-Za-z0-9._ -]", "_", name or src.name)
        if not media_kind(base):
            raise RecordingError(f"{base!r} needs the extension of what it is (.mp4, .png, .ogg ...)")
        key = f"media/{base}"
        if key in self.media and self.media[key] != str(src):
            raise RecordingError(f"{key} is already another file; give this one a name")
        self.media[key] = str(src)
        self.keep()
        return {"name": key, "kind": media_kind(base), "size": src.stat().st_size, **probe(src)}

    def media_name(self, ref: Any, kinds: tuple[str, ...]) -> str:
        """A cue's file: the name add_media gave (with or without media/)."""
        if not isinstance(ref, str):
            raise RecordingError("a file is the name add_media gave")
        key = ref if ref.startswith("media/") else f"media/{ref}"
        if key not in self.media:
            try:                                   # a library name used straight in a cue: bring it into the draft
                key = self.add_media(ref)["name"]
            except RecordingError:
                raise RecordingError(f"{ref!r} isn't in the draft or the library: see list_library, then add_media "
                                     f"(in the draft now: {', '.join(self.media) or 'none yet'})") from None
        if media_kind(key) not in kinds:
            raise RecordingError(f"{key} is {media_kind(key)}, not {' or '.join(kinds)}")
        return key

    # ---- events
    def normalise(self, e: Any) -> dict:
        if not isinstance(e, dict):
            raise RecordingError("a cue is an object")
        e = dict(e)
        ty = e.get("type")
        allowed = EVENT_TYPES + (STORY_EVENT_TYPES if self.story else ())
        if ty not in allowed:
            extra = (f" ({ty} is a story cue: make a story with new_story, and give its scene)"
                     if ty in STORY_EVENT_TYPES else "")
            raise RecordingError(f"unknown cue type {ty!r}; types are {', '.join(allowed)}{extra}")
        t = _num(e.get("t"))
        if t is None or t < 0 or t > 86400:
            raise RecordingError("t is the time in seconds (0 or more)")
        e["t"] = round(t, 3)
        check = getattr(self, f"_check_{ty}", None)
        if check:
            check(e)
        return e

    def _check_set(self, e):
        self.gate(str(e.get("path")))
        e["value"] = check_setting(str(e.get("path")), e.get("value"))
        self._only(e, ("t", "type", "path", "value"))

    def _check_ramp(self, e):
        path = str(e.get("path"))
        self.gate(path)
        spec = SETTINGS.get(path)
        if spec is None:
            check_setting(path, 0)          # says what it can't be
        if spec["kind"] not in ("number", "integer"):
            raise RecordingError(f"{path} isn't a number setting, so it can't glide")
        e["to"] = check_setting(path, e.get("to"))
        s = _num(e.get("s"))
        if s is None or not RAMP_MIN_S <= s <= RAMP_MAX_S:
            raise RecordingError(f"a ramp's s (seconds) is {RAMP_MIN_S} to {RAMP_MAX_S}")
        e["s"] = round(s, 3)
        self._only(e, ("t", "type", "path", "to", "s"))

    def _check_words(self, e):
        if not isinstance(e.get("layer"), int) or isinstance(e["layer"], bool) or not 0 <= e["layer"] < WORD_LAYERS:
            raise RecordingError(f"words layer is 0 to {WORD_LAYERS - 1}")
        if not isinstance(e.get("text", ""), str) or len(e.get("text", "")) > 600:
            raise RecordingError("words text is up to 600 characters")
        self._only(e, WORD_FIELDS | {"t", "type"})
        for k, (lo, hi) in WORD_NUM.items():
            if k in e:
                n = _num(e[k])
                if n is None or not lo <= n <= hi:
                    raise RecordingError(f"words {k} is {lo:g} to {hi:g}")
        for k in WORD_BOOL:
            if k in e and not isinstance(e[k], bool):
                raise RecordingError(f"words {k} is true or false")
        for k, ok in (("font", WORD_FONTS), ("mode", WORD_MODES), ("distort", WORD_DISTORT)):
            if k in e and e[k] not in ok:
                hint = ""
                if isinstance(e[k], str) and e[k] in WORD_BOOL:
                    hint = f" ({e[k]} is not a {k}: it is a true/false field, so write \"{e[k]}\": true next to the others)"
                raise RecordingError(f"words {k} is one of {', '.join(ok)}{hint}")
        if "color" in e and parse_color(e["color"]) is None:
            raise RecordingError("words color is \"#rrggbb\"")
        if isinstance(e.get("color"), (int, float)):
            e["color"] = f"#{int(e['color']):06x}"

    def _check_words_append(self, e):
        if not isinstance(e.get("layer"), int) or isinstance(e["layer"], bool) or not 0 <= e["layer"] < WORD_LAYERS:
            raise RecordingError(f"words_append layer is 0 to {WORD_LAYERS - 1}")
        if not isinstance(e.get("text"), str) or not 0 < len(e["text"]) <= 600:
            raise RecordingError("words_append text is 1 to 600 characters")
        p = _num(e.get("pause", 2.0))
        if p is None or not 0 <= p <= 600:
            raise RecordingError("words_append pause is 0 to 600 seconds")
        if "newline" in e and not isinstance(e["newline"], bool):
            raise RecordingError("words_append newline is true or false")
        self._only(e, ("t", "type", "layer", "text", "pause", "newline"))

    def _check_words_clear(self, e):
        if "layers" in e and not (isinstance(e["layers"], list) and all(
                isinstance(n, int) and 0 <= n < WORD_LAYERS for n in e["layers"])):
            raise RecordingError("words_clear layers is a list of layer numbers (leave it out for all)")
        f = _num(e.get("fade", 1.0))
        if f is None or not 0 <= f <= 120:
            raise RecordingError("words_clear fade is 0 to 120 seconds")
        self._only(e, ("t", "type", "layers", "fade"))

    def _check_picture(self, e):
        src = e.get("source")
        if not isinstance(src, dict):
            raise RecordingError("a picture has a source: {kind: black|color|image|file, ...}")
        src = dict(src)
        kind = src.get("kind")
        if kind == "black":
            self._only(src, ("kind",), "picture source")
        elif kind == "color":
            c = parse_color(src.get("rgb"))
            if c is None:
                raise RecordingError("a colour picture has rgb: \"#rrggbb\" or a whole number")
            src["rgb"] = c
            self._only(src, ("kind", "rgb"), "picture source")
        elif kind in ("image", "file"):
            src["file"] = self.media_name(src.get("file"), ("image",) if kind == "image" else ("video",))
            if src.setdefault("layout", "mono") not in LAYOUTS:
                raise RecordingError(f"layout is one of {', '.join(LAYOUTS)}")
            allowed = ["kind", "file", "layout", "heading_yaw", "heading_pitch", "carry_yaw", "carry_pitch"] + (["from_s", "loop"] if kind == "file" else [])
            self._only(src, allowed, "picture source")
            aimed = [k for k in ("heading_yaw", "heading_pitch", "carry_yaw", "carry_pitch") if k in src]
            if aimed and not src["layout"].startswith("eq"):
                raise RecordingError(f"{aimed[0]} is for a 360 picture (layout eq, eqtb, eqsbs, eq180, eq180tb or eq180sbs)")
            for k, lim in (("heading_yaw", 180), ("heading_pitch", 90)):
                if k in src:
                    v = _num(src[k])
                    if v is None or not -lim <= v <= lim:
                        raise RecordingError(f"{k} is degrees, -{lim} to {lim}")
                    src[k] = round(v, 2)
            for k in ("carry_yaw", "carry_pitch"):
                if k in src and not isinstance(src[k], bool):
                    raise RecordingError(f"{k} is true or false")
            if kind == "file":
                fs = _num(src.get("from_s", 0))
                if fs is None or fs < 0:
                    raise RecordingError("from_s is seconds into the video (0 or more)")
                if "loop" in src and not isinstance(src["loop"], bool):
                    raise RecordingError("loop is true or false")
        else:
            raise RecordingError("a picture source kind is black, color, image or file (a video)")
        e["source"] = src
        tr = dict(e.get("transition") or {})
        eff = tr.get("effect", "cut")
        s = _num(tr.get("s", 0))
        if eff not in TRANSITIONS or s is None or not 0 <= s <= 60:
            raise RecordingError(f"transition is {{effect: {'|'.join(TRANSITIONS)}, s: 0 to 60}}")
        e["transition"] = {"effect": eff, "s": round(s, 3)}
        if "motion" in e:
            if kind != "image":
                raise RecordingError("motion is for a still picture (kind image); a video moves by itself")
            try:
                e["motion"] = effects.check_motion(e["motion"])
            except ValueError as err:
                raise RecordingError(str(err)) from None
        self._only(e, ("t", "type", "source", "transition", "motion"))

    def _check_audio(self, e):
        if e.get("track") not in recording.AUDIO_TRACKS:
            raise RecordingError("audio track is music or voice")
        e["file"] = self.media_name(e.get("file"), ("sound",))
        for k, lo, hi, d in (("from_s", 0, 86400, 0), ("gain", 0, 1.5, 1.0), ("fade_s", 0, 120, 0)):
            n = _num(e.get(k, d))
            if n is None or not lo <= n <= hi:
                raise RecordingError(f"audio {k} is {lo:g} to {hi:g}")
        self._only(e, ("t", "type", "track", "file", "from_s", "gain", "fade_s"))

    def _check_audio_stop(self, e):
        if e.get("track") != "music":
            raise RecordingError("audio_stop stops the music track only (track: \"music\"); a voice line cannot be stopped, "
                                 "it plays out. To change the music, start another `audio` cue or ramp mix.music_vol")
        f = _num(e.get("fade_s", 0))
        if f is None or not 0 <= f <= 120:
            raise RecordingError("audio_stop fade_s is 0 to 120")
        self._only(e, ("t", "type", "track", "fade_s"))

    def _check_audio_ctl(self, e):
        if e.get("track") != "music":
            raise RecordingError(f"audio_ctl pauses or seeks the music track only (track: \"music\"), you gave "
                                 f"{e.get('track')!r}. Voice lines cannot be paused or seeked. You do not need audio_ctl "
                                 f"to play sound: an `audio` cue starts it")
        self._control(e)

    def _check_video(self, e):
        self._control(e)

    def _control(self, e):
        has_p, has_s = "paused" in e, "seek" in e
        if has_p == has_s:
            raise RecordingError(f"{e['type']} pauses or seeks what is already playing, and takes `paused` (true/false) OR `seek` "
                                 f"(seconds), exactly one of them. You do not need it to start or change a picture or video: "
                                 f"a `picture` cue starts a video, and the next `picture` cue replaces it")
        if has_p and not isinstance(e["paused"], bool):
            raise RecordingError("paused is true or false")
        if has_s and (_num(e["seek"]) is None or e["seek"] < 0):
            raise RecordingError("seek is seconds (0 or more)")
        self._only(e, ("t", "type", "track", "paused", "seek"))

    def _check_toys(self, e):
        if not self.o.toys:
            raise RecordingError("toys are switched off on this server")
        if "estim" in e or "estim_stop" in e:
            e["v"] = estim_command(e)
            e.pop("estim", None)
            e.pop("estim_stop", None)
            self._only(e, ("t", "type", "v"))
            return
        if "v" in e and not any(k in e for k in ("levels", "stop", "pattern", "speed")):
            if not isinstance(e["v"], str) or not 0 < len(e["v"]) <= 400:
                raise RecordingError("toys v is a base64 command up to 400 characters")
            self._only(e, ("t", "type", "v"))
            return
        e["v"] = toy_command(e)
        for k in ("levels", "stop", "pattern", "speed"):
            e.pop(k, None)
        self._only(e, ("t", "type", "v"))

    # ---- the story cues (only in a scene of a story)
    @staticmethod
    def _action(a: Any, what: str) -> dict:
        try:
            return storymod.check_action(a)
        except storymod.StoryError as err:
            raise RecordingError(f"{what}: {err}") from None

    def _check_marker(self, e):
        n = e.get("name")
        if not isinstance(n, str) or not 0 < len(n.strip()) <= 60:
            raise RecordingError("a marker has a name (1 to 60 characters): a place other scenes can jump to")
        e["name"] = n.strip()
        self._only(e, ("t", "type", "name"))

    def _check_set_var(self, e):
        n = e.get("name")
        if not isinstance(n, str) or not storymod.VAR_NAME.match(n) or len(n) > 40:
            raise RecordingError("a variable's name is letters, digits and _ (up to 40), not starting with a digit")
        if n in storymod.FACT_NAMES or n == "visits":
            raise RecordingError(f"{n!r} is a value the player knows; name the variable something else")
        if ("value" in e) == ("add" in e):
            raise RecordingError("set_var has either a `value` (set it) or an `add` (a number added to it), not both")
        if "add" in e and (isinstance(e["add"], bool) or not isinstance(e["add"], (int, float))):
            raise RecordingError("set_var add is a number")
        if "value" in e and not (isinstance(e["value"], (bool, int, float)) or (isinstance(e["value"], str) and len(e["value"]) <= 200)):
            raise RecordingError("set_var value is a number, true/false or short text")
        self._only(e, ("t", "type", "name", "value", "add"))

    def _check_jump(self, e):
        if "do" not in e:
            raise RecordingError("a jump has `do`: the action it takes, e.g. {do: goto, scene: other}")
        e["do"] = self._action(e["do"], "jump")
        self._only(e, ("t", "type", "do"))

    def _check_choice(self, e):
        opts = e.get("options", [])
        if not isinstance(opts, list) or len(opts) > 20:
            raise RecordingError("a choice's options are a list of up to 20: {when: \"condition\", do: action}")
        out = []
        for n, o in enumerate(opts, 1):
            if not isinstance(o, dict) or set(o) - {"when", "do", "set", "label", "icon", "yaw", "pitch"}:
                raise RecordingError(f"option {n} is {{when, do}}, optionally set (a variable: {{name, value|add}}), and for a choice put to the viewer also label, icon, yaw, pitch")
            w = o.get("when")
            if not isinstance(w, str) or not w.strip() or len(w) > 300:
                raise RecordingError(f"option {n}: `when` is a condition, e.g. \"toy_count >= 1\"")
            why = storymod.condition_error(w)
            if why:
                raise RecordingError(f"option {n}: {why}")
            if "set" in o:
                sv = o["set"]
                if (not isinstance(sv, dict) or set(sv) - {"name", "value", "add"} or ("value" in sv) == ("add" in sv)
                        or not isinstance(sv.get("name"), str) or not storymod.VAR_NAME.match(sv["name"])
                        or sv["name"] in storymod.FACT_NAMES or sv["name"] == "visits"):
                    raise RecordingError(f"option {n}: `set` is {{name, value}} or {{name, add}}, a variable of your own "
                                         "(letters, digits and _; not a name the player knows)")
            out.append({**{k: v for k, v in o.items() if k in ("label", "icon", "yaw", "pitch", "set")},
                        "when": w.strip(), "do": self._action(o.get("do"), f"option {n}")})
        e["options"] = out
        if e.get("default") is None:
            raise RecordingError("a choice needs a `default` (the action taken when no option holds): silence would stall it")
        e["default"] = self._action(e["default"], "default")
        if e.get("ask") is not None:
            msgs = storymod.check_ask(e["ask"], out)
            if msgs:
                raise RecordingError("a choice's `ask` (it puts the choice to the viewer, who looks at an option to pick it): "
                                     + "; ".join(msgs))
        self._only(e, ("t", "type", "options", "default", "ask"))

    def _check_end(self, e):
        self._only(e, ("t", "type"))

    @staticmethod
    def _only(e: dict, allowed, what: str = "cue"):
        extra = sorted(set(e) - set(allowed))
        if extra:
            hint = ""
            if extra[0] == "from" and "path" in allowed and "to" in allowed:
                hint = (". A ramp starts from the value the setting has now: `set` it first at the same time, or for a "
                        "picture's zoom/pan put `motion: {from: {...}, to: {...}}` on the picture cue instead")
            raise RecordingError(f"{what} has no field {extra[0]!r} (it has {', '.join(sorted(allowed))}){hint}")

    def add_events(self, events: list) -> list[int]:
        """All of [events] go in (kept in time order, same-time ones in the order given), or none do.
        Returns where each landed."""
        if not isinstance(events, list) or not events:
            raise RecordingError("events is a list of cues")
        if len(self.events) + len(events) > MAX_EVENTS:
            raise RecordingError(f"a recording holds up to {MAX_EVENTS} cues")
        added = []
        for n, e in enumerate(events):
            try:
                added.append(self.normalise(e))
            except RecordingError as err:
                raise RecordingError(f"cue {n + 1} of {len(events)}: {err}") from None
        new = list(self.events)
        for e in added:
            i = len(new)
            while i > 0 and new[i - 1]["t"] > e["t"]:
                i -= 1
            new.insert(i, e)
        self.events = new
        self.keep()
        return [next(i for i, x in enumerate(new) if x is e) for e in added]

    def remove_events(self, indexes: list[int] | None = None, from_t: float | None = None,
                      to_t: float | None = None) -> int:
        if indexes is not None:
            bad = [i for i in indexes if not isinstance(i, int) or not 0 <= i < len(self.events)]
            if bad:
                raise RecordingError(f"no cue at {bad[0]} (there are {len(self.events)}, counted from 0)")
            gone = set(indexes)
        elif from_t is not None and to_t is not None:
            gone = {i for i, e in enumerate(self.events) if from_t <= e["t"] < to_t}
        else:
            raise RecordingError("say which: indexes, or from_t and to_t")
        self.events = [e for i, e in enumerate(self.events) if i not in gone]
        self.keep()
        return len(gone)

    def list_events(self, from_t: float | None = None, to_t: float | None = None) -> list[dict]:
        return [{"index": i, **e} for i, e in enumerate(self.events)
                if (from_t is None or e["t"] >= from_t) and (to_t is None or e["t"] < to_t)]

    # ---- effects: clips that the editor shows on its Effects track
    def add_effect(self, effect: str, t: float, length: float, params: dict | None = None,
                   fade_in: float = 0.0, fade_out: float = 0.0) -> int:
        """An effect from [t] for [length] seconds: its settings set as it starts (glided in over [fade_in] if they fade) and
        put back as it ends (glided out over [fade_out]). Returns its index in list_effects."""
        for name, v, lo, hi in (("t", t, 0, 86400), ("length", length, 0.05, 86400), ("fade_in", fade_in, 0, 3600),
                                ("fade_out", fade_out, 0, 3600)):
            n = _num(v)
            if n is None or not lo <= n <= hi:
                raise RecordingError(f"{name} is {lo:g} to {hi:g} seconds")
        try:
            clip = effects.effect_clip(effect, float(t), float(length), params, float(fade_in), float(fade_out))
        except ValueError as err:
            raise RecordingError(str(err)) from None
        if fade_in + fade_out > length + 1e-6:
            raise RecordingError("fade_in and fade_out together are longer than the effect")
        for key, value in clip["cue"]["params"].items():
            self._check_set({"t": 0, "type": "set", "path": key, "value": value})
            self.gate(key)
        # A fade in from black that starts a moment after 0 s: the picture and the sound are dark from the start, not for the
        # moment before it begins (the beats, say, would be heard at full strength first)
        p = clip["cue"]["params"]
        if effect == "dim" and t <= 1.0 and fade_in == 0 and fade_out > 0 and p.get("fx.fade", 1.0) <= 0.001:
            for key in ("fx.fade", "mix.master"):
                if p.get(key, 1.0) <= 0.001:
                    section, name = key.split(".")
                    self.start.setdefault(section, {})[name] = p[key]
        if len(self.effects) >= 200:
            raise RecordingError("a recording holds up to 200 effects")
        self.effects.append(clip)
        self.effects.sort(key=lambda c: c["start"])
        self.keep()
        return self.effects.index(clip)

    def remove_effects(self, indexes: list[int]) -> int:
        bad = [i for i in indexes if not isinstance(i, int) or not 0 <= i < len(self.effects)]
        if bad:
            raise RecordingError(f"no effect at {bad[0]} (there are {len(self.effects)}, counted from 0)")
        gone = set(indexes)
        self.effects = [c for i, c in enumerate(self.effects) if i not in gone]
        self.keep()
        return len(gone)

    def list_effects(self) -> list[dict]:
        return [{"index": i, "effect": c["cue"]["effect"], "t": c["start"], "length": c["length"],
                 "fade_in": c.get("inFade", 0.0), "fade_out": c.get("fadeOut", 0.0), "params": c["cue"].get("params", {})}
                for i, c in enumerate(self.effects)]

    def all_events(self) -> list[dict]:
        """The cues as the recording holds them: those given, the effects and the pictures' moves made into `set` and `ramp`
        cues (tagged, so the editor reads them back as effects and motion), in time order (same time: the given ones first,
        so a picture comes before the move that goes with it)."""
        if not self.effects and not any("motion" in e for e in self.events):
            return self.events
        horizon = max([e["t"] + (e["s"] if e["type"] == "ramp" else 0) for e in self.events] +
                      [c["start"] + c["length"] for c in self.effects] + [0.0])
        pics = [e for e in self.events if e["type"] == "picture"]
        spans = [(e["t"], pics[i + 1]["t"] if i + 1 < len(pics) else horizon, e) for i, e in enumerate(pics)]
        taken = max((e.get("fxg", 0) for e in self.events), default=0)     # groups the toys clips' cues already use
        extra = effects.effect_cues(self.effects, taken + 1) + effects.motion_cues(spans)
        return sorted(self.events + extra, key=lambda e: e["t"])

    # ---- checking the whole
    def timeline(self) -> dict:
        tl = {"format": recording.FORMAT, "start": self.start, "events": self.all_events()}
        if self.on_end != "stop":
            tl["on_end"] = self.on_end
        return tl

    def problems(self) -> tuple[list[str], list[str]]:
        """(things that stop it being saved, things worth a second look)."""
        errors: list[str] = []
        warn: list[str] = []
        tl = self.timeline()
        try:
            recording.check_timeline(tl, story=self.story)
        except RecordingError as e:
            errors.append(str(e))
        # the look can't change faster than a live script's may (no strobing by settings), and the
        # light pulse stays under its limit
        times = [e["t"] for e in self.events if e["type"] in ("set", "ramp") and e["path"].startswith(VISUAL_PREFIXES)]
        # (effects and a picture's move are made of cues that come all at once on purpose: they aren't counted)
        for i, a in enumerate(times):
            n = sum(1 for b in times[i:] if b < a + 1.0)
            if n > VISUAL_PER_S:
                errors.append(f"the picture's look changes {n} times in one second at {a:g} s "
                              f"(at most {VISUAL_PER_S}); use a ramp for a smooth change")
                break
        errors += self._photic_problems()
        for i, e in enumerate(self.events):
            if e["type"] == "toys" and not self.o.toys:
                errors.append(f"cue {i}: toys are switched off on this server")
        used = {e["source"].get("file") for e in self.events if e["type"] == "picture"} | \
               {e.get("file") for e in self.events if e["type"] == "audio"}
        for name in self.media:
            if name not in used:
                warn.append(f"{name} is added but no cue uses it (it is left out of the file)")
        if not any(e["type"] == "end" for e in self.events):
            warn.append("no `end` cue: save ends it where the last cue finishes")
        elif self.events[-1]["type"] != "end":
            warn.append("cues come after the `end` cue; the recording stops at the end")
        if not any(e["type"] == "picture" for e in self.events):
            warn.append("no picture cue: the picture stays black (the words and effects draw over it)")
        if toys_left_on(self.events):
            warn.append("the toys are left running at the end (the Vessel stops them when it ends, but add a stop cue)")
        return errors, warn

    def _photic_problems(self) -> list[str]:
        if not self.o.light_pulse:
            bad = [p for p in [f"{s}.{k}" for s, kv in self.start.items() for k in kv] if p.startswith("photic.")]
            return [f"{bad[0]}: the light pulse is switched off on this server"] if bad else []
        vals = {"photic.on": False, "photic.sync": True, "photic.hz": 10.0, "beats.beat_hz": 6.0}
        for s, kv in self.start.items():
            for k, v in kv.items():
                vals[f"{s}.{k}"] = v
        steps = [(0.0, None, None)] + [(e["t"], e["path"], e["value"] if e["type"] == "set" else e["to"])
                                       for e in self.all_events() if e["type"] in ("set", "ramp")]
        for t, path, v in steps:
            if path in vals:
                vals[path] = v
            if vals["photic.on"]:
                hz = vals["beats.beat_hz"] if vals["photic.sync"] else vals["photic.hz"]
                if hz > PHOTIC_MAX_HZ:
                    what = "beats.beat_hz (the pulse follows it)" if vals["photic.sync"] else "photic.hz"
                    return [f"at {t:g} s the light pulse would run at {hz:g} Hz through {what}; "
                            f"it is held to {PHOTIC_MAX_HZ:g} Hz"]
        return []

    def summary(self) -> dict:
        tl = self.timeline()
        errors, warn = self.problems()
        return {"draft": self.name, "title": self.title, "on_end": self.on_end, "cues": len(self.events),
                "effects": len(self.effects),
                "length_s": round(recording.length_of(tl), 3), "features": recording.features_of(tl),
                "media": sorted(self.media), "errors": errors, "warnings": warn}

    # ---- looking
    def state_at(self, t: float) -> dict:
        import preview
        return preview.summary(self.timeline(), t)

    def preview(self, times: list[float], columns: int = 3) -> tuple[bytes, list[str]]:
        """A picture (a JPEG: one frame, or a sheet of several with their times) and notes on what it can't show."""
        import preview
        if not times or len(times) > 12:
            raise RecordingError("preview takes 1 to 12 times")
        if any(_num(t) is None or t < 0 for t in times):
            raise RecordingError("a time is seconds (0 or more)")
        errors, _ = self.problems()
        if errors:
            raise RecordingError("fix these first: " + "; ".join(errors))
        try:
            r = preview.Renderer({k: Path(v) for k, v in self.media.items()})
        except RuntimeError as e:
            raise RecordingError(str(e)) from None
        frames, notes = [], []
        for t in times:
            img, n = r.render(self.timeline(), float(t))
            frames.append(img)
            notes += [f"{t:g} s: {x}" for x in n]
        out = frames[0] if len(frames) == 1 else preview.contact_sheet(frames, [f"{t:g} s" for t in times], columns)
        return preview.jpeg(out), notes

    # ---- the file
    def save(self, filename: str | None = None) -> dict:
        errors, warn = self.problems()
        if errors:
            raise RecordingError("not saved: " + "; ".join(errors))
        if not any(e["type"] == "end" for e in self.events):
            self.events.append({"t": round(recording.length_of(self.timeline()), 3), "type": "end"})
            self.keep()
        tl = self.timeline()
        used = {e["source"].get("file") for e in self.events if e["type"] == "picture"} | \
               {e.get("file") for e in self.events if e["type"] == "audio"}
        key = load_key(self.o.identity)
        self.o.out_dir.mkdir(parents=True, exist_ok=True)
        stem = re.sub(r"\s+", " ", re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", filename or self.title)).strip()[:80] or "Recording"
        path, n = self.o.out_dir / f"{stem}.hivesight", 1
        while path.exists():               # never over another file
            n += 1
            path = self.o.out_dir / f"{stem} {n}.hivesight"
        part = path.with_suffix(".part")
        manifest = recording.build(
            part, title=self.title, author=key, author_name=self.o.author_name or "Guide", timeline=tl,
            description=self.description, origin="hand",
            media={name: Path(src) for name, src in self.media.items() if name in used})
        recording.verify(part)
        part.replace(path)
        return {"path": str(path), "title": self.title, "length_s": manifest["length_s"],
                "features": manifest["features"], "media": sorted(m for m in manifest["files"] if m.startswith("media/")),
                "warnings": warn}
