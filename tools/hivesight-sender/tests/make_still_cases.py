"""Makes still_cases.json (and the pictures in still_cases/) for the Dart still-picture test, by running stills.py:
each case is a picture, a layout and the image settings, the box each eye gets (stills.eye_box) and the I420 frame
render_program makes from them at a small eye size. Run it again only if stills.py's drawing changes."""
from __future__ import annotations

import base64
import gzip
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import stills  # noqa: E402

HERE = Path(__file__).resolve().parent
EYE_W, EYE_H = 96, 54


def picture(w: int, h: int, seed: int) -> Image.Image:
    """Smooth colour with a few solid blocks, so a shift or a wrong scale shows."""
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    a = np.stack([xx / w * 255, yy / h * 255, (xx + yy) / (w + h) * 255], axis=-1)
    rng = np.random.default_rng(seed)
    for _ in range(5):
        bw, bh = rng.integers(w // 8, w // 3), rng.integers(h // 8, h // 3)
        bx, by = rng.integers(0, w - bw), rng.integers(0, h - bh)
        a[by:by + bh, bx:bx + bw] = rng.integers(0, 255, 3)
    return Image.fromarray(a.astype(np.uint8))


PICTURES = {"wide": (80, 50, 1), "tall": (48, 90, 2), "pair": (120, 40, 3), "stack": (50, 100, 4), "square": (64, 64, 5),
            "eq": (100, 50, 6), "eqwide": (160, 40, 7), "eqtall": (40, 80, 8)}
CASES = []
for pic, layout in [("wide", "mono"), ("tall", "mono"), ("square", "mono"), ("pair", "sbs"), ("pair", "hsbs"),
                    ("stack", "tb"), ("stack", "htb"), ("wide", "sbs")]:
    for fit in ("fit", "fill", "stretch"):
        for zoom, x, y in [(1, 0, 0), (0.5, 0, 0), (2.5, 0.3, -0.6), (1.7, -1, 1)]:
            CASES.append((pic, layout, fit, zoom, x, y))
for pic, layout in [("wide", "mono"), ("tall", "sbs")]:
    for zoom, x, y in [(10, 0.5, 0.5), (40, -0.2, 0.7), (0.05, 0, 0), (100, 0, 0), (3, 5, -5), (6, 1, 1)]:
        CASES.append((pic, layout, "fit", zoom, x, y))
CASES.append(("wide", "mono", "fill", 20, 0.1, -0.1))

(HERE / "still_cases").mkdir(exist_ok=True)
images = {}
for name, (w, h, seed) in PICTURES.items():
    im = picture(w, h, seed)
    im.save(HERE / "still_cases" / f"{name}.png")
    images[name] = im

out = []
for pic, layout, fit, zoom, x, y in CASES:
    im = images[pic]
    left, right, stretch = stills.eye_regions(layout, im.width, im.height)
    boxes = [stills.eye_box(r, stretch, EYE_W, EYE_H, zoom, x, y, fit) for r in (left, right)]
    rgb = stills.render_program(im, layout, EYE_W, EYE_H, zoom, x, y, fit)
    out.append({
        "picture": f"still_cases/{pic}.png", "w": im.width, "h": im.height, "layout": layout, "fit": fit,
        "zoom": zoom, "x": x, "y": y,
        "boxes": [None if b is None else list(map(float, b)) for b in boxes],
        "i420": base64.b64encode(gzip.compress(stills.to_i420(rgb), 9, mtime=0)).decode(),
    })
# A 360 session: a frame of P360_W x P360_H, whose eyes are EYE_W x EYE_H along its top (switcher.configure_program)
P360_W, P360_H = 192, 96
cases360 = []
for pic, layout in [("eq", "eq"), ("square", "eqtb"), ("eqwide", "eqsbs"), ("square", "eq180"), ("eqtall", "eq180tb"),
                    ("wide", "eq180sbs"), ("eq", "eq180")]:
    im = images[pic]
    rgb = stills.render_eq(im, layout, P360_W, P360_H)
    cases360.append({"picture": f"still_cases/{pic}.png", "w": im.width, "h": im.height, "layout": layout,
                     "i420": base64.b64encode(gzip.compress(stills.to_i420(rgb), 9, mtime=0)).decode()})
for pic, layout, fit, zoom, x, y in [("wide", "mono", "fit", 1, 0, 0), ("tall", "mono", "fill", 2, 0.4, -0.3),
                                      ("pair", "sbs", "fit", 1, 0, 0), ("stack", "htb", "stretch", 1.5, -1, 1)]:
    im = images[pic]
    rgb = stills.render_program(im, layout, EYE_W, EYE_H, zoom, x, y, fit)
    rgb = np.vstack([rgb, np.zeros((P360_H - rgb.shape[0], rgb.shape[1], 3), np.uint8)])
    cases360.append({"picture": f"still_cases/{pic}.png", "w": im.width, "h": im.height, "layout": layout, "fit": fit,
                     "zoom": zoom, "x": x, "y": y,
                     "i420": base64.b64encode(gzip.compress(stills.to_i420(rgb), 9, mtime=0)).decode()})
(HERE / "still_cases.json").write_text(json.dumps(
    {"eye": [EYE_W, EYE_H], "cases": out, "program360": [P360_W, P360_H], "cases360": cases360}, indent=0) + "\n")
print(len(out), "cases")
