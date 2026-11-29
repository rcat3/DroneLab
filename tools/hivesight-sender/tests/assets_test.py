"""Speech from a (fake) Wyoming server, the simple assets, looking at media, and generator commands."""
from __future__ import annotations

import io
import json
import math
import socketserver
import struct
import sys
import tempfile
import threading
from pathlib import Path

import assets
import authoring
import hivesight_author_mcp as srv
import speech
from authoring import Options
from recording import RecordingError

VOICES = [
    {"name": "en_US-ryan-high", "languages": ["en_US"], "description": "ryan (high)"},
    {"name": "en_US-ryan-low", "languages": ["en_US"], "description": "ryan (low)"},
    {"name": "en_US-lessac-medium", "languages": ["en_US"], "description": "lessac"},
    {"name": "en_GB-alan-medium", "languages": ["en_GB"], "description": "alan"},
    {"name": "en_GB-vctk-medium", "languages": ["en_GB"], "description": "vctk",
     "speakers": [{"name": "p239"}, {"name": "p236"}]},
    {"name": "en_GB-broken-medium", "languages": ["en_GB"], "description": "fails"},
]


class Handler(socketserver.StreamRequestHandler):
    """A Wyoming server: describe, and synthesize (a tone as long as the text, 22050 Hz mono), on one connection."""

    def send(self, typ, data=None, payload=b""):
        body = json.dumps(data).encode() if data else b""
        head = {"type": typ}
        if body:
            head["data_length"] = len(body)
        if payload:
            head["payload_length"] = len(payload)
        self.wfile.write(json.dumps(head).encode() + b"\n" + body + payload)
        self.wfile.flush()

    def handle(self):
        while True:
            line = self.rfile.readline()
            if not line:
                return
            head = json.loads(line)
            data = json.loads(self.rfile.read(head["data_length"])) if head.get("data_length") else head.get("data", {})
            self.server.log.append((head["type"], data))
            if head["type"] == "describe":
                self.send("info", {"tts": [{"name": "piper", "voices": VOICES}]})
            elif head["type"] == "synthesize":
                voice = (data.get("voice") or {}).get("name", "en_US-lessac-medium")
                if "broken" in voice:
                    self.send("error", {"text": "[Errno 2] No such file or directory: ''", "code": "FileNotFoundError"})
                    continue
                n = int(22050 * 0.05 * len(data["text"]))            # 50 ms a character
                pcm = b"".join(struct.pack("<h", int(8000 * math.sin(i * 0.1))) for i in range(n))
                self.send("audio-start", {"rate": 22050, "width": 2, "channels": 1})
                for i in range(0, len(pcm), 8192):
                    self.send("audio-chunk", {"rate": 22050, "width": 2, "channels": 1}, pcm[i:i + 8192])
                self.send("audio-stop")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def px(img, x, y):
    return img.getpixel((x, y))


def raises(fn, *a, **kw):
    try:
        fn(*a, **kw)
    except RecordingError as e:
        return str(e)
    return None


