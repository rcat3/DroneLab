"""Offline authoring: the vocabulary, the checks on cues, toys, media, saving a signed file, and the MCP server over stdio."""
from __future__ import annotations

import ast
import base64
import io
import json
import tempfile
import zipfile
from pathlib import Path

import authoring
import effects
import hivesight_author_mcp as srv
import recording
from authoring import Draft, Options
from recording import RecordingError


def raises(fn, *a, **kw) -> str | None:
    try:
        fn(*a, **kw)
    except RecordingError as e:
        return str(e)
    return None


def run(check):
    work = Path(tempfile.mkdtemp(prefix="authortest"))
    media = work / "media"
    (media / "sub").mkdir(parents=True)
    (media / "still.png").write_bytes(b"\x89PNG not really")
    (media / "film.mp4").write_bytes(b"film" * 1000)
    (media / "tone.ogg").write_bytes(b"ogg!" * 100)
    (media / "notes.txt").write_text("not media")
    (work / "outside.png").write_bytes(b"x")
    seed = bytes(range(32))
    (work / "identity-seed").write_text(base64.b64encode(seed).decode())
    (work / "shared_preferences.json").write_text(json.dumps({"flutter.username": "Hal"}))

    def opts(**kw) -> Options:
        o = Options(media_dirs=[media], builtin_dir=work / "nobuiltin", out_dir=work / "out",
                    work_dir=work / "drafts", identity=work / "identity-seed", author_name="Hal")
        for k, v in kw.items():
            setattr(o, k, v)
        return o

    # ---- the vocabulary is the sender's
    src = (Path(__file__).resolve().parent.parent / "hivesight_sender.py").read_text()
    tree = ast.parse(src)
    default_state = next(ast.literal_eval(n.value) for n in tree.body
                         if isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") == "DEFAULT_STATE")
    expect, wrong = {}, []
    for sec in recording.SETTING_SECTIONS:
        for k, v in default_state[sec].items():
            if f"{sec}.{k}" not in authoring.LIVE_ONLY:
                expect[f"{sec}.{k}"] = v
    for p, v in expect.items():
        if p not in authoring.SETTINGS or authoring.SETTINGS[p]["default"] != v:
            wrong.append(p)
    wrong += [p for p in authoring.SETTINGS if p not in expect]
    check("author: the settings table is the sender's defaults, section by section", not wrong, wrong)

    # ---- settings
    s = authoring.check_setting
    check("author: a number is range-checked, a bool is a bool, a choice is one of its choices",
          s("fx.fade", 0.5) == 0.5 and raises(s, "fx.fade", 2) and raises(s, "fx.invert", 1)
          and raises(s, "beats.source", "red") and s("beats.source", "pink") == "pink"
          and raises(s, "spiral.arms", 2.5) and s("spiral.arms", 4) == 4, "")
    check("author: a colour is a whole number or #rrggbb", s("color.rgb", "#102030") == 0x102030
          and s("color.rgb", 255) == 255 and raises(s, "color.rgb", "blue") and raises(s, "color.rgb", -1), "")
    check("author: a setting a recording can't set says which ones it can", "spiral" in (raises(s, "spiral.nope", 1) or "")
          and raises(s, "view.k1", 1) and raises(s, "mix.jitter_ms", 40), raises(s, "spiral.nope", 1))

    # ---- cues
    d = Draft("t", opts(), "Test")
    at = d.add_events([{"t": 5, "type": "set", "path": "fx.fade", "value": 0},
                       {"t": 1, "type": "ramp", "path": "fx.fade", "to": 1, "s": 4},
                       {"t": 5, "type": "words", "layer": 0, "text": "Hello", "mode": "breathe", "color": "#ff0000"}])
    check("author: cues are kept in time order, equal times in the order given",
          [e["t"] for e in d.events] == [1, 5, 5] and d.events[1]["type"] == "set" and d.events[2]["type"] == "words"
          and at == [1, 0, 2], (at, d.events))
    n = len(d.events)
    err = raises(d.add_events, [{"t": 6, "type": "set", "path": "fx.fade", "value": 0.2},
                                {"t": 7, "type": "set", "path": "fx.fade", "value": 9}])
    check("author: one wrong cue stops the batch and is named", err and "cue 2 of 2" in err and len(d.events) == n, err)
    for what, cue, word in [
        ("an unknown type", {"t": 1, "type": "explode"}, "unknown cue type"),
        ("a missing time", {"type": "end"}, "t is"),
        ("a stray field", {"t": 1, "type": "set", "path": "fx.fade", "value": 1, "when": 3}, "no field 'when'"),
        ("a ramp of a bool", {"t": 1, "type": "ramp", "path": "fx.invert", "to": 1, "s": 2}, "can't glide"),
        ("a ramp too short", {"t": 1, "type": "ramp", "path": "fx.fade", "to": 1, "s": 0.001}, "seconds"),
        ("a words layer", {"t": 1, "type": "words", "layer": 8, "text": "x"}, "layer"),
        ("a words font", {"t": 1, "type": "words", "layer": 0, "text": "x", "font": "comic"}, "font"),
        ("a words size", {"t": 1, "type": "words", "layer": 0, "text": "x", "size": 3}, "size"),
        ("a words field", {"t": 1, "type": "words", "layer": 0, "text": "x", "sparkle": 1}, "sparkle"),
        ("a picture file not added", {"t": 1, "type": "picture", "source": {"kind": "image", "file": "a.png"}}, "add_media"),
        ("a picture kind", {"t": 1, "type": "picture", "source": {"kind": "hologram"}}, "source kind"),
        ("a transition", {"t": 1, "type": "picture", "source": {"kind": "black"}, "transition": {"effect": "wipe"}}, "transition"),
        ("a video with both", {"t": 1, "type": "video", "paused": True, "seek": 1}, "one of them"),
        ("a toy level", {"t": 1, "type": "toys", "levels": [21]}, "0 to 20"),
        ("a toy pattern", {"t": 1, "type": "toys", "levels": [5], "pattern": "Tsunami"}, "Wave"),
        ("a toy channel", {"t": 1, "type": "toys", "levels": {"V7": 5}}, "V1 to V6"),
    ]:
        e = raises(d.add_events, [cue])
        check(f"author: {what} is refused with the reason", bool(e) and word in e, e)

    # ---- toys: the same bytes the Guide makes (OthersCommand.setVibe)
    tc = authoring.toy_command
    check("author: toys levels make the Vibe set command", base64.b64decode(tc({"levels": [8, 8]}))
          == bytes([0x41, 0x03, 8, 8, 100, 0, 0, 0]), base64.b64decode(tc({"levels": [8, 8]})).hex())
    check("author: a named channel and a pattern", base64.b64decode(tc({"levels": {"V2": 12}, "pattern": "wave", "speed": 150}))
          == bytes([0x41, 0x02, 12, 150, 0, 0, 1]) + b"Wave", "")
    check("author: stop is one byte 0x40", base64.b64decode(tc({"stop": True})) == b"\x40", "")
    check("author: toy_summary reads them back", authoring.toy_summary(tc({"levels": [3, 0, 7]}))
          == {"kind": "set", "levels": {"V1": 3, "V2": 0, "V3": 7}}
          and authoring.toy_summary(tc({"stop": True})) == {"kind": "stop"}
          and authoring.toy_summary(tc({"levels": [4], "pattern": "Surge"}))["pattern"] == "Surge", "")
    d2 = Draft("toys", opts(toys=False))
    check("author: toys can be switched off", "switched off" in (raises(d2.add_events, [{"t": 1, "type": "toys", "levels": [5]}]) or ""), "")

    # ---- E-stim cues: 0x51 set / 0x50 stop, with a consent of their own (feature `estim`, not `toys`)
    ec = authoring.estim_command
    check("author: an E-stim set is 0x51 a b preset effect, a stop 0x50",
          base64.b64decode(ec({"estim": {"a": 30, "b": 20, "preset": "waves"}})) == bytes([0x51, 30, 20, 118, 128])
          and base64.b64decode(ec({"estim_stop": True})) == b"\x50", "")
    for what, cue, word in [
        ("an E-stim level over 100", {"t": 1, "type": "toys", "estim": {"a": 101, "b": 0}}, "0 to 100"),
        ("an E-stim preset name", {"t": 1, "type": "toys", "estim": {"a": 1, "b": 1, "preset": "zap"}}, "preset"),
        ("an E-stim field", {"t": 1, "type": "toys", "estim": {"a": 1, "x": 1}}, "estim"),
    ]:
        e = raises(Draft("e", opts()).add_events, [cue])
        check(f"author: {what} is refused with the reason", bool(e) and word in e, e)
    de = Draft("e", opts())
    de.add_events([{"t": 1, "type": "toys", "estim": {"a": 40, "b": 40}}, {"t": 5, "type": "toys", "estim_stop": True}, {"t": 6, "type": "end"}])
    sm = de.summary()
    check("author: E-stim has its own feature and no Vibe `toys`", "estim" in sm["features"] and "toys" not in sm["features"], sm["features"])
    de.add_events([{"t": 7, "type": "toys", "estim": {"a": 40, "b": 0}}])
    check("author: an E-stim set left playing is warned about", any("toys are left running" in w for w in de.summary()["warnings"]), de.summary())
    check("author: the cue list says what an E-stim cue does", authoring.toy_summary(ec({"estim": {"a": 30, "b": 20}}))["kind"] == "estim", "")

    # ---- the light pulse: off unless allowed, then held to 3 Hz
    d3 = Draft("p", opts())
    check("author: photic is refused by default, in cues and in the start state",
          "switched off" in (raises(d3.add_events, [{"t": 1, "type": "set", "path": "photic.on", "value": True}]) or "")
          and "switched off" in (raises(d3.add_events, [{"t": 1, "type": "ramp", "path": "photic.depth", "to": 1, "s": 2}]) or "")
          and "switched off" in (raises(d3.set_start, {"photic.on": True}) or ""), "")
    d4 = Draft("p2", opts(light_pulse=True))
    d4.add_events([{"t": 1, "type": "set", "path": "photic.on", "value": True}])
    errs, _ = d4.problems()
    check("author: with the pulse allowed, one that follows a fast beat is an error", any("Hz" in e for e in errs), errs)
    d4.add_events([{"t": 0.5, "type": "set", "path": "beats.beat_hz", "value": 2}])
    errs, _ = d4.problems()
    check("author: ... and fine once the beat is slow", not errs, errs)
    d4.add_events([{"t": 3, "type": "ramp", "path": "beats.beat_hz", "to": 8, "s": 5}])
    errs, _ = d4.problems()
    check("author: ... but a ramp up past the limit is caught at its end", any("8 Hz" in e for e in errs), errs)

    # ---- strobing by settings
    d5 = Draft("s", opts())
    d5.add_events([{"t": 1 + i * 0.1, "type": "set", "path": "fx.brightness", "value": 0.4 if i % 2 else -0.4} for i in range(8)])
    errs, _ = d5.problems()
    check("author: the look changing more than 6 times a second is an error", any("times in one second" in e for e in errs), errs)

    # ---- what it does at the end
    de = Draft("e", opts())
    de.add_events([{"t": 1, "type": "set", "path": "fx.brightness", "value": 0.1}])
    check("author: a draft stops at its end unless told to loop",
          de.on_end == "stop" and "on_end" not in de.timeline(), de.timeline())
    de.set_info(on_end="loop")
    check("author: on_end loop is in the timeline, kept with the draft and shown in the summary",
          de.timeline().get("on_end") == "loop" and Draft.load("e", opts()).on_end == "loop" and de.summary()["on_end"] == "loop", de.timeline())
    check("author: an unknown on_end is refused", raises(de.set_info, on_end="bounce") is not None, "")
    saved = de.save()
    zf = zipfile.ZipFile(saved["path"])
    check("author: a looping recording is saved with on_end in its timeline",
          json.loads(zf.read("timeline.json")).get("on_end") == "loop", "")
    bad_tl = {"format": 1, "events": [], "on_end": "bounce"}
    check("author: a timeline with a bad on_end doesn't pass the check", raises(recording.check_timeline, bad_tl) is not None, "")

    # ---- effects and a picture's move, written the way the editor writes them
    dx = Draft("fx", opts())
    dx.add_media("still.png", "still.png")
    dx.add_events([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/still.png"},
                    "motion": {"to": {"zoom": 1.2}}}, {"t": 10, "type": "end"}])
    i = dx.add_effect("dim", 0, 3, {"fx.fade": 0}, fade_out=3)
    dx.add_effect("spiral", 4, 5, {"spiral.amount": 0.5}, fade_in=1, fade_out=1)
    ev = dx.timeline()["events"]
    dim = [e for e in ev if e.get("fxg") == 1 and e["path"] == "fx.fade"]
    check("effects: a fade in is a set to black, a ramp back to full over its fade out, then a set at its end",
          [(e["type"], e["path"], e.get("value", e.get("to")), e["t"]) for e in dim] ==
          [("set", "fx.fade", 0.0, 0.0), ("ramp", "fx.fade", 1.0, 0.0), ("set", "fx.fade", 1.0, 3.0)], dim)
    check("effects: the first cue of an effect carries the whole clip, which is what the editor reads back",
          "fxclip" in dim[0] and dim[0]["fxclip"]["cue"] == {"type": "effect", "effect": "dim", "params": {"fx.fade": 0.0, "mix.master": 0.0}}
          and dim[0]["fxclip"]["fadeOut"] == 3.0 and all("fxclip" not in e for e in dim[1:]), dim[0])
    sp = [e for e in ev if e.get("fxg") == 2]
    check("effects: a spiral glides in from nothing and back out, the settings that don't fade are set and put back",
          any(e["type"] == "ramp" and e["path"] == "spiral.amount" and e["to"] == 0.5 and e["s"] == 1.0 for e in sp)
          and any(e["type"] == "ramp" and e["path"] == "spiral.amount" and e["to"] == 0.0 for e in sp)
          and sp[-1]["t"] == 9.0, sp)
    mg = [e for e in ev if e.get("mg")]
    check("effects: a picture's motion is a set to where it starts and a ramp to where it ends, tagged, just after its picture",
          [(e["type"], e["path"]) for e in mg] == [("set", "image.zoom"), ("ramp", "image.zoom"), ("set", "image.x"), ("set", "image.y")]
          and ev.index(mg[0]) > ev.index(next(e for e in ev if e["type"] == "picture"))
          and mg[1]["to"] == 1.2 and mg[1]["s"] == 10.0, mg)
    check("effects: they are kept with the draft",
          Draft.load("fx", opts()).effects == dx.effects and len(dx.list_effects()) == 2 and dx.summary()["effects"] == 2, "")
    check("effects: an unknown effect or setting, or a bad value, is refused",
          raises(dx.add_effect, "sparkle", 0, 1) is not None and raises(dx.add_effect, "spiral", 0, 1, {"spiral.nope": 1}) is not None
          and raises(dx.add_effect, "spiral", 0, 1, {"spiral.amount": 9}) is not None
          and raises(dx.add_effect, "dim", 0, 2, fade_in=2, fade_out=2) is not None, "")
    check("effects: motion on a video, or out of range, is refused",
          raises(dx.add_events, [{"t": 1, "type": "picture", "source": {"kind": "color", "rgb": "#000000"}, "motion": {"to": {"zoom": 2}}}]) is not None
          and raises(dx.add_events, [{"t": 1, "type": "picture", "source": {"kind": "image", "file": "media/still.png"},
                                      "motion": {"to": {"zoom": 9}}}]) is not None, "")
    pic = lambda **k: [{"t": 1, "type": "picture", "source": {"kind": "image", "file": "media/still.png", **k}}]
    check("360: a heading and carry flags go in a 360 picture's source, and are refused elsewhere or out of range",
          raises(dx.add_events, pic(layout="eq", heading_yaw=90, heading_pitch=-10, carry_yaw=True, carry_pitch=False)) is None
          and raises(dx.add_events, pic(heading_yaw=90)) is not None
          and raises(dx.add_events, pic(layout="eq", heading_yaw=200)) is not None
          and raises(dx.add_events, pic(layout="eq", heading_pitch=95)) is not None
          and raises(dx.add_events, pic(layout="eq", carry_yaw="yes")) is not None, "")
    dd = Draft("dissolve", opts())
    dd.add_media("still.png", "still.png")
    dd.add_events([{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/still.png"}, "motion": {"to": {"zoom": 1.2, "x": 0.4}}},
                   {"t": 10, "type": "picture", "source": {"kind": "image", "file": "media/still.png"}, "transition": {"effect": "dissolve", "s": 2},
                    "motion": {"from": {"zoom": 1.0}, "to": {"zoom": 1.1}}}, {"t": 20, "type": "end"}])
    import preview as _pv
    st = _pv.state_at(dd.timeline(), 10.5)
    check("preview: the picture going out under a dissolve keeps the framing it had, the next picture's starting framing isn't put on it",
          st["under"] is not None and abs(st["under"]["look"]["zoom"] - 1.2) < 1e-6 and abs(st["under"]["look"]["x"] - 0.4) < 1e-6
          and abs(float(st["values"]["image.zoom"]) - 1.0) < 0.01, st["under"])
    dg = Draft("gap", opts())
    dg.add_effect("dim", 0.1, 2, {"fx.fade": 0}, fade_out=2)
    st0 = _pv.state_at(dg.timeline(), 0.05)
    check("effects: a fade in from black that starts just after 0 s keeps the picture and the sound dark until it does",
          dg.start.get("fx", {}).get("fade") == 0 and dg.start.get("mix", {}).get("master") == 0
          and float(st0["values"]["mix.master"]) == 0 and float(st0["values"]["fx.fade"]) == 0, dg.start)
    dh = Draft("fadeout", opts())
    dh.add_effect("dim", 5, 4, {"fx.fade": 0}, fade_in=2)
    check("effects: a fade out later in the recording changes nothing at the start", "mix" not in dh.start and "fx" not in dh.start, dh.start)
    check("effects: removing one leaves the others", dx.remove_effects([i]) == 1 and [c["cue"]["effect"] for c in dx.effects] == ["spiral"], "")
    here = Path(__file__).resolve().parents[3] / "app" / "lib" / "comm" / "hivesight_effects.dart"
    if here.is_file():
        import re as _re
        dart = {}
        text = here.read_text()
        text = text[text.index("const effectDefs"):text.index("EffectDef? effectDef(")]
        for chunk in text.split("EffectDef('")[1:]:
            dart[chunk.split("'")[0]] = _re.findall(r"EffectParam\(\s*'([\w.]+)'", chunk)
        check("effects: the effect tables here have the same effects and settings as the editor's (hivesight_effects.dart)",
              {k: list(effects.effect_params(k)) for k in effects.EFFECTS} == dart, (dart, list(effects.EFFECTS)))

    # ---- media
    dm = Draft("m", opts())
    lib = authoring.Library(dm.o)
    names = [m["file"] for m in lib.listing()]
    check("author: the library lists pictures, videos and sounds, not other files",
          sorted(names) == ["film.mp4", "still.png", "tone.ogg"], names)
    check("author: a name outside the library is refused: absolute, up a folder, or not media",
          all(raises(dm.add_media, f) for f in (str(work / "outside.png"), "../outside.png", "notes.txt", "nothere.png", "")), "")
    (media / "link.png").symlink_to(work / "outside.png")
    check("author: a link out of the library is refused", bool(raises(dm.add_media, "link.png")), "")
    info = dm.add_media("still.png")
    dm.add_media("film.mp4", "my film.mp4")
    dm.add_media("tone.ogg")
    check("author: add_media names it under media/", info["name"] == "media/still.png" and "media/my film.mp4" in dm.media, info)
    again = dm.add_media("media/still.png", "other.png")
    check("author: adding what is already in the draft changes nothing", again.get("already_in_draft") and "media/other.png" not in dm.media, again)
    check("author: a made file's draft name is not a library name for add_media",
          dm.add_media("media/tone.ogg")["name"] == "media/tone.ogg", "")
    check("author: a library name in a cue is added to the draft", dm.media_name("tone.ogg", ("sound",)) == "media/tone.ogg"
          and "isn't in the draft or the library" in (raises(dm.media_name, "nothere.png", ("image",)) or ""), "")
    check("author: a ramp with from says how to start it", "set` it first" in (raises(dm.add_events, [{"t": 1, "type": "ramp", "path": "fx.fade", "from": 0, "to": 1, "s": 2}]) or ""), "")
    check("author: a picture's file must be the right kind",
          "not video" in (raises(dm.add_events, [{"t": 1, "type": "picture", "source": {"kind": "file", "file": "still.png"}}]) or "")
          and "not sound" in (raises(dm.add_events, [{"t": 1, "type": "audio", "track": "music", "file": "still.png"}]) or ""), "")

    # ---- a whole recording, saved and read back
    dm.set_start({"fx.fade": 0, "beats.on": True})
    dm.add_events([
        {"t": 0, "type": "picture", "source": {"kind": "image", "file": "still.png", "layout": "mono"}},
        {"t": 1, "type": "ramp", "path": "fx.fade", "to": 1, "s": 3},
        {"t": 4, "type": "picture", "source": {"kind": "file", "file": "my film.mp4", "layout": "sbs", "loop": True},
         "transition": {"effect": "dissolve", "s": 2}},
        {"t": 5, "type": "audio", "track": "music", "file": "media/tone.ogg", "gain": 0.5, "fade_s": 2},
        {"t": 6, "type": "words", "layer": 1, "text": "Let go"},
        {"t": 8, "type": "toys", "levels": [6]},
        {"t": 12, "type": "toys", "stop": True},
        {"t": 14, "type": "end"}])
    dm.set_info(description="A test.")
    summ = dm.summary()
    check("author: a good draft validates, with its features and length",
          not summ["errors"] and summ["length_s"] == 14 and {"toys", "words", "video", "images", "music"} <= set(summ["features"]),
          summ)
    st = dm.state_at(2.0)
    check("author: state_at glides a ramp and shows the picture", st["settings_changed_from_default"].get("fx.fade") == 0.3333
          and st["picture"]["kind"] == "image" and st["gliding"] == ["fx.fade"], st)
    st = dm.state_at(9.0)
    check("author: state_at shows words, music and toys", [w["text"] for w in st["words"]] == ["Let go"]
          and st["sounds"][0]["file"] == "media/tone.ogg" and st["toys"]["levels"]["V1"] == 6 and st["picture"]["kind"] == "file", st)
    saved = dm.save()
    path = Path(saved["path"])
    manifest, timeline = recording.verify(path)
    check("author: save writes a file that verifies, signed by the identity's key",
          path.suffix == ".hivesight" and manifest["author"]["key"] == recording.key_hex(authoring.load_key(work / "identity-seed"))
          and manifest["author"]["name"] == "Hal", manifest["author"])
    check("author: it is marked as made by hand, with nothing saying otherwise",
          manifest["origin"] == "hand" and "claude" not in json.dumps(manifest).lower() and "ai" not in manifest["author"]["name"].lower(), manifest["origin"])
    with zipfile.ZipFile(path) as z:
        kinds = {i.filename: i.compress_type for i in z.infolist()}
        film = z.read("media/my film.mp4")
    check("author: the media comes in stored, whole and under media/, only what is used",
          set(kinds) == {"manifest.json", "manifest.sig", "timeline.json", "media/still.png", "media/my film.mp4", "media/tone.ogg"}
          and set(kinds.values()) == {0} and film == b"film" * 1000 and timeline["events"][-1]["type"] == "end", sorted(kinds))
    again = dm.save()
    check("author: saving again never overwrites", again["path"] != saved["path"] and Path(saved["path"]).exists(), again["path"])
    lonely = Draft("lonely", opts(), "No End")
    lonely.add_events([{"t": 0, "type": "set", "path": "fx.fade", "value": 1}, {"t": 2, "type": "ramp", "path": "spiral.amount", "to": 1, "s": 5}])
    out = lonely.save()
    check("author: save adds the end where the last cue finishes", recording.verify(out["path"])[1]["events"][-1] == {"t": 7.0, "type": "end"}, out)
    check("author: saving with no key says so", "identity" in (raises(Draft("k", opts(identity=work / "nokey")).save) or ""), "")

    # ---- drafts survive a restart
    back = Draft.load("m", opts())
    check("author: a draft is kept on disk and comes back whole", back.events == dm.events and back.media == dm.media
          and back.start == dm.start and back.title == dm.title and "m" in Draft.names(opts()), "")

    # ---- recording.build streams files (no behaviour change)
    big = work / "big.bin"
    big.write_bytes(b"0123456789" * 300000)
    p2 = work / "stream.hivesight"
    m2 = recording.build(p2, title="s", author=authoring.load_key(work / "identity-seed"), author_name="x",
                         timeline={"start": {}, "events": [{"t": 0, "type": "end"}]},
                         media={"media/big.bin": big, "media/small.bin": b"abc"})
    with zipfile.ZipFile(p2) as z:
        got = z.read("media/big.bin")
    check("author: recording.build takes a file as a file and the hash still matches",
          got == big.read_bytes() and m2["files"]["media/big.bin"]["size"] == 3000000
          and recording.verify(p2)[0]["files"]["media/small.bin"]["size"] == 3, "")

    # ---- the MCP server over stdio
    a = srv.Author(opts())
    lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
             {"jsonrpc": "2.0", "method": "notifications/initialized"},
             {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
             {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "add_events", "arguments": {"events": []}}},
             {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "new_draft", "arguments": {"name": "viaMcp", "title": "Via MCP"}}},
             {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "add_events", "arguments": {"events": [
                 {"t": 0, "type": "set", "path": "fx.fade", "value": 1}, {"t": 3, "type": "end"}]}}},
             {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "save", "arguments": {}}},
             {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "reference", "arguments": {}}}]
    outp = io.StringIO()
    srv.serve(a, io.StringIO("\n".join(json.dumps(x) for x in lines)), outp)
    rep = {r["id"]: r for r in map(json.loads, outp.getvalue().splitlines())}
    check("author mcp: it answers each request and skips notifications", sorted(rep) == [1, 2, 3, 4, 5, 6, 7], sorted(rep))
    tools = {t["name"] for t in rep[2]["result"]["tools"]}
    check("author mcp: it offers the authoring tools, none that touch a live session",
          {"reference", "new_draft", "add_events", "add_media", "state_at", "validate", "save"} <= tools
          and not tools & {"set", "take", "toys", "get_preview"}, sorted(tools))
    check("author mcp: a cue call with no draft is a tool error with a reason",
          rep[3]["result"]["isError"] and "new_draft" in rep[3]["result"]["content"][0]["text"], rep[3])
    check("author mcp: a draft is made, filled and saved through the tools",
          not rep[4]["result"]["isError"] and not rep[5]["result"]["isError"] and not rep[6]["result"]["isError"]
          and Path(json.loads(rep[6]["result"]["content"][0]["text"])["path"]).name == "Via MCP.hivesight", rep[6])
    ref = rep[7]["result"]["content"][0]["text"]
    check("author mcp: the reference lists the cues and settings and what is allowed",
          "words_append" in ref and "spiral.amount" in ref and "light pulse (photic.*): OFF" in ref and "toys: allowed" in ref, ref[:80])
    on = srv.reference(opts(light_pulse=True, toys=False))
    check("author mcp: the reference says when toys are off and the pulse is on",
          "toys: OFF" in on and "photic.*): allowed" in on, "")
    bad = srv.handle({"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "add_events", "arguments": {"events": [{"t": 1, "type": "set", "path": "x.y", "value": 1}]}}}, a)
    check("author mcp: a refused cue is a tool error with the reason", bad["result"]["isError"] and "x.y" in bad["result"]["content"][0]["text"], bad)
