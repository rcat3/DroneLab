"""180° pictures: the converter (to180.py), the layout's shape notes and how the preview draws one."""
from __future__ import annotations

import tempfile
from pathlib import Path

from PIL import Image, ImageDraw

import media
import preview
import stereo3d
import to180


def bands() -> Image.Image:
    """A 2:1 sphere of twelve 30-degree bands, each its own colour (the first starts at -180)."""
    im = Image.new("RGB", (1920, 960))
    d = ImageDraw.Draw(im)
    for i in range(12):
        d.rectangle([i * 160, 0, i * 160 + 159, 959], fill=(20 + i * 20, 255 - i * 20, 128))
    return im


def band(i: int) -> tuple:
    return (20 + i * 20, 255 - i * 20, 128)


def near(a, b, tol=14):
    return all(abs(x - y) <= tol for x, y in zip(a, b))


def run(check):
    check("180: the stereo layout is guessed from the shape of a 360 file",
          [to180.guess_stereo(*s) for s in ((3840, 1920), (2880, 2880), (5760, 1440))] == ["mono", "tb", "sbs"], "")
    check("180: the layouts are known, and their shapes explained",
          all(x in media.LAYOUTS for x in ("eq180", "eq180tb", "eq180sbs"))
          and media.shape_note("eq180", 2880, 2880) is None and media.shape_note("eq180tb", 1920, 3840) is None
          and media.shape_note("eq180sbs", 3840, 1920) is None and "isn't square" in (media.shape_note("eq180", 3840, 1920) or ""), "")
    check("180: a 180 picture's eyes are cut out like a 360 one's",
          preview.eye_box("eq180tb", 100, 200, "right") == (0, 100, 100, 200) and preview.eye_box("eq180sbs", 200, 100, "left") == (0, 0, 100, 100), "")
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        bands().save(td / "sph.png")
        r = to180.convert(td / "sph.png", td / "front.png", yaw=90, size=240)
        out = Image.open(td / "front.png").convert("RGB")
        # yaw 90: straight ahead is 90 degrees right of the file's middle, which is where band 9 begins; the left edge is 0 degrees
        # (band 6) and the right edge 180 (band 11)
        check("180: the converter keeps the front half, turned by --yaw", r["layout"] == "eq180" and out.size == (240, 240)
              and near(out.getpixel((2, 120)), band(6)) and near(out.getpixel((237, 120)), band(11)) and near(out.getpixel((150, 120)), band(9)),
              (out.size, out.getpixel((2, 120)), out.getpixel((237, 120))))
        pair = Image.new("RGB", (480, 480))
        pair.paste(bands().resize((480, 240)), (0, 0))
        pair.paste(bands().resize((480, 240)), (0, 240))
        pair.save(td / "pair.png")
        r = to180.convert(td / "pair.png", td / "pair180.png", size=100)
        check("180: a stacked stereo pair comes out as a stacked pair of squares", r["layout"] == "eq180tb" and Image.open(td / "pair180.png").size == (100, 200), r)
        check("180: the metadata marks the front half of a sphere (a quarter of the width cropped off each side)",
              stereo3d._sv3d(180)[-8:] == b"\x40\x00\x00\x00\x40\x00\x00\x00" and stereo3d._sv3d()[-8:] == bytes(8), "")
        # a file that already is 180 (VR180) is only scaled down, never up, and never turned
        vr = Image.new("RGB", (800, 400), (200, 30, 30))
        vr.save(td / "vr.png")
        r = to180.convert(td / "vr.png", td / "vr_small.png", resize=True, size=100)
        r2 = to180.convert(td / "vr.png", td / "vr_same.png", resize=True)
        try:
            to180.convert(td / "vr.png", td / "vr_bad.png", yaw=10, resize=True)
            turned = True
        except ValueError:
            turned = False
        check("180: --resize scales a side-by-side VR180 file down to --size per eye, never up, and doesn't turn it",
              r["layout"] == "eq180sbs" and Image.open(td / "vr_small.png").size == (200, 100)
              and Image.open(td / "vr_same.png").size == (800, 400) and not turned and to180.guess_stereo_180(400, 400) == "mono"
              and to180.guess_stereo_180(400, 800) == "tb", (r, r2))
        # the preview draws a 180 picture in the middle of the view and nothing behind it
        sq = Image.new("RGB", (400, 400))
        sq.paste((255, 0, 0), (0, 0, 200, 400))
        sq.paste((0, 0, 255), (200, 0, 400, 400))
        rr = preview.Renderer({}, (160, 90))
        rr.view = (0, 0)
        ahead = rr._equirect(sq, {"layout": "eq180"})[0]
        rr.view = (150, 0)
        behind = rr._equirect(sq, {"layout": "eq180"})[0]
        rr.view = (-40, 0)
        left = rr._equirect(sq, {"layout": "eq180"})[0]
        check("180: the preview shows the picture ahead (its left half on the left), and black behind",
              ahead[45, 70, 0] > 0.9 and ahead[45, 90, 2] > 0.9 and behind.max() < 0.01 and left[45, 80, 0] > 0.9,
              (ahead[45, 70], ahead[45, 90], behind.max(), left[45, 80]))
        edge = preview.half_edge(100)
        check("180: the edges fade out", edge[0] < 0.05 and edge[-1] < 0.05 and edge[50] == 1.0 and edge[1] < edge[4] < 1.0, (edge[0], edge[1], edge[4]))
