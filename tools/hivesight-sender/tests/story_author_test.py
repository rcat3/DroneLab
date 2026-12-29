"""Making a story with the authoring tools (authoring_story.py, hivesight_author_mcp.py): scenes, exits, story cues,
the limits across jumps, simulate, save."""
from __future__ import annotations

import base64
import io
import json
import tempfile
import zipfile
from pathlib import Path

import hivesight_author_mcp as srv
import recording
import authoring
from authoring import Options
from recording import RecordingError


def run(check):
    work = Path(tempfile.mkdtemp(prefix="storyauthor"))
    (work / "identity-seed").write_text(base64.b64encode(bytes(range(32))).decode())
    (work / "shared_preferences.json").write_text(json.dumps({"flutter.username": "Hal"}))

    def opts(**kw) -> Options:
        o = Options(media_dirs=[work], builtin_dir=work / "none", out_dir=work / "out", work_dir=work / "drafts",
                    identity=work / "identity-seed", author_name="Hal")
        for k, v in kw.items():
            setattr(o, k, v)
        return o

    def refused(fn, *a, **kw):
        try:
            fn(*a, **kw)
        except RecordingError as e:
            return str(e)
        return None

    a = srv.Author(opts())
    call = a.call
    call("new_story", {"name": "tour", "title": "Tour", "entry": "intro", "vars": {"rounds": 0}})
    call("add_scene", {"scene": "toys"})
    call("add_scene", {"scene": "plain"})
    call("add_scene", {"scene": "core"})
    call("add_events", {"scene": "intro", "events": [
        {"t": 0, "type": "picture", "source": {"kind": "color", "rgb": "#103040"}},
        {"t": 1, "type": "words", "layer": 0, "text": "Hello {{toy_count}}"},
        {"t": 4, "type": "choice", "options": [{"when": "toy_count >= 1", "do": {"do": "goto", "scene": "toys", "transition": {"effect": "fade", "s": 2}}}],
         "default": {"do": "goto", "scene": "plain", "cut": True}}]})
    call("add_events", {"scene": "toys", "events": [
        {"t": 1, "type": "marker", "name": "mid"}, {"t": 3, "type": "set_var", "name": "rounds", "add": 1},
        {"t": 5, "type": "jump", "do": {"do": "goto", "scene": "core", "at": "deep", "transition": {"effect": "dissolve", "s": 1}}}]})
    call("add_events", {"scene": "plain", "events": [{"t": 1, "type": "words", "layer": 0, "text": "plain"}]})
    call("add_events", {"scene": "core", "events": [
        {"t": 2, "type": "marker", "name": "deep"}, {"t": 4, "type": "words", "layer": 0, "text": "deep"}]})
    call("set_exit", {"scene": "plain", "do": {"do": "goto", "scene": "core", "at": "deep", "cut": True}})
    call("set_exit", {"scene": "core", "do": {"do": "loop", "count": 2, "then": {"do": "end", "name": "done"}}})

    v = call("validate", {})
    check("story author: a sound story validates", not v["errors"] and v["ends"] == ["done"], str(v["errors"]))
    m = call("story_map", {})
    check("story author: the map says what leads where",
          m["scenes"]["core"]["entered_from"] == ["core", "plain", "toys"] and m["scenes"]["core"]["markers"] == {"deep": 2.0}
          and m["nothing_leads_to"] == [] and m["scenes"]["intro"]["leads_to"] == ["plain", "toys"], str(m["scenes"]["core"]))

    # the same story, two ways
    s0 = call("simulate", {"facts": {"toy_count": 0}})
    s2 = call("simulate", {"facts": {"toy_count": 2}})
    check("story author: simulate takes the plain way with no toys", s0["end"] == "done" and "toys" in s0["not_visited"]
          and s0["visits"]["core"] == 2, str(s0["log"]))
    check("story author: simulate takes the toys way, with its transitions, and counts the variable",
          s2["end"] == "done" and "plain" in s2["not_visited"] and s2["vars"]["rounds"] == 1
          and any("tr=fade:2" in x for x in s2["log"]) and any("tr=dissolve:1" in x for x in s2["log"]), str(s2["log"]))
    check("story author: simulate can start a path with variables and visits set",
          call("simulate", {"facts": {"toy_count": 2}, "vars": {"rounds": 5}})["vars"]["rounds"] == 6
          and refused(call, "simulate", {"facts": {"nope": 1}}) is not None
          and refused(call, "simulate", {"vars": {"nope": 1}}) is not None, "")

    check("story author: simulate takes the toy-type facts",
          call("simulate", {"facts": {"toy_count": 2, "estim_count": 1, "has_estim": True}})["end"] == "done", "")

    # a choice put to the viewer
    call("new_story", {"name": "asky", "title": "Asked", "entry": "hall"})
    call("add_scene", {"draft": "asky", "scene": "left"})
    call("add_scene", {"draft": "asky", "scene": "right"})
    call("add_scene", {"draft": "asky", "scene": "stay"})
    call("add_events", {"draft": "asky", "scene": "hall", "events": [
        {"t": 0, "type": "words", "layer": 0, "text": "Hall"},
        {"t": 5, "type": "choice", "ask": {"window": 4, "dwell": 1.5, "layout": "stack"},
         "options": [{"when": "true", "label": "Go left", "icon": "left", "set": {"name": "path", "value": "left"}, "do": {"do": "goto", "scene": "left"}},
                     {"when": "toy_count >= 1", "label": "Go right", "do": {"do": "goto", "scene": "right", "transition": {"effect": "fade", "s": 1}}}],
         "default": {"do": "goto", "scene": "stay"}}]})
    for sc in ("left", "right", "stay"):
        call("add_events", {"draft": "asky", "scene": sc, "events": [{"t": 1, "type": "words", "layer": 0, "text": sc}]})
        call("set_exit", {"draft": "asky", "scene": sc, "do": {"do": "end", "name": sc}})
    av = call("validate", {"draft": "asky"})
    check("story author: a choice put to the viewer validates", not av["errors"], str(av["errors"]))
    first = call("simulate", {"draft": "asky", "facts": {"toy_count": 2}})
    check("story author: simulate picks the first option on offer unless told", first["end"] == "left"
          and any('picked "Go left"' in n for n in first["notes"]), str(first["notes"]))
    right = call("simulate", {"draft": "asky", "facts": {"toy_count": 2}, "viewer": {"hall@5": "go right"}})
    check("story author: simulate can have the viewer look at another option", right["end"] == "right", str(right["notes"]))
    check("story author: an option's set is done when it is taken, and only then",
          first["vars"].get("path") == "left" and right["vars"].get("path") is None, str((first["vars"], right["vars"])))
    nobody = call("simulate", {"draft": "asky", "facts": {"toy_count": 2}, "viewer": {"*": "nothing"}})
    check("story author: ...or say nothing, so the default is taken", nobody["end"] == "stay"
          and any("no answer" in n for n in nobody["notes"]), str(nobody["notes"]))
    hidden = call("simulate", {"draft": "asky", "facts": {"toy_count": 0}, "viewer": {"*": "Go right"}})
    check("story author: an option whose condition is false isn't on offer", hidden["end"] == "stay", str(hidden["notes"]))
    check("story author: a viewer answer for a choice that isn't there is refused",
          "isn't a choice" in (refused(call, "simulate", {"draft": "asky", "viewer": {"hall@9": "x"}}) or ""), "")
    for label, ask, optlist in (
            ("a window of nothing", {"window": 0}, None),
            ("a dwell that is too short", {"dwell": 0.1}, None),
            ("an unknown layout", {"layout": "ring"}, None),
            ("an unknown ask field", {"colour": "red"}, None),
            ("an unknown icon", {}, [{"when": "true", "icon": "banana", "do": {"do": "end"}}]),
            ("an option setting a variable named like a fact", {}, [{"when": "true", "label": "x", "set": {"name": "battery", "add": 1}, "do": {"do": "end"}}]),
            ("an option's set with neither value nor add", {}, [{"when": "true", "label": "x", "set": {"name": "k"}, "do": {"do": "end"}}]),
            ("an option with neither label nor icon", {}, [{"when": "true", "do": {"do": "end"}}]),
            ("five options", {}, [{"when": "true", "label": str(n), "do": {"do": "end"}} for n in range(5)])):
        ev = {"t": 6, "type": "choice", "ask": ask, "default": {"do": "end"},
              "options": optlist or [{"when": "true", "label": "x", "do": {"do": "end"}}]}
        check(f"story author: {label} is refused in an ask", refused(call, "add_events", {"draft": "asky", "scene": "hall", "events": [ev]}) is not None, "")

    # refusals while adding
    call("new_draft", {"name": "plainrec"})
    check("story author: a story cue is refused in a plain recording, with the way to a story",
          "new_story" in (refused(call, "add_events", {"draft": "plainrec", "events": [{"t": 1, "type": "marker", "name": "x"}]}) or ""), "")
    check("story author: a story tool on a plain recording says so",
          "not a story" in (refused(call, "add_scene", {"draft": "plainrec", "scene": "x"}) or ""), "")
    check("story author: a recording and a story can't share a name",
          refused(call, "new_story", {"name": "plainrec"}) is not None and refused(call, "new_draft", {"name": "tour"}) is not None, "")
    check("story author: more than one scene needs `scene`", "which scene" in (refused(call, "add_events", {"draft": "tour", "events": [{"t": 1, "type": "end"}]}) or ""), "")
    for label, ev in (
            ("a choice with no default", {"t": 1, "type": "choice", "options": []}),
            ("a bad condition", {"t": 1, "type": "choice", "options": [{"when": "a >", "do": {"do": "end"}}], "default": {"do": "end"}}),
            ("a transition on an end", {"t": 1, "type": "jump", "do": {"do": "end", "transition": {"effect": "fade", "s": 1}}}),
            ("a transition longer than a minute", {"t": 1, "type": "jump", "do": {"do": "goto", "scene": "core", "transition": {"effect": "fade", "s": 90}}}),
            ("a variable named like a fact", {"t": 1, "type": "set_var", "name": "battery", "add": 1}),
            ("set_var with neither", {"t": 1, "type": "set_var", "name": "x"}),
            ("a marker with no name", {"t": 1, "type": "marker"}),
            ("a jump with no action", {"t": 1, "type": "jump"})):
        check(f"story author: {label} is refused", refused(call, "add_events", {"scene": "core", "events": [ev]}) is not None, "")
    check("story author: continue is refused as a scene's exit",
          refused(call, "set_exit", {"scene": "core", "do": {"do": "continue"}}) is not None, "")

    # errors only the graph can see
    call("add_events", {"scene": "plain", "events": [{"t": 2, "type": "jump", "do": {"do": "goto", "scene": "ghost"}}]})
    errs = call("validate", {})["errors"]
    check("story author: a goto to a scene that isn't there is an error, and blocks saving and simulating",
          any("ghost" in e for e in errs) and "not saved" in (refused(call, "save", {}) or "") and refused(call, "simulate", {}) is not None, str(errs))
    call("remove_events", {"scene": "plain", "indexes": [1]})

    # renaming keeps the references
    n = call("rename_scene", {"scene": "toys", "to": "gadgets"})
    ev = call("list_events", {"scene": "intro"})
    check("story author: renaming a scene follows every reference", n["references_changed"] >= 1
          and ev[2]["options"][0]["do"]["scene"] == "gadgets" and not call("validate", {})["errors"], str(n))
    call("rename_scene", {"scene": "gadgets", "to": "toys"})
    check("story author: the entry scene can't be removed, others leave errors to fix",
          refused(call, "remove_scene", {"scene": "intro"}) is not None
          and call("remove_scene", {"scene": "toys"})["still_lead_to_it"] == ["intro"] and bool(call("validate", {})["errors"]), "")
    call("add_scene", {"scene": "toys", "copy_from": "plain"})

    # the light pulse across jumps
    b = srv.Author(opts(light_pulse=True))
    b.call("new_story", {"name": "pulse"})
    b.call("add_scene", {"scene": "two"})
    b.call("set_exit", {"scene": "main", "do": {"do": "goto", "scene": "two"}})
    b.call("add_events", {"scene": "main", "events": [{"t": 1, "type": "set", "path": "beats.beat_hz", "value": 2.0},
                                                       {"t": 2, "type": "set", "path": "photic.on", "value": True}]})
    b.call("add_events", {"scene": "two", "events": [{"t": 1, "type": "set", "path": "beats.beat_hz", "value": 8.0}]})
    e = b.call("validate", {})["errors"]
    check("story author: a faster pulse in a scene a carry-on jump can reach is an error", any("light pulse" in x and "carries on" in x for x in e), str(e))
    c = srv.Author(opts())
    c.call("new_story", {"name": "pulse"})
    check("story author: the light pulse stays off where the server has it off",
          refused(c.call, "add_events", {"events": [{"t": 1, "type": "set", "path": "photic.on", "value": True}]}) is not None, "")

    # toys left running where the story ends
    t = srv.Author(opts())
    t.call("new_story", {"name": "toys"})
    t.call("add_events", {"events": [{"t": 1, "type": "toys", "levels": [5, 5]}]})
    check("story author: toys left running where the story can end are warned about",
          any("toys are left running" in w for w in t.call("validate", {})["warnings"]), "")

    # saving
    r = call("save", {})
    p = Path(r["path"])
    manifest, graph = recording.verify(p)
    with zipfile.ZipFile(p) as z:
        gj = json.loads(z.read("graph.json"))
        names = sorted(z.namelist())
    check("story author: a story is saved signed, with its scenes, and reads back",
          p.name == "Tour.hivesight" and "scenes/core.json" in names and gj["entry"] == "intro"
          and gj["scenes"]["intro"].get("next") is None and "branching" in manifest["requires"]
          and gj["scenes"]["core"]["next"]["then"] == {"do": "end", "name": "done"}, str(names))
    call("set_story", {"layout": {"intro": [0, 0], "core": [300, 120]}})
    r2 = call("save", {"filename": "Tour layout"})
    with zipfile.ZipFile(r2["path"]) as z:
        gj = json.loads(z.read("graph.json"))
    check("story author: the map layout is kept in graph.json", gj["layout"] == {"intro": [0.0, 0.0], "core": [300.0, 120.0]}, str(gj.get("layout")))
    check("story author: a layout naming a scene that isn't there is refused",
          refused(call, "set_story", {"layout": {"ghost": [0, 0]}}) is not None, "")

    # it is kept between runs
    a2 = srv.Author(opts())
    check("story author: a story is kept between runs", a2.call("validate", {"draft": "tour"})["entry"] == "intro"
          and {"draft": "tour", "kind": "story", "current": True} in a2.call("list_drafts", {}), "")

    # over the wire
    out = io.StringIO()
    srv.serve(srv.Author(opts()), io.StringIO("\n".join(json.dumps(x) for x in [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "reference", "arguments": {}}}])), out)
    rep = {r["id"]: r for r in map(json.loads, out.getvalue().splitlines())}
    tools = {x["name"] for x in rep[1]["result"]["tools"]}
    ref = rep[2]["result"]["content"][0]["text"]
    check("story author: the story tools are offered and the reference teaches them",
          {"new_story", "add_scene", "set_exit", "simulate", "story_map", "set_story", "rename_scene", "remove_scene"} <= tools
          and "transition" in ref and "continue" in ref and "carry" in ref.lower() and "visits." in ref and "LIMITS HOLD" in ref, "")
    add = next(x for x in rep[1]["result"]["tools"] if x["name"] == "add_events")
    check("story author: add_events takes the story cues and a scene",
          "choice" in add["inputSchema"]["properties"]["events"]["items"]["properties"]["type"]["enum"] and "scene" in add["inputSchema"]["properties"], "")

    # ---- opening a saved file again
    listing = {x["file"]: x for x in call("list_recordings", {})}
    check("story author: list_recordings shows what was saved, with its kind and whether it is yours",
          listing["Tour layout.hivesight"]["kind"] == "story" and listing["Tour layout.hivesight"]["yours"] is True, str(listing))
    before = call("story_map", {"draft": "tour"})

    def shape(m):          # what a saved file keeps; a scene's cue count and length grow by the `end` cue save adds
        return {"entry": m["entry"], "vars": m["vars"], "ends": m["ends"], "endless": m["endless_loop"],
                "scenes": {k: {x: v[x] for x in ("markers", "exit", "cue_exits", "leads_to", "entered_from", "sets")}
                           for k, v in m["scenes"].items()}}

    o2 = srv.Author(opts())
    r = o2.call("open_story", {"file": "Tour layout.hivesight", "name": "reopened"})
    after = o2.call("story_map", {"draft": "reopened"})
    check("story author: a saved story opens with its scenes, exits, markers and variables as they were",
          r["author_is_you"] and not r["errors"] and shape(after) == shape(before), str(r)[:300])
    again_story = o2.call("save", {"draft": "reopened", "filename": "Tour again"})
    with zipfile.ZipFile(again_story["path"]) as z:
        gj2 = json.loads(z.read("graph.json"))
    check("story author: saving it again writes a new file, keeping the layout, and leaves the old one",
          Path(again_story["path"]).name == "Tour again.hivesight" and (Path(again_story["path"]).parent / "Tour layout.hivesight").exists()
          and gj2.get("layout") == {"intro": [0.0, 0.0], "core": [300.0, 120.0]}, str(gj2.get("layout")))
    o2.call("add_events", {"draft": "reopened", "scene": "core", "events": [{"t": 5, "type": "words", "layer": 0, "text": "added later"}]})
    o2.call("set_exit", {"draft": "reopened", "scene": "plain", "do": {"do": "end", "name": "early"}})
    sim = o2.call("simulate", {"draft": "reopened", "facts": {"toy_count": 0}})
    check("story author: a reopened story can be edited and simulated", sim["end"] == "early" and "core" in sim["not_visited"], str(sim["log"]))
    check("story author: a draft with that name isn't thrown away unless asked",
          refused(o2.call, "open_story", {"file": "Tour layout.hivesight", "name": "reopened"}) is not None
          and o2.call("open_story", {"file": "Tour layout.hivesight", "name": "reopened", "replace": True})["scenes"], "")
    check("story author: only a recording in the saves folder opens, by its bare name",
          refused(o2.call, "open_story", {"file": "../x.hivesight"}) is not None
          and refused(o2.call, "open_story", {"file": "nothere.hivesight"}) is not None
          and refused(o2.call, "open_story", {"file": "x.png"}) is not None, "")

    (work / "still.png").write_bytes(b"\x89PNG not really")
    p1 = srv.Author(opts())
    p1.call("new_draft", {"name": "plain", "title": "Plain one"})
    p1.call("add_media", {"file": "still.png"})
    p1.call("add_events", {"events": [{"t": 0, "type": "picture", "source": {"kind": "image", "file": "media/still.png"},
                                        "motion": {"to": {"zoom": 1.3}}},
                                       {"t": 1, "type": "words", "layer": 0, "text": "hi"}]})
    p1.call("add_effect", {"effect": "spiral", "t": 1, "length": 6, "fade_in": 1, "fade_out": 1})
    saved = p1.call("save", {})
    with zipfile.ZipFile(saved["path"]) as z:
        tl1 = json.loads(z.read("timeline.json"))
    p3 = srv.Author(opts())
    opened = p3.call("open_recording", {"file": Path(saved["path"]).name, "name": "plain-again"})
    evs = p3.call("list_events", {})
    check("story author: a recording opens with its effects as clips and its picture's move as `motion`, not as loose cues",
          len(p3.call("list_effects", {})) == 1 and not opened["errors"] and any(e.get("motion") for e in evs)
          and not any(e.get("fxg") or e.get("mg") for e in evs), str(opened)[:300])
    check("story author: its media comes with it", opened["media_copied"] == ["media/still.png"], str(opened["media_copied"]))
    again = p3.call("save", {"filename": "Plain two"})
    with zipfile.ZipFile(again["path"]) as z:
        names2 = z.namelist()
        tl2 = json.loads(z.read("timeline.json"))
    count = lambda tl, key: sum(1 for e in tl["events"] if e.get(key))
    check("story author: saved again, the effect and the move are written once, as before, and the media is in the file",
          "media/still.png" in names2 and count(tl2, "fxclip") == 1 and count(tl2, "fxclip") == count(tl1, "fxclip")
          and count(tl2, "mg") == count(tl1, "mg") > 0 and count(tl2, "fxg") == count(tl1, "fxg") > 0,
          f"{count(tl1, 'fxg')} {count(tl2, 'fxg')} {count(tl1, 'mg')} {count(tl2, 'mg')}")
    # a toys clip with a fade is carried like an effect (`fxg`, `fxclip`) but has no effect or settings
    clip = {"kind": "toys", "start": 1, "length": 4, "cue": {"type": "toys", "v": "QQEUZAAAAA=="}, "fadeOut": 1}
    faded = [{"t": 1, "type": "toys", "v": "QQEUZAAAAA==", "fxg": 1, "fxclip": clip},
             {"t": 4.5, "type": "toys", "v": "QQEUMgAAAA==", "fxg": 1},
             {"t": 5, "type": "toys", "v": "QQEUAAAAAA==", "fxg": 1}]
    p3.call("new_draft", {"name": "toyfade", "title": "Toy fade"})
    p3.call("add_events", {"events": [{"t": 0, "type": "words", "layer": 0, "text": "hi"}]})
    with zipfile.ZipFile(p3.call("save", {})["path"]) as z:
        tl0 = json.loads(z.read("timeline.json"))
    tl0["events"][1:1] = faded
    tl0["events"][-1]["t"] = 8
    o = p3.o
    recording.build(o.out_dir / "Faded.hivesight", title="Faded", author=authoring.load_key(o.identity), author_name="G",
                    timeline=tl0)
    opened = p3.call("open_recording", {"file": "Faded.hivesight", "name": "faded"})
    p3.call("add_effect", {"effect": "spiral", "t": 2, "length": 3})
    with zipfile.ZipFile(p3.call("save", {"filename": "Faded two"})["path"]) as z:
        tl3 = json.loads(z.read("timeline.json"))
    kept = [e for e in tl3["events"] if e["type"] == "toys"]
    groups = {e["fxg"] for e in tl3["events"] if e["type"] != "toys" and "fxg" in e}
    check("story author: a faded toys clip opens and saves unchanged, and a new effect takes another group",
          not opened["errors"] and kept == faded and groups and 1 not in groups, f"{opened.get('errors')} {kept} {groups}")
    check("story author: each opener refuses the other kind, pointing to the right one",
          "open_recording" in (refused(p3.call, "open_story", {"file": Path(saved["path"]).name, "name": "z1"}) or "")
          and "open_story" in (refused(p3.call, "open_recording", {"file": "Tour layout.hivesight", "name": "z2"}) or ""), "")
