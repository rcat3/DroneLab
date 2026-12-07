"""Trimming a recording's videos to the part used (trim.py)."""
from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

import trim


def pic(t, name, from_s=0.0, effect="cut", s=0, **kw):
    return {"t": t, "type": "picture", "source": {"kind": "file", "file": name, "from_s": from_s, **kw},
            "transition": {"effect": effect, "s": s}}


def run(check):
    m = trim.MARGIN_S
    tl = {"events": [pic(0, "media/01-a.mp4", 20.0), {"t": 10, "type": "end"}]}
    sp = trim.spans(tl)["media/01-a.mp4"]
    check("a video's used part is from where it starts to where the recording ends",
          sp == (20.0, 30.0 + 2 * m), f"{sp}")

    tl = {"events": [pic(0, "media/01-a.mp4", 5.0), {"t": 4, "type": "video", "paused": True},
                     {"t": 8, "type": "video", "paused": False}, {"t": 9, "type": "video", "seek": 100.0},
                     {"t": 12, "type": "end"}]}
    sp = trim.spans(tl)["media/01-a.mp4"]
    check("a pause stops the clock and a seek moves it", sp[0] == 5.0 and abs(sp[1] - (103.0 + 2 * m)) < 1e-6, f"{sp}")

    tl = {"events": [pic(0, "media/01-a.mp4", 0.0, loop=True), {"t": 3, "type": "end"}]}
    check("a looping video is kept whole", trim.spans(tl)["media/01-a.mp4"] is None, "")

    tl = {"events": [pic(0, "media/01-a.mp4", 2.0), pic(10, "media/02-b.mp4", 0.0, "dissolve", 4),
                     {"t": 20, "type": "end"}]}
    sp = trim.spans(tl)
    check("the old video plays on through a dissolve", sp["media/01-a.mp4"][1] == 2.0 + 14.0 + m, f"{sp}")

    tl = {"events": [pic(0, "media/01-a.mp4", 2.0), {"t": 1, "type": "audio", "track": "music", "file": "media/01-a.mp4"},
                     {"t": 5, "type": "end"}]}
    check("a file the sound cues use is kept whole", trim.spans(tl)["media/01-a.mp4"] is None, "")

    moved = trim.shift({"events": [pic(0, "media/01-a.mp4", 20.0), {"t": 3, "type": "video", "seek": 25.0}]},
                       {"media/01-a.mp4": 18.0})["events"]
    check("a trimmed video's places move back", moved[0]["source"]["from_s"] == 2.0 and moved[1]["seek"] == 7.0, f"{moved}")

    # A story: scenes share a video; it is cut once, for the part any scene uses, and every scene moves with it
    sa = {"events": [pic(0, "media/01-a.mp4", 20.0), {"t": 10, "type": "end"}]}
    sb = {"events": [pic(0, "media/01-a.mp4", 40.0), {"t": 5, "type": "end"}]}
    sp = trim.merged_spans({"a": sa, "b": sb})["media/01-a.mp4"]
    check("story: a shared video's span covers every scene", sp[0] == 20.0 and abs(sp[1] - (45.0 + 2 * m)) < 1e-6, f"{sp}")
    sc = {"events": [{"t": 0, "type": "words", "text": "no picture"}, {"t": 3, "type": "end"}]}
    check("story: a picture a scene carries on into is kept whole",
          trim.merged_spans({"a": sa, "c": sc})["media/01-a.mp4"] is None, "")
    sp = trim.merged_spans({"a": sa, "b": sb}, {"scenes": [{"next": {"do": "goto", "scene": "b", "transition": {"effect": "dissolve", "s": 4}}}]})
    check("story: the last picture plays on through a transition",
          abs(sp["media/01-a.mp4"][1] - (45.0 + 2 * m + 4)) < 1e-6, f"{sp}")

    # The real thing: a minute of video with a keyframe every 2 seconds
    d = Path(tempfile.mkdtemp())
    src = d / "long.mp4"
    r = subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=25:duration=60",
                        "-f", "lavfi", "-i", "sine=frequency=440:duration=60", "-c:v", "libx264", "-g", "50",
                        "-keyint_min", "50", "-sc_threshold", "0", "-c:a", "aac", "-shortest", str(src)],
                       capture_output=True)
    if r.returncode != 0:
        check("ffmpeg makes a test video", False, r.stderr.decode()[-200:])
        return
    tl = {"events": [pic(0, "media/01-long.mp4", 21.0), {"t": 10, "type": "end"}]}
    out = d / "work"
    out.mkdir()
    got = trim.trim_recording(tl, {"media/01-long.mp4": str(src)}, str(out))
    check("a long video is trimmed", got is not None, "")
    if not got:
        return
    tl2, media = got
    k = 20.0
    check("it starts at the keyframe before the start", tl2["events"][0]["source"]["from_s"] == 1.0,
          f"{tl2['events'][0]['source']}")
    dur = trim.duration(media["media/01-long.mp4"]) or 0
    want = (31.0 + m) - k
    check("it holds the part used and a little after", abs(dur - want) < 2.0, f"{dur:.1f}s, wanted about {want:.1f}")
    check("it's much smaller", Path(media["media/01-long.mp4"]).stat().st_size < src.stat().st_size * 0.5, "")
    whole = {"events": [pic(0, "media/01-long.mp4", 2.0), {"t": 50, "type": "end"}]}
    check("a video that's mostly used is left alone", trim.trim_recording(whole, {"media/01-long.mp4": str(src)}, str(out)) is None, "")

    sa = {"events": [pic(0, "media/01-long.mp4", 21.0), {"t": 5, "type": "end"}]}
    sb = {"events": [pic(0, "media/01-long.mp4", 41.0), {"t": 5, "type": "end"}]}
    out2 = d / "work-story"
    out2.mkdir()
    got = trim.trim_timelines({"a": sa, "b": sb}, {"media/01-long.mp4": str(src)}, str(out2))
    ok = got is not None and got[0]["a"]["events"][0]["source"]["from_s"] == 1.0 and got[0]["b"]["events"][0]["source"]["from_s"] == 21.0
    check("story: two scenes share one cut and both move back", ok, f"{got and got[0]}")

    # A video inside another recording's zip, trimmed by the command line (what the Guide's manager runs)
    import json
    import struct
    import zipfile
    z = d / "other.hivesight"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_STORED) as zf:
        zf.writestr("timeline.json", "{}")
        zf.write(src, "media/01-long.mp4")
        zi = zf.getinfo("media/01-long.mp4")
    with open(z, "rb") as f:
        f.seek(zi.header_offset + 26)
        n, x = struct.unpack("<HH", f.read(4))
    off = zi.header_offset + 30 + n + x
    work = d / "w2"
    work.mkdir()
    job = d / "job.json"
    job.write_text(json.dumps({"timeline": tl, "media": {"media/01-long.mp4": [str(z), off, zi.file_size]},
                               "workdir": str(work)}))
    r = subprocess.run(["python3", str(Path(trim.__file__)), str(job)], capture_output=True, text=True)
    lines = [json.loads(x) for x in r.stdout.splitlines() if x.strip()]
    res = lines[-1].get("result") if lines else None
    check("a video inside a zip is trimmed through the command line",
          r.returncode == 0 and res is not None and "media/01-long.mp4" in res["media"]
          and res["timeline"]["events"][0]["source"]["from_s"] == 1.0
          and any("progress" in x for x in lines), f"{r.stderr[-200:]} {lines[-1:]}")
