#!/usr/bin/python3
"""Makes small test recordings (.hivesight) to import on a phone.

    /usr/bin/python3 tools/hivesight-sender/make_test_recordings.py OUT_DIR

Signed with a test author (named "Test Author", a fixed key, so the same
person every time you make them). Three recordings:

  breathing    settings only: the spiral swells and fades, beats come in
  words        words typed on and cleared over a slow glow
  light pulse  the same with the light pulse in it, to try the consent step
  pictures     colours, a still and a short video (test pattern), through cuts and fades
  toys         vibration on V1 in steps, with words (a unit with a toy on V1 needed)
  story        branching: a choice on the toys connected, a marker jump, a loop and two ends
  sound        a video with its own beeps, two music tones crossfading, and a voice (tone) track
"""
from __future__ import annotations

import hashlib
import subprocess
import sys
import tempfile
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import recording

TEST_AUTHOR = Ed25519PrivateKey.from_private_bytes(hashlib.sha256(b"hivesight test author").digest())


def word(t, layer, text, **kw):
    return {"t": t, "type": "words", "layer": layer, "text": text, "fade": 2.0, **kw}


def breathing():
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          {"t": 0.0, "type": "set", "path": "beats.on", "value": True}]
    t = 2.0
    for _ in range(6):
        ev.append({"t": t, "type": "ramp", "path": "spiral.amount", "to": 0.8, "s": 4.0})
        ev.append({"t": t + 5.0, "type": "ramp", "path": "spiral.amount", "to": 0.1, "s": 5.0})
        t += 10.0
    ev.append({"t": t, "type": "end"})
    return {"start": {"spiral": {"amount": 0.0, "speed": 0.2, "arms": 3}, "beats": {"beat_hz": 6.0},
                      "mix": {"beats_vol": 0.3}}, "events": ev}


def words_glow(pulse: bool):
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          {"t": 0.0, "type": "ramp", "path": "spiral.amount", "to": 0.5, "s": 6.0},
          word(3.0, 0, "Breathe in", size=0.14, mode="still"),
          {"t": 8.0, "type": "words_clear", "layers": [0], "fade": 2.0},
          word(10.0, 0, "Breathe out", size=0.14),
          {"t": 15.0, "type": "words_clear", "layers": [0], "fade": 2.0},
          word(17.0, 1, "Let go", size=0.2, color="#ff80c0"),
          {"t": 24.0, "type": "words_clear", "fade": 3.0}]
    if pulse:
        ev.insert(2, {"t": 1.0, "type": "set", "path": "photic.on", "value": True})
        ev.append({"t": 27.0, "type": "set", "path": "photic.on", "value": False})
    ev.append({"t": 30.0, "type": "end"})
    start = {"spiral": {"amount": 0.0, "speed": 0.15}}
    if pulse:
        start["photic"] = {"hz": 8.0, "depth": 0.4, "amount": 0.2, "sync": False}
    return {"start": start, "events": ev}


