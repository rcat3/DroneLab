#!/usr/bin/env python3
"""composite.py FOREGROUND.mp4 BACKGROUND OUT.mp4 [options]

Puts a person filmed in front of any plain backdrop (no green screen) over a picture or a video. A matting network
(Robust Video Matting) cuts the person out, then the composite is dressed so it doesn't look pasted on: a softer background,
the background's colour spilling onto the edges and across the subject, a floor shadow, matched blacks and a little grain.

BACKGROUND is a picture or a video (a video is looped). The sound of FOREGROUND is kept. The result is flat: for 3D run
hs-stereo-video on it afterwards.

A file named as in the HiveSight library (generated/x.png) is looked for there. Needs torch with CUDA and ffmpeg. The model is `rvm_resnet50_fp32.torchscript` (set HS_RVM_MODEL, or put it in ~/ai-dl/rvm).
Options (all optional):
  --size WxH        output size (default: the foreground's)
  --scale S         subject size, 1 = as filmed (default 1)
  --x X --y Y       where the subject's bottom centre goes, as fractions of the output (default 0.5, 1.0)
  --shrink PX       eat this many pixels off the matte edge, to lose any halo of the backdrop (default 1)
  --soft PX         feather the matte edge by this many pixels (default 1.5)
  --bg-blur PX      blur the background, as if out of focus (default 2)
  --bg-dim F        scale the background's brightness (default 1)
  --wrap F          light wrap: background colour bleeding onto the subject's edge, 0..1 (default 0.35)
  --tint F          pull the subject's colour toward the background's average, 0..1 (default 0.15)
  --lift F          lift the subject's blacks toward the background's darks, 0..1 (default 0.25)
  --shadow F        floor shadow opacity, 0..1 (default 0.35; needs the feet inside the frame)
  --grain F         film grain over everything (default 0.015)
  --matte-out FILE  also write the matte as a black and white video, to check it
  --model FILE      matting model (default as above)
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

PICTURES = {".png", ".jpg", ".jpeg", ".webp", ".bmp"}


@dataclass
class Look:
    scale: float = 1.0
    x: float = 0.5
    y: float = 1.0
    shrink: float = 1.0
    soft: float = 1.5
    bg_blur: float = 2.0
    bg_dim: float = 1.0
    wrap: float = 0.35
    tint: float = 0.15
    lift: float = 0.25
    shadow: float = 0.35
    grain: float = 0.015


def blur(t: torch.Tensor, sigma: float) -> torch.Tensor:
    """Gaussian blur of (1, C, H, W)."""
    if sigma <= 0.2:
        return t
    r = max(1, int(sigma * 3))
    k = torch.exp(-torch.arange(-r, r + 1, device=t.device, dtype=t.dtype) ** 2 / (2 * sigma * sigma))
    k = k / k.sum()
    c = t.shape[1]
    t = F.conv2d(F.pad(t, (r, r, 0, 0), mode="replicate"), k.view(1, 1, 1, -1).repeat(c, 1, 1, 1), groups=c)
    return F.conv2d(F.pad(t, (0, 0, r, r), mode="replicate"), k.view(1, 1, -1, 1).repeat(c, 1, 1, 1), groups=c)


def refine(alpha: torch.Tensor, look: Look) -> torch.Tensor:
    """Pulls the matte in a little (backdrop halo) and feathers it. (1, 1, H, W) in 0..1."""
    n = int(round(look.shrink))
    if n > 0:
        alpha = -F.max_pool2d(-alpha, 2 * n + 1, 1, n)
    return blur(alpha, look.soft).clamp(0, 1)


def place(fg: torch.Tensor, alpha: torch.Tensor, look: Look):
    """The subject at [look.scale], its bottom centre at (x, y) of the output. Returns the moved fg and alpha."""
    _, _, h, w = fg.shape
    if look.scale == 1.0 and look.x == 0.5 and look.y == 1.0:
        return fg, alpha
    # output pixel (u, v) takes source pixel ((u - ox) / s, (v - oy) / s), with the source's bottom centre going to (x*w, y*h)
    s = look.scale
    ox = look.x * w - s * (w / 2)
    oy = look.y * h - s * h
    theta = torch.tensor([[1 / s, 0, (w - 2 * ox) / (s * w) - 1], [0, 1 / s, (h - 2 * oy) / (s * h) - 1]],
                         device=fg.device, dtype=fg.dtype)[None]
    both = torch.cat([fg, alpha], 1)
    grid = F.affine_grid(theta, list(both.shape), align_corners=False)
    out = F.grid_sample(both, grid, mode="bilinear", padding_mode="zeros", align_corners=False)
    return out[:, :3], out[:, 3:]


def feet(alpha: torch.Tensor) -> int | None:
    """Row of the lowest solid pixel of the matte, or None if it runs off the bottom of the frame (no floor to shadow)."""
    rows = (alpha[0, 0] > 0.5).any(1).nonzero()
    if rows.numel() == 0:
        return None
    r = int(rows.max())
    return None if r >= alpha.shape[2] - 3 else r


def shadow_of(alpha: torch.Tensor, bottom: int) -> torch.Tensor:
    """A soft contact shadow on the floor under the feet: where the lowest part of the subject is, spread wide and thin
    around the feet's row. (1, 1, H, W)."""
    _, _, h, w = alpha.shape
    band = max(2, int(h * 0.05))
    cols = alpha[:, :, max(0, bottom - band):bottom + 1].amax(2, keepdim=True)          # (1, 1, 1, W) where the feet are
    cols = blur(cols, max(2.0, h / 40))
    cols = (cols * 1.6).clamp(0, 1)
    ys = torch.arange(h, device=alpha.device, dtype=alpha.dtype)
    s = max(2.0, h * 0.012)
    prof = torch.exp(-((ys - (bottom + s)) ** 2) / (2 * (s * 1.6) ** 2)).view(1, 1, h, 1)
    return (cols * prof).clamp(0, 1)


