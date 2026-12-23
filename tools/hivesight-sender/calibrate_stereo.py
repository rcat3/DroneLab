#!/usr/bin/env python3
"""Measures how far a stereo camera's two eyes are out of line, so the sender can line them up
(stereo_calibration.py). Needs OpenCV (Debian, Ubuntu: `sudo apt install python3-opencv`) and a printed
checkerboard: tools/hivesight-sender/checkerboard/ has one to print at 100 % on US Letter or A4, 10 x 7
squares of 25 mm (9 x 6 inner corners). Stick it flat on something stiff, and measure the 100 mm bar
printed under it: if it's not 100 mm, pass the real size of a square with --square-mm.

    calibrate_stereo.py capture POSES_DIR --device /dev/v4l/by-id/...-video-index0
    calibrate_stereo.py solve POSES_DIR [--square-mm 25.125] [--skip pose_17.png] [--install]
    calibrate_stereo.py verify POSES_DIR

capture: opens a window with the camera's picture, and keeps a frame each time the board is seen in both
  eyes, held still and sharp, in a pose unlike those already kept (a shutter sound each time, and a chime at
  the end). Move the board about: near and far, tilted every way, and towards the edges of the picture.
  About 20 poses. The poses and the camera's USB id are saved in POSES_DIR.
solve: finds the corners in the saved poses, solves each lens and the pair, and works out how far each eye's
  picture has to move to line up with the other's. With --install the result goes where the sender looks for
  it; without, it's saved in POSES_DIR as stereo_calibration.json. A pose with a badly found corner is named
  (its error is far above the rest): leave it out with --skip and solve again.
verify: applies the correction the way the sender will to the corners of every saved pose, and says how far
  apart vertically the two eyes' corners are, before and after. What's left is mostly the lenses' distortion,
  which shows for a board that's near the camera and off to the side, where it sits at different distances
  from the middle of each lens; it isn't a fault. For things further off it's small."""
from __future__ import annotations

import argparse
import datetime
import glob
import json
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import stereo_calibration  # noqa: E402

try:
    import cv2
    import numpy as np
except ImportError:
    sys.exit("This needs OpenCV: sudo apt install python3-opencv")

PATTERN = (9, 6)
SHUTTER = "/usr/share/sounds/freedesktop/stereo/camera-shutter.oga"
CHIME = "/usr/share/sounds/freedesktop/stereo/complete.oga"
CRITERIA = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 60, 1e-4)


# ------------------------------------------------------------------ corners
def find(gray):
    """The checkerboard's inner corners in an eye's picture, to a fraction of a pixel, or None."""
    ok, c = cv2.findChessboardCorners(gray, PATTERN, cv2.CALIB_CB_ADAPTIVE_THRESH | cv2.CALIB_CB_NORMALIZE_IMAGE)
    if not ok:
        return None
    return cv2.cornerSubPix(gray, c, (11, 11), (-1, -1), CRITERIA).reshape(-1, 2)


def same_order(a, b):
    """Both eyes must list the corners the same way round, or the pairs are wrong."""
    return (a[-1, 0] - a[0, 0]) * (b[-1, 0] - b[0, 0]) > 0 and (a[-1, 1] - a[0, 1]) * (b[-1, 1] - b[0, 1]) > 0


