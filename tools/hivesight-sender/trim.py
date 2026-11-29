"""Keeping only the part of each video that a recording uses.

A recording points at the whole video file it was made from (`from_s`, pauses and seeks say which part
played). Saved as it is, 20 seconds of a long film costs the whole film. Here the part used is cut out with
a stream copy (no re-encoding, so it takes seconds and loses nothing), starting at the keyframe before it, and
the cues are moved to match. A trimmed video can't be made longer afterwards: that's the choice made at saving.
"""
from __future__ import annotations

import copy
import logging
import subprocess
from pathlib import Path

log = logging.getLogger("hivesight.trim")

MARGIN_S = 1.5        # kept after the last moment a video is used (the decoder runs a little ahead)
WORTH_IT = 0.8        # only trimmed if what's used is less than this part of the video
LOOK_BACK_S = 120.0   # how far before the start to look for a keyframe


def spans(timeline: dict) -> dict[str, tuple[float, float] | None]:
    """For each video file the picture cues play: the (first, last) second of it that is used, or None if all
    of it must stay (it loops, or it's a file the timeline uses another way)."""
    out: dict[str, tuple[float, float] | None] = {}
    cur: dict | None = None
    events = timeline.get("events", [])
    end_t = max([float(e.get("t", 0)) for e in events] or [0.0])

    def widen(name: str, lo: float, hi: float) -> None:
        if name in out and out[name] is None:
            return
        a, b = out.get(name) or (lo, hi)
        out[name] = (min(a, lo), max(b, hi))

    def advance(t: float) -> None:
        if cur is None:
            return
        if not cur["paused"] and t > cur["last"]:
            cur["pos"] += t - cur["last"]
        cur["last"] = max(cur["last"], t)
        widen(cur["name"], cur["pos"], cur["pos"])

    for e in events:
        t = float(e.get("t", 0))
        kind = e.get("type")
        if kind == "picture":
            tr = e.get("transition") or {}
            advance(t + float(tr.get("s", 0)))   # the old one plays on through the fade or dissolve
            src = e.get("source") or {}
            if src.get("kind") == "file":
                name = src["file"]
                start = float(src.get("from_s", 0))
                cur = {"name": name, "pos": start, "last": t, "paused": False}
                widen(name, start, start)
                if src.get("loop"):
                    out[name] = None
            else:
                cur = None
        elif kind == "video" and cur is not None:
            advance(t)
            if "seek" in e:
                cur["pos"] = float(e["seek"])
                widen(cur["name"], cur["pos"], cur["pos"])
            if "paused" in e:
                cur["paused"] = bool(e["paused"])
    advance(end_t + MARGIN_S)
    # A file the sound cues also play (not a video's own sound) is left whole
    for e in events:
        if e.get("type") == "audio" and e.get("file") in out:
            out[e["file"]] = None
    return {k: (None if v is None else (v[0], v[1] + MARGIN_S)) for k, v in out.items()}


def _run(args: list[str], timeout: float) -> str | None:
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError) as e:
        log.warning("%s failed: %s", args[0], e)
        return None
    if r.returncode != 0:
        log.warning("%s failed: %s", args[0], r.stderr.strip()[-300:])
        return None
    return r.stdout


def duration(path: str) -> float | None:
    out = _run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path], 60)
    try:
        return float(out.strip()) if out else None
    except ValueError:
        return None


def keyframe_before(path: str, t: float) -> float | None:
    """The time of the last video keyframe at or before [t]."""
    lo = max(0.0, t - LOOK_BACK_S)
    out = _run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", f"{lo:.3f}%{t + 0.05:.3f}",
                "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", path], 120)
    best = None
    for line in (out or "").splitlines():
        parts = line.split(",")
        if len(parts) >= 2 and "K" in parts[1]:
            try:
                k = float(parts[0])
            except ValueError:
                continue
            if k <= t + 0.001:
                best = k if best is None else max(best, k)
    return best


def cut(src: str, dest: str, start: float, length: float) -> bool:
    """A stream copy of [length] seconds from [start] (a keyframe): first video, first sound."""
    out = _run(["ffmpeg", "-v", "error", "-y", "-ss", f"{start:.3f}", "-i", src, "-t", f"{length:.3f}",
                "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy", "-sn", "-dn", "-avoid_negative_ts", "make_zero", dest],
               1800)
    return out is not None and Path(dest).is_file() and Path(dest).stat().st_size > 0


