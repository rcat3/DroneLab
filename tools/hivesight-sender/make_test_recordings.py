#!/usr/bin/python3
"""Makes small test recordings (.hivesight) to import on a phone.

    /usr/bin/python3 tools/hivesight-sender/make_test_recordings.py OUT_DIR

Signed with a test author (named "Test Author", a fixed key, so the same
person every time you make them). Three recordings:

  breathing    settings only: the spiral swells and fades, beats come in
  words        words typed on and cleared over a slow glow
  light pulse  the same with the light pulse in it, to try the consent step
  colors       the simplest test: solid red, green, blue, with and without setting the picture level
  pictures     colours, a still and a short video (test pattern), through cuts and fades
  toys         vibration on V1 in steps, with words (a unit with a toy on V1 needed)
  estim        the E-stim box at 10 % then 20 % of your maximum, then stopped (the Test Author must be on your E-stim list)
  story        branching: a choice on the toys connected, a marker jump, a loop and two ends
  story-tour   every story action and a transition of each kind, on colour pictures (no media), ends 'plain' or 'with toys'
  ask-tour     choices put to the viewer: look at an option (a row, a stack, icons only, four at once) to pick it; needs a phone in a viewer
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
                    "video/x-raw,width=1280,height=720,framerate=30/1", "!", "videoconvert", "!", "video/x-raw,format=I420", "!",
                    # 4:2:0 and the High profile: the test source's own colour format makes x264 write 4:4:4, which phones can't decode
                    "x264enc", "tune=zerolatency", "!", "video/x-h264,profile=high", "!",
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


def estim():
    """E-stim at low shares of the wearer's own range: 0x51 set (levelA, levelB, preset 118 waves, effect), 0x50 stop."""
    import base64
    def sets(a, b):
        return base64.b64encode(bytes([0x51, a, b, 118, 128])).decode()
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          word(1.0, 0, "Gently", size=0.14),
          {"t": 3.0, "type": "toys", "v": sets(10, 10)},
          {"t": 8.0, "type": "toys", "v": sets(20, 20)},
          word(9.0, 0, "A little more", size=0.14),
          {"t": 13.0, "type": "toys", "v": "UA=="},      # 0x50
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