def run(check):
    srv_ = Server(("127.0.0.1", 0), Handler)
    srv_.log = []
    threading.Thread(target=srv_.serve_forever, daemon=True).start()
    port = srv_.server_address[1]
    work = Path(tempfile.mkdtemp(prefix="assetstest"))
    o = Options(media_dirs=[work / "media"], builtin_dir=work / "nb", work_dir=work / "drafts", out_dir=work / "out",
                tts=f"127.0.0.1:{port}", tts_voice="en_US-lessac-medium")

    # ---- speech
    check("speech: the address is host:port in any of the usual spellings",
          speech.parse_url("h:10201") == ("h", 10201) and speech.parse_url("tcp://h") == ("h", 10200)
          and speech.parse_url("wyoming://10.0.0.5:99/") == ("10.0.0.5", 99) and bool(raises(speech.parse_url, "not an address!")), "")
    s = speech.split_script("Hello there. How are you? [pause 2s] Fine!\n\nAnd you... [pause 1.5] Good.")
    check("speech: text is split into sentences, with pause marks as extra pauses",
          s == [("Hello there.", 0.0), ("How are you?", 0.0), ("Fine!", 2.0), ("And you...", 0.0), ("Good.", 1.5)], s)
    host, p_ = speech.parse_url(o.tts)
    v = speech.Voices(host, p_, o.tts_voice)
    check("speech: voices are listed with their speakers, and by language",
          [x["name"] for x in v.listing("en_GB")["voices"]] == ["en_GB-alan-medium", "en_GB-broken-medium", "en_GB-vctk-medium"]
          and v.listing()["default"] == "en_US-lessac-medium" and v.listing("en_GB")["voices"][2]["speakers"] == ["p239", "p236"], "")
    check("speech: a short voice name matches the best quality of that voice",
          v.resolve("ryan", None)[0] == "en_US-ryan-high" and v.resolve(None, None)[0] == "en_US-lessac-medium"
          and v.resolve("en_GB-alan-medium", None)[0] == "en_GB-alan-medium", "")
    check("speech: an unknown voice, an ambiguous one and a wrong speaker are refused with the reason",
          "no voice" in (raises(v.resolve, "zzz", None) or "") and "more than one" in (raises(v.resolve, "en_", None) or "")
          and "no speaker" in (raises(v.resolve, "vctk", "p1") or "") and "just one" in (raises(v.resolve, "lessac", "x") or "")
          and v.resolve("vctk", "p239") == ("en_GB-vctk-medium", "p239"), "")
    out = work / "t.ogg"
    srv_.log.clear()
    res = speech.speak("Hello there. [pause 1s] Fine now.", v, out, "ryan")
    sent = [d for t, d in srv_.log if t == "synthesize"]
    check("speech: each sentence is spoken on its own, with the voice asked for",
          [d["text"] for d in sent] == ["Hello there.", "Fine now."] and sent[0]["voice"] == {"name": "en_US-ryan-high"}, sent)
    t1, t2 = res["timings"]
    check("speech: timings follow the sentences' lengths, the gap and the pause",
          abs(t1["start_s"]) < 1e-6 and abs((t1["end_s"] - t1["start_s"]) - 12 * 0.05) < 0.02
          and abs(t2["start_s"] - (t1["end_s"] + 0.4 + 1.0)) < 0.02 and abs(res["duration_s"] - t2["end_s"]) < 0.02, res)
    probe = assets.probe_streams(out)
    check("speech: the file is Ogg Opus of that length", out.read_bytes()[:4] == b"OggS" and abs(probe["duration_s"] - res["duration_s"]) < 0.1
          and probe.get("has_audio"), probe)
    slow = speech.speak("Hello there. Fine now.", v, work / "slow.ogg", None, speed=0.5)
    fast = speech.speak("Hello there. Fine now.", v, work / "fast.ogg", None, speed=1.0)
    check("speech: speed 0.5 makes the speech twice as long (the gap stays)",
          abs((slow["timings"][0]["end_s"]) - 2 * (fast["timings"][0]["end_s"])) < 0.05, (slow["timings"], fast["timings"]))
    check("speech: a voice the server fails on is reported as the server's, with a hint to try another",
          "try another" in (raises(speech.speak, "Hi.", v, work / "b.ogg", "en_GB-broken-medium") or ""), "")
    check("speech: nothing to say, too long and a bad speed are refused",
          all(raises(speech.speak, t, v, work / "x.ogg", None, **kw) for t, kw in
              (("  ", {}), ("a" * 7000, {}), ("Hi.", {"speed": 3}), ("Hi.", {"gap_s": 99}), ("x. " * 200, {}))), "")
    check("speech: a server that isn't there is a plain message",
          "can't reach" in (raises(speech.speak, "Hi.", speech.Voices("127.0.0.1", 1, None), work / "n.ogg") or ""), "")

    # ---- through the author server
    a = srv.Author(o)
    a.call("new_draft", {"name": "d", "title": "D"})
    r = a.call("make_speech", {"text": "Breathe in. Let go.", "voice": "ryan"})
    check("speech: make_speech writes into generated/, adds the file to the draft, and returns the timings",
          r["file"].startswith("generated/speech-") and r["media"] == "media/" + r["file"].split("/")[1]
          and r["added_to_draft"] == "d" and len(r["timings"]) == 2 and r["voice"] == "en_US-ryan-high"
          and (work / "media" / r["file"]).is_file() and (work / "media" / (r["file"] + ".info.json")).is_file(), r)
    n_calls = len([1 for t, _ in srv_.log if t == "synthesize"])
    r2 = a.call("make_speech", {"text": "Breathe in. Let go.", "voice": "ryan"})
    check("speech: the same request again is the file already made, with no more work for the server",
          r2["reused"] and r2["file"] == r["file"] and r2["timings"] == r["timings"]
          and len([1 for t, _ in srv_.log if t == "synthesize"]) == n_calls, r2)
    r3 = a.call("make_speech", {"text": "Breathe in. Let go.", "voice": "ryan", "name": "my voice", "add_to_draft": False})
    check("speech: a name of its own is kept, and add_to_draft false leaves the draft alone",
          r3["file"] == "generated/my_voice.ogg" and r3["added_to_draft"] is None and "media/my_voice.ogg" not in a.get("d").media, r3)
    check("speech: a name already taken is refused, never overwritten",
          "already there" in (raises(a.call, "make_speech", {"text": "Other.", "name": "my voice"}) or ""), "")
    a.get("d").add_events([{"t": 0, "type": "audio", "track": "voice", "file": r["media"]}, {"t": 8, "type": "end"}])
    check("speech: the voice goes in a recording as a voice track", not a.get("d").problems()[0], a.get("d").problems())
    check("speech: no speech tools without a server, and make_speech says so",
          "make_speech" in srv.available(o) and "make_speech" not in srv.available(Options())
          and "list_voices" not in srv.available(Options()) and "no speech server" in (raises(srv.Author(Options(media_dirs=[work / "m2"])).call, "make_speech", {"text": "Hi."}) or ""), "")

    # ---- simple stills
    A = lambda kind, **p: assets.make_still(kind, {"width": 200, "height": 100, **p})            # noqa: E731
    img = A("solid", color="#336699")
    check("assets: a solid colour", px(img, 5, 5) == (0x33, 0x66, 0x99) and img.size == (200, 100), px(img, 5, 5))
    g = A("gradient", colors=["#000000", "#ffffff"], angle=0)
    check("assets: a gradient runs from the first colour to the last, left to right at angle 0",
          px(g, 0, 50)[0] < 10 and px(g, 199, 50)[0] > 245 and abs(px(g, 100, 50)[0] - 128) < 8, (px(g, 0, 50), px(g, 199, 50)))
    g = A("gradient", colors=["#000000", "#ffffff"], angle=90)
    check("assets: ... and top to bottom at 90", px(g, 100, 0)[0] < 10 and px(g, 100, 99)[0] > 245, "")
    r_ = A("radial", colors=["#ffffff", "#000000"])
    check("assets: a radial is the first colour in the middle and the last at the corners", px(r_, 100, 50)[0] > 240 and px(r_, 0, 0)[0] < 25, (px(r_, 100, 50), px(r_, 0, 0)))
    n1, n2, n3 = A("noise", seed=1), A("noise", seed=1), A("noise", seed=2)
    check("assets: noise is the same for the same seed, different for another, and uses the range",
          list(n1.getdata()) == list(n2.getdata()) and list(n1.getdata()) != list(n3.getdata()) and len({px(n1, x, 50) for x in range(0, 200, 7)}) > 8, "")
    pt = A("pattern", style="checker", colors=["#000000", "#ffffff"], scale=0.5)
    check("assets: a checker alternates", px(pt, 10, 10) != px(pt, 60, 10) and px(pt, 10, 10) == px(pt, 60, 60), (px(pt, 10, 10), px(pt, 60, 10)))
    tc = A("text_card", text="HI", background="#000000", color="#ffffff", size=0.4)
    check("assets: a text card has light letters on its background", max(px(tc, x, 50)[0] for x in range(200)) > 200 and px(tc, 0, 0) == (0, 0, 0), "")
    check("assets: sizes, colours and kinds are checked",
          all(raises(fn) for fn in (lambda: A("solid", width=99999), lambda: A("solid", color="red"), lambda: A("gradient", colors=["#000000"]),
                                    lambda: A("pattern", style="x"), lambda: A("text_card", text=""), lambda: A("nope"))), "")
    check("assets: sbs repeats the picture for both eyes", assets.sbs(g).size == (400, 100) and px(assets.sbs(g), 300, 99) == px(g, 100, 99), "")

    # ---- through make_asset
    m1 = assets.make_asset(o, "still:gradient", {"colors": ["#102030", "#a0c0e0"], "width": 320, "height": 180, "layout": "sbs"}, None)
    check("assets: make_asset writes a PNG into generated/ with its info, and says its layout",
          m1["file"].startswith("generated/still-gradient-") and m1["layout"] == "sbs" and m1["width"] == 640 and m1["kind"] == "image"
          and (work / "media" / m1["file"]).is_file(), m1)
    m1b = assets.make_asset(o, "still:gradient", {"colors": ["#102030", "#a0c0e0"], "width": 320, "height": 180, "layout": "sbs"}, None)
    check("assets: the same request again reuses the file", m1b["reused"] and m1b["file"] == m1["file"], m1b)
    m2 = assets.make_asset(o, "still:solid", {"color": "#ff0000", "width": 64, "height": 64}, "red")
    check("assets: a name is used, and again is refused", m2["file"] == "generated/red.png" and "already there" in (raises(assets.make_asset, o, "still:solid", {}, "red") or ""), m2)
    check("assets: an unknown kind names the choices", "still:<" in (raises(assets.make_asset, o, "still:nope", {}, None) or "")
          and bool(raises(assets.make_asset, o, "video", {}, None)), "")
    vid = assets.make_asset(o, "video:colorcycle", {"seconds": 2, "width": 160, "height": 90, "layout": "sbs"}, "cycle")
    vp = assets.probe_streams(work / "media" / vid["file"])
    check("assets: a colour-cycle video is an MP4 of the length and (side-by-side) width asked", abs(vp["duration_s"] - 2) < 0.2
          and vp["width"] == 320 and vp["height"] == 90 and vid["loops_seamlessly"], (vp, vid))
    vb = assets.make_asset(o, "video:breathing", {"seconds": 2, "width": 160, "height": 90}, "breath")
    check("assets: a breathing video is made too", (work / "media" / vb["file"]).stat().st_size > 1000, vb)
    check("assets: a video over the limits is refused", bool(raises(assets.make_asset, o, "video:colorcycle", {"seconds": 9999}, None))
          and bool(raises(assets.make_asset, o, "video:colorcycle", {"width": 5000}, None)), "")
    for kind, params in (("sound:drone", {"seconds": 3, "fade_s": 1}), ("sound:noise", {"seconds": 3, "color": "brown", "lowpass_hz": 800}),
                         ("sound:silence", {"seconds": 2})):
        s_ = assets.make_asset(o, kind, params, None)
        pr = assets.probe_streams(work / "media" / s_["file"])
        check(f"assets: {kind} is an Ogg Opus file of the length asked", abs(pr["duration_s"] - params["seconds"]) < 0.2 and pr["channels"] == 2, pr)
    dr = assets.describe_media(authoring.Library(o), assets.make_asset(o, "sound:drone", {"seconds": 3}, None)["file"])
    check("assets: a generated drone is quiet (level -12 dB) and not silent", -40 < dr["peak_db"] < -9, dr)
    check("assets: freqs and noise colours are checked", bool(raises(assets.make_asset, o, "sound:drone", {"freqs": [5]}, None))
          and bool(raises(assets.make_asset, o, "sound:noise", {"color": "blue"}, None)), "")

    # ---- looking at media
    lib = authoring.Library(o)
    d = assets.describe_media(lib, m1["file"])
    check("assets: describe_media of a picture: size, layout guess, how it was made",
          d["width"] == 640 and d["layout_guess"]["layout"] == "sbs" and d["made_by"]["generator"] == "still:gradient", d)
    wide = assets.make_asset(o, "still:solid", {"width": 1600, "height": 400}, "wide")
    check("assets: a very wide picture is guessed side by side", assets.describe_media(lib, wide["file"])["layout_guess"]["layout"] == "sbs", "")
    check("assets: a name says its layout too", assets.guess_layout("film_hsbs.mp4", 1920, 1080)["layout"] == "hsbs"
          and assets.guess_layout("film.mp4", 1920, 1080)["layout"] == "mono", "")
    ds = assets.describe_media(lib, r["file"])
    check("assets: describe_media of speech carries its length, loudness and sentence timings", ds["kind"] == "sound" and ds["duration_s"] > 1
          and "mean_db" in ds and len(ds["timings"]) == 2, ds)
    from PIL import Image
    j, text = assets.look_at_media(lib, m1["file"])
    check("assets: look_at_media of a picture is a JPEG of the whole picture", j[:2] == b"\xff\xd8" and Image.open(io.BytesIO(j)).size[0] == 640, "")
    j, text = assets.look_at_media(lib, vid["file"], 4)
    check("assets: ... of a video a sheet of frames", j[:2] == b"\xff\xd8" and Image.open(io.BytesIO(j)).size[0] == 960, Image.open(io.BytesIO(j)).size)
    j, text = assets.look_at_media(lib, r["file"])
    check("assets: ... of a sound its waveform", j[:2] == b"\xff\xd8" and Image.open(io.BytesIO(j)).size == (1000, 200), "")
    check("assets: a file outside the library can't be looked at", all(raises(assets.look_at_media, lib, f) for f in ("../x.png", "/etc/passwd", "nothere.png")), "")

    # ---- generators
    gen = work / "gen.py"
    gen.write_text("import sys, json\nfrom PIL import Image\nargs = sys.argv[1:]\nout = args[-1]\n"
                   "open(out + '.args', 'w').write(json.dumps(args))\n"
                   "if 'FAIL' in args: sys.exit('it broke')\n"
                   "if 'NOTHING' in args: sys.exit(0)\n"
                   "Image.new('RGB', (32, 32), (255, 0, 0)).save(out, 'PNG')\n")
    cfg = work / "generators.json"
    cfg.write_text(json.dumps({"generators": {"image": {
        "description": "makes a red square", "extension": "png", "timeout": 30,
        "command": [sys.executable, str(gen), "--prompt", "{prompt}", "--style", "{style}", "{out}"],
        "params": {"prompt": {"description": "what", "required": True}, "style": {"description": "how", "default": "plain"}}}}}))
    gens = assets.load_generators(cfg)
    check("generators: the file is read, and described with its params", list(gens) == ["image"]
          and assets.describe_generators(gens)[0]["params"]["prompt"]["required"] and assets.describe_generators(gens)[0]["makes"] == "image", "")
    g1 = assets.run_generator(o, gens, "image", {"prompt": "a cat; rm -rf / \"x\" $(true)"}, None)
    made = work / "media" / g1["file"]
    check("generators: the command runs, its file goes into generated/ with its info", made.is_file() and g1["kind"] == "image"
          and (work / "media" / (g1["file"] + ".info.json")).is_file(), g1)
    seen = json.loads((made.parent / (made.stem + ".part.png.args")).read_text())
    check("generators: a value is one argument whatever it holds (no shell), and defaults fill in",
          seen[1] == "a cat; rm -rf / \"x\" $(true)" and seen[3] == "plain" and seen[0] == "--prompt", seen)
    g2 = assets.run_generator(o, gens, "image", {"prompt": "a cat; rm -rf / \"x\" $(true)"}, None)
    check("generators: the same request again is reused", g2.get("reused") and g2["file"] == g1["file"], g2)
    check("generators: unknown generators, unknown or missing params are refused",
          "no generator" in (raises(assets.run_generator, o, gens, "x", {}, None) or "")
          and "no parameter" in (raises(assets.run_generator, o, gens, "image", {"prompt": "a", "size": 1}, None) or "")
          and "needs prompt" in (raises(assets.run_generator, o, gens, "image", {}, None) or ""), "")
    check("generators: a command that fails says why; one that makes no file says so",
          "it broke" in (raises(assets.run_generator, o, gens, "image", {"prompt": "FAIL"}, None) or "")
          and "no file" in (raises(assets.run_generator, o, gens, "image", {"prompt": "NOTHING"}, None) or ""), "")
    bad = work / "bad.json"
    bad.write_text(json.dumps({"generators": {"x": {"command": ["echo"], "extension": "png"}}}))
    check("generators: a command with no {out}, or an extension that isn't media, is refused", bool(raises(assets.load_generators, bad))
          and bool(raises(assets.load_generators, work / "missing.json")), "")
    o2 = Options(media_dirs=[work / "media"], builtin_dir=work / "nb", work_dir=work / "drafts", out_dir=work / "out", generators=cfg)
    a2 = srv.Author(o2)
    a2.call("new_draft", {"name": "g", "title": "G"})
    res = a2.call("run_generator", {"generator": "image", "params": {"prompt": "dog"}})
    check("generators: through the author server the file is added to the draft",
          res["media"].startswith("media/image-") and "run_generator" in srv.available(o2) and "run_generator" not in srv.available(Options()), res)

    # ---- the tools over stdio, as an AI would use them
    lines = [{"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
             {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "look_at_media", "arguments": {"file": m1["file"]}}},
             {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "make_speech", "arguments": {"text": "Hello. World.", "voice": "alan"}}},
             {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "list_voices", "arguments": {"language": "en_US"}}},
             {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "make_asset", "arguments": {"kind": "still:solid", "params": {"color": "nope"}}}}]
    out_ = io.StringIO()
    srv.serve(a, io.StringIO("\n".join(json.dumps(x) for x in lines)), out_)
    rep = {x["id"]: x["result"] for x in map(json.loads, out_.getvalue().splitlines())}
    names = {t["name"] for t in rep[1]["tools"]}
    check("assets mcp: the tools are offered", {"make_speech", "list_voices", "make_asset", "describe_media", "look_at_media"} <= names, sorted(names))
    check("assets mcp: look_at_media answers with an image and the description", rep[2]["content"][0]["type"] == "image" and "width" in rep[2]["content"][1]["text"], rep[2]["content"][0]["type"])
    check("assets mcp: make_speech answers with the timings as text", not rep[3]["isError"] and "timings" in rep[3]["content"][0]["text"], rep[3])
    check("assets mcp: list_voices filters by language and a bad asset is an error with the reason",
          "ryan" in rep[4]["content"][0]["text"] and "alan" not in rep[4]["content"][0]["text"] and rep[5]["isError"] and "colour" in rep[5]["content"][0]["text"], rep[5])
    ref = srv.reference(o)
    check("assets mcp: the reference tells how to make and use assets", "make_speech" in ref and "text_card" in ref and "start_s" in ref, "")
    srv_.shutdown()
