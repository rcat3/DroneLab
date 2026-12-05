"""Export a recording as an ordinary video file (MP4, H.264 + AAC) that can be shared, on YouTube for one.

A recording is a script, not a video, so this plays it offline: every frame is drawn by `preview.Renderer` (one eye, no lens
distortion), the sound is mixed by `exportaudio.Mixer`, and ffmpeg encodes the two. What it can't make: toys, the light
pulse (off unless asked for, and then only noted), and what preview.py doesn't draw (see its header).

    python3 export.py RECORDING.hivesight OUT.mp4 [--eye left|right|both] [--layout sbs|hsbs|tb|htb] [--size 1280x720] [--fps 30] [--frame vessel|picture] [--projection flat|equirect]
                      [--to S] [--jobs N]

`field` chooses how much the frame shows: "picture" (the default) is cropped to the picture, so it fills the frame and
words are as big as the Vessel's view makes them relative to it; "vessel" is the whole field the Vessel sees around it,
with the black border a picture has there.
"""
from __future__ import annotations

import argparse
import io
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Callable

import numpy as np
from PIL import Image

import authoring
import exportaudio
import preview
import recording
import stereo3d

PICTURE_HALF_H = preview.IMAGE_HALF_H        # what a picture at zoom 1 half fills: the frame's half height in "picture" mode