def story_tour():
    """A story that uses every action (goto, gosub with and without `then`, return, loop with a count and for ever, end,
    stop, continue), every transition effect on goto, gosub and loop, markers, set_var (value and add), choices on facts,
    variables and `visits.`, and a jump to a marker. (Counters that grow round a cycle are kept out of its conditions: the
    editor's Explore every path follows every option, and a count with no top would never close its state space.) Colour pictures only, so the file is tiny. With no toys it goes
    intro, hub, (hub's call to detour), hub, loopy twice, hub, finale, bridge, outro, bridge and ends 'plain'; with a
    toy on V1 it goes intro, toys, hub... and ends 'with toys'. Returns (graph, scenes)."""
    def pic(t, rgb):
        return {"t": t, "type": "picture", "source": {"kind": "color", "rgb": int(rgb.lstrip("#"), 16)},
                "transition": {"effect": "cut", "s": 0}}

    def say(t, text, layer=0):
        return {"t": t, "type": "words", "layer": layer, "text": text, "fade": 0.5, "size": 0.1}

    def tr(effect, s=0.0, sound=0.0, toys=0.0):
        # effect "scene" leaves the picture to the scene's own cue: the transition is only for sound_s / toys_s
        return {"effect": effect, "s": s, **({"sound_s": sound} if sound else {}), **({"toys_s": toys} if toys else {})}

    goto = lambda scene, **kw: {"do": "goto", "scene": scene, **kw}
    clear = lambda t: {"t": t, "type": "words_clear", "fade": 0.5}
    end = lambda t: {"t": t, "type": "end"}
    scenes = {
        "intro": [pic(0, "#802020"), {"t": 1.0, "type": "marker", "name": "mid"},
                  {"t": 1.0, "type": "set_var", "name": "mood", "value": "calm"},
                  {"t": 1.0, "type": "set_var", "name": "rounds", "add": 1},
                  say(1.5, "Story tour. {{toy_count}} toys."),
                  {"t": 2.5, "type": "choice", "options": [
                      {"when": "toy_count >= 1", "do": goto("toys", transition=tr("fade", 1.0, toys=2.0))},
                      {"when": "name == \"forever\"", "do": goto("forever")}],
                   "default": {"do": "continue"}},
                  clear(4.0), end(5.0)],
        "toys": [pic(0, "#204080"), say(0.5, "The toys way."), {"t": 1.0, "type": "toys", "v": vibe(15)},
                 {"t": 3.0, "type": "toys", "v": vibe(0)},
                 # a loop from a cue: this scene twice (a cut), then on to the hub's marker
                 {"t": 3.5, "type": "jump", "do": {"do": "loop", "scene": "toys", "count": 2, "transition": tr("cut", toys=1.0),
                                                   "then": goto("hub", at="back", cut=True)}},
                 end(4.0)],
        "hub": [pic(0, "#206020"), {"t": 1.0, "type": "marker", "name": "back"},
                {"t": 1.0, "type": "set_var", "name": "mood", "value": "busy"},
                {"t": 1.5, "type": "jump", "do": {"do": "continue"}},
                say(2.0, "Visit {{mood}}"),
                {"t": 3.0, "type": "choice", "options": [
                    {"when": "visits.hub == 1", "do": {"do": "gosub", "scene": "detour", "transition": tr("fade", 0.5)}},
                    {"when": "visits.hub == 2", "do": goto("loopy", transition=tr("dissolve", 2.0))},
                    {"when": "visits.hub >= 3 or mood == \"gone\" or battery < 5", "do": goto("finale", at="coda", transition=tr("fade", 1.5))}],
                 "default": {"do": "continue"}},
                clear(5.0), end(6.0)],
        "detour": [pic(0, "#808020"), say(0.5, "A detour, called from hub."), {"t": 2.0, "type": "jump", "do": {"do": "return"}},
                   end(3.0)],
        "loopy": [pic(0, "#802080"), say(0.5, "Going round."), end(3.0)],
        "finale": [pic(0, "#e0e0e0"), say(1.0, "The finale."), {"t": 4.0, "type": "marker", "name": "coda"},
                   say(4.5, "Coda."),
                   {"t": 6.0, "type": "choice", "options": [
                       {"when": "toy_count >= 1", "do": goto("toys_end", transition=tr("cut"))}],
                    "default": {"do": "gosub", "scene": "bridge", "transition": tr("cut", sound=1.0), "then": goto("outro")}},
                   end(8.0)],
        "bridge": [pic(0, "#000000"), say(0.5, "A bridge."), end(2.0)],
        "outro": [pic(0, "#404040"), say(0.5, "Nearly over."), end(3.0)],
        "toys_end": [pic(0, "#206080"), say(0.5, "That was with toys."), end(3.0)],
        "forever": [pic(0, "#ff00ff"), say(0.5, "This goes on for ever."), end(3.0)],
    }
    for sid, ev in scenes.items():      # every scene's own words start with its name, so a viewer can follow the path
        for e in ev:
            if e["type"] == "words" and e.get("layer", 0) == 0:
                e["text"] = f"[{sid}] {e['text']}"
    graph = {"entry": "intro", "vars": {"rounds": 0}, "scenes": {
        "intro": {"next": goto("hub", transition=tr("dissolve", 1.0))},
        "toys": {"next": goto("hub", at="back", cut=True, transition=tr("scene", sound=2.0, toys=2.0))},
        "hub": {"next": goto("hub", cut=True, transition=tr("scene", sound=3.0))},
        "detour": {},
        "loopy": {"next": {"do": "loop", "count": 2, "transition": tr("fade", 0.5), "then": goto("hub")}},
        "finale": {"next": {"do": "stop"}},
        "bridge": {"next": {"do": "return"}},
        "outro": {"next": {"do": "gosub", "scene": "bridge", "transition": tr("dissolve", 1.0), "then": {"do": "end", "name": "plain"}}},
        "toys_end": {"next": {"do": "end", "name": "with toys"}},
        "forever": {"next": {"do": "loop", "transition": tr("dissolve", 0.5)}},
    }}
    # binaural beats to hear the cuts' sound_s: the story starts on 6 Hz and carries them on; a cut into the hub glides them to 12 Hz
    starts = {"intro": {"beats": {"on": True, "beat_hz": 6.0, "carrier_hz": 200.0}, "mix": {"beats_vol": 0.3}},
              "hub": {"beats": {"on": True, "beat_hz": 12.0, "carrier_hz": 200.0}, "mix": {"beats_vol": 0.3}}}
    return graph, {sid: {"start": starts.get(sid, {}), "events": ev} for sid, ev in scenes.items()}