def compose(fg: torch.Tensor, alpha: torch.Tensor, bg: torch.Tensor, look: Look, noise: torch.Tensor | None = None,
            bottom: int | None = None) -> torch.Tensor:
    """fg (1, 3, H, W) and its matte alpha (1, 1, H, W) over bg (1, 3, H, W), all 0..1 floats. Returns the composite."""
    alpha = refine(alpha, look)
    fg, alpha = place(fg, alpha, look)
    bg = (blur(bg, look.bg_blur) * look.bg_dim).clamp(0, 1)
    # what the subject should pick up from the scene
    mean = bg.mean((2, 3), keepdim=True)
    tint = mean / mean.mean().clamp(min=1e-3)
    fg = fg * ((1 - look.tint) + look.tint * tint)
    dark = F.avg_pool2d(bg, 8).flatten(2).quantile(0.05, dim=2).view(1, 3, 1, 1)
    fg = fg + look.lift * (1 - fg) * dark
    edge = (alpha * (1 - blur(alpha, alpha.shape[2] / 100))).clamp(0, 1) * 2.0     # light wrap: a band just inside the silhouette
    fg = fg + look.wrap * edge.clamp(0, 1) * blur(bg, alpha.shape[2] / 80)
    fg = fg.clamp(0, 1)
    if look.shadow > 0 and bottom is not None:
        bg = bg * (1 - look.shadow * shadow_of(alpha, bottom))
    out = fg * alpha + bg * (1 - alpha)
    if look.grain > 0 and noise is not None:
        out = out + noise * look.grain
    return out.clamp(0, 1)


# ---------------------------------------------------------------- video plumbing

def probe(path: str) -> tuple[int, int, float]:
    d = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                            "stream=width,height,r_frame_rate", "-of", "json", path]))["streams"][0]
    n, den = (d["r_frame_rate"].split("/") + ["1"])[:2]
    return int(d["width"]), int(d["height"]), float(n) / float(den)