class VideoFrames:
    """Frames of the videos in a recording, read in order from one ffmpeg each, the way the timeline asks for them.
    A request near the next frame is read on; one far away (a seek, a loop, a new picture) starts ffmpeg again."""

    def __init__(self, fps: float, max_w: int = 1920):
        self.fps, self.max_w = fps, max_w
        self.pipes: dict[str, dict] = {}

    def _start(self, path: Path, at: float):
        info = authoring.probe(path)
        w, h = info.get("width", 0), info.get("height", 0)
        if not w or not h:
            return None
        if w > self.max_w:
            h, w = round(h * self.max_w / w), self.max_w
        w, h = w // 2 * 2, h // 2 * 2
        p = subprocess.Popen(["ffmpeg", "-v", "error", "-ss", f"{max(0.0, at):.3f}", "-i", str(path), "-an", "-vf", f"fps={self.fps},scale={w}:{h}",
                              "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
        return {"p": p, "w": w, "h": h, "at": at, "last": None, "dur": float(info.get("duration_s") or 0)}

    def _stop(self, key: str):
        s = self.pipes.pop(key, None)
        if s:
            s["p"].kill()
            s["p"].wait()

    def __call__(self, path: Path, at: float) -> "Image.Image | None":
        key, step = str(path), 1.0 / self.fps
        s = self.pipes.get(key)
        # s["at"] is the time of the frame in s["last"]
        if s is not None and (at < s["at"] - step * 0.5 or at > s["at"] + 2.0):
            self._stop(key)
            s = None
        if s is None:
            s = self._start(path, at)
            if s is None:
                return None
            self.pipes[key] = s
            s["last"], s["at"] = None, at - step
        size = s["w"] * s["h"] * 3
        while s["last"] is None or s["at"] + step * 0.5 < at:
            data = s["p"].stdout.read(size)
            if len(data) < size:                   # ran out (the end): the last picture stays
                break
            s["last"], s["at"] = data, s["at"] + step
        if s["last"] is None:
            return None
        return Image.frombuffer("RGB", (s["w"], s["h"]), s["last"], "raw", "RGB", 0, 1)

    def close(self):
        for k in list(self.pipes):
            self._stop(k)


def extract(recording_path: Path, into: Path) -> tuple[dict, dict[str, Path]]:
    """Checks a recording and unpacks its media; returns (timeline, {name: file})."""
    _, timeline = recording.verify(recording_path)
    media: dict[str, Path] = {}
    with zipfile.ZipFile(recording_path) as z:
        for info in z.infolist():
            if info.filename.startswith("media/") and not info.is_dir():
                dest = into / info.filename
                dest.parent.mkdir(parents=True, exist_ok=True)
                with z.open(info) as src, open(dest, "wb") as out:
                    shutil.copyfileobj(src, out, 1 << 20)
                media[info.filename] = dest
    return timeline, media


def frame_size(size: tuple[int, int], eye: str, layout: str, projection: str = "flat") -> tuple[int, int]:
    """The video's size: [size] is one eye's. Half layouts squeeze each eye to half the width (or height) so the file stays [size]."""
    w, h = size
    if eye != "both":
        return size
    if projection == "equirect":         # each eye is a whole 2:1 picture, so none is squeezed
        return (w * 2, h) if layout in ("sbs", "hsbs") else (w, h * 2)
    return {"sbs": (w * 2, h), "hsbs": (w, h), "tb": (w, h * 2), "htb": (w, h)}[layout]


def join_eyes(imgs: list["Image.Image"], layout: str) -> "Image.Image":
    left, right = imgs
    w, h = left.size
    if layout in ("hsbs", "htb"):
        w2, h2 = (w // 2, h) if layout == "hsbs" else (w, h // 2)
        left, right = (i.resize((w2, h2), Image.Resampling.LANCZOS) for i in (left, right))
        w, h = w2, h2
    side = layout in ("sbs", "hsbs")
    out = Image.new("RGB", (w * 2, h) if side else (w, h * 2))
    out.paste(left, (0, 0))
    out.paste(right, (w, 0) if side else (0, h))
    return out


class SphereDrawer:
    """A frame of a 360 export: the 360 pictures are the frame, and what a viewer sees head-locked (flat pictures, words, the
    spiral, the vignette) is drawn as one flat view and laid on the sphere in front, where [look] (yaw, pitch degrees) points.
    The flat view is drawn twice, over black and over white, which says how much of each pixel it covers."""

    def __init__(self, media, size: tuple[int, int], video, field: float, eye: str, stereo: bool, look: tuple[float, float]):
        self.w, self.h = size
        self.sphere = preview.Renderer(media, size, video_frame=video, field_half_h=field, eye=eye, stereo=stereo)
        self.sphere.part = "sphere"
        fh = max(360, min(1080, self.h // 2)) // 2 * 2
        self.front = preview.Renderer(media, (fh * 16 // 9 // 2 * 2, fh), video_frame=video, field_half_h=field, eye=eye, stereo=stereo)
        self.front.part = "front"
        # which pixel of the flat view each sphere pixel in front of the viewer falls on (the inverse of Renderer._equirect)
        yaw, pitch = np.radians(look[0]), np.radians(look[1])
        j, i = np.mgrid[0:self.h, 0:self.w].astype(np.float64)
        lon, lat = ((i + 0.5) / self.w - 0.5) * 2 * np.pi, (0.5 - (j + 0.5) / self.h) * np.pi
        x, y, z = np.cos(lat) * np.sin(lon), np.cos(lat) * np.cos(lon), np.sin(lat)
        cy, sy, cp, sp = np.cos(yaw), np.sin(yaw), np.cos(pitch), np.sin(pitch)
        x, y = x * cy - y * sy, x * sy + y * cy
        y, z = y * cp + z * sp, -y * sp + z * cp
        ok = y > 0.05
        qx, qy = np.where(ok, x / np.where(ok, y, 1), 0), np.where(ok, z / np.where(ok, y, 1), 0)
        fw, fh = self.front.w, self.front.h
        px = qx / field * (fh / 2) + fw / 2 - 0.5
        py = -qy / field * (fh / 2) + fh / 2 - 0.5
        ok &= (px >= 0) & (px <= fw - 1) & (py >= 0) & (py <= fh - 1)
        self.ys, self.xs = np.nonzero(ok)
        px, py = px[ok].astype(np.float32), py[ok].astype(np.float32)
        self.x0, self.y0 = np.floor(px).astype(np.int32), np.floor(py).astype(np.int32)
        self.x1, self.y1 = np.minimum(self.x0 + 1, fw - 1), np.minimum(self.y0 + 1, fh - 1)
        self.tx, self.ty = (px - self.x0)[:, None], (py - self.y0)[:, None]

    def _sample(self, a):
        return ((a[self.y0, self.x0] * (1 - self.tx) + a[self.y0, self.x1] * self.tx) * (1 - self.ty)
                + (a[self.y1, self.x0] * (1 - self.tx) + a[self.y1, self.x1] * self.tx) * self.ty)

    def draw(self, timeline: dict, t: float) -> "Image.Image":
        base = np.asarray(self.sphere.render(timeline, t)[0]).copy()
        fade = self.sphere.last_fade
        self.front.bg = 0.0
        on_black = np.asarray(self.front.render(timeline, t)[0], np.float32)
        self.front.bg = 1.0
        on_white = np.asarray(self.front.render(timeline, t)[0], np.float32)
        a = np.clip(1.0 - (on_white - on_black).mean(axis=2), 0.0, 1.0)
        if a.max() > 0.002:
            cover = self._sample(a[..., None])
            region = base[self.ys, self.xs].astype(np.float32) * (1 - cover) + self._sample(on_black)
            base[self.ys, self.xs] = np.clip(region + 0.5, 0, 255).astype(np.uint8)
        if fade < 1.0:
            base = (base * fade + 0.5).astype(np.uint8)
        return Image.fromarray(base, "RGB")


def render_frames(timeline: dict, media: dict[str, Path], out_pipe, frames: range, *, size: tuple[int, int], fps: float, eye: str,
                  field: float, photic: bool, layout: str = "sbs", progress: Callable[[int], None] | None = None,
                  projection: str = "flat"):
    """Draws [frames] (numbers at [fps]) and writes them to [out_pipe] as raw RGB. [projection] "equirect": each frame is a whole 360 picture."""
    both = eye == "both"
    eyes = ["left", "right"] if both else [eye]
    if projection == "equirect":
        video = VideoFrames(fps, max_w=size[0])
        draw = [SphereDrawer(media, size, video, field, e, both, _LOOK).draw for e in eyes]
    else:
        video = VideoFrames(fps)
        rs = [preview.Renderer(media, size, video_frame=video, field_half_h=field, eye=e, stereo=both) for e in eyes]
        for r in rs:
            r.view = _LOOK
        draw = [lambda tl, t, r=r: r.render(tl, t)[0] for r in rs]
    try:
        for i in frames:
            imgs = [d(timeline, i / fps) for d in draw]
            out_pipe.write(join_eyes(imgs, layout).tobytes() if both else imgs[0].tobytes())
            if progress:
                progress(i)
    finally:
        video.close()


_LOOK = (0.0, 0.0)              # where a 360 picture is looked into (yaw, pitch degrees): set by export() before the workers fork
_DONE = None                    # frames each worker has drawn, shared by the fork


def _chunk(args):
    """One worker: a stretch of the frames into its own MP4 (video only)."""
    timeline, media, dest, frames, size, fps, eye, field, photic, layout, slot, projection = args
    enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "x".join(map(str, frame_size(size, eye, layout, projection))), "-r", str(fps), "-i", "-",
                            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-g", str(int(fps) * 2), str(dest)],
                           stdin=subprocess.PIPE)
    def tick(i):
        if _DONE is not None:
            _DONE[slot] = i - frames.start + 1
    render_frames(timeline, media, enc.stdin, frames, size=size, fps=fps, eye=eye, field=field, photic=photic, layout=layout, progress=tick, projection=projection)
    enc.stdin.close()
    enc.wait()
    return enc.returncode


def export(recording_path: str | Path, out_path: str | Path, *, eye: str = "left", size: tuple[int, int] = (1280, 720), fps: float = 30,
           frame: str = "picture", layout: str = "sbs", end: float | None = None, jobs: int | None = None, photic: bool = False,
           look: tuple[float, float] = (0.0, 0.0), projection: str = "flat", progress: Callable[[str, float], None] | None = None) -> dict:
    """Makes the video. [progress] is called with (what it's doing, 0..1). Returns a small report."""
    if eye not in ("left", "right", "both"):
        raise ValueError("eye is left, right or both")
    global _LOOK
    _LOOK = (float(look[0]), float(look[1]))
    if layout not in ("sbs", "hsbs", "tb", "htb"):
        raise ValueError("layout is sbs, hsbs, tb or htb")
    if projection not in ("flat", "equirect"):
        raise ValueError("projection is flat or equirect")
    if projection == "equirect":
        if abs(size[0] - 2 * size[1]) > 1:
            raise ValueError("a 360 picture is 2:1: the size is twice as wide as it is high")
        if eye == "both" and layout in ("hsbs", "htb"):
            layout = "sbs" if layout == "hsbs" else "tb"
    if not shutil.which("ffmpeg"):
        raise RuntimeError("ffmpeg isn't installed")
    t0 = time.time()
    say = progress or (lambda what, x: None)
    out_path = Path(out_path)
    field = PICTURE_HALF_H if frame == "picture" else preview.FIELD_HALF_H
    with tempfile.TemporaryDirectory(prefix="hivesight-export-") as td:
        work = Path(td)
        say("Unpacking", 0)
        timeline, media = extract(Path(recording_path), work)
        length = recording.length_of(timeline)
        end = length if end is None else min(end, length)
        if end <= 0:
            raise ValueError("nothing to export")
        n = int(math.ceil(end * fps))
        shifted = timeline

        say("Mixing the sound", 0)
        mix = exportaudio.Mixer(shifted, media, work, end)
        pcm = mix.render(lambda x: say("Mixing the sound", x))
        wav = work / "sound.wav"
        exportaudio.write_wav(wav, pcm)

        jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
        jobs = max(1, min(jobs, n // int(fps * 2) or 1))
        per = int(math.ceil(n / jobs))
        parts = [range(i * per, min(n, (i + 1) * per)) for i in range(jobs)]
        parts = [p for p in parts if len(p)]
        dests = [work / f"part{i}.mp4" for i in range(len(parts))]
        say("Drawing", 0)
        import multiprocessing as mp
        global _DONE
        _DONE = mp.get_context("fork").Array("i", len(parts), lock=False)
        with mp.get_context("fork").Pool(len(parts)) as pool:
            res = pool.map_async(_chunk, [(shifted, media, d, p, size, fps, eye, field, photic, layout, k, projection) for k, (d, p) in enumerate(zip(dests, parts))])
            while not res.ready():
                res.wait(1.0)
                say("Drawing", min(0.99, sum(_DONE) / n))
            if any(res.get()):
                raise RuntimeError("a part failed to draw")
        listing = work / "parts.txt"
        listing.write_text("".join(f"file '{d}'\n" for d in dests))
        say("Joining", 0.99)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        part = out_path.with_name(out_path.name + ".part")
        r = subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(listing), "-i", str(wav), "-c:v", "copy",
                            "-c:a", "aac", "-b:a", "192k", "-t", f"{end:.3f}", "-movflags", "+faststart", "-f", "mp4", str(part)],
                           capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"joining failed: {r.stderr.strip()[:300]}")
        if eye == "both" or projection == "equirect":
            stereo3d.tag_stereo(part, ("tb" if layout in ("tb", "htb") else "sbs") if eye == "both" else "mono", equirect=projection == "equirect")
        part.replace(out_path)
    say("Done", 1)
    return {"seconds": round(end, 2), "frames": n, "took_s": round(time.time() - t0, 1), "bytes": out_path.stat().st_size,
            "light_pulse_used": any(e.get("path") == "photic.on" and e.get("value") for e in timeline["events"] if e["type"] == "set")}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("recording")
    ap.add_argument("out")
    ap.add_argument("--eye", default="left", choices=["left", "right", "both"], help="both makes a stereo video")
    ap.add_argument("--layout", default="sbs", choices=["sbs", "hsbs", "tb", "htb"], help="for both eyes: side by side, or top-bottom; h = squeezed to the size of one eye")
    ap.add_argument("--size", default="1280x720")
    ap.add_argument("--fps", type=float, default=30)
    ap.add_argument("--frame", default="picture", choices=["picture", "vessel"])
    ap.add_argument("--to", dest="end", type=float, default=None)
    ap.add_argument("--look", default="0,0", help="where a 360 picture is looked into: yaw,pitch in degrees (yaw to the right, pitch up); head tracking does this on the Vessel")
    ap.add_argument("--projection", default="flat", choices=["flat", "equirect"],
                    help="equirect: a 360 video (2:1 per eye, such as 3840x1920): 360 pictures fill it as they are; flat pictures, words and effects sit in front, at --look")
    ap.add_argument("--jobs", type=int, default=None)
    ap.add_argument("--json", action="store_true", help="progress and the result as JSON lines on stdout, for the app")
    a = ap.parse_args(argv)
    w, h = (int(x) for x in a.size.lower().split("x"))
    last = [""]

    def prog(what, x):
        if a.json:
            print(json.dumps({"progress": what, "i": round(x * 1000), "of": 1000}), flush=True)
            return
        if what != last[0] or int(x * 20) != getattr(prog, "q", -1):
            last[0], prog.q = what, int(x * 20)
            print(f"{what} {x * 100:.0f}%", file=sys.stderr, flush=True)

    rep = export(a.recording, a.out, eye=a.eye, size=(w, h), fps=a.fps, frame=a.frame, layout=a.layout, end=a.end, jobs=a.jobs, look=tuple(float(x) for x in a.look.split(",")), projection=a.projection, progress=prog)
    print(json.dumps({"result": rep}) if a.json else rep)


if __name__ == "__main__":
    main()
