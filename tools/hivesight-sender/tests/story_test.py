"""Stories (story.py): the shared cases the app and the phone run too (app/test/story_cases.json), then what only
the authoring tools do: validating a graph, simulating."""
from __future__ import annotations

import json
from pathlib import Path

import story

CASES = Path(__file__).resolve().parents[3] / "app" / "test" / "story_cases.json"
WORDS10 = [{"t": 10, "type": "words", "text": "x"}]


def graph_of(c: dict) -> story.Graph:
    scenes = {sid: {"events": s.get("events", WORDS10)} for sid, s in c["scenes"].items()}
    g = {"entry": c["entry"], "vars": c.get("vars", {}),
         "scenes": {sid: ({"next": s["next"]} if s.get("next") else {}) for sid, s in c["scenes"].items()}}
    return story.Graph.from_json(g, scenes)


def words(t=10):
    return {"t": t, "type": "words", "text": "x"}


def mk(scenes: dict, entry="a", vars=None) -> story.Graph:
    g = {"entry": entry, "vars": vars or {}, "scenes": {sid: ({"next": s["next"]} if s.get("next") else {}) for sid, s in scenes.items()}}
    return story.Graph.from_json(g, {sid: {"events": s.get("events", [words()])} for sid, s in scenes.items()})


def run(check):
    cases = json.loads(CASES.read_text())

    check("story: the icons are the shared ones", list(story.STORY_ICONS) == cases["icons"], str(story.STORY_ICONS))
    wrong_ask = []
    for c in cases["ask_checks"]:
        opts = [{"when": "true", "do": {"do": "end"}, **o} for o in c["options"]]
        cue = {"t": 1, "type": "choice", "ask": c["ask"], "options": opts, "default": {"do": "end"}}
        errs = [str(i) for i in mk({"a": {"events": [cue, words()]}}).validate() if i.error]
        direct = story.check_ask(c["ask"], opts)
        if (not errs) != c["valid"] or (not direct) != c["valid"]:
            wrong_ask.append((c["name"], errs, direct))
    check("story: choices put to the viewer are checked as the app checks them", not wrong_ask, str(wrong_ask[:2]))
    bad = [c for c in cases["conditions"] if story.Cond.parse(c["cond"]).holds(c["values"]) != c["holds"]]
    check("story: conditions give the shared answers", not bad, str(bad[:2]))
    wrong = [c for c in cases["names"] if sorted(story.Cond.parse(c["cond"]).names) != sorted(c["names"])]
    check("story: a condition lists the names it looks up", not wrong, str(wrong))
    unrejected = []
    for b in cases["bad_conditions"]:
        try:
            story.Cond.parse(b)
            unrejected.append(b)
        except story.StoryError:
            pass
    check("story: mistakes in a condition are refused", not unrejected, str(unrejected))

    for c in cases["runs"]:
        g = graph_of(c)
        r = story.Runner(g, c.get("facts"))
        failure = None
        asked = None
        for n, op in enumerate(c["ops"]):
            for _ in range(op.get("repeat", 1)):
                kind = op["op"]
                if kind == "setVar":
                    r.set_var(op["cue"])
                    continue
                if kind == "begin":
                    got = r.begin()
                elif kind == "sceneEnded":
                    got = r.scene_ended()
                elif kind == "cue":
                    got = r.cue(op["cue"])
                    if isinstance(got, story.Asking):
                        asked = got
                elif kind == "answer":
                    got = r.answer(asked, op["option"])
                elif kind == "timeout":
                    got = r.timeout(asked, at_end=bool(op.get("atEnd")))
                elif kind == "peekEnd":
                    got = r.peek_end()
                else:
                    got = r.peek_cue(op["cue"])
                got = "none" if got is None else str(got)
                if got != op["expect"]:
                    failure = f"op {n} ({kind}): expected {op['expect']!r}, got {got!r}"
                    break
            if failure:
                break
        after = c.get("after", {})
        if not failure and "vars" in after and any(r.vars.get(k) != v for k, v in after["vars"].items()):
            failure = f"vars {r.vars} != {after['vars']}"
        if not failure and "visits" in after and r.visits != after["visits"]:
            failure = f"visits {r.visits} != {after['visits']}"
        check(f"story case: {c['name']}", failure is None, failure or "")

    # ---- actions
    ok = story.check_action({"do": "goto", "scene": "b", "transition": {"effect": "fade", "s": 2}})
    check("story: a goto keeps its transition", ok["transition"] == {"effect": "fade", "s": 2.0}, str(ok))
    for label, a in (("a transition on an end", {"do": "end", "transition": {"effect": "fade", "s": 1}}),
                     ("a transition longer than 60 s", {"do": "goto", "scene": "b", "transition": {"effect": "fade", "s": 61}}),
                     ("an unknown effect", {"do": "goto", "scene": "b", "transition": {"effect": "wipe"}}),
                     ("a sound change over longer than 60 s", {"do": "goto", "scene": "b", "transition": {"effect": "scene", "sound_s": 61}}),
                     ("a negative toys change over", {"do": "goto", "scene": "b", "transition": {"effect": "scene", "toys_s": -1}}),
                     ("a goto with no scene", {"do": "goto"}), ("an unknown action", {"do": "jump"}),
                     ("a count of 0", {"do": "loop", "count": 0}), ("a stray field", {"do": "end", "when": "x"})):
        try:
            story.check_action(a)
            check(f"story: {label} is refused", False, "")
        except story.StoryError:
            check(f"story: {label} is refused", True, "")
    nested = story.check_action({"do": "gosub", "scene": "s", "then": {"do": "goto", "scene": "a", "transition": {"effect": "dissolve", "s": 1}}})
    check("story: a then keeps its own transition", nested["then"]["transition"]["effect"] == "dissolve", str(nested))

    # ---- a choice put to the viewer
    opt = {"when": "true", "label": "Go", "do": {"do": "end"}}
    for label, ask, opts, want in (
            ("a good ask", {}, [opt, {**opt, "icon": "door"}], None),
            ("a full ask", {"window": 12, "dwell": 3, "layout": "stack"}, [{**opt, "yaw": -20, "pitch": 5}], None),
            ("no options", {}, [], "needs options"),
            ("five options", {}, [opt] * 5, "at most 4"),
            ("an option with nothing to show", {}, [{"when": "true", "do": {"do": "end"}}], "label or an icon"),
            ("an unknown icon", {}, [{**opt, "icon": "banana"}], "Unknown icon"),
            ("a long label", {}, [{**opt, "label": "x" * 33}], "up to 32"),
            ("a yaw too far", {}, [{**opt, "yaw": 90}], "yaw"),
            ("a window of 0", {"window": 0}, [opt], "window"),
            ("a dwell too short", {"dwell": 0.1}, [opt], "dwell"),
            ("an unknown layout", {"layout": "ring"}, [opt], "layout"),
            ("a stray field", {"speed": 1}, [opt], 'no field "speed"'),
            ("an ask that is not an object", "yes", [opt], '"ask" is an object')):
        msgs = story.check_ask(ask, opts)
        check(f"story: {label} is judged right", (not msgs) if want is None else any(want in m for m in msgs), str(msgs))
    g_ask = mk({"a": {"events": [{"t": 1, "type": "choice", "ask": {"layout": "ring"}, "options": [opt],
                                   "default": {"do": "continue"}}, words()]}})
    check("story: validate reports a bad ask", any("layout" in str(i) for i in g_ask.validate() if i.error), "")

    # ---- validate
    def problems(g):
        return [str(i) for i in g.validate() if i.error]

    ok_graph = mk({"a": {"next": {"do": "goto", "scene": "b", "at": "x"}},
                   "b": {"events": [{"t": 2, "type": "marker", "name": "x"}, words()], "next": {"do": "end"}}})
    check("story: a sound story has no errors", not problems(ok_graph), str(problems(ok_graph)))
    cases_bad = {
        "a goto to a scene that isn't there": mk({"a": {"next": {"do": "goto", "scene": "zzz"}}}),
        "a marker the target doesn't have": mk({"a": {"next": {"do": "goto", "scene": "b", "at": "no"}}, "b": {}}),
        "a call at the end with no then": mk({"a": {"next": {"do": "gosub", "scene": "b"}}, "b": {}}),
        "a choice with no default": mk({"a": {"events": [{"t": 1, "type": "choice", "options": []}, words()]}}),
        "a bad condition": mk({"a": {"events": [{"t": 1, "type": "choice", "options": [{"when": "a >", "do": {"do": "end"}}],
                                                 "default": {"do": "end"}}, words()]}}),
        "continue at a scene's end": mk({"a": {"next": {"do": "continue"}}}),
        "continue after a loop": mk({"a": {"next": {"do": "loop", "count": 2, "then": {"do": "continue"}}}}),
        "a loop in a cue with no scene": mk({"a": {"events": [{"t": 1, "type": "jump", "do": {"do": "loop"}}, words()]}}),
        "two markers of one name": mk({"a": {"events": [{"t": 1, "type": "marker", "name": "m"}, {"t": 2, "type": "marker", "name": "m"}, words()]}}),
        "a variable named like a fact": mk({"a": {}}, vars={"battery": 1}),
        "visits of a scene that isn't there": mk({"a": {"events": [{"t": 1, "type": "choice", "options": [{"when": "visits.q > 0", "do": {"do": "end"}}],
                                                                      "default": {"do": "end"}}, words()]}}),
        "set_var with both value and add": mk({"a": {"events": [{"t": 1, "type": "set_var", "name": "n", "value": 1, "add": 1}, words()]}}),
    }
    for label, g in cases_bad.items():
        check(f"story: {label} is an error", bool(problems(g)), "")
    warned = [str(i) for i in mk({"a": {}, "lonely": {}}, vars={}).validate() if not i.error]
    check("story: a scene nothing leads to is a warning", any("Nothing leads here" in w for w in warned), str(warned))
    unset = [str(i) for i in mk({"a": {"events": [{"t": 1, "type": "choice", "options": [{"when": "mystery > 1", "do": {"do": "end"}}],
                                                    "default": {"do": "end"}}, words()]}}).validate() if not i.error]
    check("story: a condition on a name nothing sets is a warning", any("mystery" in w for w in unset), str(unset))
    check("story: Ends and endless loops are found",
          ok_graph.ends() == {"end"} and mk({"a": {"next": {"do": "loop"}}}).has_endless_loop(), "")

    # ---- simulate
    g = mk({"a": {"events": [{"t": 1, "type": "set_var", "name": "n", "add": 1}, {"t": 2, "type": "choice",
                                                                                   "options": [{"when": "n >= 2", "do": {"do": "end", "name": "twice"}}],
                                                                                   "default": {"do": "continue"}}, words(3)],
                  "next": {"do": "loop", "count": 5}}}, vars={"n": 0})
    p = story.Playback(g)
    p.run()
    check("story: the simulator loops, counts and reaches the End a choice picks", p.over and p.end_name == "twice"
          and any("kept playing" in n[2] for n in p.notes) and g.scenes["a"].length == 3, f"{p.end_name} {p.notes}")
    p = story.Playback(mk({"a": {"events": [{"t": 1, "type": "choice", "options": [{"when": "toy_count >= 1", "do": {"do": "end", "name": "toys"}}],
                                                "default": {"do": "end", "name": "plain"}}, words(2)]}}), facts={"toy_count": 2})
    p.run()
    check("story: the simulator reads the facts it is given", p.end_name == "toys", str(p.end_name))
    p = story.Playback(mk({"a": {"next": {"do": "loop"}}}))
    p.run(seconds=100)
    check("story: an endless story runs out of time rather than ending", not p.over and p.clock >= 100, f"{p.clock}")

    # ---- the fixture story (make_test_recordings.py story_tour) uses every action and a transition of each kind
    import make_test_recordings as fx
    graph, scs = fx.story_tour()
    g = story.Graph.from_json({"entry": graph["entry"], "vars": graph["vars"], "scenes": {k: ({"next": v["next"]} if v.get("next") else {}) for k, v in graph["scenes"].items()}},
                              {k: {"events": v["events"]} for k, v in scs.items()})
    issues = [str(i) for i in g.validate()]
    check("story tour: it has no errors and no warnings", not issues, str(issues))
    acts = [a for s in g.scenes.values() for top in s.actions() for a in story.walk(top)]
    kinds = {a["do"] for a in acts}
    check("story tour: it uses every action", kinds == set(story.ACTION_KINDS), str(set(story.ACTION_KINDS) - kinds))
    seen = {(a["do"], a["transition"]["effect"]) for a in acts if a.get("transition")}
    # "scene" (the picture left to the scene) only rides on a goto here; sound_s and toys_s ride on the others
    want = {(k, e) for k in ("goto", "gosub", "loop") for e in story.TRANSITION_EFFECTS if e != "scene"} | {("goto", "scene")}
    check("story tour: every transition effect is on a goto, a gosub and a loop", want <= seen, str(want - seen))
    check("story tour: sound and toys take time on some jumps",
          any(a.get("transition", {}).get("sound_s") for a in acts) and any(a.get("transition", {}).get("toys_s") for a in acts), "")
    check("story tour: it has a count-less loop, a gosub with then, a jump to a marker, visits and a variable",
          any(a["do"] == "loop" and a.get("count") is None for a in acts) and any(a["do"] == "gosub" and a.get("then") for a in acts)
          and any(isinstance(a.get("at"), str) for a in acts) and g.has_endless_loop(), "")
    for toys, end_name in ((0, "plain"), (1, "with toys")):
        p = story.Playback(g, facts={"toy_count": toys, "battery": 80})
        p.run()
        path = [s.scene for _, s in p.log if isinstance(s, story.Go)]
        check(f"story tour: with {toys} toys it ends '{end_name}'", p.end_name == end_name, f"{p.end_name} {path}")
        if toys == 0:
            check("story tour: with no toys it goes round the hub, calls detour, and loops twice",
                  path.count("hub") == 4 and path.count("detour") == 1 and path.count("loopy") == 2 and path.count("bridge") == 2, str(path))