def corrupt(im):
    """A frame the camera sent part of: the missing part decodes green."""
    b, g, r = [im[:, :, i].astype(np.int16) for i in range(3)]
    return ((g - (b + r) // 2) > 60).mean() > 0.002


def usb_id_of(device):
    return stereo_calibration.usb_id(device)


# ------------------------------------------------------------------ capture
def descriptor(pts):
    """Where the board is, how big, and how tilted (perspective)."""
    g = pts.reshape(PATTERN[1], PATTERN[0], 2)
    cx, cy = pts.mean(axis=0)
    size = np.sqrt(cv2.contourArea(cv2.convexHull(pts.astype(np.float32))))
    top = np.linalg.norm(g[0, -1] - g[0, 0])
    bot = np.linalg.norm(g[-1, -1] - g[-1, 0])
    left = np.linalg.norm(g[-1, 0] - g[0, 0])
    right = np.linalg.norm(g[-1, -1] - g[0, -1])
    return np.array([cx, cy, size, (top - bot) / (top + bot), (left - right) / (left + right)])


def new_pose(d, kept):
    return all(abs(d[0] - k[0]) >= 90 or abs(d[1] - k[1]) >= 70 or abs(np.log(d[2] / k[2])) >= 0.2
               or abs(d[3] - k[3]) >= 0.05 or abs(d[4] - k[4]) >= 0.05 for k in kept)


def sharpness(gray, pts):
    x0, y0 = pts.min(axis=0).astype(int)
    x1, y1 = pts.max(axis=0).astype(int)
    return cv2.Laplacian(gray[max(y0, 0):y1, max(x0, 0):x1], cv2.CV_64F).var()


def play(path):
    if os.path.exists(path):
        subprocess.Popen(["pw-play", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def capture(a):
    out = Path(a.dir)
    out.mkdir(parents=True, exist_ok=True)
    W, H = a.width, a.height
    cap = cv2.VideoCapture(a.device, cv2.CAP_V4L2)
    cap.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*"MJPG"))
    cap.set(cv2.CAP_PROP_FRAME_WIDTH, W)
    cap.set(cv2.CAP_PROP_FRAME_HEIGHT, H)
    cap.set(cv2.CAP_PROP_FPS, 60)      # this camera drops part of some frames at 30, and none at 60
    if not cap.isOpened():
        sys.exit("can't open the camera")
    (out / "camera.json").write_text(json.dumps({"device": a.device, "usb_id": usb_id_of(a.device), "frame": [W, H]}))
    os.environ.setdefault("QT_QPA_PLATFORM", "xcb")
    cv2.namedWindow("Stereo calibration", cv2.WINDOW_NORMAL)
    cv2.resizeWindow("Stereo calibration", 1800, int(1800 * H / W) + 1)
    print(f"Hold the board in view and move it between poses: {a.poses} wanted, {a.seconds:.0f} s. "
          "Press q or Esc in the window to stop.", flush=True)
    half = W // 2
    kept, prev, still, bad = [], None, 0, 0
    t0 = last_try = last_seen = flash_until = 0.0
    t0 = time.time()
    pl = pr = None
    status = "looking for the board"
    stop = False
    while len(kept) < a.poses and time.time() - t0 < a.seconds and not stop:
        ok, im = cap.read()
        if not ok or im.shape[1] != W:
            continue
        now = time.time()
        if now - last_try >= 0.25:                  # about four looks a second
            last_try = now
            if corrupt(im):
                bad += 1
                status = "bad frame, skipped"
            else:
                gray = cv2.cvtColor(im, cv2.COLOR_BGR2GRAY)
                pl, pr = find(gray[:, :half]), find(gray[:, half:])
                last_seen = now
                if pl is None or pr is None:
                    prev, still = None, 0
                    status = "board not found in " + ("both eyes" if pl is None and pr is None
                                                      else "the left eye" if pl is None else "the right eye")
                elif not same_order(pl, pr):
                    status = "corners disagree between the eyes: tilt the board less"
                else:
                    c = pl.mean(axis=0)
                    still = still + 1 if prev is not None and np.linalg.norm(c - prev) < 3 else 0
                    prev = c
                    d = descriptor(pl)
                    if still < 2:
                        status = "found: hold still"
                    elif not new_pose(d, kept):
                        status = "found, but too like a pose already kept: move or tilt it"
                    elif min(sharpness(gray[:, :half], pl), sharpness(gray[:, half:], pr)) < 60:
                        status = "found, but blurred: hold still"
                    else:
                        kept.append(d)
                        cv2.imwrite(str(out / f"pose_{len(kept):02d}.png"), im)
                        play(SHUTTER)
                        flash_until, still, status = now + 0.5, 0, "kept"
                        print(f"kept {len(kept):2d}/{a.poses}  board at x={d[0]:4.0f} y={d[1]:3.0f}", flush=True)
        vis = im.copy()
        if now - last_seen < 0.6:
            for off, pts in ((0, pl), (half, pr)):
                if pts is not None:
                    cv2.drawChessboardCorners(vis[:, off:off + half], PATTERN, pts.reshape(-1, 1, 2), True)
        for k in kept:                              # where the board has been, in the left eye
            cv2.circle(vis, (int(k[0]), int(k[1])), 14, (255, 120, 0), -1)
        if now < flash_until:
            cv2.rectangle(vis, (0, 0), (W - 1, H - 1), (0, 255, 0), 24)
        cv2.rectangle(vis, (0, 0), (W, 56), (0, 0, 0), -1)
        cv2.putText(vis, f"{len(kept)}/{a.poses} kept   " + ("KEPT!" if now < flash_until else status), (16, 40),
                    cv2.FONT_HERSHEY_SIMPLEX, 1.3, (255, 255, 255), 3, cv2.LINE_AA)
        cv2.imshow("Stereo calibration", vis)
        if cv2.waitKey(1) & 0xFF in (27, ord("q")):
            stop = True
    print(f"Done: {len(kept)} poses kept, {bad} corrupt frames skipped.", flush=True)
    play(CHIME)
    cv2.waitKey(1200)
    cv2.destroyAllWindows()
    time.sleep(1.0)


# -------------------------------------------------------------------- solve
def load_poses(d, skip=()):
    info = json.loads((Path(d) / "camera.json").read_text())
    W, H = info["frame"]
    half = W // 2
    left, right, names = [], [], []
    for f in sorted(glob.glob(str(Path(d) / "pose_*.png"))):
        if os.path.basename(f) in skip:
            continue
        gray = cv2.cvtColor(cv2.imread(f), cv2.COLOR_BGR2GRAY)
        a, b = find(gray[:, :half]), find(gray[:, half:])
        if a is None or b is None:
            print("no board found in", f)
            continue
        left.append(a)
        right.append(b)
        names.append(os.path.basename(f))
    return info, left, right, names


def eye_shifts(k_left, k_right, rot, size, trim=0.1):
    """How far each eye's picture moves to line up with the other's: the right eye's picture is put into
    the left camera's orientation (p_left = K_left R^T K_right^-1 p_right), and the shift is the mean of
    where its points land, over the middle of the eye. Half of it is given to each eye, so the two are
    cropped alike. Returns the left and right shifts, and the error left over when it's a plain shift (roll
    and the rest)."""
    w, h = size
    homography = k_left @ rot.T @ np.linalg.inv(k_right)
    xs, ys = np.meshgrid(np.linspace(trim * w, (1 - trim) * w, 9), np.linspace(trim * h, (1 - trim) * h, 7))
    p = np.stack([xs.ravel(), ys.ravel(), np.ones(xs.size)])
    q = homography @ p
    d = (q[:2] / q[2] - p[:2]).T
    mean = d.mean(axis=0)
    left_over = float(np.sqrt(((d - mean) ** 2).sum(axis=1).mean()))
    return (-mean / 2).tolist(), (mean / 2).tolist(), left_over


def solve(a):
    info, left, right, names = load_poses(a.dir, a.skip)
    W, H = info["frame"]
    size = (W // 2, H)
    if len(names) < 8:
        sys.exit(f"only {len(names)} usable poses: need at least 8, and about 20 is better")
    sq = a.square_mm
    obj = np.zeros((PATTERN[0] * PATTERN[1], 3), np.float32)
    obj[:, :2] = np.mgrid[0:PATTERN[0], 0:PATTERN[1]].T.reshape(-1, 2) * sq
    objs = [obj] * len(names)
    flags = cv2.CALIB_FIX_K3                    # the poses are mostly near the middle: keep the lens model small
    r1, k1, d1, _, _ = cv2.calibrateCamera(objs, left, size, None, None, flags=flags, criteria=CRITERIA)
    r2, k2, d2, _, _ = cv2.calibrateCamera(objs, right, size, None, None, flags=flags, criteria=CRITERIA)
    rms, k1, d1, k2, d2, rot, trans, _, _, _, _, per_view = cv2.stereoCalibrateExtended(
        objs, left, right, k1, d1, k2, d2, size, np.eye(3), np.zeros((3, 1)),
        flags=cv2.CALIB_FIX_INTRINSIC, criteria=CRITERIA)
    worst = per_view.max(axis=1)
    for name, err in zip(names, worst):
        if err > 3 * float(np.median(worst)) and err > 1.0:
            print(f"  {name} fits badly ({err:.2f} px against a typical {np.median(worst):.2f}): a corner may be "
                  f"misplaced; try --skip {name}")
    shift_l, shift_r, leftover = eye_shifts(k1, k2, rot, size)
    angles = np.degrees(cv2.Rodrigues(rot)[0].ravel())
    baseline = float(np.linalg.norm(trans))
    print(f"{len(names)} poses.  Reprojection error: left {r1:.2f} px, right {r2:.2f} px, pair {rms:.2f} px")
    print(f"Lens centres (px): left ({k1[0, 2]:.1f}, {k1[1, 2]:.1f}), right ({k2[0, 2]:.1f}, {k2[1, 2]:.1f})")
    print(f"Baseline {baseline:.1f} mm; the right lens points {angles[0]:+.2f} deg pitch, {angles[1]:+.2f} deg yaw, "
          f"{angles[2]:+.2f} deg roll from the left's")
    print(f"Left eye moves {shift_l[0]:+.1f}, {shift_l[1]:+.1f} px; right eye {shift_r[0]:+.1f}, {shift_r[1]:+.1f} px "
          f"(error left over by a plain shift: {leftover:.2f} px)")
    cal = {"version": stereo_calibration.VERSION, "usb_id": info.get("usb_id") or a.usb_id, "name": a.name,
           "frame": [W, H], "shift": {"left": [round(v, 2) for v in shift_l], "right": [round(v, 2) for v in shift_r]},
           "calibrated": datetime.date.today().isoformat(), "poses": len(names), "square_mm": sq,
           "pair_error_px": round(float(rms), 3), "left_over_px": round(leftover, 3),
           "baseline_mm": round(baseline, 2), "rotation_deg": [round(float(v), 3) for v in angles]}
    if not cal["usb_id"]:
        sys.exit("don't know the camera's USB id: pass --usb-id")
    (Path(a.dir) / "stereo_calibration.json").write_text(json.dumps(cal, indent=1))
    if a.install:
        folder = stereo_calibration.directory()
        folder.mkdir(parents=True, exist_ok=True)
        target = folder / f"{cal['usb_id'].replace(':', '-')}.json"
        target.write_text(json.dumps(cal, indent=1))
        print("Installed:", target)
    else:
        print("Saved in", Path(a.dir) / "stereo_calibration.json", "(add --install to use it)")


# ------------------------------------------------------------------- verify
def verify(a):
    cal = json.loads((Path(a.dir) / "stereo_calibration.json").read_text())
    info, left, right, names = load_poses(a.dir)
    W, H = info["frame"]
    wins = stereo_calibration.windows(cal, W, H)
    if wins is None:
        sys.exit("the calibration doesn't change anything at this size")
    half = W // 2
    (lx, ly, cw, ch), (rx, ry, _, _) = wins
    rx -= half                                       # inside the right eye
    sx, sy = half / cw, H / ch                       # the window is stretched to fill the eye
    print(f"windows {cw}x{ch}: left ({lx}, {ly}), right ({rx}, {ry}); magnified {sx:.3f} x {sy:.3f}")
    before, after = [], []
    for name, pl, pr in zip(names, left, right):
        b = pl[:, 1] - pr[:, 1]
        al = (pl - [lx, ly]) * [sx, sy]
        ar = (pr - [rx, ry]) * [sx, sy]
        c = al[:, 1] - ar[:, 1]
        before.append(b)
        after.append(c)
        print(f"  {name}: vertical difference {b.mean():+6.2f} -> {c.mean():+5.2f} px (corners vary by {c.std():.2f})")
    b, c = np.concatenate(before), np.concatenate(after)
    print(f"All poses: before {b.mean():+.2f} px, after {c.mean():+.2f} px; corners vary by {c.std():.2f} px "
          "(the lenses' distortion, which a shift can't take out)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("capture")
    c.add_argument("dir")
    c.add_argument("--device", required=True, help="V4L2 device, best the /dev/v4l/by-id/ one")
    c.add_argument("--width", type=int, default=2560, help="the camera's full frame, both eyes")
    c.add_argument("--height", type=int, default=720)
    c.add_argument("--poses", type=int, default=20)
    c.add_argument("--seconds", type=float, default=240)
    s = sub.add_parser("solve")
    s.add_argument("dir")
    s.add_argument("--square-mm", type=float, default=25.0, help="a printed square's side, as measured")
    s.add_argument("--skip", action="append", default=[], help="a pose file to leave out")
    s.add_argument("--usb-id", help="the camera's USB id (vvvv:pppp), if capture couldn't find it")
    s.add_argument("--name", default="stereo camera")
    s.add_argument("--install", action="store_true", help="put it where the sender looks for it")
    v = sub.add_parser("verify")
    v.add_argument("dir")
    a = ap.parse_args()
    {"capture": capture, "solve": solve, "verify": verify}[a.cmd](a)


if __name__ == "__main__":
    main()
