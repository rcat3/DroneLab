"""Lines up the two eyes of a stereo camera that isn't quite lined up.

The ELP stereo camera's right lens sits about 18 pixels lower on its sensor than the left, so the two
pictures disagree vertically by about 21 pixels. That's hard to look at in a headset. `calibrate_stereo.py`
measures it once, with a checkerboard, and writes a small file; this module reads the file and works out
where each eye's picture should be cut from the camera's frame (see `switcher.arrange`).

The file is JSON in `~/.config/hivesight/camera-calibration/` (or the folder named by the environment
variable HIVESIGHT_CAMERA_CALIBRATION), and is used for the camera whose USB id it names:

    {"version": 1, "usb_id": "32e4:0035", "name": "...", "frame": [2560, 720],
     "shift": {"left": [dx, dy], "right": [dx, dy]}, ...}

`frame` is the camera mode it was measured in; it's used only in that mode. `shift` is how far each eye's
picture is moved, in that eye's pixels (positive: right and down). The eyes' windows are smaller than
the eye by twice the biggest shift, so the picture is magnified by a little to fill the eye again: a shift
of about 10 pixels in 720 costs about 3 % of the field of view.

This module needs nothing but the standard library, so the sender and its tests can use it anywhere."""
from __future__ import annotations

import json
import logging
import os
from pathlib import Path

log = logging.getLogger("hivesight")

VERSION = 1


def directory() -> Path:
    env = os.environ.get("HIVESIGHT_CAMERA_CALIBRATION")
    return Path(env).expanduser() if env else Path.home() / ".config" / "hivesight" / "camera-calibration"


def usb_id(device: str) -> str | None:
    """The 'vvvv:pppp' USB id of the camera behind a /dev/video device, from sysfs; None if it isn't a USB camera."""
    try:
        node = Path(os.path.realpath(device)).name
        found = Path(os.path.realpath(f"/sys/class/video4linux/{node}/device"))
        for p in [found, *found.parents]:
            if (p / "idVendor").is_file() and (p / "idProduct").is_file():
                return f"{(p / 'idVendor').read_text().strip()}:{(p / 'idProduct').read_text().strip()}".lower()
    except OSError:
        pass
    return None


def valid(cal) -> bool:
    try:
        return (isinstance(cal, dict) and cal["version"] == VERSION and len(cal["frame"]) == 2
                and all(len(cal["shift"][eye]) == 2 for eye in ("left", "right"))
                and all(isinstance(v, (int, float)) for eye in ("left", "right") for v in cal["shift"][eye]))
    except (KeyError, TypeError):
        return False


def load(device: str, folder: Path | None = None) -> dict | None:
    """The calibration for the camera at [device], or None if there isn't one."""
    uid = usb_id(device)
    if uid is None:
        return None
    for f in sorted((folder or directory()).glob("*.json")):
        try:
            cal = json.loads(f.read_text())
        except (OSError, ValueError):
            log.warning("camera calibration %s can't be read", f)
            continue
        if valid(cal) and str(cal.get("usb_id", "")).lower() == uid:
            cal["file"] = str(f)
            return cal
    return None


def windows(cal: dict | None, w: int, h: int):
    """Where each eye's picture is cut from a w x h side-by-side camera frame, as ((x, y, w, h) left,
    (x, y, w, h) right): the same size for both, whole pixels, inside their half. None when there's no
    correction to make: no calibration, another camera mode than it was measured in, or nothing to correct."""
    if not valid(cal) or [w, h] != list(cal["frame"]):
        return None
    ew, eh = w // 2, h
    left, right = cal["shift"]["left"], cal["shift"]["right"]
    mx = max(abs(left[0]), abs(right[0]))
    my = max(abs(left[1]), abs(right[1]))
    if mx < 0.05 and my < 0.05:
        return None
    # A window smaller than the eye by the biggest shift each side (and a pixel for rounding), in the eye's shape
    zoom = max(eh / (eh - 2 * (my + 1)), ew / (ew - 2 * (mx + 1)))
    cw, ch = int(ew / zoom) // 2 * 2, int(eh / zoom) // 2 * 2
    # The picture moves by (sx, sy), so its window moves the other way. The left window is rounded to
    # a whole pixel, and the right one is put the rounded difference from it, so that what matters,
    # how far apart the eyes' pictures are, is right to half a pixel
    lx = round((ew - cw) / 2 - left[0])
    ly = round((eh - ch) / 2 - left[1])
    rx = lx + round(left[0] - right[0])
    ry = ly + round(left[1] - right[1])
    clamp = lambda v, hi: max(0, min(hi, v))      # noqa: E731
    return ((clamp(lx, ew - cw), clamp(ly, eh - ch), cw, ch),
            (ew + clamp(rx, ew - cw), clamp(ry, eh - ch), cw, ch))
