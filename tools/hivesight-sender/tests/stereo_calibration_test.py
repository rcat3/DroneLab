"""The stereo camera's eye alignment (stereo_calibration.py, switcher.arrange): a side-by-side frame whose
right eye sits 20 pixels low and 4 to the side is put through the sender's own pipeline text with the
calibration's windows, and the two eyes that come out must line up. Needs GStreamer (gi), numpy."""
from __future__ import annotations

import json
import tempfile
from pathlib import Path

import numpy as np

import stereo_calibration as SC

CAL = {"version": 1, "usb_id": "32e4:0035", "name": "test", "frame": [2560, 720],
       "shift": {"left": [2.0, 10.0], "right": [-2.0, -10.0]}}


def scene(w, h, seed=3):
    """Random coloured blocks, so any shift shows up as a difference."""
    rng = np.random.default_rng(seed)
    small = rng.integers(0, 256, (h // 8, w // 8), dtype=np.uint8)
    return np.kron(small, np.ones((8, 8), np.uint8))


def frame(dx=4, dy=20):
    """An SBS frame (I420 luma plus flat chroma): the right eye sees the same scene [dx], [dy] further over."""
    big = scene(1280 + 64, 720 + 64)
    left = big[32:32 + 720, 32:32 + 1280]
    right = big[32 - dy:32 - dy + 720, 32 - dx:32 - dx + 1280]
    y = np.hstack([left, right])
    return y.tobytes() + bytes([128]) * (2560 * 720 // 2)


def through_arrange(windows):
    import gi
    gi.require_version("Gst", "1.0")
    from gi.repository import Gst
    import switcher
    Gst.init(None)
    desc = ("appsrc name=src format=time caps=video/x-raw,format=I420,width=2560,height=720,framerate=30/1 ! "
            + switcher.arrange("sbs", 2560, 720, windows) + "appsink name=vsink sync=false")
    pipe = Gst.parse_launch(desc)
    src, sink = pipe.get_by_name("src"), pipe.get_by_name("vsink")
    pipe.set_state(Gst.State.PLAYING)
    data = frame()
    out = None
    for i in range(4):
        buf = Gst.Buffer.new_wrapped(data)
        buf.pts, buf.duration = i * Gst.SECOND // 30, Gst.SECOND // 30
        src.emit("push-buffer", buf)
        s = sink.emit("try-pull-sample", Gst.SECOND)
        if s:
            ok, m = s.get_buffer().map(Gst.MapFlags.READ)
            out = np.frombuffer(m.data, np.uint8)[:2560 * 720].reshape(720, 2560).copy()
            s.get_buffer().unmap(m)
    pipe.set_state(Gst.State.NULL)
    return out


def offset(out, span):
    """How far the right eye's picture is from the left's: the (dx, dy) in -span..span with the least difference."""
    left, right = out[:, :1280].astype(int), out[:, 1280:].astype(int)
    c = (slice(120, 600), slice(160, 1120))
    best = min(((np.abs(left[c] - np.roll(right, (dy, dx), (0, 1))[c]).mean(), dx, dy)
                for dy in range(-span, span + 1) for dx in range(-span, span + 1)))
    return best[1], best[2], best[0]


def run(check):
    w = SC.windows(CAL, 2560, 720)
    check("a calibration gives two windows of one size, inside their eyes",
          w is not None and w[0][2:] == w[1][2:] and 0 <= w[0][0] and w[0][0] + w[0][2] <= 1280
          and 1280 <= w[1][0] and w[1][0] + w[1][2] <= 2560 and w[0][1] + w[0][3] <= 720 and w[1][1] + w[1][3] <= 720, f"{w}")
    check("the windows keep the eye's shape and lose only about 3 % of it",
          abs(w[0][2] / w[0][3] - 16 / 9) < 0.02 and 0.95 < w[0][3] / 720 < 0.99, f"{w[0][2:]}")
    check("the right eye's window sits 20 pixels above the left's, 4 to the side",
          (w[0][1] - w[1][1], (w[0][0]) - (w[1][0] - 1280)) == (-20, -4) or (w[1][1] - w[0][1], (w[1][0] - 1280) - w[0][0]) == (20, 4),
          f"{w}")
    check("another camera mode, or no shift, leaves the picture alone",
          SC.windows(CAL, 1920, 1080) is None and SC.windows(None, 2560, 720) is None
          and SC.windows({**CAL, "shift": {"left": [0, 0], "right": [0, 0]}}, 2560, 720) is None, "")
    check("a calibration that isn't one is refused", not SC.valid({"version": 1}) and not SC.valid({**CAL, "version": 9})
          and not SC.valid({**CAL, "shift": {"left": [1], "right": [1, 2]}}), "")

    with tempfile.TemporaryDirectory() as d:
        (Path(d) / "other.json").write_text(json.dumps({**CAL, "usb_id": "1234:5678"}))
        (Path(d) / "broken.json").write_text("{")
        (Path(d) / "mine.json").write_text(json.dumps(CAL))
        real = SC.usb_id
        try:
            SC.usb_id = lambda dev: "32e4:0035" if dev == "/dev/video9" else None
            found = SC.load("/dev/video9", Path(d))
            check("the calibration for a camera is found by its USB id, past files that aren't its own",
                  found is not None and found["usb_id"] == "32e4:0035" and found["file"].endswith("mine.json"), f"{found}")
            check("a camera without one, or that isn't USB, gets none", SC.load("/dev/video3", Path(d)) is None, "")
        finally:
            SC.usb_id = real

    try:
        import gi  # noqa: F401
    except ImportError:
        return
    before = through_arrange(None)
    dx0, dy0, _ = offset(before, 24)
    check("(the test frame's right eye is out as built)", (dx0, dy0) != (0, 0) and abs(dy0) >= 18, f"{dx0},{dy0}")
    after = through_arrange(w)
    dx, dy, err = offset(after, 4)
    check("through the sender's pipeline the corrected eyes line up", (dx, dy) == (0, 0), f"off by {dx},{dy} (error {err:.1f})")