def reader(path: str, w: int, h: int, fps: float, loop: bool = False):
    """Frames of [path] as (h, w, 3) uint8 arrays at [fps], scaled to cover w x h and cropped to it."""
    cmd = ["ffmpeg", "-v", "error"] + (["-stream_loop", "-1"] if loop else []) + ["-i", path, "-an",
           "-vf", f"fps={fps},scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h}",
           "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    size = w * h * 3
    while True:
        buf = p.stdout.read(size)
        if len(buf) < size:
            break
        yield np.frombuffer(buf, np.uint8).reshape(h, w, 3)
    p.stdout.close()
    p.wait()


def writer(path: str, w: int, h: int, fps: float, audio: str | None, gray: bool = False):
    cmd = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "gray" if gray else "rgb24", "-s", f"{w}x{h}",
           "-framerate", str(fps), "-i", "-"]
    if audio:
        cmd += ["-i", audio, "-map", "0:v", "-map", "1:a?", "-c:a", "aac", "-shortest"]
    cmd += ["-c:v", "libx264", "-crf", "17", "-pix_fmt", "yuv420p", path]
    return subprocess.Popen(cmd, stdin=subprocess.PIPE)


def to_t(a: np.ndarray, dev) -> torch.Tensor:
    return torch.from_numpy(a.copy()).to(dev).permute(2, 0, 1)[None].float() / 255


def lib(p: str) -> str:
    """A file named as in the HiveSight library (generated/x.png) is looked for there when it isn't a path that exists."""
    if p and not os.path.exists(p):
        q = os.path.join(os.environ.get("HIVESIGHT_MEDIA", os.path.expanduser("~/Documents/HiveSight/media")), p)
        if os.path.exists(q):
            return q
    return p


def free_comfy():
    """The ComfyUI server keeps its models on the GPU between jobs: ask it to let go first."""
    import urllib.request
    try:
        urllib.request.urlopen(urllib.request.Request(
            "http://127.0.0.1:8188/free", data=json.dumps({"unload_models": True, "free_memory": True}).encode(),
            headers={"Content-Type": "application/json"}), timeout=5)
    except Exception:
        pass


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("foreground")
    ap.add_argument("background")
    ap.add_argument("out")
    ap.add_argument("--size")
    ap.add_argument("--matte-out")
    ap.add_argument("--model", default=os.environ.get("HS_RVM_MODEL", str(Path.home() / "ai-dl/rvm/rvm_resnet50_fp32.torchscript")))
    for name, default in Look().__dict__.items():
        ap.add_argument("--" + name.replace("_", "-"), type=float, default=default)
    a = ap.parse_args(argv)
    a.foreground, a.background = lib(a.foreground), lib(a.background)
    look = Look(**{k: getattr(a, k) for k in Look().__dict__})
    fw, fh, fps = probe(a.foreground)
    w, h = (int(v) for v in a.size.lower().split("x")) if a.size else (fw, fh)
    w, h = w // 2 * 2, h // 2 * 2
    free_comfy()
    dev = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    model = torch.jit.load(a.model, map_location=dev).eval()
    ratio = min(512 / max(h, w), 1.0)
    is_pic = Path(a.background).suffix.lower() in PICTURES
    bgs = reader(a.background, w, h, fps, loop=True) if not is_pic else None
    still = to_t(next(reader(a.background, w, h, fps)), dev) if is_pic else None
    audio = a.foreground if subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index",
                                            "-of", "csv=p=0", a.foreground], capture_output=True, text=True).stdout.strip() else None
    outp = writer(a.out, w, h, fps, audio)
    mp = writer(a.matte_out, w, h, fps, None, gray=True) if a.matte_out else None
    rec = [None] * 4
    bottom = None
    n = 0
    with torch.no_grad():
        for frame in reader(a.foreground, w, h, fps):
            src = to_t(frame, dev)
            _, pha, *rec = model(src, *rec, ratio)
            bg = still if is_pic else to_t(next(bgs), dev)
            f = feet(place(src, pha, look)[1]) if look.shadow > 0 else None
            if f is not None:
                bottom = f if bottom is None else int(0.9 * bottom + 0.1 * f)
            noise = torch.randn(1, 1, h, w, device=dev) if look.grain > 0 else None
            img = compose(src, pha, bg, look, noise, bottom if f is not None else None)
            outp.stdin.write((img[0].permute(1, 2, 0) * 255 + 0.5).byte().cpu().numpy().tobytes())
            if mp:
                mp.stdin.write((refine(pha, look)[0, 0] * 255 + 0.5).byte().cpu().numpy().tobytes())
            n += 1
            if n % 24 == 0:
                print(f"frame {n}", flush=True)
    for p in (outp, mp):
        if p:
            p.stdin.close()
            p.wait()
    print("wrote", a.out, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
