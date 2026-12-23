"""Checks for equirect.py that need no depth model: python3 test_equirect.py (any python with torch)."""
import math
import sys
from types import SimpleNamespace

import numpy as np
import torch

import equirect as E

ok = True


def check(name, cond, detail=""):
    global ok
    ok &= bool(cond)
    print("PASS" if cond else "FAIL", name, detail)


dev = "cuda" if torch.cuda.is_available() else "cpu"
a = SimpleNamespace(smooth=0.85, strength=1.2, zero=0.5)

# ---- directions: column w/2 is straight ahead, the top row is up
d = E.directions(8, 16)
check("directions: the middle column looks ahead, the top row up",
      np.allclose(d[4, 8], [0, 0, 1], atol=0.2) and d[0, 8, 1] > 0.9, d[4, 8])

# ---- warp: near things move right in the left eye (positive shift), the picture wraps round
h, w = 4, 32
fr = torch.zeros(h, w, 3, device=dev)
fr[:, 0] = 255                                  # a bright column at the very edge
near = torch.ones(h, w, device=dev)
out = E.warp(fr, torch.full((h, w), -3.0, device=dev), near)
bright = torch.nonzero(out[0, :, 0] > 128).flatten().tolist()
check("warp: a pixel moved left past the edge comes in at the other end", 29 in bright or 28 in bright, bright)
fr = torch.zeros(h, w, 3, device=dev)
fr[:, 10] = 255
out = E.warp(fr, torch.full((h, w), 4.0, device=dev), near)
check("warp: a positive shift moves content right", out[0, 14, 0] > 128 and out[0, 10, 0] < 128, out[0, :, 0].tolist())

# ---- warp: the nearer pixel wins where two land together, and the gap is filled from the far side
fr = torch.zeros(h, w, 3, device=dev)
fr[:, 8] = torch.tensor([255.0, 0, 0], device=dev)       # red, near
fr[:, 12] = torch.tensor([0, 0, 255.0], device=dev)      # blue, far
nr = torch.full((h, w), 0.1, device=dev)
nr[:, 8] = 0.9
sh = torch.zeros(h, w, device=dev)
sh[:, 8] = 4.0                                            # the near one moves onto the far one
out = E.warp(fr, sh, nr)
check("warp: the nearer pixel is in front", out[0, 12, 0] > 200 and out[0, 12, 2] < 60, out[0, 12].tolist())
bg = torch.full((h, w, 3), 100.0, device=dev)
bg[:, 8] = torch.tensor([255.0, 0, 0], device=dev)
out = E.warp(bg, sh, nr)
check("warp: where the near pixel moved from, the background shows (not black, not red)",
      abs(out[0, 8, 0].item() - 100) < 1 and abs(out[0, 8, 1].item() - 100) < 1, out[0, 8].tolist())

# ---- the disparity falls to nothing at the poles
n = torch.ones(16, 32, device=dev)
dd = E.disparity(n, 1.0, 0.0)
check("disparity: biggest at the equator, tiny at the poles", dd[8, 0] > 10 * dd[0, 0] and dd[0, 0] > 0, (dd[8, 0].item(), dd[0, 0].item()))

# ---- views fitted to each other: depth of a known shape, seen with every view's own scale and offset
conv = E.Stereo360(a, 1024, None)
f, r, u = E.view_axes()
rng = np.random.default_rng(1)
truth = lambda dirs: 2 + 0.8 * dirs[..., 0] + 0.5 * np.sin(4 * dirs[..., 2]) + 0.6 * dirs[..., 1]   # noqa: E731
views = []
for i in range(conv.nv):
    dv = truth(E.view_rays(f[i], r[i], u[i])) * rng.uniform(0.5, 2.0) + rng.uniform(-0.3, 0.3)
    views.append(dv)
dv = torch.from_numpy(np.stack(views)).float().to(dev)
dn, ab = conv.align(dv, False)
got = conv.blend(dn, ab).cpu().numpy()
want = truth(E.directions(conv.hd, conv.wd))
c = np.corrcoef(got.ravel(), want.ravel())[0, 1]
check("align: views with their own scale and offset come back as one depth map of the sphere", c > 0.98, f"correlation {c:.4f}")

sys.exit(0 if ok else 1)
