"""Making an interactive recording (a story) offline: scenes, how each is left, and the story cues in them.

A `StoryDraft` is a graph plus one `Draft` per scene (so every cue, effect, media and preview tool works on a scene
as it does on a recording). The story's own rules are `story.py`'s (the same as the app's editor); the limits on toys,
the light pulse and the look hold in every scene and across the jumps between them. The format is in
docs/development/hivesight-interactive.md; the tools are in hivesight_author_mcp.py.
"""
from __future__ import annotations

import json
import re
import shutil
import zipfile
from pathlib import Path
from typing import Any

import authoring
import recording
import story as storymod
from authoring import Draft, Options
from recording import RecordingError

MAX_SCENES = 100
SCENE_ID = re.compile(r"^[A-Za-z0-9_-]{1,40}$")
MAX_SIM_S = 6 * 3600


class SceneDraft(Draft):
    """One scene's timeline. It is kept with the story, and shares its media."""

    def __init__(self, owner: "StoryDraft", sid: str):
        super().__init__(f"{owner.name}/{sid}", owner.o)
        self.owner, self.sid = owner, sid
        self.story = True
        self.media = owner.media

    def keep(self) -> None:
        self.owner.keep()

    def dump(self) -> dict:
        return {"start": self.start, "events": self.events, "effects": self.effects}