def pictures(work: Path):
    """Colours, a still and a video with fades between, and their files."""
    from PIL import Image, ImageDraw
    png = work / "grid.png"
    im = Image.new("RGB", (1280, 720), (20, 20, 60))
    dr = ImageDraw.Draw(im)
    for x in range(0, 1280, 80):
        dr.line([(x, 0), (x, 720)], fill=(90, 90, 200), width=2)
    for y in range(0, 720, 80):
        dr.line([(0, y), (1280, y)], fill=(90, 90, 200), width=2)
    dr.ellipse([440, 160, 840, 560], outline=(255, 200, 0), width=12)
    im.save(png)
    mp4 = work / "balls.mp4"
    subprocess.run(["gst-launch-1.0", "-q", "videotestsrc", "num-buffers=240", "pattern=ball", "!",
                    "video/x-raw,width=1280,height=720,framerate=30/1", "!", "x264enc", "tune=zerolatency", "!",
                    "mp4mux", "!", "filesink", f"location={mp4}"], check=True)
    ev = [{"t": 0.0, "type": "picture", "source": {"kind": "color", "rgb": 0x802020}, "transition": {"effect": "cut", "s": 0}},
          {"t": 4.0, "type": "picture", "source": {"kind": "image", "file": "media/grid.png", "layout": "mono"},
           "transition": {"effect": "fade", "s": 2.0}},
          {"t": 5.0, "type": "ramp", "path": "image.zoom", "to": 2.5, "s": 3.0},
          {"t": 8.0, "type": "ramp", "path": "image.x", "to": 0.8, "s": 1.5},
          {"t": 10.0, "type": "picture", "source": {"kind": "file", "file": "media/balls.mp4", "layout": "mono", "from_s": 0.0},
           "transition": {"effect": "fade", "s": 2.0}},
          {"t": 13.0, "type": "video", "paused": True},
          {"t": 15.0, "type": "video", "paused": False},
          {"t": 17.0, "type": "video", "seek": 0.5},
          {"t": 20.0, "type": "picture", "source": {"kind": "color", "rgb": 0x204080},
           "transition": {"effect": "fade", "s": 1.0}},
          {"t": 22.0, "type": "set", "path": "color.rgb", "value": 0x40C040},
          {"t": 24.0, "type": "picture", "source": {"kind": "black"}, "transition": {"effect": "cut", "s": 0}},
          word(25.0, 0, "The end", size=0.14),
          {"t": 30.0, "type": "end"}]
    return {"start": {}, "events": ev}, {"media/grid.png": png, "media/balls.mp4": mp4}


def tone(path: Path, freq: int, seconds: int, volume: float = 0.3, wave: str = "sine"):
    subprocess.run(["gst-launch-1.0", "-q", "audiotestsrc", f"num-buffers={seconds * 100}", "samplesperbuffer=480",
                    f"freq={freq}", f"volume={volume}", f"wave={wave}", "!", "audio/x-raw,rate=48000,channels=2", "!",
                    "audioconvert", "!", "opusenc", "!", "oggmux", "!", "filesink", f"location={path}"], check=True)


def sound(work: Path):
    """A video that beeps (AAC), two music tones that crossfade, and a voice track."""
    video = work / "beeps.mp4"
    subprocess.run(["gst-launch-1.0", "-q", "videotestsrc", "num-buffers=300", "pattern=ball", "!",
                    "video/x-raw,width=1280,height=720,framerate=30/1", "!", "x264enc", "tune=zerolatency", "!", "queue", "!", "mux.",
                    "audiotestsrc", "num-buffers=500", "samplesperbuffer=960", "freq=660", "volume=0.2", "wave=square", "!",
                    "audio/x-raw,rate=48000,channels=2", "!", "avenc_aac", "!", "queue", "!", "mux.",
                    "mp4mux", "name=mux", "!", "filesink", f"location={video}"], check=True)
    a, b, v = work / "music-a.ogg", work / "music-b.ogg", work / "voice.ogg"
    tone(a, 220, 20)
    tone(b, 330, 20)
    tone(v, 880, 6, 0.25, "sine")
    ev = [{"t": 0.0, "type": "picture", "source": {"kind": "color", "rgb": 0x101030}, "transition": {"effect": "cut", "s": 0}},
          {"t": 1.0, "type": "audio", "track": "music", "file": "media/music-a.ogg", "from_s": 0, "gain": 0.5, "fade_s": 2.0},
          {"t": 4.0, "type": "audio_ctl", "track": "music", "paused": True},
          {"t": 6.0, "type": "audio_ctl", "track": "music", "paused": False},
          {"t": 8.0, "type": "audio", "track": "voice", "file": "media/voice.ogg", "from_s": 0},
          {"t": 12.0, "type": "audio", "track": "music", "file": "media/music-b.ogg", "from_s": 0, "gain": 0.5, "fade_s": 4.0},
          {"t": 18.0, "type": "picture", "source": {"kind": "file", "file": "media/beeps.mp4", "layout": "mono", "from_s": 0.0},
           "transition": {"effect": "fade", "s": 2.0}},
          {"t": 26.0, "type": "audio_stop", "track": "music", "fade_s": 3.0},
          {"t": 32.0, "type": "picture", "source": {"kind": "black"}, "transition": {"effect": "fade", "s": 2.0}},
          word(33.0, 0, "Silence", size=0.14),
          {"t": 37.0, "type": "end"}]
    return {"start": {}, "events": ev}, {"media/beeps.mp4": video, "media/music-a.ogg": a, "media/music-b.ogg": b,
                                         "media/voice.ogg": v}