def ask_tour():
    """Choices put to the viewer (the `ask` block), on colour pictures: look at an option until its ring fills (or press a
    controller's confirm button) to pick it. Five scenes of choices in a row, a stack, icons only and four options at once, with
    one option that shows only with a toy connected, then an End named for what was picked last. Doing nothing takes each
    choice's default. Returns (graph, scenes)."""
    def pic(t, rgb):
        return {"t": t, "type": "picture", "source": {"kind": "color", "rgb": int(rgb.lstrip("#"), 16)},
                "transition": {"effect": "cut", "s": 0}}

    def say(t, text, layer=0, **kw):
        return {"t": t, "type": "words", "layer": layer, "text": text, "fade": 0.5, "size": 0.09, **kw}

    goto = lambda scene, **kw: {"do": "goto", "scene": scene, **kw}
    clear = lambda t: {"t": t, "type": "words_clear", "fade": 0.5}
    end = lambda t: {"t": t, "type": "end"}
    opt = lambda label, to, icon=None, when="true", **kw: {"when": when, "label": label, **({"icon": icon} if icon else {}),
                                                           "do": goto(to), **kw}
    scenes = {
        "intro": [pic(0, "#202030"), say(0.5, "Choices to look at. Keep your eyes on an option until its ring fills.", size=0.07),
                  clear(4.0), say(4.8, "Where to?"), clear(6.5),
                  {"t": 7.0, "type": "choice", "ask": {"window": 14, "dwell": 2, "layout": "row"},
                   "options": [opt("Red room", "red", "left"), opt("Blue room", "blue", "right"),
                               opt("Toys room", "second", "star", when="toy_count >= 1")],
                   "default": goto("nothing")},
                  end(21.0)],
        "red": [pic(0, "#802020"), say(0.5, "You chose red.")] + [end(3.0)],
        "blue": [pic(0, "#203080"), say(0.5, "You chose blue.")] + [end(3.0)],
        "nothing": [pic(0, "#303030"), say(0.5, "You chose nothing, so you were sent here.")] + [end(3.0)],
        "second": [pic(0, "#205030"), say(0.5, "Icons only, in a stack, with a short dwell."), clear(3.0),
                   {"t": 3.6, "type": "choice", "ask": {"window": 10, "dwell": 1.2, "layout": "stack"},
                    "options": [{"when": "true", "icon": "yes", "do": goto("third")}, {"when": "true", "icon": "no", "do": goto("third")},
                                {"when": "true", "icon": "heart", "do": goto("third")}],
                    "default": {"do": "continue"}},
                   end(14.0)],
        "third": [pic(0, "#504020"), say(0.5, "Four at once."), clear(2.5),
                  {"t": 3.1, "type": "choice", "ask": {"window": 10},
                   "options": [opt("Yes", "yes", "yes"), opt("No", "no", "no"), opt("Maybe so", "maybe", "question"),
                               opt("Take me home", "home", "door")],
                   "default": goto("silent")},
                  end(14.0)],
    }
    for name, rgb in (("yes", "#206020"), ("no", "#802020"), ("maybe", "#806020"), ("home", "#204060"), ("silent", "#101010")):
        scenes[name] = [pic(0, rgb), say(0.5, f"The End: {name}."), end(3.0)]
    for sid, ev in scenes.items():
        for e in ev:
            if e["type"] == "words" and e.get("layer", 0) == 0:
                e["text"] = f"[{sid}] {e['text']}"
    graph = {"entry": "intro", "vars": {}, "scenes": {
        "intro": {"next": goto("nothing")},
        "red": {"next": goto("second")}, "blue": {"next": goto("second")}, "nothing": {"next": goto("second")},
        "second": {"next": goto("third")},
        "third": {"next": goto("silent")},
        **{n: {"next": {"do": "end", "name": n}} for n in ("yes", "no", "maybe", "home", "silent")},
    }}
    return graph, {sid: {"start": {"fx": {"fade": 1.0}}, "events": ev} for sid, ev in scenes.items()}


