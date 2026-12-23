#!/usr/bin/env python3
"""Turn flat photos and videos into side-by-side stereo (left eye | right eye).

    python3 mono2stereo.py clip.mp4 photo.jpg ... [-o OUTDIR] [--strength 3] [--zero 0.5]

Depth comes from Depth-Anything V2 (cached from Hugging Face; needs a CUDA GPU), then each eye's picture is
shifted sideways by an amount that depends on depth. Videos keep their audio; the depth is smoothed over time
(and reset at scene cuts) so it doesn't shimmer.

--strength  total depth, as % of the picture width, from the nearest to the farthest thing (default 3)
--zero      how much of the depth range sits behind the screen: 0 = everything pops out, 1 = everything
            recedes, 0.5 = the screen is in the middle (default 0.5). Raise it if things look cross-eyed.
--width     width of each eye in pixels (default: the source's, up to 1280)
--smooth    0..0.95, how much of the previous frame's depth is kept (default 0.85)
--anaglyph  also write a red/cyan version, for a quick look without a headset

--equirect  for 360 pictures and videos (equirectangular, 2:1). The result is one eye above the other (left eye on top,
            HiveSight's eqtb layout), each eye --width wide (default 2880, so the file is 2880x2880: about the biggest a
            phone plays). Like a real 360 stereo camera it puts the far distance at zero depth and everything nearer in
            front of the screen (--zero 0). --strength is the depth of the nearest things in % of the width (default 2;
            raise it for more depth; --curve 0.6 lifts middle distances for more depth overall) and falls to nothing at the poles. --start and --duration cut a test clip first. Needs ffmpeg; the work is on the GPU.
"""
import sys
sys.modules["torchvision"] = None      # the conda torchvision here is broken and transformers trips on it
import argparse, subprocess
from pathlib import Path
import cv2, numpy as np, torch
from transformers import DepthAnythingForDepthEstimation

MODEL = "depth-anything/Depth-Anything-V2-Large-hf"
PHOTOS = {".jpg", ".jpeg", ".png", ".webp", ".bmp"}


def guided(guide, src, r, eps):
    """He's guided filter: [src] smoothed, but keeping the edges that [guide] (a grey picture, 0..1) has."""
    box = lambda x: cv2.boxFilter(x, -1, (2 * r + 1, 2 * r + 1))     # noqa: E731
    g, s = guide.astype(np.float32), src.astype(np.float32)
    mg, ms = box(g), box(s)
    a = (box(g * s) - mg * ms) / (box(g * g) - mg * mg + eps)
    return box(a) * g + box(ms - a * mg)


