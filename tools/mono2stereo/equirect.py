"""Stereo from a mono 360 picture (equirectangular), for mono2stereo.py --equirect.

Depth-Anything doesn't do well on the stretched 2:1 picture, so it looks at the sphere through eight flat views
(six round the horizon, one straight up, one straight down, each 100 degrees wide so they overlap). Each view's depth is
only relative, so a scale and an offset are fitted for every view to make them agree where they overlap, and the views
are blended back into one depth map of the sphere. Each eye's picture is then made by moving every pixel along its row
(round the sphere, so the left and right edges meet), by an amount that falls to nothing toward the poles, where there
is no sideways to move in. The pair comes out one above the other (left eye on top), the layout HiveSight calls eqtb.

Everything per frame runs on the GPU. The maths is kept apart from the model (see Stereo360.depth_views) so it can be
tested without one: python3 test_equirect.py
"""
from __future__ import annotations

import math
import subprocess
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

VIEW_FOV = 100.0                       # degrees across each flat view
YAWS = (0, 60, 120, 180, 240, 300)     # round the horizon
PITCHES = (90, -90)                    # straight up, straight down
VIEW_PX = 518                          # the model's side (37 patches of 14)
ALIGN_SAMPLES = 24000                  # directions on the sphere used to fit the views to each other


# ------------------------------------------------------------------ geometry
def view_axes():
    """(forward, right, up) of every view, as numpy (nv, 3) arrays in x right, y up, z forward."""
    f, r, u = [], [], []
    for pitch, yaws in ((0, YAWS), *((p, (0,)) for p in PITCHES)):
        for yaw in yaws:
            a, p = math.radians(yaw), math.radians(pitch)
            fw = np.array([math.cos(p) * math.sin(a), math.sin(p), math.cos(p) * math.cos(a)])
            rt = np.array([math.cos(a), 0.0, -math.sin(a)])
            f.append(fw), r.append(rt), u.append(np.cross(fw, rt))
    return np.array(f), np.array(r), np.array(u)


def directions(h: int, w: int) -> np.ndarray:
    """Unit direction of every pixel of an h x w equirectangular picture, (h, w, 3). Column w/2 is straight ahead."""
    lon = ((np.arange(w) + 0.5) / w * 2 - 1) * math.pi
    lat = (0.5 - (np.arange(h) + 0.5) / h) * math.pi
    lon, lat = np.meshgrid(lon, lat)
    return np.stack([np.cos(lat) * np.sin(lon), np.sin(lat), np.cos(lat) * np.cos(lon)], axis=-1)


def to_equirect_grid(d: np.ndarray) -> np.ndarray:
    """grid_sample coordinates (x right, y down, -1..1) on an equirectangular picture, for directions d (..., 3)."""
    lon = np.arctan2(d[..., 0], d[..., 2])
    lat = np.arcsin(np.clip(d[..., 1], -1, 1))
    return np.stack([lon / math.pi, -lat / (math.pi / 2)], axis=-1)


def project(d: np.ndarray, f, r, u, fov=VIEW_FOV):
    """Where directions d (..., 3) fall in a flat view: (x, y) in -1..1 (y down) and whether they're in front of it."""
    t = math.tan(math.radians(fov) / 2)
    cz = d @ f
    cx, cy = d @ r, d @ u
    with np.errstate(divide="ignore", invalid="ignore"):
        x, y = cx / cz / t, -cy / cz / t
    return np.stack([x, y], axis=-1), cz > 1e-3


def view_rays(f, r, u, n=VIEW_PX, fov=VIEW_FOV) -> np.ndarray:
    """The direction through every pixel of a flat view, (n, n, 3)."""
    t = math.tan(math.radians(fov) / 2)
    g = ((np.arange(n) + 0.5) / n * 2 - 1) * t
    gx, gy = np.meshgrid(g, g)
    d = f[None, None] + gx[..., None] * r[None, None] - gy[..., None] * u[None, None]
    return d / np.linalg.norm(d, axis=-1, keepdims=True)


def fibonacci_sphere(n: int) -> np.ndarray:
    i = np.arange(n) + 0.5
    y = 1 - 2 * i / n
    rad = np.sqrt(1 - y * y)
    th = math.pi * (3 - math.sqrt(5)) * i
    return np.stack([rad * np.sin(th), y, rad * np.cos(th)], axis=-1)


# ------------------------------------------------------------------ pictures
def box(x, r):
    return F.avg_pool2d(x, 2 * r + 1, 1, r, count_include_pad=False)


def guided(guide, src, r, eps):
    """He's guided filter on (1, 1, h, w) tensors: [src] smoothed, keeping the edges [guide] has."""
    mg, ms = box(guide, r), box(src, r)
    a = (box(guide * src, r) - mg * ms) / (box(guide * guide, r) - mg * mg + eps)
    return box(a, r) * guide + box(ms - a * mg, r)