def colors():
    """The simplest picture test: solid colours, nothing else. Part A (0-9 s) is picture cues only; part B (9-18 s) sets the
    picture's level (fx.fade) to full first. If A is black and B is coloured the level is the cause."""
    def pic(t, rgb, effect="cut", s=0.0):
        return {"t": t, "type": "picture", "source": {"kind": "color", "rgb": rgb}, "transition": {"effect": effect, "s": s}}

    def say(t, text):
        return {"t": t, "type": "words", "layer": 0, "text": text, "fade": 0.3, "size": 0.1}

    ev = [pic(0.0, 0xFF0000), say(0.5, "A: red"), pic(3.0, 0x00FF00), say(3.5, "A: green"),
          pic(6.0, 0x0000FF, "fade", 1.0), say(6.5, "A: blue (a fade)"),
          {"t": 9.0, "type": "set", "path": "fx.fade", "value": 1.0},
          pic(9.0, 0xFF0000), say(9.5, "B: red, after fx.fade = 1"), pic(12.0, 0x00FF00), say(12.5, "B: green"),
          pic(15.0, 0xFFFF00), say(15.5, "B: yellow"), {"t": 18.0, "type": "end"}]
    return {"start": {}, "events": ev}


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
    p = out / "colors.hivesight"
    m = recording.build(p, title="Colour test", author=TEST_AUTHOR, author_name="Test Author", timeline=colors(),
                        description="Solid colours only. 0-9 s: red, green, blue with picture cues alone. 9-18 s: the same after "
                                    "setting the picture level to full. Each says which it is.", origin="script")
    print(f"{p}: {m['length_s']:.0f} s")
    p = out / "toys.hivesight"
    m = recording.build(p, title="Toys", author=TEST_AUTHOR, author_name="Test Author", timeline=toys(),
                        description="Vibration on V1 at a low level, then higher, then stopped, with words. Needs a unit with a "
                                    "toy mapped to V1, and your OK to use your toys.", origin="script")
    print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features'])}")
    p = out / "estim.hivesight"
    m = recording.build(p, title="E-stim", author=TEST_AUTHOR, author_name="Test Author", timeline=estim(),
                        description="Your E-stim box at 10 % then 20 % of your own maximum, then stopped, with words. Needs the "
                                    "box connected and calibrated, Test Author on your E-stim list, and your OK to use your toys.",
                        origin="script")
    print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features'])}")
    graph, scenes = story()
    p = out / "story.hivesight"
    m = recording.build_story(p, title="Story", author=TEST_AUTHOR, author_name="Test Author", graph=graph, scenes=scenes,
                              description="A choose-your-own story. With no toys connected it goes the plain way, with a toy on V1 "
                                          "the toys way; both reach the same middle three times, then one of two ends. Watch "
                                          "whether the yellow EARLY CUE shows on the plain way (cut) and the toys way (carry on).",
                              origin="script")
    print(f"{p}: {m['length_s']:.0f} s in all, uses {', '.join(m['features'])}")
    graph, scenes = story_tour()
    p = out / "story-tour.hivesight"
    m = recording.build_story(p, title="Story tour (names in text)", author=TEST_AUTHOR, author_name="Test Author", graph=graph, scenes=scenes,
                              description="Every story action and a transition of each kind (cut, fade, dissolve) on goto, gosub and "
                                          "loop, on plain colours. With no toys: intro, hub, a call to detour, hub again, loopy twice, "
                                          "hub, finale, bridge, outro, bridge, then End 'plain'. With a toy on V1 it goes by the toys "
                                          "scene and ends 'with toys'.", origin="script")
    print(f"{p}: {m['length_s']:.0f} s in all, {len(scenes)} scenes, {p.stat().st_size // 1024} KB")
    graph, scenes = ask_tour()
    p = out / "ask-tour.hivesight"
    m = recording.build_story(p, title="Ask tour", author=TEST_AUTHOR, author_name="Test Author", graph=graph, scenes=scenes,
                              description="Choices put to the viewer: look at an option until the ring fills, or do nothing and the "
                                          "default is taken. A row of three, a stack of icons, then four at once, then an End.",
                              origin="script")
    print(f"{p}: {m['length_s']:.0f} s in all, {len(scenes)} scenes, {p.stat().st_size // 1024} KB")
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