class StoryDraft:
    def __init__(self, name: str, o: Options, title: str = "", description: str = ""):
        self.name, self.o = name, o
        self.title, self.description = title or name, description
        self.entry = "main"
        self.vars: dict[str, Any] = {}
        self.layout: dict[str, list[float]] = {}
        self.media: dict[str, str] = {}
        self.exits: dict[str, dict | None] = {}
        self.scenes: dict[str, SceneDraft] = {}

    # ---- keeping it between runs
    def path(self) -> Path:
        return self.o.work_dir / f"{re.sub(r'[^A-Za-z0-9._-]', '_', self.name)}.story.json"

    def keep(self) -> None:
        self.o.work_dir.mkdir(parents=True, exist_ok=True)
        tmp = self.path().with_suffix(".part")
        tmp.write_text(json.dumps({
            "title": self.title, "description": self.description, "entry": self.entry, "vars": self.vars,
            "layout": self.layout, "media": self.media,
            "scenes": {sid: {"next": self.exits.get(sid), **d.dump()} for sid, d in self.scenes.items()}}, indent=1))
        tmp.replace(self.path())

    @classmethod
    def load(cls, name: str, o: Options) -> "StoryDraft":
        s = cls(name, o)
        j = json.loads(s.path().read_text())
        s.title, s.description, s.entry = j["title"], j.get("description", ""), j["entry"]
        s.vars, s.layout, s.media = j.get("vars", {}), j.get("layout", {}), j.get("media", {})
        for sid, v in j["scenes"].items():
            d = SceneDraft(s, sid)
            d.start, d.events, d.effects = v["start"], v["events"], v.get("effects", [])
            s.scenes[sid], s.exits[sid] = d, v.get("next")
        return s

    @staticmethod
    def names(o: Options) -> list[str]:
        return sorted(p.name[:-len(".story.json")] for p in o.work_dir.glob("*.story.json")) if o.work_dir.is_dir() else []

    # ---- the story
    def set_story(self, title=None, description=None, entry=None, vars=None, layout=None) -> None:
        if title is not None:
            if not isinstance(title, str) or not title.strip() or len(title) > 120:
                raise RecordingError("the title is some words, up to 120 characters")
            self.title = title.strip()
        if description is not None:
            if not isinstance(description, str) or len(description) > recording.MAX_DESCRIPTION:
                raise RecordingError(f"the description is text up to {recording.MAX_DESCRIPTION} characters")
            self.description = description
        if entry is not None:
            if entry not in self.scenes:
                raise RecordingError(f"no scene {entry!r} (scenes: {', '.join(self.scenes)})")
            self.entry = entry
        if vars is not None:
            if not isinstance(vars, dict):
                raise RecordingError("vars is {name: starting value}")
            for k, v in vars.items():
                if not storymod.VAR_NAME.match(str(k)) or k in storymod.FACT_NAMES or str(k).startswith("visits"):
                    raise RecordingError(f"{k!r} can't be a variable: letters, digits and _, and not a name the player knows "
                                         f"({', '.join(storymod.FACT_NAMES)}, visits...)")
                if not (isinstance(v, (bool, int, float)) or (isinstance(v, str) and len(v) <= 200)):
                    raise RecordingError(f"{k}: a variable starts as a number, true/false or short text")
            self.vars = dict(vars)
        if layout is not None:
            if not isinstance(layout, dict):
                raise RecordingError("layout is {scene: [x, y]}, where the story map draws each scene")
            out = {}
            for sid, xy in layout.items():
                if sid not in self.scenes:
                    raise RecordingError(f"layout names a scene {sid!r} that doesn't exist")
                if not (isinstance(xy, list) and len(xy) == 2 and all(isinstance(n, (int, float)) and not isinstance(n, bool) for n in xy)):
                    raise RecordingError(f"layout {sid}: [x, y] in map units")
                out[sid] = [float(xy[0]), float(xy[1])]
            self.layout = out
        self.keep()

    def scene(self, sid: str | None) -> SceneDraft:
        if sid is None:
            if len(self.scenes) == 1:
                return next(iter(self.scenes.values()))
            raise RecordingError(f"which scene? give `scene` (scenes: {', '.join(self.scenes)})")
        if sid not in self.scenes:
            raise RecordingError(f"no scene {sid!r} (scenes: {', '.join(self.scenes)})")
        return self.scenes[sid]

    def add_scene(self, sid: str, copy_from: str | None = None) -> SceneDraft:
        if not isinstance(sid, str) or not SCENE_ID.match(sid):
            raise RecordingError("a scene's name is letters, digits, - and _ (up to 40)")
        if sid in self.scenes:
            raise RecordingError(f"there is a scene {sid!r} already")
        if len(self.scenes) >= MAX_SCENES:
            raise RecordingError(f"a story holds up to {MAX_SCENES} scenes")
        d = SceneDraft(self, sid)
        if copy_from is not None:
            src = self.scene(copy_from)
            d.start, d.events, d.effects = json.loads(json.dumps(src.start)), json.loads(json.dumps(src.events)), json.loads(json.dumps(src.effects))
            self.exits[sid] = json.loads(json.dumps(self.exits.get(copy_from))) if self.exits.get(copy_from) else None
        else:
            self.exits[sid] = None
        self.scenes[sid] = d
        if len(self.scenes) == 1:
            self.entry = sid
        self.keep()
        return d

    def remove_scene(self, sid: str) -> list[str]:
        """Takes a scene out. What still leads to it is left as an error for validate to show (point it elsewhere).
        Returns the scenes that still do."""
        self.scene(sid)
        if len(self.scenes) == 1:
            raise RecordingError("a story keeps at least one scene")
        if sid == self.entry:
            raise RecordingError(f"{sid} is where the story starts: set_story entry to another scene first")
        del self.scenes[sid]
        self.exits.pop(sid, None)
        self.layout.pop(sid, None)
        self.keep()
        return sorted(s for s, g in self._graph_loose().items() if sid in g)

    def rename_scene(self, old: str, new: str) -> int:
        """Renames a scene and every action, `then` and `visits.` condition that named it. Returns how many places changed."""
        self.scene(old)
        if not isinstance(new, str) or not SCENE_ID.match(new):
            raise RecordingError("a scene's name is letters, digits, - and _ (up to 40)")
        if new in self.scenes:
            raise RecordingError(f"there is a scene {new!r} already")
        changed = 0

        def fix(a: dict | None) -> None:
            nonlocal changed
            while a:
                if a.get("scene") == old:
                    a["scene"] = new
                    changed += 1
                a = a.get("then")

        cond = re.compile(r"visits\." + re.escape(old) + r"(?![A-Za-z0-9_\-])")
        for sid, d in self.scenes.items():
            fix(self.exits.get(sid))
            for e in d.events:
                if e["type"] == "jump":
                    fix(e["do"])
                if e["type"] == "choice":
                    for o in e["options"]:
                        fix(o["do"])
                        w = cond.sub(f"visits.{new}", o["when"])
                        changed += w != o["when"]
                        o["when"] = w
                    fix(e["default"])
        d = self.scenes[old]
        d.sid, d.name = new, f"{self.name}/{new}"
        self.scenes = {(new if k == old else k): v for k, v in self.scenes.items()}
        self.exits = {(new if k == old else k): v for k, v in self.exits.items()}
        self.layout = {(new if k == old else k): v for k, v in self.layout.items()}
        if self.entry == old:
            self.entry = new
        self.keep()
        return changed

    def set_exit(self, sid: str, action: Any) -> dict | None:
        """How a scene is left when it plays to its end; None: it waits there."""
        self.scene(sid)
        if action is None:
            self.exits[sid] = None
        else:
            try:
                a = storymod.check_action(action)
            except storymod.StoryError as e:
                raise RecordingError(f"exit: {e}") from None
            for x in storymod.walk(a):
                if x["do"] == "continue":
                    raise RecordingError("a scene's end can't be `continue`: nothing is left to keep playing "
                                         "(use it in a choice or a jump cue)")
            self.exits[sid] = a
        self.keep()
        return self.exits[sid]

    # ---- the graph
    def _graph_loose(self) -> dict[str, set[str]]:
        """Scene -> the scenes it can lead to, whatever is wrong with the rest."""
        out = {}
        for sid, d in self.scenes.items():
            t: set[str] = set()
            acts = [self.exits.get(sid)] + [x for e in d.events for x in _cue_actions(e)]
            for a in acts:
                for x in storymod.walk(a) if a else ():
                    t.update(storymod.action_targets(x, sid))
            out[sid] = t
        return out

    def graph(self) -> storymod.Graph:
        tl = {sid: d.timeline() for sid, d in self.scenes.items()}
        return storymod.Graph.from_json(
            {"entry": self.entry, "vars": self.vars,
             "scenes": {sid: ({"next": self.exits[sid]} if self.exits.get(sid) else {}) for sid in self.scenes}}, tl)

    # ---- checking
    def problems(self) -> tuple[list[str], list[str]]:
        errors: list[str] = []
        warn: list[str] = []
        g = self.graph()
        for i in g.validate():
            (errors if i.error else warn).append(f"{'scene ' + i.scene + ': ' if i.scene else ''}{i.message}")
        used = set()
        for sid, d in self.scenes.items():
            er, wa = d.problems()
            errors += [f"scene {sid}: {m}" for m in er]
            for m in wa:
                if m.startswith(("no `end` cue", "cues come after the `end` cue", "no picture cue", "the toys are left running")) \
                        or "is added but no cue uses it" in m:
                    continue                      # judged for the story as a whole, below
                warn.append(f"scene {sid}: {m}")
            for e in d.events:
                if e["type"] == "picture" and e["source"].get("file"):
                    used.add(e["source"]["file"])
                if e["type"] == "audio":
                    used.add(e["file"])
        for name in self.media:
            if name not in used:
                warn.append(f"{name} is added but no scene uses it (it is left out of the file)")
        if not any(e["type"] == "picture" for d in self.scenes.values() for e in d.events):
            warn.append("no scene has a picture cue: the picture stays black")
        errors += self._photic_across(g)
        warn += self._toys_at_ends(g)
        return errors, warn

    def _photic_across(self, g: storymod.Graph) -> list[str]:
        """A jump that carries on keeps what is playing, the light pulse included, so a scene's own check (which starts
        from its own start state) isn't enough: if any scene turns the pulse on, no scene may set it, or the beats it
        follows, above the limit."""
        if not self.o.light_pulse:
            return []
        turned_on = None
        fast: tuple[str, str, float] | None = None
        for sid, d in self.scenes.items():
            vals = [(f"{s}.{k}", v) for s, kv in d.start.items() for k, v in kv.items()]
            vals += [(e["path"], e["value"] if e["type"] == "set" else e["to"]) for e in d.all_events() if e["type"] in ("set", "ramp")]
            for path, v in vals:
                if path == "photic.on" and v is True and turned_on is None:
                    turned_on = sid
                if path in ("photic.hz", "beats.beat_hz") and isinstance(v, (int, float)) and v > authoring.PHOTIC_MAX_HZ and fast is None:
                    fast = (sid, path, float(v))
        if turned_on and fast:
            return [f"scene {fast[0]} sets {fast[1]} to {fast[2]:g}, and scene {turned_on} turns the light pulse on: a jump that "
                    f"carries on keeps the pulse running, so it could run at {fast[2]:g} Hz (held to {authoring.PHOTIC_MAX_HZ:g} Hz). "
                    f"Keep {fast[1]} within the limit in every scene, or leave the light pulse out of this story"]
        return []

    def _toys_at_ends(self, g: storymod.Graph) -> list[str]:
        out = []
        for sid, d in self.scenes.items():
            if not authoring.toys_left_on(d.events):
                continue
            s = g.scenes[sid]
            ends_here = s.next is None or any(x["do"] in ("end", "stop") for x in storymod.walk(s.next)) \
                or any(x["do"] == "end" for e in d.events for a in _cue_actions(e) for x in storymod.walk(a))
            if ends_here:
                out.append(f"scene {sid}: the toys are left running where the story can end (the Vessel stops them when it ends, "
                           f"but add a stop cue)")
        return out

    # ---- looking
    def summary(self) -> dict:
        errors, warn = self.problems()
        g = self.graph()
        return {"story": self.name, "title": self.title, "entry": self.entry, "vars": self.vars,
                "scenes": {sid: {"cues": len(d.events), "effects": len(d.effects), "length_s": round(g.scenes[sid].length, 3),
                                 "exit": self.exits.get(sid)} for sid, d in self.scenes.items()},
                "ends": sorted(g.ends()), "endless_loop": g.has_endless_loop(),
                "media": sorted(self.media), "errors": errors, "warnings": warn}

    def story_map(self) -> dict:
        g = self.graph()
        leads = self._graph_loose()
        came: dict[str, list[str]] = {sid: [] for sid in self.scenes}
        for sid, ts in leads.items():
            for t in ts:
                if t in came:
                    came[t].append(sid)
        reach = g.reach(self.entry) if self.entry in self.scenes else set()
        scenes = {}
        for sid, d in self.scenes.items():
            s = g.scenes[sid]
            scenes[sid] = {
                "length_s": round(s.length, 3), "cues": len(d.events),
                "markers": s.markers, "exit": self.exits.get(sid),
                "cue_exits": [{"t": e["t"], "type": e["type"], **({"do": e["do"]} if e["type"] == "jump" else
                                                                   {"options": e["options"], "default": e["default"]})}
                              for e in d.events if e["type"] in ("jump", "choice")],
                "leads_to": sorted(leads[sid]), "entered_from": sorted(came[sid]),
                "sets": sorted({e["name"] for e in d.events if e["type"] == "set_var"}),
            }
        return {"entry": self.entry, "vars": self.vars, "scenes": scenes, "ends": sorted(g.ends()),
                "endless_loop": g.has_endless_loop(), "nothing_leads_to": sorted(set(self.scenes) - reach)}

    def simulate(self, facts: dict | None = None, vars: dict | None = None, visits: dict | None = None,
                 seconds: float = 3600, notes: bool = True, viewer: dict | None = None) -> dict:
        """Plays the story as the player does on a clock, with the phone facts, variables and starting visit counts given."""
        errors, _ = self.problems()
        if errors:
            raise RecordingError("fix these first: " + "; ".join(errors[:5]) + (f" (+{len(errors) - 5} more)" if len(errors) > 5 else ""))
        facts, vars, visits = facts or {}, vars or {}, visits or {}
        for k in facts:
            if k not in storymod.FACT_NAMES:
                raise RecordingError(f"{k!r} isn't a fact a condition can read ({', '.join(storymod.FACT_NAMES)})")
        for k in vars:
            if k not in self.vars and not any(e["type"] == "set_var" and e["name"] == k for d in self.scenes.values() for e in d.events):
                raise RecordingError(f"{k!r} isn't a variable of this story")
        for k in visits:
            if k not in self.scenes:
                raise RecordingError(f"visits names a scene {k!r} that doesn't exist")
        seconds = float(seconds)
        if not 0 < seconds <= MAX_SIM_S:
            raise RecordingError(f"seconds is 0 to {MAX_SIM_S}")
        answers = self._viewer_answers(viewer)
        p = storymod.Playback(self.graph(), facts, vars, visits, viewer=answers)
        p.run(seconds)
        seen = [s.scene for _, s in p.log if isinstance(s, storymod.Go)]
        out: dict[str, Any] = {
            "over": p.over, "end": p.end_name, "story_clock_s": round(p.clock, 2),
            "log": [f"{t:.1f} s: {s}" for t, s in p.log[:200]],
            "visited": sorted(set(seen)), "not_visited": sorted(set(self.scenes) - set(seen)),
            "vars": p.runner.vars, "visits": p.runner.visits}
        if len(p.log) > 200:
            out["log"].append(f"... {len(p.log) - 200} more")
        if notes:
            out["notes"] = [f"{t:.1f} s, {sc}: {m}" for t, sc, m in p.notes[:200]]
        if not p.over:
            out["note"] = f"it hadn't ended after {seconds:g} s of story (an endless loop, or a long one): raise `seconds` or look at the log"
        elif isinstance(p.log[-1][1], storymod._Fixed):
            out["note"] = "it stopped (a scene with no way on, or a call too deep): not an End"
        return out

    def _viewer_answers(self, viewer: dict | None):
        """What the simulated viewer does at each choice put to them: `{"scene@seconds" or "*": "option label or icon" |
        "nothing"}`; a choice not named takes the "*" answer, else the first option on offer."""
        if viewer is None:
            return None
        if not isinstance(viewer, dict):
            raise RecordingError('viewer is {"scene@seconds": "label of the option they look at" or "nothing", "*": ...}')
        keys = {f"{sid}@{float(e.get('t', 0)):g}" for sid, d in self.scenes.items() for e in d.events
                if e["type"] == "choice" and isinstance(e.get("ask"), dict)}
        for k in viewer:
            if k != "*" and k not in keys:
                raise RecordingError(f"viewer names {k!r}, which isn't a choice put to the viewer "
                                     f"({', '.join(sorted(keys)) or 'there are none'})")

        def answer(asking, scene):
            want = viewer.get(f"{scene}@{asking.t:g}", viewer.get("*"))
            if want is None:
                return asking.options[0].index
            if str(want).strip().lower() == "nothing":
                return None
            for o in asking.options:
                if str(want).strip().lower() in (o.label.strip().lower(), (o.icon or "").lower()):
                    return o.index
            return None   # not on offer (its condition is false): the viewer can't pick it
        return answer

    # ---- media: the scenes share one set
    def add_media(self, file: str, name: str | None = None) -> dict:
        return next(iter(self.scenes.values())).add_media(file, name)

    # ---- the file
    def save(self, filename: str | None = None) -> dict:
        errors, warn = self.problems()
        if errors:
            raise RecordingError("not saved: " + "; ".join(errors[:6]) + (f" (+{len(errors) - 6} more)" if len(errors) > 6 else ""))
        scenes = {}
        used: set[str] = set()
        for sid, d in self.scenes.items():
            tl = d.timeline()
            tl["events"] = list(tl["events"])
            if not any(e["type"] == "end" for e in tl["events"]):      # the editor writes one: it sets the scene's length
                tl["events"].append({"t": round(recording.length_of(tl), 3), "type": "end"})
            tl.pop("on_end", None)
            scenes[sid] = tl
            for e in d.events:
                if e["type"] == "picture" and e["source"].get("file"):
                    used.add(e["source"]["file"])
                if e["type"] == "audio":
                    used.add(e["file"])
        graph = {"entry": self.entry, "vars": self.vars, "layout": self.layout,
                 "scenes": {sid: ({"next": self.exits[sid]} if self.exits.get(sid) else {}) for sid in self.scenes}}
        key = authoring.load_key(self.o.identity)
        self.o.out_dir.mkdir(parents=True, exist_ok=True)
        stem = re.sub(r"\s+", " ", re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", filename or self.title)).strip()[:80] or "Story"
        path, n = self.o.out_dir / f"{stem}.hivesight", 1
        while path.exists():
            n += 1
            path = self.o.out_dir / f"{stem} {n}.hivesight"
        part = path.with_suffix(".part")
        manifest = recording.build_story(
            part, title=self.title, author=key, author_name=self.o.author_name or "Guide", graph=graph, scenes=scenes,
            description=self.description, origin="hand",
            media={name: Path(src) for name, src in self.media.items() if name in used})
        recording.verify(part)
        part.replace(path)
        return {"path": str(path), "title": self.title, "scenes": len(self.scenes), "length_s": manifest["length_s"],
                "features": manifest["features"], "media": sorted(m for m in manifest["files"] if m.startswith("media/")),
                "warnings": warn}


def _cue_actions(e: dict):
    if e["type"] == "jump":
        yield e["do"]
    elif e["type"] == "choice":
        for o in e["options"]:
            yield o["do"]
        yield e["default"]


# ---------------------------------------------------------------- opening a saved file again
def recordings_folder_listing(o: Options) -> list[dict]:
    """The .hivesight files in the folder `save` writes to, with what each is (read, signature checked)."""
    out = []
    mine = None
    try:
        mine = recording.key_hex(authoring.load_key(o.identity))
    except (RecordingError, OSError, ValueError):
        pass
    for p in sorted(o.out_dir.glob("*.hivesight")) if o.out_dir.is_dir() else []:
        try:
            m, _ = recording.verify(p)
        except (RecordingError, OSError, ValueError, KeyError) as e:
            out.append({"file": p.name, "problem": str(e)})
            continue
        with zipfile.ZipFile(p) as z:
            story = "graph.json" in z.namelist()
        out.append({"file": p.name, "title": m.get("title"), "kind": "story" if story else "recording",
                    "length_s": m.get("length_s"), "yours": m["author"]["key"] == mine,
                    "size_mb": round(p.stat().st_size / 1e6, 2)})
    return out


def _file_in_folder(o: Options, name: Any) -> Path:
    if not isinstance(name, str) or not name or Path(name).name != name or not name.endswith(".hivesight"):
        raise RecordingError("file is the name of a recording in the folder saves go to, as list_recordings shows (e.g. Tour.hivesight)")
    p = o.out_dir / name
    if not p.is_file():
        raise RecordingError(f"no recording {name!r} in {o.out_dir} (list_recordings)")
    return p


def _split(tl: dict) -> tuple[dict, list[dict], list[dict]]:
    """A saved timeline as a draft holds it: the effects' and picture moves' cues folded back into effect clips and
    `motion` (what the editor does when it reads a file), so editing doesn't write them twice. A toys clip with a fade is
    carried the same way but isn't an effect: its cues stay as they are, tags and all, for the editor to read back."""
    events, clips = [], {}
    other = {e["fxg"] for e in tl.get("events", []) if "fxg" in e and e.get("fxclip", {}).get("kind", "effect") != "effect"}
    for e in tl.get("events", []):
        if e.get("mg"):
            continue                                    # a picture's move: made again from its `motion`
        g = e.get("fxg")
        if g is not None and g not in other:
            if "fxclip" in e:
                clips[g] = e["fxclip"]
            continue
        events.append(e)
    return dict(tl.get("start") or {}), events, sorted(clips.values(), key=lambda c: c["start"])


def open_file(o: Options, filename: str, name: str | None, expect: str, replace: bool,
              exists: "callable") -> tuple[Draft | StoryDraft, dict]:
    """Reads a saved recording or story into a draft that can be changed and saved again (as a new file). Its signature is
    checked first; its media is copied out of the file into the drafts folder. Saving signs it with the Guide's key, so a
    file somebody else made would be saved as yours: the answer says so."""
    path = _file_in_folder(o, filename)
    manifest, _ = recording.verify(path)
    with zipfile.ZipFile(path) as z:
        story = "graph.json" in z.namelist()
        if expect == "story" and not story:
            raise RecordingError(f"{filename} is a recording of one scene, not a story: open_recording opens it")
        if expect == "recording" and story:
            raise RecordingError(f"{filename} is a story: open_story opens it")
        stem = re.sub(r"[^A-Za-z0-9._-]", "_", name or path.stem)[:60] or "opened"
        if exists(stem) and not replace:
            raise RecordingError(f"there is already a draft called {stem!r}; give another `name`, or `replace: true` to throw it away")
        media_dir = o.work_dir / "opened" / stem
        media: dict[str, str] = {}
        for key in manifest["files"]:
            parts = key.split("/")
            if len(parts) != 2 or parts[0] != "media" or parts[1] in ("", ".", ".."):
                continue
            dest = media_dir / "media" / parts[1]
            dest.parent.mkdir(parents=True, exist_ok=True)
            with z.open(key) as src, open(dest, "wb") as out:
                shutil.copyfileobj(src, out)
            media[key] = str(dest)
        title, desc = manifest.get("title") or stem, manifest.get("description", "")
        if story:
            g = json.loads(z.read("graph.json"))
            st = StoryDraft(stem, o, title, desc)
            st.entry, st.vars = g["entry"], g.get("vars", {})
            st.layout = {k: v for k, v in (g.get("layout") or {}).items() if k in g["scenes"]}
            st.media = media
            for sid, s in g["scenes"].items():
                d = SceneDraft(st, sid)
                d.start, d.events, d.effects = _split(json.loads(z.read(s["timeline"])))
                st.scenes[sid], st.exits[sid] = d, s.get("next")
            st.keep()
            result: Draft | StoryDraft = st
        else:
            tl = json.loads(z.read("timeline.json"))
            d = Draft(stem, o, title, desc)
            d.start, d.events, d.effects = _split(tl)
            d.on_end = tl.get("on_end", "stop")
            d.media = media
            d.keep()
            result = d
    mine = recording.key_hex(authoring.load_key(o.identity))
    notes = {"opened": filename, "author": manifest["author"].get("name"), "author_is_you": manifest["author"]["key"] == mine,
             "media_copied": sorted(media)}
    if not notes["author_is_you"]:
        notes["warning"] = "somebody else made this; saving it writes a new file signed with your key, under your name"
    return result, notes
