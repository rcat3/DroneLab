"""Assets for recordings: seeing what a media file is, making simple ones (no outside tools), and running the
generators the person has set up (an image maker, a music maker... any command that writes a file).

Everything is written into the library's `generated/` folder, never over another file, with a `.info.json`
beside it saying how it was made. Needs numpy and PIL (stills, sound) and ffmpeg (video, Opus, frames).
"""
from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import time
import wave
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import authoring
from authoring import Library, Options, media_kind
from recording import RecordingError

try:
    import numpy as np
    from PIL import Image, ImageDraw, ImageFont
    HAVE_DRAWING = True
except ImportError:
    HAVE_DRAWING = False

MAX_STILL = (3840, 2160)
MAX_VIDEO = (1920, 1080)
MAX_VIDEO_S = 120
MAX_AUDIO_S = 1800
SIDECAR = ".info.json"


def need_drawing():
    if not HAVE_DRAWING:
        raise RecordingError("this needs numpy and PIL (pip install numpy pillow)")


def need_ffmpeg():
    if not shutil.which("ffmpeg"):
        raise RecordingError("this needs ffmpeg")


def run(cmd: list[str], timeout: float, what: str) -> subprocess.CompletedProcess:
    try:
        p = subprocess.run(cmd, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise RecordingError(f"{what} took over {timeout:g} seconds and was stopped") from None
    except OSError as e:
        raise RecordingError(f"{what}: {e}") from None
    if p.returncode:
        raise RecordingError(f"{what} failed: {p.stderr.decode(errors='replace').strip()[-300:]}")
    return p


# ---------------------------------------------------------------- where generated files go
def generated_dir(o: Options) -> Path:
    if not o.media_dirs:
        raise RecordingError("no media folder is set (HIVESIGHT_MEDIA)")
    return o.media_dirs[0] / "generated"


def new_path(o: Options, stem: str, ext: str, explicit: bool) -> Path:
    """A new file in generated/. With an explicit name an existing file is an error (never over another)."""
    stem = re.sub(r"\.(mp4|webm|mov|mkv|png|jpe?g|webp|ogg|wav|mp3|flac|m4a|opus)$", "", stem, flags=re.I)  # the extension is added
    stem = re.sub(r"[^A-Za-z0-9._-]+", "_", stem).strip("._") or "asset"
    d = generated_dir(o)
    d.mkdir(parents=True, exist_ok=True)
    def taken(q: Path) -> bool:        # a file being made (a job's .part) holds its name too
        return q.exists() or q.with_name(q.stem + ".part" + q.suffix).exists()
    p = d / f"{stem}.{ext}"
    if explicit and taken(p):
        raise RecordingError(f"generated/{stem}.{ext} is already there: pick another name (or use that file)")
    n = 1
    while taken(p):
        n += 1
        p = d / f"{stem}-{n}.{ext}"
    return p


def rel(o: Options, p: Path) -> str:
    return p.relative_to(o.media_dirs[0]).as_posix()


def write_info(p: Path, info: dict) -> None:
    (p.parent / (p.name + SIDECAR)).write_text(json.dumps({**info, "made": int(time.time())}, indent=1, ensure_ascii=False))


def read_info(p: Path) -> dict | None:
    try:
        return json.loads((p.parent / (p.name + SIDECAR)).read_text())
    except (OSError, ValueError):
        return None


def param_key(kind: str, params: dict) -> str:
    return hashlib.sha256(json.dumps([kind, params], sort_keys=True).encode()).hexdigest()[:8]


# ---------------------------------------------------------------- colours and ramps
def color(v: Any, what: str = "colour") -> tuple[int, int, int]:
    c = authoring.parse_color(v)
    if c is None:
        raise RecordingError(f"{what} is \"#rrggbb\" (or a whole number)")
    return (c >> 16) & 255, (c >> 8) & 255, c & 255


def colors(v: Any, lo: int = 2, hi: int = 6, default: list | None = None) -> list[tuple[int, int, int]]:
    v = default if v is None else v
    if not isinstance(v, list) or not lo <= len(v) <= hi:
        raise RecordingError(f"colors is a list of {lo} to {hi} colours (\"#rrggbb\")")
    return [color(c) for c in v]


def ramp(stops: list[tuple[int, int, int]], t) -> "np.ndarray":
    """Colours along 0..1 through [stops], for an array [t]: h x w x 3 floats 0..255."""
    pos = np.linspace(0, 1, len(stops))
    arr = np.asarray(stops, np.float32)
    t = np.clip(t, 0, 1)
    return np.stack([np.interp(t, pos, arr[:, k]) for k in range(3)], -1)


def size(params: dict, default: tuple[int, int], limit: tuple[int, int]) -> tuple[int, int]:
    w, h = int(params.get("width", default[0])), int(params.get("height", default[1]))
    if not (16 <= w <= limit[0] and 16 <= h <= limit[1]):
        raise RecordingError(f"width and height are 16 up to {limit[0]} x {limit[1]}")
    return w, h


def number(params: dict, key: str, default: float, lo: float, hi: float) -> float:
    v = params.get(key, default)
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not lo <= v <= hi:
        raise RecordingError(f"{key} is a number from {lo:g} to {hi:g}")
    return float(v)


# ---------------------------------------------------------------- stills
def _smooth_noise(w: int, h: int, scale: float, octaves: int, seed: int) -> "np.ndarray":
    rng = np.random.default_rng(seed)
    total = np.zeros((h, w), np.float32)
    amp, norm = 1.0, 0.0
    for o in range(octaves):
        gw = max(2, int(round(1 / max(0.01, scale / 2 ** o))))
        gh = max(2, int(round(gw * h / w)))
        grid = Image.fromarray((rng.random((gh, gw)) * 255).astype(np.uint8), "L")
        total += np.asarray(grid.resize((w, h), Image.Resampling.BICUBIC), np.float32) / 255 * amp
        norm += amp
        amp /= 2
    total /= norm
    lo, hi = np.percentile(total, 1), np.percentile(total, 99)
    return np.clip((total - lo) / max(hi - lo, 1e-6), 0, 1)


def _font(family: str, px: int):
    import preview
    names = preview.FONT_FILES.get(family, preview.FONT_FILES["sans"])
    for d in preview.FONT_DIRS:
        f = Path(d) / f"{names[0]}.ttf"
        if f.is_file():
            return ImageFont.truetype(str(f), px)
    return ImageFont.load_default(px)


def make_still(kind: str, p: dict) -> "Image.Image":
    w, h = size(p, (1920, 1080), MAX_STILL)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    u, v = xx / (w - 1), yy / (h - 1)
    if kind == "solid":
        arr = np.broadcast_to(np.asarray(color(p.get("color", "#202020")), np.float32), (h, w, 3))
    elif kind == "gradient":
        ang = np.radians(number(p, "angle", 90, -360, 360))        # 0: left to right, 90: top to bottom
        d = (u - 0.5) * np.cos(ang) * (w / h) + (v - 0.5) * np.sin(ang)
        span = abs(np.cos(ang)) * (w / h) + abs(np.sin(ang))
        arr = ramp(colors(p.get("colors"), default=["#102030", "#406080"]), d / span + 0.5)
    elif kind == "radial":
        cx, cy = number(p, "center_x", 0.5, 0, 1), number(p, "center_y", 0.5, 0, 1)
        r = np.hypot((u - cx) * (w / h), v - cy) / np.hypot(max(cx, 1 - cx) * (w / h), max(cy, 1 - cy))
        arr = ramp(colors(p.get("colors"), default=["#406080", "#050810"]), r)
    elif kind == "noise":
        n = _smooth_noise(w, h, number(p, "scale", 0.25, 0.02, 1.0), int(number(p, "octaves", 3, 1, 5)), int(p.get("seed", 1)))
        arr = ramp(colors(p.get("colors"), default=["#0a1020", "#5070a0"]), n)
    elif kind == "pattern":
        style = p.get("style", "checker")
        cell = number(p, "scale", 0.1, 0.01, 0.5) * h
        a, b = colors(p.get("colors"), 2, 2, ["#101820", "#304050"])
        if style == "checker":
            m = ((xx // cell).astype(int) + (yy // cell).astype(int)) % 2
        elif style == "stripes":
            m = (xx // cell).astype(int) % 2
        elif style == "rings":
            m = (np.hypot(xx - w / 2, yy - h / 2) // cell).astype(int) % 2
        elif style == "dots":
            m = (np.hypot(xx % (2 * cell) - cell, yy % (2 * cell) - cell) < cell * 0.6).astype(int)
        else:
            raise RecordingError("pattern style is checker, stripes, rings or dots")
        arr = np.where(m[..., None] == 0, np.asarray(a, np.float32), np.asarray(b, np.float32))
    elif kind == "text_card":
        text = str(p.get("text", ""))
        if not text.strip() or len(text) > 400:
            raise RecordingError("text is 1 to 400 characters")
        img = Image.new("RGB", (w, h), color(p.get("background", "#000000")))
        px = max(8, int(number(p, "size", 0.12, 0.03, 0.5) * h))
        font = _font(p.get("font", "sans"), px)
        lines, wrap = [], w * 0.85
        for para in text.split("\n"):
            cur = ""
            for word in para.split(" "):
                trial = f"{cur} {word}" if cur else word
                if cur and font.getlength(trial) > wrap:
                    lines.append(cur)
                    cur = word
                else:
                    cur = trial
            lines.append(cur)
        y = h / 2 - len(lines) * px * 1.25 / 2
        d = ImageDraw.Draw(img)
        for line in lines:
            d.text((w / 2, y), line, font=font, fill=color(p.get("color", "#ffffff")), anchor="ma")
            y += px * 1.25
        return img
    else:
        raise RecordingError(f"no such still: {kind}")
    return Image.fromarray(np.clip(arr + 0.5, 0, 255).astype(np.uint8), "RGB")


def sbs(img: "Image.Image") -> "Image.Image":
    out = Image.new("RGB", (img.width * 2, img.height))
    out.paste(img, (0, 0))
    out.paste(img, (img.width, 0))
    return out


# ---------------------------------------------------------------- video (seamless loops)
def make_video(kind: str, p: dict, out: Path) -> dict:
    need_ffmpeg()
    need_drawing()
    w, h = size(p, (1280, 720), MAX_VIDEO)
    w, h = w // 2 * 2, h // 2 * 2
    secs = number(p, "seconds", 20, 2, MAX_VIDEO_S)
    fps = 24
    still_args = {**p, "width": w, "height": h}
    with tempfile.TemporaryDirectory(prefix="vid") as tmp:
        png = Path(tmp) / "base.png"
        if kind == "colorcycle":        # hue turns once round in `seconds`, so the loop joins up
            make_still("gradient", {"colors": p.get("colors") or ["#c04060", "#4060c0", "#40c080"], "angle": p.get("angle", 45),
                                    "width": w, "height": h}).save(png)
            vf = f"hue=h=360*t/{secs}"
        elif kind == "breathing":       # brightness swells and falls once in `seconds`
            depth = number(p, "depth", 0.6, 0.05, 1.0)
            make_still("radial", {**still_args, "colors": p.get("colors") or ["#5080b0", "#101828"]}).save(png)
            vf = f"eq=brightness='-{depth * 0.5:.3f}*(1-cos(2*PI*t/{secs}))':eval=frame"
        else:
            raise RecordingError("a video is colorcycle or breathing")
        if p.get("layout", "mono") == "sbs":
            vf += ",split[a][b];[a][b]hstack"
        elif p.get("layout", "mono") != "mono":
            raise RecordingError("layout is mono or sbs")
        part = out.with_name(out.stem + ".part" + out.suffix)
        run(["ffmpeg", "-v", "error", "-y", "-loop", "1", "-framerate", str(fps), "-i", str(png), "-t", f"{secs}", "-vf", vf + ",format=yuv420p",
             "-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-movflags", "+faststart", "-f", "mp4", str(part)],
            secs * 20 + 60, "making the video")
        part.replace(out)
    return {"seconds": secs, "width": w * (2 if p.get("layout") == "sbs" else 1), "height": h, "loops_seamlessly": True}


# ---------------------------------------------------------------- sound
def _noise_channel(rng, n: int, color_name: str, sr: int, lowpass: float | None) -> "np.ndarray":
    spec = rng.standard_normal(n // 2 + 1) + 1j * rng.standard_normal(n // 2 + 1)
    f = np.fft.rfftfreq(n, 1 / sr)
    f[0] = f[1]
    if color_name == "pink":
        spec /= np.sqrt(f)
    elif color_name == "brown":
        spec /= f
    elif color_name != "white":
        raise RecordingError("noise color is white, pink or brown")
    spec[0] = 0
    if lowpass:
        spec[f > lowpass] = 0
    x = np.fft.irfft(spec, n)
    return x / max(np.abs(x).max(), 1e-9)


def make_sound(kind: str, p: dict, out: Path) -> dict:
    need_drawing()
    need_ffmpeg()
    sr = 44100
    secs = number(p, "seconds", 60, 1, MAX_AUDIO_S)
    n = int(secs * sr)
    level = 10 ** (number(p, "level_db", -12, -60, 0) / 20)
    fade = min(number(p, "fade_s", 3, 0, 60), secs / 2)
    rng = np.random.default_rng(int(p.get("seed", 1)))
    t = np.arange(n, dtype=np.float64) / sr
    if kind == "drone":
        freqs = p.get("freqs") or [110.0, 165.0, 220.0]
        if not isinstance(freqs, list) or not 1 <= len(freqs) <= 8 or not all(isinstance(f, (int, float)) and 20 <= f <= 4000 for f in freqs):
            raise RecordingError("freqs is 1 to 8 frequencies, 20 to 4000 Hz")
        shimmer = number(p, "shimmer_hz", 0.07, 0, 2)
        chans = []
        for side in (-1, 1):
            x = np.zeros(n)
            for i, f in enumerate(freqs):
                detune = side * 0.15 * (1 + i % 3)             # a slow beating between the ears
                am = 0.75 + 0.25 * np.sin(2 * np.pi * shimmer * t * (1 + 0.31 * i) + i)
                x += np.sin(2 * np.pi * (f + detune) * t) * am / (1 + i * 0.3)
            chans.append(x / max(np.abs(x).max(), 1e-9))
        audio = np.stack(chans, -1)
    elif kind == "noise":
        low = p.get("lowpass_hz")
        if low is not None:
            low = number(p, "lowpass_hz", 4000, 100, 20000)
        audio = np.stack([_noise_channel(rng, n, p.get("color", "pink"), sr, low) for _ in range(2)], -1)
    elif kind == "silence":
        audio = np.zeros((n, 2))
        level = 1.0
    else:
        raise RecordingError("a sound is drone, noise or silence")
    env = np.ones(n)
    k = int(fade * sr)
    if k:
        env[:k] = np.linspace(0, 1, k)
        env[-k:] = np.minimum(env[-k:], np.linspace(1, 0, k))
    audio = (audio * env[:, None] * level * 32767).astype(np.int16)
    with tempfile.TemporaryDirectory(prefix="snd") as tmp:
        wav = Path(tmp) / "s.wav"
        with wave.open(str(wav), "wb") as f:
            f.setnchannels(2)
            f.setsampwidth(2)
            f.setframerate(sr)
            f.writeframes(audio.tobytes())
        part = out.with_name(out.stem + ".part" + out.suffix)
        run(["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-c:a", "libopus", "-b:a", "96k", str(part)], secs + 60, "writing the sound")
        part.replace(out)
    return {"seconds": secs}


STILLS = ("solid", "gradient", "radial", "noise", "pattern", "text_card")
VIDEOS = ("colorcycle", "breathing")
SOUNDS = ("drone", "noise", "silence")
KINDS = {"still": STILLS, "video": VIDEOS, "sound": SOUNDS}
ASSET_DOC = {
    "solid": "color",
    "gradient": "colors (2-6), angle (degrees: 0 left to right, 90 top to bottom)",
    "radial": "colors (centre first), center_x, center_y (0-1)",
    "noise": "colors (dark, light), scale (0.02 fine to 1 coarse, default 0.25), octaves (1-5), seed",
    "pattern": "style (checker|stripes|rings|dots), colors (2), scale (cell size as a fraction of the height)",
    "text_card": "text, color, background, size (fraction of the height), font (sans|serif|mono|...)",
    "colorcycle": "colors, seconds (2-120), angle: a gradient whose hue turns once round: the loop joins up",
    "breathing": "colors (centre first), seconds, depth (0.05-1): brightness swells and falls once: the loop joins up",
    "drone": "freqs (1-8, Hz), seconds (up to 1800), fade_s, shimmer_hz, level_db (default -12), seed: slowly shifting sines, stereo",
    "noise (sound)": "color (white|pink|brown), seconds, lowpass_hz, fade_s, level_db, seed",
    "silence": "seconds",
}


def make_asset(o: Options, kind: str, params: dict, name: str | None) -> dict:
    """Makes one of the simple assets. [kind] is `still:gradient`, `video:colorcycle`, `sound:drone`..."""
    group, _, what = kind.partition(":")
    if what not in KINDS.get(group, ()):
        raise RecordingError("kind is still:<" + "|".join(STILLS) + ">, video:<" + "|".join(VIDEOS) + ">, sound:<" + "|".join(SOUNDS) + ">")
    if not isinstance(params, dict):
        raise RecordingError("params is an object")
    key = param_key(kind, params)
    ext = {"still": "png", "video": "mp4", "sound": "ogg"}[group]
    stem = name or f"{group}-{what}-{key}"
    if not name:                                  # the same request again: the file that is already there
        cached = generated_dir(o) / f"{stem}.{ext}"
        if cached.exists():
            return {"file": rel(o, cached), "kind": {"still": "image", "video": "video", "sound": "sound"}[group], "reused": True,
                    **{k: v for k, v in (read_info(cached) or {}).items() if k in ("seconds", "width", "height")}}
    path = new_path(o, stem, ext, bool(name))
    extra: dict[str, Any] = {}
    if group == "still":
        need_drawing()
        img = make_still(what, params)
        if params.get("layout", "mono") == "sbs":
            img = sbs(img)
        elif params.get("layout", "mono") != "mono":
            raise RecordingError("layout is mono or sbs")
        img.save(path)
        extra = {"width": img.width, "height": img.height}
    elif group == "video":
        extra = make_video(what, params, path)
    else:
        extra = make_sound(what, params, path)
    write_info(path, {"generator": kind, "params": params, **extra})
    return {"file": rel(o, path), "kind": {"still": "image", "video": "video", "sound": "sound"}[group],
            "layout": "sbs" if params.get("layout") == "sbs" else "mono", **extra}


# ---------------------------------------------------------------- generators the person has set up
@dataclass
class Generator:
    name: str
    description: str
    command: list[str]
    extension: str
    params: dict[str, dict]
    timeout: float
    slow: bool = False          # takes minutes or more: runs as a background job unless told otherwise


def load_generators(path: Path | None) -> dict[str, Generator]:
    """The generators file: {"generators": {name: {description, command: [argv with {param} and {out}], extension, params,
    timeout, slow}}}. `slow` ones run as background jobs by default (timeout then counts the whole job: 2 hours if not given)."""
    if not path:
        return {}
    try:
        raw = json.loads(Path(path).read_text())["generators"]
    except (OSError, ValueError, KeyError) as e:
        raise RecordingError(f"can't read the generators file {path}: {e}") from None
    out = {}
    for name, g in raw.items():
        cmd = g.get("command")
        if not (isinstance(cmd, list) and cmd and all(isinstance(x, str) for x in cmd)) or "{out}" not in " ".join(cmd):
            raise RecordingError(f"generator {name}: command is a list of strings, with {{out}} in it")
        ext = str(g.get("extension", "")).lstrip(".").lower()
        if not media_kind(f"x.{ext}"):
            raise RecordingError(f"generator {name}: extension must be a picture, video or sound type")
        slow = bool(g.get("slow", False))
        out[name] = Generator(name, str(g.get("description", "")), cmd, ext, dict(g.get("params") or {}),
                              float(g.get("timeout", 7200 if slow else 300)), slow)
    return out


def describe_generators(gens: dict[str, Generator]) -> list[dict]:
    return [{"generator": g.name, "makes": media_kind(f"x.{g.extension}"), "description": g.description,
             **({"slow": "runs as a background job (job_status to follow it)"} if g.slow else {}),
             "params": {k: {"description": v.get("description", ""), "required": bool(v.get("required")),
                            **({"default": v["default"]} if "default" in v else {})} for k, v in g.params.items()}}
            for g in gens.values()]


def plan_generator(o: Options, gens: dict[str, Generator], name: str, params: dict, out_name: str | None) -> dict:
    """What running a generator comes to: {"reused": result} when the file is already made, or {gen, values, final, part,
    argv, key}. Checks the params. Reserves the file's name (the part file's place is its)."""
    g = gens.get(name)
    if g is None:
        raise RecordingError(f"no generator {name!r} ({', '.join(gens) or 'none are set up: HIVESIGHT_GENERATORS'})")
    params = dict(params or {})
    extra = sorted(set(params) - set(g.params))
    if extra:
        raise RecordingError(f"{name} has no parameter {extra[0]!r} (it has {', '.join(g.params) or 'none'})")
    values = {}
    for k, spec in g.params.items():
        if k in params:
            values[k] = str(params[k])
        elif "default" in spec:
            values[k] = str(spec["default"])
        elif spec.get("required"):
            raise RecordingError(f"{name} needs {k}")
        else:
            values[k] = ""
    key = param_key(name, values)
    stem = out_name or f"{name}-{key}"
    if not out_name:
        cached = generated_dir(o) / f"{stem}.{g.extension}"
        if cached.exists():
            return {"reused": {"file": rel(o, cached), "kind": media_kind(cached.name), "reused": True}}
    return {"gen": g, "values": values, "key": key, "stem": stem, "explicit": bool(out_name)}


def reserve(o: Options, plan: dict) -> dict:
    """Picks the file's name (never an existing one) and the command line for it."""
    g = plan["gen"]
    final = new_path(o, plan["stem"], g.extension, plan["explicit"])
    part = final.with_name(final.stem + ".part" + final.suffix)
    part.touch()                                           # holds the name while it is made
    argv = [x.format_map({**plan["values"], "out": str(part)}) for x in g.command]       # no shell: each is one argument
    return {**plan, "final": final, "part": part, "argv": argv}


def finish_generator(o: Options, name: str, values: dict, final: Path, part: Path) -> dict:
    """The command has finished: its file is put in place (or the part is cleaned up and it is said it made none)."""
    if not part.is_file() or part.stat().st_size == 0:
        part.unlink(missing_ok=True)
        raise RecordingError(f"generator {name} finished but made no file")
    part.replace(final)
    write_info(final, {"generator": name, "params": values})
    return {"file": rel(o, final), "kind": media_kind(final.name), "size": final.stat().st_size, **authoring.probe(final)}


def run_generator(o: Options, gens: dict[str, Generator], name: str, params: dict, out_name: str | None) -> dict:
    """Runs a generator and waits for it."""
    plan = plan_generator(o, gens, name, params, out_name)
    if "reused" in plan:
        return plan["reused"]
    r = reserve(o, plan)
    try:
        run(r["argv"], plan["gen"].timeout, f"generator {name}")
    except RecordingError:
        r["part"].unlink(missing_ok=True)
        raise
    return finish_generator(o, name, r["values"], r["final"], r["part"])


# ---------------------------------------------------------------- looking at media
def probe_streams(path: Path) -> dict:
    need_ffmpeg()
    p = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration:stream=codec_type,codec_name,width,height,channels",
                        "-of", "json", str(path)], capture_output=True, text=True, timeout=30)
    try:
        j = json.loads(p.stdout or "{}")
    except ValueError:
        return {}
    out: dict[str, Any] = {}
    if j.get("format", {}).get("duration"):
        out["duration_s"] = round(float(j["format"]["duration"]), 2)
    for s in j.get("streams", []):
        if s.get("codec_type") == "video" and "width" in s and "width" not in out:
            out["width"], out["height"], out["video_codec"] = s["width"], s["height"], s.get("codec_name")
        if s.get("codec_type") == "audio":
            out["has_audio"] = True
            out["channels"] = s.get("channels")
    return out


def guess_layout(name: str, w: int | None, h: int | None) -> dict:
    """What a picture's layout probably is: from its name, or a shape that can only be side by side."""
    low = name.lower()
    for token, lay in (("hsbs", "hsbs"), ("htb", "htb"), ("sbs", "sbs"), ("_lr", "sbs"), ("-lr", "sbs"), ("3d", "sbs"), ("_tb", "tb"), ("-tb", "tb")):
        if token in low:
            return {"layout": lay, "why": f"'{token}' in the name"}
    if w and h and w / h >= 3.0:
        return {"layout": "sbs", "why": f"{w}x{h} is wide enough to be two pictures side by side"}
    if w and h and 1.95 <= w / h <= 2.05:
        return {"layout": "eq", "why": f"{w}x{h} is exactly 2:1: a 360 picture (equirectangular)"}
    if w and h and 0.95 < w / h < 1.05:
        return {"layout": "eqtb", "why": f"{w}x{h} is square: probably two 360 pictures (one per eye), top and bottom"}
    return {"layout": "mono", "why": "nothing says otherwise (a half side-by-side file can't be told from a flat one by its shape: check with look_at_media)"}


def loudness(path: Path) -> dict:
    p = subprocess.run(["ffmpeg", "-v", "info", "-i", str(path), "-af", "volumedetect", "-vn", "-f", "null", "-"], capture_output=True, text=True, timeout=300)
    out = {}
    for key, name in (("mean_volume", "mean_db"), ("max_volume", "peak_db")):
        m = re.search(rf"{key}: (-?[0-9.]+) dB", p.stderr)
        if m:
            out[name] = float(m.group(1))
    return out


def describe_media(lib: Library, name: str) -> dict:
    path = lib.resolve(name)
    kind = media_kind(path.name)
    d: dict[str, Any] = {"file": name, "kind": kind, "size_bytes": path.stat().st_size}
    if kind == "image":
        need_drawing()
        with Image.open(path) as im:
            d["width"], d["height"] = im.size
    elif shutil.which("ffprobe"):
        d.update(probe_streams(path))
    if kind in ("image", "video"):
        d["layout_guess"] = guess_layout(path.name, d.get("width"), d.get("height"))
    if kind == "sound" and shutil.which("ffmpeg"):
        d.update(loudness(path))
    elif kind == "video" and d.get("has_audio") and shutil.which("ffmpeg"):
        d.update(loudness(path))
    info = read_info(path)
    if info:
        d["made_by"] = {k: v for k, v in info.items() if k != "timings"}
        if "timings" in info:
            d["timings"] = info["timings"]
    return d


def look_at_media(lib: Library, name: str, count: int = 4) -> tuple[bytes, str]:
    """(a JPEG, words): a picture shows itself, a video a sheet of frames across it, a sound its waveform."""
    import preview
    need_drawing()
    path = lib.resolve(name)
    kind = media_kind(path.name)
    d = describe_media(lib, name)
    if kind == "image":
        with Image.open(path) as im:
            img = im.convert("RGB")
        img.thumbnail((1280, 720))
        return preview.jpeg(img), json.dumps(d)
    if kind == "video":
        need_ffmpeg()
        dur = float(d.get("duration_s") or 0)
        count = max(1, min(9, count))
        times = [dur * (i + 0.5) / count for i in range(count)] if dur else [0.0]
        frames = []
        for t in times:
            f = preview.ffmpeg_frame(path, t)
            if f is None:
                raise RecordingError("ffmpeg couldn't read frames from that video")
            frames.append(f)
        cell = (480, max(1, round(480 * frames[0].height / frames[0].width)))
        sheet = preview.contact_sheet(frames, [f"{t:.1f} s" for t in times], 3 if len(frames) > 4 else 2, cell)
        return preview.jpeg(sheet), json.dumps(d)
    need_ffmpeg()
    p = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vn", "-ac", "1", "-ar", "4000", "-f", "s16le", "-"], capture_output=True, timeout=300)
    x = np.frombuffer(p.stdout, np.int16).astype(np.float32) / 32768
    if not len(x):
        raise RecordingError("ffmpeg couldn't read that sound")
    w, h = 1000, 200
    bins = np.array_split(np.abs(x), w)
    peak = np.array([b.max() if len(b) else 0 for b in bins])
    img = Image.new("RGB", (w, h), (20, 22, 28))
    dr = ImageDraw.Draw(img)
    for i, v in enumerate(peak):
        dr.line((i, h / 2 - v * h / 2, i, h / 2 + v * h / 2), fill=(120, 190, 240))
    dur = len(x) / 4000
    for s in range(0, int(dur) + 1, max(1, int(dur // 10) or 1)):
        xx = s / dur * w
        dr.line((xx, h - 8, xx, h), fill=(200, 200, 200))
        dr.text((xx + 2, h - 22), f"{s}s", fill=(200, 200, 200))
    return preview.jpeg(img), json.dumps(d)