def warp(fr: torch.Tensor, shift: torch.Tensor, near: torch.Tensor) -> torch.Tensor:
    """Moves every pixel of [fr] (h, w, 3) along its row by [shift] pixels (h, w), nearer ones (larger [near], h x w)
    in front. Rows wrap round, so the picture's two edges meet. What no pixel lands on (background that something
    moved off) is filled from whichever end of the gap is farther away, so a foreground edge isn't smeared over it."""
    h, w, _ = fr.shape
    dev = fr.device
    cols = torch.arange(w, device=dev)[None].expand(h, w)
    rows = torch.arange(h, device=dev)[:, None].expand(h, w)
    # every pixel lands on the one nearest where it goes; where the picture is stretched that leaves cracks, which are
    # filled below like any other gap
    x0 = torch.round(cols + shift).long()
    tidx = (rows * w + x0 % w).reshape(-1)
    z = near.reshape(-1)
    zbuf = torch.full((h * w,), -1.0, device=dev).scatter_reduce(0, tidx, z, "amax")
    win = z >= zbuf[tidx] - 1e-6
    colors = fr.reshape(-1, 3)
    out = torch.zeros(h * w, 3, device=dev, dtype=fr.dtype)
    out[tidx[win]] = colors[win]
    out = out.reshape(h, w, 3)
    land = zbuf.reshape(h, w)
    hit = land >= 0
    if bool(hit.all()):
        return out
    # fill along the row, round the sphere: work on a copy with a margin of the row's other end on both sides
    pad = max(8, w // 16)
    ext = lambda t: torch.cat([t[:, -pad:], t, t[:, :pad]], dim=1)   # noqa: E731
    out_e, land_e, hit_e = ext(out), ext(land), ext(hit)
    we = w + 2 * pad
    c = torch.arange(we, device=dev)[None].expand(h, we)
    left = torch.cummax(torch.where(hit_e, c, torch.full_like(c, -1)), dim=1).values
    right = torch.flip(torch.cummin(torch.flip(torch.where(hit_e, c, torch.full_like(c, we)), [1]), dim=1).values, [1])
    lc, rc = left.clamp(0, we - 1), right.clamp(0, we - 1)
    pick_left = (right >= we) | ((left >= 0) & (land_e.gather(1, lc) <= land_e.gather(1, rc)))
    src = torch.where(pick_left, lc, rc)
    filled = out_e.gather(1, src[..., None].expand(h, we, 3))
    res = torch.where(hit_e[..., None], out_e, filled)
    return res[:, pad:pad + w]


def disparity(near: torch.Tensor, strength: float, zero: float, curve: float = 1.0) -> torch.Tensor:
    """Pixels between the eyes for every pixel of an equirectangular picture, + = nearer than the screen. [strength] is
    the whole depth range in per cent of the picture's width; it falls away as cos(latitude): at the poles there is no
    sideways to look across. [curve] below 1 lifts the middle distances toward the nearest (a camera's own depth is
    1/distance, which leaves most of a scene with very little): 1 is as measured, 0.6 shows a lot more of it."""
    near = near.clamp(0, 1) ** curve
    h, w = near.shape
    lat = (0.5 - (torch.arange(h, device=near.device) + 0.5) / h) * math.pi
    return (near - zero) * (strength / 100 * w) * torch.cos(lat)[:, None]


# ------------------------------------------------------------------ the converter
class Stereo360:
    def __init__(self, a, width: int, model=None):
        """[a] has strength, zero, smooth. [width] is one eye's width (its height is half). [model] is the depth
        model (None for tests that give the depth themselves)."""
        self.a = a
        self.w, self.h = width, width // 2
        self.dev = torch.device("cuda" if torch.cuda.is_available() else "cpu")
        self.model = model
        if model is not None:
            self.mean = torch.tensor([0.485, 0.456, 0.406], device=self.dev).view(1, 3, 1, 1).half()
            self.std = torch.tensor([0.229, 0.224, 0.225], device=self.dev).view(1, 3, 1, 1).half()
        f, r, u = view_axes()
        self.nv = len(f)
        t = lambda x: torch.from_numpy(np.ascontiguousarray(x)).float().to(self.dev)  # noqa: E731
        # the views as pictures taken from the frame
        self.view_grid = t(np.stack([to_equirect_grid(view_rays(f[i], r[i], u[i])) for i in range(self.nv)]))
        # the depth map's size, and for each of its pixels where it falls in each view
        self.hd, self.wd = self.h // 2, self.w // 2
        dirs = directions(self.hd, self.wd)
        grids, weights = [], []
        for i in range(self.nv):
            xy, front = project(dirs, f[i], r[i], u[i])
            m = np.maximum(np.abs(xy[..., 0]), np.abs(xy[..., 1]))
            wgt = np.where(front & (m < 1), (1 - np.clip(m, 0, 1)) ** 2 + 1e-4, 0.0)
            grids.append(xy), weights.append(wgt)
        self.map_grid, self.map_weight = t(np.stack(grids)), t(np.stack(weights))
        # the directions the views are fitted to each other by: those that more than one view sees
        s = fibonacci_sphere(ALIGN_SAMPLES)
        sxy, sin = [], []
        for i in range(self.nv):
            xy, front = project(s, f[i], r[i], u[i])
            sxy.append(xy), sin.append(front & (np.abs(xy) < 0.92).all(axis=-1))
        sxy, sin = np.stack(sxy), np.stack(sin)                       # (nv, n, 2), (nv, n)
        s1, v1, v2 = [], [], []
        for k in range(ALIGN_SAMPLES):
            vs = np.flatnonzero(sin[:, k])
            for p, q in zip(vs[:-1], vs[1:]):
                s1.append(k), v1.append(p), v2.append(q)
        self.sample_grid = t(sxy)[:, None]                            # (nv, 1, n, 2)
        self.pair_s = torch.tensor(s1, device=self.dev)
        self.pair_a = torch.tensor(v1, device=self.dev)
        self.pair_b = torch.tensor(v2, device=self.dev)
        self.gray_w = torch.tensor([0.114, 0.587, 0.299], device=self.dev)  # BGR
        self.reset()

    def reset(self):
        self.ab = self.lo = self.hi = self.near = self.prev = self.depth = None
        self.since = 0

    # ---- depth
    def depth_views(self, frame: torch.Tensor) -> torch.Tensor:
        """The model's depth of each flat view: frame (1, 3, h, w) rgb 0..1 -> (nv, V, V), larger = nearer."""
        views = F.grid_sample(frame.expand(self.nv, -1, -1, -1), self.view_grid, mode="bilinear",
                              padding_mode="border", align_corners=False)
        with torch.inference_mode():
            x = (views.half() - self.mean) / self.std
            d = self.model(pixel_values=x).predicted_depth.float()
        return d

    def align(self, d: torch.Tensor, video: bool) -> torch.Tensor:
        """Per view scale and offset (nv, 2) that make the views' depths agree where they overlap."""
        d = d / (torch.quantile(d.flatten(1)[:, ::7], 0.98, dim=1)[:, None, None] + 1e-6)
        dm = F.grid_sample(d[:, None], self.sample_grid, mode="bilinear", padding_mode="border",
                           align_corners=False)[:, 0, 0]               # (nv, n)
        d1, d2 = dm[self.pair_a, self.pair_s], dm[self.pair_b, self.pair_s]
        p = d1.shape[0]
        A = torch.zeros(p, 2 * self.nv, device=self.dev)
        ar = torch.arange(p, device=self.dev)
        A[ar, 2 * self.pair_a], A[ar, 2 * self.pair_a + 1] = d1, 1.0
        A[ar, 2 * self.pair_b], A[ar, 2 * self.pair_b + 1] = -d2, -1.0
        lam = 0.01 * p / self.nv           # a pull toward scale 1, offset 0, which also settles the free overall scale
        target = torch.tensor([1.0, 0.0], device=self.dev).repeat(self.nv)
        x = torch.linalg.solve(A.T @ A + lam * torch.eye(2 * self.nv, device=self.dev), lam * target)
        x = x.view(self.nv, 2)
        k = self.a.smooth if video and self.ab is not None else 0.0
        self.ab = x if self.ab is None else k * self.ab + (1 - k) * x
        return d, self.ab

    def blend(self, d: torch.Tensor, ab: torch.Tensor) -> torch.Tensor:
        """The views' aligned depths put back on the sphere and blended: (hd, wd)."""
        aligned = d * ab[:, 0, None, None] + ab[:, 1, None, None]
        on_sphere = F.grid_sample(aligned[:, None], self.map_grid, mode="bilinear", padding_mode="zeros",
                                  align_corners=False)[:, 0]          # (nv, hd, wd)
        return (on_sphere * self.map_weight).sum(0) / self.map_weight.sum(0).clamp_min(1e-6)

    def nearness(self, depth: torch.Tensor, gray: torch.Tensor, video: bool) -> torch.Tensor:
        """Depth (hd, wd) -> nearness 0..1 at the picture's size, smoothed in time and snapped to the picture's edges."""
        a = self.a
        lo, hi = torch.quantile(depth.flatten()[::5], 0.02), torch.quantile(depth.flatten()[::5], 0.98)
        k = a.smooth if video and self.near is not None else 0.0
        # the range is smoothed too: a range that changes every frame makes the whole picture pump in and out
        self.lo = lo if self.lo is None else k * self.lo + (1 - k) * lo
        self.hi = hi if self.hi is None else k * self.hi + (1 - k) * hi
        n = ((depth - self.lo) / (self.hi - self.lo + 1e-6)).clamp(0, 1)
        self.near = n if self.near is None else k * self.near + (1 - k) * n
        big = F.interpolate(self.near[None, None], size=(self.h, self.w), mode="bilinear", align_corners=False)
        return guided(gray[None, None], big, max(4, self.w // 240), 1e-3).clamp(0, 1)[0, 0]

    # ---- one picture
    def stereo(self, bgr: np.ndarray, video: bool = True, depth: torch.Tensor | None = None):
        """(left, right) pictures, each (h, w, 3) uint8 bgr, from one (h, w, 3) uint8 bgr equirectangular frame. [depth]
        (hd, wd) skips the model, for tests."""
        small = bgr[::8, ::8].astype(np.int16)
        if video and self.prev is not None and np.abs(small - self.prev).mean() > 25:
            self.reset()                                              # a cut: forget the last scene's depth
        self.prev = small
        fr = torch.from_numpy(bgr).to(self.dev)
        gray = (fr.float() * self.gray_w).sum(-1) / 255
        if depth is None:
            every = max(1, int(getattr(self.a, "depth_every", 1)))
            if video and self.depth is not None and self.since % every:
                depth = self.depth                       # the last frame's depth: the model is most of the time spent
            else:
                rgb = fr[..., [2, 1, 0]].permute(2, 0, 1)[None].float() / 255
                d, ab = self.align(self.depth_views(rgb), video)
                depth = self.depth = self.blend(d, ab)
            self.since += 1
        near = self.nearness(depth, gray, video)
        disp = disparity(near, self.a.strength, self.a.zero, getattr(self.a, "curve", 1.0))
        f32 = fr.float()
        # a nearer thing is farther right in the left eye's picture, and farther left in the right's
        left = warp(f32, disp / 2, near)
        right = warp(f32, -disp / 2, near)
        return left.round().clamp(0, 255).byte().cpu().numpy(), right.round().clamp(0, 255).byte().cpu().numpy()


# ------------------------------------------------------------------ files
def _size(src: Path):
    import json
    j = json.loads(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,r_frame_rate", "-of", "json", str(src)],
                                  capture_output=True, text=True, check=True).stdout)["streams"][0]
    n, d = j["r_frame_rate"].split("/")
    return j["width"], j["height"], float(n) / float(d or 1)


def photo(conv: Stereo360, src: Path, out_dir: Path, a):
    import cv2
    fr = cv2.imread(str(src))
    fr = cv2.resize(fr, (conv.w, conv.h), interpolation=cv2.INTER_AREA)
    conv.reset()
    left, right = conv.stereo(fr, video=False)
    cv2.imwrite(str(out_dir / f"{src.stem}_eqtb.jpg"), np.vstack([left, right]), [cv2.IMWRITE_JPEG_QUALITY, 95])


def video(conv: Stereo360, src: Path, out_dir: Path, a):
    """Reads [src] scaled to the working size through ffmpeg (fast even for 8K), and writes a top-bottom stereo MP4."""
    _, _, fps = _size(src)
    w, h = conv.w, conv.h
    cut = (["-ss", str(a.start)] if a.start else []) + (["-t", str(a.duration)] if a.duration else [])
    dec = subprocess.Popen(["ffmpeg", "-v", "error", *cut, "-i", str(src), "-map", "0:v:0", "-vf", f"scale={w}:{h}:flags=area",
                            "-f", "rawvideo", "-pix_fmt", "bgr24", "-"], stdout=subprocess.PIPE)
    out = out_dir / f"{src.stem}_eqtb.mp4"
    enc = subprocess.Popen(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{w}x{h * 2}", "-r", str(fps),
                            "-i", "-", *cut, "-i", str(src), "-map", "0:v", "-map", "1:a:0?", "-c:v", "libx264", "-preset", "fast",
                            "-crf", "18", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(out)], stdin=subprocess.PIPE)
    conv.reset()
    n, size = 0, w * h * 3
    while True:
        buf = dec.stdout.read(size)
        if len(buf) < size:
            break
        left, right = conv.stereo(np.frombuffer(buf, np.uint8).reshape(h, w, 3))
        enc.stdin.write(np.vstack([left, right]).tobytes())
        n += 1
        if n % 25 == 0:
            print(f"  {n} frames", flush=True)
    enc.stdin.close()
    enc.wait()
    dec.wait()
    # Marked as a top-bottom stereo 360 video, so that YouTube and VR players show it as one
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "hivesight-sender"))
    try:
        import stereo3d
        stereo3d.tag_stereo(out, "tb", equirect=True)
    except Exception as e:  # the video is fine without the marking
        print(f"  (couldn't mark the video as 360: {e})", flush=True)
    print(f"  {n} frames -> {out.name}", flush=True)
