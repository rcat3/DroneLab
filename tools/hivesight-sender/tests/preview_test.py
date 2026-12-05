"""The recording preview: the state worked out from cues (a port of the editor's previewAt) and the picture drawn from it."""
from __future__ import annotations

import base64
import io
import json
import subprocess
import tempfile
from pathlib import Path

import hivesight_author_mcp as srv
import preview
from authoring import Draft, Options
from recording import RecordingError


def tl(events, start=None):
    return {"format": 1, "start": start or {}, "events": events}


def run(check):
    # ---- the state, cue by cue
    S = preview.state_at
    ev = [{"t": 1, "type": "picture", "source": {"kind": "color", "rgb": 0x102030}, "transition": {"effect": "fade", "s": 4}}]
    check("preview: a fade goes out through black and in", S(tl(ev), 0.5)["picture"] is None
          and S(tl(ev), 2)["picture"] is None and abs(S(tl(ev), 4)["picture"]["alpha"] - 0.5) < 1e-9
          and S(tl(ev), 6)["picture"]["alpha"] == 1.0, "")
    ev = [{"t": 0, "type": "picture", "source": {"kind": "color", "rgb": 1}},
          {"t": 2, "type": "picture", "source": {"kind": "color", "rgb": 2}, "transition": {"effect": "fade", "s": 4}}]
    st = S(tl(ev), 3)
    check("preview: ... the old picture is still on its way out in the first half",
          st["picture"]["source"]["rgb"] == 1 and abs(st["picture"]["alpha"] - 0.5) < 1e-9, st["picture"])
    ev[1]["transition"]["effect"] = "dissolve"
    st = S(tl(ev), 4)
    check("preview: a dissolve brings the new one in over the old, which stays whole",
          st["picture"]["source"]["rgb"] == 2 and abs(st["picture"]["alpha"] - 0.5) < 1e-9
          and st["under"]["source"]["rgb"] == 1 and st["under"]["alpha"] == 1.0, st)
    check("preview: a colour cue sets color.rgb, and a later set takes over",
          S(tl(ev), 8)["values"]["color.rgb"] == 2
          and S(tl(ev + [{"t": 9, "type": "set", "path": "color.rgb", "value": 7}]), 10)["values"]["color.rgb"] == 7, "")

    film = [{"t": 2, "type": "picture", "source": {"kind": "file", "file": "media/v.mp4", "from_s": 10}},
            {"t": 5, "type": "video", "paused": True}, {"t": 8, "type": "video", "paused": False},
            {"t": 10, "type": "video", "seek": 1.0}]
    at = lambda t: S(tl(film), t)["picture"]["video_at"]       # noqa: E731
    check("preview: a video plays from where it starts, holds, goes on, and jumps",
          abs(at(4) - 12) < 1e-9 and abs(at(6.5) - 13) < 1e-9 and abs(at(9) - 14) < 1e-9 and abs(at(11) - 2.0) < 1e-9
          and S(tl(film), 6)["picture"]["held"], [at(4), at(6.5), at(9), at(11)])

    # ---- values
    ev = [{"t": 0, "type": "ramp", "path": "spiral.amount", "to": 1.0, "s": 10},
          {"t": 5, "type": "ramp", "path": "spiral.amount", "to": 0.0, "s": 5}]
    st = S(tl(ev), 5)
    check("preview: a new ramp starts from where the last had got to",
          abs(st["values"]["spiral.amount"] - 0.5) < 1e-3 and S(tl(ev), 7.5)["values"]["spiral.amount"] == 0.25
          and S(tl(ev), 20)["values"]["spiral.amount"] == 0.0 and S(tl(ev), 6)["gliding"] == ["spiral.amount"], st["values"]["spiral.amount"])
    ev = [{"t": 0, "type": "ramp", "path": "spiral.speed", "to": 1.0, "s": 4}, {"t": 4, "type": "set", "path": "spiral.speed", "value": 2}]
    start = {"spiral": {"speed": 0.0}}
    check("preview: the turns of a spiral are the area under its speed",
          abs(preview.path_integral(tl(ev, start), "spiral.speed", 4) - 2.0) < 1e-6
          and abs(preview.path_integral(tl(ev, start), "spiral.speed", 6) - 6.0) < 1e-6
          and abs(preview.path_integral(tl([], {"spiral": {"speed": 0.5}}), "spiral.speed", 10) - 5.0) < 1e-9, "")

    # ---- words
    ev = [{"t": 1, "type": "words", "layer": 0, "text": "A", "fade": 2},
          {"t": 5, "type": "words", "layer": 0, "text": "B", "fade": 4},
          {"t": 12, "type": "words_clear", "fade": 2}]
    w = lambda t: [(x["text"], round(x["alpha"], 3), x.get("leaving", False)) for x in S(tl(ev), t)["words"]]       # noqa: E731
    check("preview: words fade in, a new phrase on the layer crosses over the old, and a clear fades out",
          w(2) == [("A", 0.5, False)] and w(7) == [("A", 0.5, True), ("B", 0.5, False)] and w(11) == [("B", 1.0, False)]
          and w(13) == [("B", 0.5, False)] and w(15) == [], [w(2), w(7), w(11), w(13), w(15)])
    ev = [{"t": 0, "type": "words", "layer": 0, "text": "One", "fade": 0},
          {"t": 1, "type": "words_append", "layer": 0, "text": "Two", "pause": 3},
          {"t": 2, "type": "words_append", "layer": 0, "text": "Three", "pause": 1, "newline": False}]
    texts = lambda t: S(tl(ev), t)["words"][0]["text"]            # noqa: E731
    check("preview: appended words come after their pause, one after the other",
          texts(3.9) == "One" and texts(4.1) == "One\nTwo" and texts(4.9) == "One\nTwo" and texts(5.1) == "One\nTwoThree", [texts(3.9), texts(4.1), texts(5.1)])
    ev = [{"t": 0, "type": "words", "layer": 0, "text": "Hello", "typing": True, "type_speed": 10, "fade": 0}]
    check("preview: typing words come out at their speed", S(tl(ev), 0.25)["words"][0]["text"] == "He"
          and S(tl(ev), 5)["words"][0]["text"] == "Hello", "")

    # ---- sound
    ev = [{"t": 0, "type": "audio", "track": "music", "file": "media/a.ogg", "gain": 0.5, "fade_s": 2},
          {"t": 10, "type": "audio", "track": "music", "file": "media/b.ogg", "fade_s": 4},
          {"t": 20, "type": "audio_stop", "track": "music", "fade_s": 2}]
    snd = lambda t: {x["file"]: x["volume"] for x in S(tl(ev), t)["sounds"]}       # noqa: E731
    check("preview: music fades in, crossfades into the next, and fades out",
          snd(1) == {"media/a.ogg": 0.25} and snd(12) == {"media/a.ogg": 0.25, "media/b.ogg": 0.5}
          and set(snd(15)) == {"media/b.ogg"} and snd(21) == {"media/b.ogg": 0.5} and snd(23) == {}, [snd(1), snd(12), snd(15), snd(21), snd(23)])

    # ---- drawing
    if not preview.HAVE_DRAWING:
        check("preview: drawing needs numpy and PIL (skipped here)", True, "")
        return
    import numpy as np
    from PIL import Image
    work = Path(tempfile.mkdtemp(prefix="previewtest"))
    arr = np.zeros((400, 800, 3), np.uint8)                      # left eye red|green, right eye blue
    arr[:, :200] = (255, 0, 0)
    arr[:, 200:400] = (0, 255, 0)
    arr[:, 400:] = (0, 0, 255)
    quad = Image.fromarray(arr)
    quad.save(work / "quad.png")
    r = preview.Renderer({"media/quad.png": work / "quad.png"}, (320, 288))

    def px(img, x, y):
        return img.getpixel((x, y))

    cx, cy = r.w // 2, r.h // 2
    colour = tl([{"t": 0, "type": "picture", "source": {"kind": "color", "rgb": 0x804020}}])
    img, notes = r.render(colour, 1.0)
    check("preview: a colour fills the middle, black round it (the picture is smaller than the view)",
          abs(px(img, cx, cy)[0] - 0x80) <= 3 and abs(px(img, cx, cy)[2] - 0x20) <= 3 and px(img, 2, 2) == (0, 0, 0)
          and px(img, cx, r.h - 3) == (0, 0, 0), (px(img, cx, cy), px(img, 2, 2)))
    half = tl([{"t": 0, "type": "picture", "source": {"kind": "color", "rgb": 0x804020}}, {"t": 0, "type": "set", "path": "fx.fade", "value": 0.5}])
    check("preview: fx.fade scales the whole picture", abs(px(r.render(half, 1.0)[0], cx, cy)[0] - 0x40) <= 3
          and px(r.render(tl([{"t": 0, "type": "set", "path": "fx.fade", "value": 0}] + colour["events"]), 1.0)[0], cx, cy) == (0, 0, 0), "")
    inv = tl(colour["events"] + [{"t": 0, "type": "set", "path": "fx.invert", "value": True}])
    check("preview: invert, tint and contrast are the shader's", abs(px(r.render(inv, 1.0)[0], cx, cy)[0] - (255 - 0x80)) <= 4, px(r.render(inv, 1.0)[0], cx, cy))

    still = tl([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/quad.png", "layout": "sbs"}}])
    img, _ = r.render(still, 1.0)
    # the left eye of an sbs file is its left 400 px: red then green, side by side, filling the picture rect
    rc = px(img, cx, cy)
    left, right = px(img, cx - 40, cy), px(img, cx + 40, cy)
    check("preview: a side-by-side still shows its left eye only (red | green, never blue)",
          left[0] > 200 and left[1] < 40 and right[1] > 200 and right[0] < 40 and rc[2] < 40, (left, right, rc))
    mono = tl([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/quad.png", "layout": "mono"}}])
    img, _ = r.render(mono, 1.0)
    check("preview: a mono still shows the whole picture, blue on the right", px(img, cx + 70, cy)[2] > 200, px(img, cx + 70, cy))
    zoom = tl(still["events"] + [{"t": 0, "type": "set", "path": "image.zoom", "value": 3}])
    img, _ = r.render(zoom, 1.0)
    check("preview: image.zoom magnifies about the middle", px(img, cx - 60, cy)[1] < 40 and px(img, cx - 60, cy)[0] > 200, px(img, cx - 60, cy))
    lost = preview.Renderer({}, (160, 144)).render(still, 1.0)
    check("preview: a picture that isn't in the recording says so and shows nothing",
          any("not found" in n for n in lost[1]) and not np.asarray(lost[0]).any(), lost[1])

    spiral = tl([{"t": 0, "type": "set", "path": "spiral.amount", "value": 1.0}, {"t": 0, "type": "set", "path": "spiral.sat", "value": 0}])
    img, _ = r.render(spiral, 1.0)
    a = np.asarray(img)[..., 0]
    check("preview: the spiral makes light and dark arms across the view", a.max() > 200 and a.min() < 40, (a.min(), a.max()))
    img2, _ = r.render(tl(spiral["events"] + [{"t": 0, "type": "set", "path": "spiral.speed", "value": 0.5}]), 0.5)
    img3, _ = r.render(tl(spiral["events"] + [{"t": 0, "type": "set", "path": "spiral.speed", "value": 0.5}]), 1.0)
    check("preview: the spiral turns with time", (np.asarray(img2) != np.asarray(img3)).any(), "")

    words = tl([{"t": 0, "type": "words", "layer": 0, "text": "HELLO", "fade": 0, "size": 0.2}])
    img, notes = r.render(words, 1.0)
    ys, xs = np.nonzero(np.asarray(img)[..., 0] > 200)
    check("preview: words are drawn white, in the middle, about as tall as their size",
          len(xs) and abs((xs.min() + xs.max()) / 2 - cx) < 12 and abs((ys.min() + ys.max()) / 2 - cy) < 12
          and 0.04 * r.h < ys.max() - ys.min() < 0.3 * r.h, (len(xs), notes))
    up = tl([{"t": 0, "type": "words", "layer": 0, "text": "HELLO", "fade": 0, "size": 0.2, "y": 1.0}])
    img, _ = r.render(up, 1.0)
    ys_up = np.nonzero(np.asarray(img)[..., 0] > 200)[0]
    check("preview: y moves words up the view (y: 1 is up)", len(ys_up) and ys_up.mean() < cy - 20, "")
    big = tl([{"t": 0, "type": "words", "layer": 0, "text": "HELLO WORLD AGAIN", "fade": 0, "size": 0.4, "x": 1.0}])
    check("preview: words that run past the edge are reported", any("past the edge" in n for n in r.render(big, 1.0)[1]), r.render(big, 1.0)[1])
    dark = r.render(tl(words["events"] + [{"t": 0, "type": "set", "path": "fx.fade", "value": 0}]), 1.0)[0]
    check("preview: words faded out with the picture aren't drawn", not np.asarray(dark).any(), "")
    pulse = tl([{"t": 0, "type": "set", "path": "photic.on", "value": True}])
    check("preview: the light pulse is noted as not drawn", any("light pulse" in n for n in r.render(pulse, 1.0)[1]), "")
    ended = r.render(tl([{"t": 1, "type": "end"}]), 2.0)[0]
    check("preview: after the end it says so", np.asarray(ended).any(), "")

    # ---- a frame of a real video
    if preview.shutil.which("ffmpeg"):
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=0x00ff00:size=320x180:rate=5:duration=3",
                        "-pix_fmt", "yuv420p", str(work / "green.mp4")], check=True)
        rv = preview.Renderer({"media/green.mp4": work / "green.mp4"}, (320, 288))
        film = tl([{"t": 0, "type": "picture", "source": {"kind": "file", "file": "media/green.mp4", "layout": "mono"}}])
        c = rv.render(film, 1.0)[0].getpixel((160, 144))
        check("preview: a video's frame is drawn", c[1] > 200 and c[0] < 60 and c[2] < 60, c)
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=red:size=160x90:rate=5:duration=1.5",
                        "-f", "lavfi", "-i", "color=c=green:size=160x90:rate=5:duration=1.5", "-filter_complex", "[0][1]concat=n=2:v=1[v]",
                        "-map", "[v]", "-pix_fmt", "yuv420p", str(work / "rg.mp4")], check=True)
        rl = preview.Renderer({"media/rg.mp4": work / "rg.mp4"}, (320, 288))

        def at(loop, t):
            e = tl([{"t": 0, "type": "picture", "source": {"kind": "file", "file": "media/rg.mp4", "layout": "mono", "loop": loop}}])
            img, notes = rl.render(e, t)
            return img.getpixel((160, 144)), notes
        (c1, n1), (c2, n2) = at(True, 3.2), at(False, 3.2)
        check("preview: a looping video wraps round past its end, and one that has ended holds its last frame",
              c1[0] > 200 and c1[1] < 60 and c2[1] > 100 and c2[0] < 60 and not n1 and not n2, (c1, c2, n1, n2))
        gone = preview.Renderer({"media/green.mp4": work / "nothere.mp4"}, (160, 144))
        check("preview: a video that can't be read is a card with a note", any("no frame" in n for n in gone.render(film, 1.0)[1]), "")

    # ---- the sheet, the draft, the tool
    sheet = preview.contact_sheet([img, img, img, img], ["a", "b", "c", "d"], 3, (100, 90))
    check("preview: a sheet is a grid of the frames", sheet.size == (300, 180), sheet.size)
    media = work / "lib"
    media.mkdir()
    (media / "quad.png").write_bytes((work / "quad.png").read_bytes())
    o = Options(media_dirs=[media], builtin_dir=work / "nb", work_dir=work / "drafts", out_dir=work / "out")
    d = Draft("p", o, "P")
    d.add_media("quad.png")
    d.add_events([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "quad.png", "layout": "sbs"}},
                  {"t": 1, "type": "words", "layer": 0, "text": "Hi"}, {"t": 5, "type": "end"}])
    data, notes = d.preview([0.5, 2, 4])
    check("preview: a draft makes a JPEG sheet of the times asked", data[:2] == b"\xff\xd8" and Image.open(io.BytesIO(data)).size == (1200, 360), Image.open(io.BytesIO(data)).size)
    data, _ = d.preview([2])
    check("preview: one time makes one frame", Image.open(io.BytesIO(data)).size == (640, 576), "")
    check("preview: too many or negative times are refused", all(_raises(d.preview, t) for t in ([], [-1], list(range(13)))), "")
    a = srv.Author(o)
    a.drafts["p"], a.last = d, "p"
    msgs = [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "preview", "arguments": {"times": [1, 3]}}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "preview", "arguments": {"from_t": 0, "to_t": 5, "count": 4}}},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "preview", "arguments": {}}}]
    out = io.StringIO()
    srv.serve(a, io.StringIO("\n".join(json.dumps(m) for m in msgs)), out)
    rep = {x["id"]: x["result"] for x in map(json.loads, out.getvalue().splitlines())}
    c = rep[1]["content"]
    check("preview mcp: the tool answers with an image the model can see, and the notes",
          not rep[1]["isError"] and c[0]["type"] == "image" and c[0]["mimeType"] == "image/jpeg"
          and base64.b64decode(c[0]["data"])[:2] == b"\xff\xd8" and c[1]["type"] == "text", c[0]["type"])
    check("preview mcp: from_t, to_t and count space the times; no times is an error with the reason",
          not rep[2]["isError"] and rep[3]["isError"] and "when" in rep[3]["content"][0]["text"], rep[3])
    # ---- 360 pictures
    import media
    from PIL import Image
    tb = Image.new("RGB", (640, 640))
    tb.paste((255, 0, 0), (0, 0, 640, 320))
    tb.paste((0, 0, 255), (0, 320, 640, 640))
    seen = {}
    for eye in ("left", "right"):
        r = preview.Renderer({}, (160, 90), eye=eye, stereo=True)
        seen[eye] = tuple(int(v * 255) for v in r._equirect(tb.crop(preview.eye_box("eqtb", *tb.size, eye)))[0][45, 80])
    check("360: each eye of a top-bottom stereo picture looks into its own half", seen == {"left": (255, 0, 0), "right": (0, 0, 255)}, seen)
    wide = Image.new("RGB", (1440, 720))
    wide.paste((255, 255, 255), (0, 0, 1440, 180))
    r = preview.Renderer({}, (160, 90))
    r.view = (0, 0)
    ahead = r._equirect(wide)[0]
    r.view = (0, 60)
    up = r._equirect(wide)[0]
    check("360: looking straight ahead shows the middle, looking up shows the top", ahead[45, 80].mean() < 0.1 and up[:20, 80].mean() > 0.5,
          (ahead[45, 80], up[:20, 80].mean()))
    check("360: a 2:1 file is guessed to be 360, a square one a stereo pair, a 16:9 one flat",
          [media.guess_layout("a.mp4", w, h) for w, h in ((3840, 1920), (2880, 2880), (1920, 1080))] == ["eq", "eqtb", "mono"], "")
    ev = [{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/a.png", "layout": "eqtb"}}]
    try:
        import recording
        recording.check_timeline(tl(ev))
        allowed = True
    except RecordingError:
        allowed = False
    check("360: a layout that doesn't fit the picture's shape is explained, and a right one isn't",
          "isn't 2:1" in (media.shape_note("eq", 2880, 2880) or "")
          and media.shape_note("eqtb", 3840, 1920) and media.shape_note("eqsbs", 5760, 1440) is None
          and media.shape_note("eq", 3840, 1920) is None and media.shape_note("mono", 100, 100) is None, "")
    check("360: a still can be 360, and is drawn looked into like a video", allowed, "")
    sph = Image.new("RGB", (1440, 720))
    sph.paste((255, 255, 255), (0, 0, 1440, 180))
    import tempfile as _tf
    with _tf.TemporaryDirectory() as td:
        sph.save(Path(td) / "sph.png")
        rr = preview.Renderer({"media/sph.png": str(Path(td) / "sph.png")}, (160, 90))
        rr.view = (0, 60)
        pic = tl([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/sph.png", "layout": "eq"}}])
        img = rr.render(pic, 1.0)[0]
        px = img.convert("L")
        check("360: a 360 still looked up at shows its top", px.getpixel((80, 10)) > 200 and px.getpixel((80, 80)) < 60,
              (px.getpixel((80, 10)), px.getpixel((80, 80))))
    d.set_start({"fx.fade": 0.5})
    d.events.append({"t": 1, "type": "explode"})
    check("preview: a draft with errors is not drawn", "fix these first" in (_raises(d.preview, [1]) or ""), "")


def _raises(fn, *a):
    try:
        fn(*a)
    except RecordingError as e:
        return str(e) or "error"
    return None