def shift(timeline: dict, starts: dict[str, float]) -> dict:
    """The timeline with each trimmed video's places moved back by where its copy begins."""
    tl = copy.deepcopy(timeline)
    cur = None
    for e in tl.get("events", []):
        if e.get("type") == "picture":
            src = e.get("source") or {}
            cur = src.get("file") if src.get("kind") == "file" else None
            if cur in starts:
                src["from_s"] = round(max(0.0, float(src.get("from_s", 0)) - starts[cur]), 3)
        elif e.get("type") == "video" and "seek" in e and cur in starts:
            e["seek"] = round(max(0.0, float(e["seek"]) - starts[cur]), 3)
    return tl


def source_url(src, workdir: str, name: str) -> str:
    """What ffmpeg reads a video from: a plain path, or, for a video inside another recording's zip
    ((path, offset, size)), ffmpeg's subfile protocol, so nothing is unpacked first."""
    if isinstance(src, str):
        return src
    path, offset, size = src
    if offset == 0 and size == Path(path).stat().st_size:
        return path
    if any(c in path for c in ",:|"):
        # the protocol's own punctuation: copy the piece out instead
        out = Path(workdir) / ("part-" + Path(name).name)
        with open(path, "rb") as f, open(out, "wb") as o:
            f.seek(offset)
            left = size
            while left > 0:
                chunk = f.read(min(left, 1 << 20))
                if not chunk:
                    break
                o.write(chunk)
                left -= len(chunk)
        return str(out)
    return f"subfile,,start,{offset},end,{offset + size},,:{path}"


def trim_recording(timeline: dict, media: dict, workdir: str, progress=None):
    """The timeline and media with the videos cut down to what's used, the copies made in [workdir]; None if
    nothing would be saved (or ffmpeg isn't there). A [media] value is a path, or (path, offset, size) for a
    video inside a recording's zip; the result maps each trimmed name to its new path (the rest are as given).
    [progress](text, done, of) is told as it goes."""
    starts: dict[str, float] = {}
    new_media = dict(media)
    todo = [(n, u) for n, u in spans(timeline).items() if u is not None and n in media]
    for i, (name, used) in enumerate(todo):
        if progress:
            progress(f"Cutting video {i + 1} of {len(todo)}", i, len(todo))
        src = media[name]
        url = source_url(src, workdir, name)
        full = Path(src).stat().st_size if isinstance(src, str) else src[2]
        total = duration(url)
        if total is None or total <= 0 or (used[1] - used[0]) >= WORTH_IT * total:
            continue
        k = keyframe_before(url, used[0])
        if k is None:
            continue
        end = min(total, used[1])
        dest = str(Path(workdir) / (Path(name).name))
        if not cut(url, dest, k, end - k):
            continue
        if Path(dest).stat().st_size >= full * WORTH_IT:
            continue
        starts[name] = k
        new_media[name] = dest
    if not starts:
        return None
    return shift(timeline, starts), new_media


def main(argv: list[str]) -> int:
    """`trim.py JOB.json`: the job is {timeline, media: {name: [path, offset, size]}, workdir}. Prints a line of
    JSON for each step ({"progress": text, "i": n, "of": n}) and, last, {"result": null} or
    {"result": {"timeline": ..., "media": {name: path of the trimmed copy}}}."""
    import json
    job = json.load(open(argv[1]))
    media = {n: tuple(v) for n, v in job["media"].items()}

    def say(text, i, n):
        print(json.dumps({"progress": text, "i": i, "of": n}), flush=True)

    got = trim_recording(job["timeline"], media, job["workdir"], say)
    if got is None:
        print(json.dumps({"result": None}), flush=True)
    else:
        tl, out = got
        print(json.dumps({"result": {"timeline": tl, "media": {n: p for n, p in out.items() if isinstance(p, str)
                                                              and n in job["media"] and p != job["media"][n][0]}}}),
              flush=True)
    return 0


if __name__ == "__main__":
    import sys
    raise SystemExit(main(sys.argv))
