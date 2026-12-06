#!/usr/bin/env python3
"""Makes a 180° video (or photo) from a 360° one: the front half of the sphere, a square frame per eye.

    python3 to180.py IN OUT [--yaw DEG] [--pitch DEG] [--roll DEG] [--stereo auto|mono|tb|sbs] [--size N]

IN is an equirectangular (2:1) file as exported from Insta360 Studio (a stereo one is stacked, `tb`, or side by side, `sbs`).
`--yaw` picks the front: degrees to the right of the file's middle that end up straight ahead (-180..180), so the crew and
lights can be anywhere outside the 180° that is kept; `--pitch` tilts it up (+), `--roll` levels a tilted camera. OUT is
tagged as the front half of a sphere (and stereo when it is), plays in HiveSight as the layout `eq180` (`eq180tb`, `eq180sbs`),
and in players that read spherical metadata (VR180).

`--size` is one eye's width and height in pixels (default 2880 for a mono picture, 1920 for a stereo one: the phone decodes
about 8 million pixels a frame); the sound is copied. Photos (jpg, png) come out as the same kind.
"""
from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

import authoring
import stereo3d

IMAGES = {".jpg", ".jpeg", ".png", ".webp"}


def guess_stereo(w: int, h: int) -> str:
    """A 360 file's stereo layout from its shape: 2:1 is one picture, square is two stacked, 4:1 is two side by side."""
    r = w / h
    return "tb" if 0.9 < r < 1.1 else "sbs" if r > 3.0 else "mono"


def layout_name(stereo: str) -> str:
    return {"mono": "eq180", "tb": "eq180tb", "sbs": "eq180sbs"}[stereo]


def out_shape(stereo: str, size: int) -> tuple[int, int]:
    """The frame of the result: one eye is size x size, a pair is stacked or side by side."""
    return {"mono": (size, size), "tb": (size, size * 2), "sbs": (size * 2, size)}[stereo]


def v360_filter(stereo: str, size: int, yaw: float, pitch: float, roll: float) -> str:
    # w and h are one eye's size: v360 stacks or joins the two itself
    f = f"v360=input=equirect:output=hequirect:w={size}:h={size}:yaw={yaw}:pitch={pitch}:roll={roll}:interp=lanczos"
    if stereo != "mono":
        f += f":in_stereo={stereo}:out_stereo={stereo}"
    return f


def convert(src: Path, dst: Path, yaw: float = 0.0, pitch: float = 0.0, roll: float = 0.0, stereo: str = "auto",
            size: int | None = None, crf: int = 18) -> dict:
    info = authoring.probe(src)
    w, h = info.get("width", 0), info.get("height", 0)
    if not w or not h:
        raise ValueError(f"{src}: no picture to read")
    if stereo == "auto":
        stereo = guess_stereo(w, h)
    size = size or (2880 if stereo == "mono" else 1920)
    size = size // 2 * 2
    ow, oh = out_shape(stereo, size)
    vf = v360_filter(stereo, size, yaw, pitch, roll)
    if src.suffix.lower() in IMAGES:
        cmd = ["ffmpeg", "-v", "error", "-y", "-i", str(src), "-vf", vf, "-frames:v", "1"]
        cmd += ["-q:v", "2"] if dst.suffix.lower() in (".jpg", ".jpeg") else []
        subprocess.run(cmd + [str(dst)], check=True)
    else:
        if ow * oh > 8_800_000:       # past H.264's level 5.1 frame size
            codec = ["-c:v", "libx265", "-crf", str(crf + 4), "-preset", "medium", "-tag:v", "hvc1"]
        else:
            codec = ["-c:v", "libx264", "-crf", str(crf), "-preset", "medium"]
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-map", "0:v:0", "-map", "0:a?", "-vf", vf + ",format=yuv420p",
                        *codec, "-c:a", "copy", "-movflags", "+faststart", str(dst)], check=True)
        stereo3d.tag_stereo(dst, stereo, equirect=True, span=180)
    return {"layout": layout_name(stereo), "width": ow, "height": oh}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Make a 180° picture from a 360° one: the front half of the sphere.")
    ap.add_argument("src", type=Path)
    ap.add_argument("dst", type=Path)
    ap.add_argument("--yaw", type=float, default=0.0, help="degrees right of the file's middle to take as straight ahead")
    ap.add_argument("--pitch", type=float, default=0.0, help="degrees to tilt the front up")
    ap.add_argument("--roll", type=float, default=0.0, help="degrees to level a tilted camera")
    ap.add_argument("--stereo", choices=("auto", "mono", "tb", "sbs"), default="auto")
    ap.add_argument("--size", type=int, help="one eye's width and height in pixels")
    ap.add_argument("--crf", type=int, default=18, help="video quality (lower is better)")
    a = ap.parse_args(argv)
    if a.src.resolve() == a.dst.resolve():
        ap.error("OUT must be a different file from IN")
    r = convert(a.src, a.dst, a.yaw, a.pitch, a.roll, a.stereo, a.size, a.crf)
    print(f"{a.dst}: {r['width']}x{r['height']}, layout {r['layout']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
