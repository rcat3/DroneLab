"""The compositing look (composite.py): placement, matte clean-up, shadow and the blend, on small synthetic pictures."""
from __future__ import annotations

import torch

import composite as C


def run(check):
    h, w = 200, 300
    alpha = torch.zeros(1, 1, h, w)
    alpha[..., 40:170, 100:200] = 1.0                   # a figure, feet at row 169
    fg = torch.full((1, 3, h, w), 0.8)
    bg = torch.zeros(1, 3, h, w)
    bg[:, 2] = 0.6                                      # a blue background

    plain = C.Look(shrink=0, soft=0, bg_blur=0, wrap=0, tint=0, lift=0, shadow=0, grain=0)
    out = C.compose(fg, alpha, bg, plain)
    check("with every dressing off the composite is the plain blend",
          torch.allclose(out, fg * alpha + bg * (1 - alpha), atol=1e-5), "")

    a2 = C.refine(alpha, C.Look(shrink=2, soft=0))
    check("shrink pulls the matte in", a2.sum() < alpha.sum() and float(a2[0, 0, 100, 150]) == 1.0, f"{a2.sum()} {alpha.sum()}")

    mf, ma = C.place(fg, alpha, C.Look(scale=0.5, x=0.25, y=1.0))
    ys, xs = (ma[0, 0] > 0.5).nonzero(as_tuple=True)
    check("a half-size subject sits with its bottom centre at the asked place",
          abs(int(ys.max()) - (h - 1 - 0.5 * (h - 1 - 169))) <= 2 and abs(float(xs.float().mean()) - (0.25 * w + 0.5 * (150 - w / 2))) <= 2,
          f"rows {int(ys.min())}-{int(ys.max())} centre {float(xs.float().mean())}")

    check("feet are found, and not when the figure runs off the bottom", C.feet(alpha) == 169 and C.feet(torch.ones(1, 1, h, w)) is None,
          f"{C.feet(alpha)}")

    sh = C.compose(fg, alpha, bg, C.Look(shrink=0, soft=0, bg_blur=0, wrap=0, tint=0, lift=0, shadow=0.6, grain=0), bottom=169)
    check("the shadow darkens the floor just under the feet and stays near them",
          float(sh[0, 2, 173, 150]) < 0.6 - 0.05 and torch.allclose(sh[:, :, :, :60], bg[:, :, :, :60], atol=1e-3),
          f"{float(sh[0, 2, 173, 150])}")

    wrap = C.compose(fg, alpha, bg, C.Look(shrink=0, soft=0, bg_blur=0, wrap=1.0, tint=0, lift=0, shadow=0, grain=0))
    check("light wrap adds the background's colour at the edge of the subject, not deep inside",
           float(wrap[0, 2, 100, 102]) > float(wrap[0, 2, 100, 150]) + 0.05, f"{wrap[0, :, 100, 102]} {wrap[0, :, 100, 150]}")