def vibe(level: int, mask: int = 1, speed: int = 100) -> str:
    """An others.h Vibe set command (0x41), base64: [mask, a level for each channel in it, speed, react, no pattern]."""
    import base64
    levels = [level for c in range(6) if mask & (1 << c)]
    return base64.b64encode(bytes([0x41, mask, *levels, speed & 255, speed >> 8, 0, 0])).decode()


STOP_TOYS = "QA=="      # 0x40


def toys():
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          word(1.0, 0, "Gently", size=0.14),
          {"t": 3.0, "type": "toys", "v": vibe(4)},
          {"t": 8.0, "type": "toys", "v": vibe(10)},
          word(9.0, 0, "More", size=0.14),
          {"t": 13.0, "type": "toys", "v": STOP_TOYS},
          word(14.0, 0, "And rest", size=0.14),
          {"t": 18.0, "type": "end"}]
    return {"start": {}, "events": ev}


def story():
    """An interactive recording (a story): a choice on how many toys are connected, jumps to a marker (carrying on
    and cut), a loop, a gosub, and two Ends. Words and settings only, with one toy command (a unit with a toy on V1
    for the toys path). Returns (graph, scenes)."""
    def w(t, layer, text, **kw):
        return {"t": t, "type": "words", "layer": layer, "text": text, "fade": 1.0, **kw}

    clear = lambda t: {"t": t, "type": "words_clear", "fade": 1.0}
    go = lambda scene, **kw: {"do": "goto", "scene": scene, **kw}
    intro = [
        {"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
        {"t": 0.0, "type": "set", "path": "spiral.amount", "value": 0.3},
        {"t": 0.0, "type": "set", "path": "beats.on", "value": False},
        w(1.0, 0, "A story with two ways in.", size=0.12),
        w(4.0, 1, "You have {{toy_count}} toys connected.", size=0.1),
        clear(8.0),
        {"t": 8.5, "type": "choice", "options": [{"when": "toy_count >= 1", "do": go("toys")}], "default": go("plain")},
    ]
    toys = [
        w(0.5, 0, "The toys way.", size=0.12),
        {"t": 1.0, "type": "toys", "v": vibe(15)},
        {"t": 5.0, "type": "toys", "v": vibe(0)},
        clear(6.0),
        # a marker jump that carries on: what is playing goes on, and core's cues before the marker are brought up
        {"t": 7.0, "type": "jump", "do": go("core", at="deep")},
    ]
    plain = [
        w(0.5, 0, "The plain way.", size=0.12),
        clear(5.0),
        {"t": 6.0, "type": "marker", "name": "leave"},
    ]
    core = [
        {"t": 0.0, "type": "set", "path": "beats.on", "value": True},
        {"t": 0.0, "type": "ramp", "path": "spiral.amount", "to": 0.9, "s": 2.0},
        w(1.0, 1, "EARLY CUE: you see this only if a jump into the middle brings the scene's state up", size=0.07,
          color="#ffcc66"),
        {"t": 5.0, "type": "words_clear", "layers": [1], "fade": 1.0},
        {"t": 6.0, "type": "marker", "name": "deep"},
        {"t": 6.5, "type": "set_var", "name": "rounds", "add": 1},
        w(7.0, 0, "deep: the middle ({{toy_count}} toys)", size=0.12),
        clear(9.0),
        {"t": 10.0, "type": "marker", "name": "round-end"},
    ]
    fin = [
        {"t": 0.0, "type": "set", "path": "beats.on", "value": False},
        w(1.0, 0, "Third time round. The end is coming.", size=0.1),
        {"t": 4.0, "type": "choice", "options": [{"when": "toy_count >= 1 and rounds >= 3", "do": {"do": "end", "name": "with toys"}}],
         "default": {"do": "end", "name": "plain"}},
        w(5.0, 0, "(you never see this)", size=0.1),
    ]
    graph = {"entry": "intro", "vars": {"rounds": 0}, "scenes": {
        "intro": {},
        "toys": {},
        "plain": {"next": go("core", at="deep", cut=True)},
        # three rounds from the marker, then on; the loop is the scene's way out
        "core": {"next": {"do": "loop", "at": "deep", "count": 3, "then": go("fin")}},
        "fin": {},
    }}
    return graph, {"intro": {"start": {}, "events": intro}, "toys": {"start": {}, "events": toys},
                   "plain": {"start": {}, "events": plain}, "core": {"start": {}, "events": core},
                   "fin": {"start": {}, "events": fin}}


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    out.mkdir(parents=True, exist_ok=True)
    for name, title, tl, about in (
        ("breathing", "Breathing", breathing(),
         "A minute of slow breathing: a spiral that swells and fades, and soft beats underneath. Nothing flashes."),
        ("words", "Words on a glow", words_glow(False),
         "Three short phrases to breathe to, over a slow glow. Settle in before it starts."),
        ("light-pulse", "Words with a light pulse", words_glow(True),
         "The same words with a flashing light pulse. Not for anyone sensitive to flashing lights."),
    ):
        p = out / f"{name}.hivesight"
        m = recording.build(p, title=title, author=TEST_AUTHOR, author_name="Test Author", timeline=tl,
                            description=about, origin="script")
        print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features']) or 'settings only'}")
    p = out / "toys.hivesight"
    m = recording.build(p, title="Toys", author=TEST_AUTHOR, author_name="Test Author", timeline=toys(),
                        description="Vibration on V1 at a low level, then higher, then stopped, with words. Needs a unit with a "
                                    "toy mapped to V1, and your OK to use your toys.", origin="script")
    print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features'])}")
    graph, scenes = story()
    p = out / "story.hivesight"
    m = recording.build_story(p, title="Story", author=TEST_AUTHOR, author_name="Test Author", graph=graph, scenes=scenes,
                              description="A choose-your-own story. With no toys connected it goes the plain way, with a toy on V1 "
                                          "the toys way; both reach the same middle three times, then one of two ends. Watch "
                                          "whether the yellow EARLY CUE shows on the plain way (cut) and the toys way (carry on).",
                              origin="script")
    print(f"{p}: {m['length_s']:.0f} s in all, uses {', '.join(m['features'])}")
    with tempfile.TemporaryDirectory() as work:
        tl, media = sound(Path(work))
        p = out / "sound.hivesight"
        m = recording.build(p, title="Sound", author=TEST_AUTHOR, author_name="Test Author", timeline=tl, media=media,
                            description="Music (a low tone, then a higher one crossfading in), a voice track of a high tone, "
                                        "and a video whose own sound is a buzzing beep. Quiet at the end.", origin="script")
        print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features'])}, {p.stat().st_size // 1024} KB")
    with tempfile.TemporaryDirectory() as work:
        tl, media = pictures(Path(work))
        p = out / "pictures.hivesight"
        m = recording.build(p, title="Pictures", author=TEST_AUTHOR, author_name="Test Author", timeline=tl, media=media,
                            description="A red colour, then a grid picture, a short video of moving balls and a blue colour, "
                                        "through fades. Then black and a word.", origin="script")
        print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features'])}, {p.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