class Converter:
    def __init__(self, a):
        self.a = a
        self.model = DepthAnythingForDepthEstimation.from_pretrained(MODEL).cuda().half().eval()
        self.mean = torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1).cuda().half()
        self.std = torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1).cuda().half()
        self.reset()

    def reset(self):
        self.depth = self.lo = self.hi = self.prev = None

    def depth_of(self, fr, video):
        """Relative nearness, 0 (far) .. 1 (near), the picture's size. Photos get a finer look than video."""
        h, w = fr.shape[:2]
        t = torch.from_numpy(fr[:, :, ::-1].copy()).cuda().half().permute(2, 0, 1)[None] / 255
        th = 518 if video else 1022
        t = torch.nn.functional.interpolate(t, (th, int(round(th * w / h / 14)) * 14), mode="bicubic")
        with torch.no_grad():
            d = self.model(pixel_values=(t - self.mean) / self.std).predicted_depth[None]
        return torch.nn.functional.interpolate(d, (h, w), mode="bilinear")[0, 0].float().cpu().numpy()

    def stereo(self, fr, video=True):
        a = self.a
        h, w = fr.shape[:2]
        small = cv2.resize(fr, (w // 2, h // 2), interpolation=cv2.INTER_AREA)
        if video and self.prev is not None and np.abs(small.astype(np.int16) - self.prev).mean() > 25:
            self.reset()                                   # a cut: forget the last scene's depth
        self.prev = small.astype(np.int16)
        d = self.depth_of(fr, video)
        lo, hi = np.percentile(d, 2), np.percentile(d, 98)
        k = a.smooth if video and self.depth is not None else 0.0
        # the range is smoothed too: a range that changes every frame makes the whole picture pump in and out
        self.lo = lo if self.lo is None else k * self.lo + (1 - k) * lo
        self.hi = hi if self.hi is None else k * self.hi + (1 - k) * hi
        d = np.clip((d - self.lo) / (self.hi - self.lo + 1e-6), 0, 1)
        self.depth = d if self.depth is None else k * self.depth + (1 - k) * d
        # snap the depth's edges to the picture's own edges, so a finger's outline in the depth is the finger's
        d = guided(cv2.cvtColor(fr, cv2.COLOR_BGR2GRAY) / 255.0, self.depth, max(4, w // 160), 1e-3)
        disp = (np.clip(d, 0, 1) - a.zero) * (a.strength / 100 * w)    # pixels between the eyes; + = nearer
        return self.warp(fr, -disp / 2, d), self.warp(fr, disp / 2, d)

    @staticmethod
    def warp(fr, shift, depth):
        """Moves each pixel sideways by [shift], nearer ones in front. What no pixel lands on (uncovered
        background behind something that moved) is filled from the picture sampled the other way, which
        stretches the background instead of leaving a gap."""
        h, w = fr.shape[:2]
        gx, gy = np.meshgrid(np.arange(w, dtype=np.float32), np.arange(h, dtype=np.float32))
        out = cv2.remap(fr, gx - shift, gy, cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
        order = np.argsort(depth, axis=None, kind="stable")          # far first, so near pixels land on top
        x0 = np.floor(gx + shift).astype(np.int32).ravel()[order]
        # every pixel lands on the two pixels it straddles, so a stretched area has no 1 px cracks
        x = np.clip(np.stack([x0, x0 + 1], axis=1).ravel(), 0, w - 1)
        y = np.repeat(gy.astype(np.int32).ravel()[order], 2)
        hit = np.zeros((h, w), bool)
        hit[y, x] = True
        moved = np.zeros_like(fr)
        moved[y, x] = np.repeat(fr.reshape(-1, 3)[order], 2, axis=0)
        land = np.full((h, w), np.inf, np.float32)           # how near what landed on each pixel is
        land[y, x] = np.repeat(depth.ravel()[order], 2)
        # A gap is background that something moved off. Fill it along the row from whichever end of the gap is
        # farther away, so a finger's edge isn't smeared into the background behind it
        cols = np.arange(w)[None, :]
        left = np.maximum.accumulate(np.where(hit, cols, -1), axis=1)
        right = np.minimum.accumulate(np.where(hit, cols, w)[:, ::-1], axis=1)[:, ::-1]
        rows = np.arange(h)[:, None]
        lc, rc = np.clip(left, 0, w - 1), np.clip(right, 0, w - 1)
        pick_left = (right >= w) | ((left >= 0) & (land[rows, lc] <= land[rows, rc]))
        src = np.where(pick_left, lc, rc)
        gap = ~hit
        moved[gap] = moved[rows.repeat(w, 1)[gap], src[gap]]
        return moved


def size_for(a, w, h):
    ew = a.width or min(w, 1280)
    return ew // 2 * 2, int(round(h * ew / w)) // 2 * 2


def anaglyph(left, right):
    out = right.copy()
    out[:, :, 2] = left[:, :, 2]                           # red from the left eye, green and blue from the right
    return out


def photo(conv, src, out_dir, a):
    fr = cv2.imread(str(src))
    conv.reset()
    ew, eh = size_for(a, fr.shape[1], fr.shape[0])
    left, right = conv.stereo(cv2.resize(fr, (ew, eh), interpolation=cv2.INTER_AREA), video=False)
    cv2.imwrite(str(out_dir / f"{src.stem}_sbs.jpg"), np.hstack([left, right]), [cv2.IMWRITE_JPEG_QUALITY, 95])
    if a.anaglyph:
        cv2.imwrite(str(out_dir / f"{src.stem}_anaglyph.jpg"), anaglyph(left, right))


def video(conv, src, out_dir, a):
    cap = cv2.VideoCapture(str(src))
    fps = cap.get(cv2.CAP_PROP_FPS)
    ew, eh = size_for(a, int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)), int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)))
    outs = []
    for name, width in ((f"{src.stem}_sbs.mp4", ew * 2),) + (((f"{src.stem}_anaglyph.mp4", ew),) if a.anaglyph else ()):
        outs.append(subprocess.Popen(
            ["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{width}x{eh}", "-r", str(fps),
             "-i", "-", "-i", str(src), "-map", "0:v", "-map", "1:a:0?", "-c:v", "libx264", "-crf", "17",
             "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(out_dir / name)], stdin=subprocess.PIPE))
    conv.reset()
    n = 0
    while True:
        ok, fr = cap.read()
        if not ok:
            break
        left, right = conv.stereo(cv2.resize(fr, (ew, eh), interpolation=cv2.INTER_AREA))
        outs[0].stdin.write(np.hstack([left, right]).tobytes())
        if a.anaglyph:
            outs[1].stdin.write(anaglyph(left, right).tobytes())
        n += 1
        if n % 50 == 0:
            print(f"  {n} frames", flush=True)
    for p in outs:
        p.stdin.close()
        p.wait()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("files", nargs="+")
    p.add_argument("-o", "--out", default="stereo")
    p.add_argument("--strength", type=float, default=None)
    p.add_argument("--zero", type=float, default=None)
    p.add_argument("--width", type=int, default=0)
    p.add_argument("--smooth", type=float, default=0.85)
    p.add_argument("--anaglyph", action="store_true")
    p.add_argument("--equirect", action="store_true", help="the pictures are 360 (equirectangular, 2:1): see the end of this help")
    p.add_argument("--depth-every", type=int, default=1, help="--equirect video: ask the model for depth every Nth frame (2 is nearly twice as fast)")
    p.add_argument("--curve", type=float, default=1.0, help="--equirect: below 1 (0.6) gives more depth to middle distances, for the same --strength")
    p.add_argument("--start", type=float, default=0, help="--equirect video: start this many seconds in")
    p.add_argument("--duration", type=float, default=0, help="--equirect video: only this many seconds")
    a = p.parse_args()
    a.strength = a.strength if a.strength is not None else (2.0 if a.equirect else 3.0)
    a.zero = a.zero if a.zero is not None else (0.0 if a.equirect else 0.5)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    if a.equirect:
        import equirect
        model = DepthAnythingForDepthEstimation.from_pretrained(MODEL).cuda().half().eval()
        conv = equirect.Stereo360(a, a.width or 2880, model)
        for f in a.files:
            src = Path(f)
            print(src.name, flush=True)
            (equirect.photo if src.suffix.lower() in PHOTOS else equirect.video)(conv, src, out, a)
        print("written to", out.resolve())
        return
    conv = Converter(a)
    for f in a.files:
        src = Path(f)
        print(src.name, flush=True)
        (photo if src.suffix.lower() in PHOTOS else video)(conv, src, out, a)
    print("written to", out.resolve())


if __name__ == "__main__":
    main()
