"""The recorder: what a live session's cues come to as a timeline."""
from __future__ import annotations

import asyncio
import os
import sys

import recording
from dispatcher import GUI, Dispatcher, Origin, param as P
from recorder import Recorder


def run(check):
    asyncio.run(_run(check))


async def _run(check):
    now = [0.0]
    d = Dispatcher(clock=lambda: now[0])
    state = {"fx": {"fade": 1.0}, "photic": {"on": False}, "voice": {"gain_db": 3}, "mix": {"master": 1.0}}
    shown = {2: {"type": "words", "layer": 2, "text": "already here"}}

    async def nop(msg):
        pass

    d.register("set", nop, {"path": P("string", required=True), "value": P("any", required=True)}, cue=True)
    d.register("set_many", nop, {"values": P("object", required=True)}, cue=True)
    d.register("words", nop, {"layer": P("int", required=True)}, cue=True, extra=True)
    d.register("words_clear", nop, {"layers": P("array")}, cue=True)
    d.register("take", nop, {"spec": P("object")})
    d.register("toys", nop, {"to": P("string"), "v": P("string", required=True)}, cue=True)

    async def at(t, cue, origin=GUI):
        now[0] = t
        await d.apply(cue, origin)

    now[0] = 10.0
    r = Recorder(d, state, shown)
    r.start()
    await at(11.0, {"type": "set", "path": "fx.fade", "value": 0.5})
    await at(11.02, {"type": "set", "path": "fx.fade", "value": 0.6})        # too soon after: held
    await at(11.05, {"type": "set", "path": "fx.fade", "value": 0.7})
    await at(11.5, {"type": "set", "path": "voice.gain_db", "value": 9})      # not a recorded section
    await at(12.0, {"type": "set_many", "values": {"mix.master": 0.4, "view.k1": 1.0}})
    await at(12.5, {"type": "words", "layer": 0, "text": "Hello", "size": 0.1})
    await at(13.0, {"type": "take", "spec": {"kind": "black"}})               # live only
    await at(13.5, {"type": "words_clear", "layers": [0]})
    await at(14.0, {"type": "set", "path": "photic.on", "value": True})
    now[0] = 15.0
    tl = r.stop()
    ev = tl["events"]
    paths = [(e["t"], e.get("path")) for e in ev if e["type"] == "set"]
    check("what's showing when it starts is in at 0", ev[0]["t"] == 0 and ev[0]["text"] == "already here", str(ev[0]))
    check("the start state is kept, without the sections a recording can't hold",
          tl["start"]["fx"]["fade"] == 1.0 and "voice" not in tl["start"], str(list(tl["start"])))
    check("times are from the start", (1.0, "fx.fade") in paths, str(paths))
    check("a quick run of values is thinned, and the last is kept",
          [e["value"] for e in ev if e.get("path") == "fx.fade"] == [0.5, 0.7], str(paths))
    check("set_many becomes sets of what a recording can hold",
          [e["value"] for e in ev if e.get("path") == "mix.master"] == [0.4]
          and not [e for e in ev if e.get("path") == "view.k1"], "")
    check("a voice setting isn't recorded", not [e for e in ev if e.get("path") == "voice.gain_db"], "")
    check("words are kept as sent, with their time",
          any(e["type"] == "words" and e["t"] == 2.5 and e["size"] == 0.1 for e in ev), "")
    check("a live-only command isn't recorded", not [e for e in ev if e["type"] == "take"], "")
    check("it ends where it was stopped", ev[-1] == {"t": 5.0, "type": "end"}, str(ev[-1]))
    check("events are in order", [e["t"] for e in ev] == sorted(e["t"] for e in ev), "")
    recording.check_timeline(tl)
    check("it's a timeline a recording can hold", "light_pulse" in recording.features_of(tl), "")
    check("and a Guide-page session isn't marked as scripted", not r.scripted, "")
    check("it stops listening", not d.taps and not r.on, "")

    r.start()
    await at(20.0, {"type": "set", "path": "fx.fade", "value": 0.1}, Origin("api", "bot"))
    r.stop()
    check("a recording with an API client's cues is marked scripted", r.scripted, "")

    # Pictures: what's on air at the start, each take after, files named for the recording
    state["switch"] = {"effect": "fade", "secs": 1.5}
    now[0] = 30.0
    r = Recorder(d, state, {})
    r.start({"kind": "file", "path": "/videos/a b.mp4", "layout": "sbs", "from_s": 12.0})
    now[0] = 33.0
    r.picture({"kind": "image", "path": "/pics/p.png", "layout": "mono", "fit": "fit", "zoom": 1.0, "x": 0.0, "y": 0.0})
    now[0] = 34.0
    r.picture({"kind": "file", "path": "/videos/a b.mp4", "layout": "sbs", "from_s": 0.0})
    now[0] = 35.0
    r.picture({"kind": "color", "rgb": 0xFF0000})
    state["switch"] = {"effect": "cut", "secs": 1.5}
    now[0] = 36.0
    r.picture({"kind": "black"})
    now[0] = 37.0
    tl = r.stop()
    pics = [e for e in tl["events"] if e["type"] == "picture"]
    check("the picture on air at the start is the first cue, a cut at 0",
          pics[0]["t"] == 0 and pics[0]["transition"] == {"effect": "cut", "s": 0}
          and pics[0]["source"]["file"].startswith("media/01-a_b.mp4"), str(pics[0]))
    check("later takes use the switcher's effect and time then",
          pics[1]["transition"] == {"effect": "fade", "s": 1.5} and pics[1]["t"] == 3.0, str(pics[1]))
    check("a cut stays a cut", pics[4]["transition"]["effect"] == "cut" and pics[4]["source"] == {"kind": "black"}, "")
    check("one file used twice is copied in once", list(r.media) == ["media/01-a_b.mp4", "media/02-p.png"]
          and pics[2]["source"]["file"] == pics[0]["source"]["file"], str(r.media))
    recording.check_timeline(tl)
    check("pictures are in what a recording uses",
          {"video", "images"} <= set(recording.features_of(tl)), str(recording.features_of(tl)))
    bad = {"format": 1, "events": [{"t": 0, "type": "picture", "source": {"kind": "file", "file": "../x"}}]}
    try:
        recording.check_timeline(bad)
        refused = False
    except recording.RecordingError:
        refused = True
    check("a picture can't point outside the recording", refused, "")

    # Sound: music as the player does it, and the voice when it begins
    now[0] = 40.0
    r = Recorder(d, state, {})
    r.start(None, {"path": "/m/a.mp3", "from_s": 31.5, "gain": 0.8})
    now[0] = 50.0
    r.music({"event": "play", "path": "/m/b.flac", "from_s": 0.0, "gain": 0.8, "fade_s": 4.0})
    now[0] = 52.0
    r.voice("/tmp/x/voice.opus")
    now[0] = 60.0
    r.music({"event": "stop", "fade_s": 1.5})
    now[0] = 61.0
    tl = r.stop()
    au = [e for e in tl["events"] if e["type"].startswith("audio")]
    check("music playing at the start begins it where it was",
          au[0]["t"] == 0 and au[0]["track"] == "music" and au[0]["from_s"] == 31.5 and au[0]["file"] == "media/01-a.mp3", str(au[0]))
    check("a new track records its crossfade", au[1]["fade_s"] == 4.0 and au[1]["t"] == 10.0, str(au[1]))
    check("the voice starts when its first block came", au[2]["track"] == "voice" and au[2]["t"] == 12.0
          and au[2]["file"] == "media/03-voice.opus", str(au[2]))
    check("stopping the music is recorded", au[3] == {"t": 20.0, "type": "audio_stop", "track": "music", "fade_s": 1.5}, str(au[3]))
    recording.check_timeline(tl)
    check("sound is in what a recording uses", {"music", "voice"} <= set(recording.features_of(tl)), str(recording.features_of(tl)))

    import tempfile
    from pathlib import Path

    import numpy as np
    import voicerec
    out = Path(tempfile.mkdtemp()) / "v.opus"
    vr = voicerec.VoiceRecorder(str(out))
    tone = (0.3 * np.sin(2 * np.pi * 440 * np.arange(48000) / 48000)).astype(np.float32)
    for i in range(0, 48000, 240):
        vr.push(np.repeat(tone[i:i + 240], 2).tobytes())
    ok = vr.finish()
    data = out.read_bytes()
    check("the voice is kept as an Ogg Opus file", ok and data[:4] == b"OggS" and b"OpusHead" in data[:200]
          and 3000 < len(data) < 30000, f"{len(data)} bytes for a second")

    # Toys: the commands to the first Vessel driven, as sent
    now[0] = 70.0
    r = Recorder(d, state, {})
    r.start()
    await at(71.0, {"type": "toys", "to": "v1", "v": "QQEKZAAAAA=="})
    await at(72.0, {"type": "toys", "to": "v2", "v": "QQIKZAAAAA=="})      # another Vessel: not this recording's
    await at(73.5, {"type": "toys", "to": "v1", "v": "QA=="})
    now[0] = 75.0
    tl = r.stop()
    toys = [e for e in tl["events"] if e["type"] == "toys"]
    check("the first Vessel's toy commands are recorded as sent, without who",
          [(e["t"], e["v"]) for e in toys] == [(1.0, "QQEKZAAAAA=="), (3.5, "QA==")] and all("to" not in e for e in toys), str(toys))
    recording.check_timeline(tl)
    check("toys are in what a recording uses", "toys" in recording.features_of(tl), "")

    # Pauses and seeks of the video and the music, and settings of a still and a colour
    d.register("media_seek", nop, {"pos": P("number")}, cue=True)
    d.register("music_pause", nop, {"paused": P("bool")}, cue=True)
    d.register("music_seek", nop, {"pos": P("number")}, cue=True)
    now[0] = 80.0
    r = Recorder(d, state, {})
    r.start(None, None, True)
    await at(81.0, {"type": "set", "path": "media.paused", "value": False})
    await at(82.0, {"type": "media_seek", "pos": 42.5})
    await at(83.0, {"type": "music_pause", "paused": True})
    await at(84.0, {"type": "music_seek", "pos": 10})
    await at(85.0, {"type": "set", "path": "image.zoom", "value": 2.0})
    await at(86.0, {"type": "set", "path": "color.rgb", "value": 255})
    now[0] = 90.0
    tl = r.stop()
    ev = [(e["t"], e["type"], e.get("paused", e.get("seek", e.get("path")))) for e in tl["events"] if e["type"] != "end"]
    check("the video's pauses and seeks are recorded, starting paused if it was",
          ev[:3] == [(0.0, "video", True), (1.0, "video", False), (2.0, "video", 42.5)], str(ev))
    check("the music's pause and seek are recorded", ev[3:5] == [(3.0, "audio_ctl", True), (4.0, "audio_ctl", 10.0)], str(ev))
    check("a still's zoom and a colour are settings a recording keeps", ev[5:] == [(5.0, "set", "image.zoom"), (6.0, "set", "color.rgb")], str(ev))
    recording.check_timeline(tl)
    try:
        recording.check_timeline({"format": 1, "events": [{"t": 0, "type": "video"}]})
        bad = False
    except recording.RecordingError:
        bad = True
    check("a video cue needs paused or seek", bad, "")

    # The camera kept as a clip
    import time as _time

    import clipwriter
    import gi
    gi.require_version("Gst", "1.0")
    from gi.repository import Gst
    out = Path(tempfile.mkdtemp()) / "cam.mp4"
    cw = clipwriter.ClipWriter(str(out))
    size = 2560 * 720 * 3 // 2
    for i in range(24):
        cw.push(Gst.Buffer.new_wrapped(bytes([i * 10 % 256]) * size))
        _time.sleep(0.03)
    cw.wait()
    data = out.read_bytes()
    check("the camera's clip is an MP4", data[4:8] == b"ftyp" and len(data) > 2000, f"{len(data)} bytes, {cw.frames} frames")

    # In a 360 session the frame is the sphere with the camera's eyes along its top: the clip keeps just the eyes
    import subprocess as _sp
    out360 = Path(tempfile.mkdtemp()) / "cam360.mp4"
    here = str(Path(__file__).resolve().parent.parent)
    code = (f"import sys; sys.path.insert(0, {here!r}); import switcher, clipwriter, time, gi; gi.require_version('Gst','1.0'); "
            "from gi.repository import Gst; Gst.init(None); switcher.configure_program(3840, 1920); "
            f"cw = clipwriter.ClipWriter({str(out360)!r}); n = 3840 * 1920 * 3 // 2\n"
            "for i in range(12):\n cw.push(Gst.Buffer.new_wrapped(bytes([i * 20 % 256]) * n)); time.sleep(0.05)\n"
            "cw.wait()")
    _sp.run([sys.executable, "-I", "-c", code], check=False, capture_output=True, text=True,
            env={**os.environ, "PYTHONPATH": here})
    dims = _sp.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", str(out360)],
                   capture_output=True, text=True).stdout.strip()
    check("a camera clip made in a 360 session is just the two eyes (3840x1080), not the whole sphere frame", dims == "3840,1080", dims)
