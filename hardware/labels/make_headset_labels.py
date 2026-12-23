#!/usr/bin/env python3
"""Print sheet of KatCorp labels to cover the maker's name on a headset's front.

Each label is the KatCorp logo (docs/images/katcorp_logo.png) on black with a
black margin, so the old lettering is hidden even if the label is a bit off.
Print at 100% (no "fit to page") on matte sticker paper, then cut along the
crop marks. Writes headset_labels.pdf and a preview PNG next to this script.

    python3 hardware/labels/make_headset_labels.py [--width 90 --height 30]
        [--logo-width 84] [--page letter|a4] [--margin 10] [--gap 4]

Sizes are in millimetres. Measure the old text on the headset and make the
label about 10 mm wider and 6 mm taller than it.
"""
import argparse
import os

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
LOGO = os.path.join(HERE, "..", "..", "docs", "images", "katcorp_logo.png")
PAGES = {"letter": (215.9, 279.4), "a4": (210.0, 297.0)}
DPI = 300


def px(mm):
    return round(mm / 25.4 * DPI)


def label(width, height, logo_width, radius):
    """One label, at 4x for smooth corners, then scaled down"""
    k = 4
    w, h = px(width) * k, px(height) * k
    shape = Image.new("L", (w, h), 0)
    ImageDraw.Draw(shape).rounded_rectangle([0, 0, w - 1, h - 1], radius=px(radius) * k, fill=255)
    logo = Image.open(LOGO).convert("RGBA")
    lw = px(logo_width) * k
    logo = logo.resize((lw, round(lw * logo.height / logo.width)), Image.LANCZOS)
    base = Image.new("RGBA", (w, h), (8, 6, 10, 255))   # the logo plate's own black
    base.alpha_composite(logo, ((w - logo.width) // 2, (h - logo.height) // 2))
    base.putalpha(shape)
    return base.resize((w // k, h // k), Image.LANCZOS)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--width", type=float, default=90)
    ap.add_argument("--height", type=float, default=30)
    ap.add_argument("--logo-width", type=float, default=84)
    ap.add_argument("--radius", type=float, default=3)
    ap.add_argument("--page", choices=PAGES, default="letter")
    ap.add_argument("--margin", type=float, default=10)
    ap.add_argument("--gap", type=float, default=4)
    a = ap.parse_args()

    pw, ph = PAGES[a.page]
    cols = int((pw - 2 * a.margin + a.gap) // (a.width + a.gap))
    rows = int((ph - 2 * a.margin + a.gap) // (a.height + a.gap))
    if cols < 1 or rows < 1:
        raise SystemExit("The label does not fit on the page")
    page = Image.new("RGB", (px(pw), px(ph)), "white")
    draw = ImageDraw.Draw(page)
    one = label(a.width, a.height, a.logo_width, a.radius)
    # Centre the grid on the page
    gx = (pw - (cols * a.width + (cols - 1) * a.gap)) / 2
    gy = (ph - (rows * a.height + (rows - 1) * a.gap)) / 2
    off, mark = 0.8, 2.0
    for r in range(rows):
        for c in range(cols):
            x, y = gx + c * (a.width + a.gap), gy + r * (a.height + a.gap)
            page.paste(one, (px(x), px(y)), one)
            for cx, sx in ((x, -1), (x + a.width, 1)):
                for cy, sy in ((y, -1), (y + a.height, 1)):
                    draw.line([(px(cx + sx * off), px(cy)), (px(cx + sx * (off + mark)), px(cy))], fill=(150, 150, 150), width=2)
                    draw.line([(px(cx), px(cy + sy * off)), (px(cx), px(cy + sy * (off + mark)))], fill=(150, 150, 150), width=2)
    pdf = os.path.join(HERE, "headset_labels.pdf")
    page.save(pdf, resolution=DPI)
    page.resize((page.width // 3, page.height // 3), Image.LANCZOS).save(os.path.join(HERE, "headset_labels_preview.png"))
    print(f"{cols} x {rows} = {cols * rows} labels of {a.width} x {a.height} mm on {a.page}: {pdf}")


if __name__ == "__main__":
    main()
