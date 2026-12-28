"""Interactive HiveSight recordings (stories) for the authoring tools: the same logic as the app's
hivesight_condition.dart / hivesight_story.dart / hivesight_story_play.dart and the phone's Story.kt.

The three are tested against one list of cases, app/test/story_cases.json (tests/story_test.py runs it here), so a
change to the grammar or to how a story is followed has to be made in all of them.

A story is a graph (`entry`, `vars`, `scenes: {id: {next?}}`) plus one timeline per scene. In memory: [Graph].
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from typing import Any

MAX_DEPTH = 16                       # a story can't call itself deeper than this
TRANSITION_EFFECTS = ("cut", "fade", "dissolve", "scene")  # "scene": the picture cue's own; sound_s / toys_s alone
TRANSITION_MAX_S = 60.0
ACTION_KINDS = ("goto", "gosub", "return", "loop", "end", "stop", "continue")
FACT_NAMES = ("name", "toy_count", "vibe_count", "estim_count", "has_vibe", "has_estim", "toy_level", "battery", "charging", "hour", "minute", "weekday",
              "session_s", "elapsed", "remaining")
# A choice put to the viewer (the cue's `ask` block): the icons an option can show, the layouts and the defaults
STORY_ICONS = ("yes", "no", "left", "right", "up", "down", "door", "heart", "star", "stop", "play", "question")
ASK_LAYOUTS = ("row", "stack", "grid")
ASK_GROUP_YAW_MAX, ASK_GROUP_PITCH_MAX, ASK_SIZE_MIN, ASK_SIZE_MAX = 90, 45, 0.5, 1.5
ASK_WINDOW_DEFAULT = 8.0
ASK_DWELL_DEFAULT = 2.0
ASK_MAX_OPTIONS = 4
ASK_MAX_LABEL = 32
ASK_MAX_QUESTION = 200
VAR_NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


class StoryError(ValueError):
    """Something that isn't a story, or a condition that doesn't parse."""


# ------------------------------------------------------------------------------------------ conditions
def truthy(v: Any) -> bool:
    if v is None:
        return False
    if isinstance(v, bool):
        return v
    if isinstance(v, (int, float)):
        return v != 0
    if isinstance(v, str):
        return v != ""
    return True


def text(v: Any) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float) and v == int(v) and abs(v) < 1e15:
        return f"{v:.1f}"
    return str(v)


_NUM_TEXT = re.compile(r"^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$")


def _num(v: Any) -> float | int | None:
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return v
    if isinstance(v, str) and _NUM_TEXT.match(v):
        return float(v)
    return None


def _same(a: Any, b: Any) -> bool:
    if a is None or b is None:
        return a is None and b is None
    n, m = _num(a), _num(b)
    if n is not None and m is not None:
        return n == m
    return text(a).lower() == text(b).lower()


class Cond:
    """A parsed condition. `holds(values)` is whether it is true; `names` every name it looks up."""

    def __init__(self, kind: str, *a):
        self.kind, self.a = kind, a

    @staticmethod
    def parse(s: str) -> "Cond":
        return _Parser(s).parse_all()

    @property
    def names(self) -> set[str]:
        if self.kind == "name":
            return {self.a[0]}
        if self.kind == "lit":
            return set()
        subs = self.a[1:] if self.kind in ("cmp", "logic") else self.a
        out: set[str] = set()
        for c in subs:
            out |= c.names
        return out

    def holds(self, values: dict) -> bool:
        return truthy(self.eval(values))

    def eval(self, values: dict) -> Any:
        k = self.kind
        if k == "lit":
            return self.a[0]
        if k == "name":
            return values.get(self.a[0])
        if k == "not":
            return not truthy(self.a[0].eval(values))
        if k == "logic":
            is_and, x, y = self.a
            left = truthy(x.eval(values))
            return (left and truthy(y.eval(values))) if is_and else (left or truthy(y.eval(values)))
        op, x, y = self.a
        left, right = x.eval(values), y.eval(values)
        if op == "==":
            return _same(left, right)
        if op == "!=":
            return not _same(left, right)
        if op == "contains":
            return left is not None and right is not None and text(right).lower() in text(left).lower()
        if left is None or right is None:
            return False
        n, m = _num(left), _num(right)
        if n is not None and m is not None:
            c = (n > m) - (n < m)
        else:
            a, b = text(left).lower(), text(right).lower()
            c = (a > b) - (a < b)
        return {"<": c < 0, "<=": c <= 0, ">": c > 0}.get(op, c >= 0)


_NUM_LIT = re.compile(r"-?\d+(\.\d+)?")
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_\-]+)*")
_WORD = re.compile(r"^[a-z]+$")
_WORD_END = re.compile(r"[A-Za-z0-9_.]")


class _Parser:
    def __init__(self, s: str):
        self.s, self.i = s, 0

    def fail(self, why: str):
        raise StoryError(f"{why} (at character {self.i + 1} of '{self.s}')")

    def ws(self):
        while self.i < len(self.s) and self.s[self.i].isspace():
            self.i += 1

    def eat(self, tok: str) -> bool:
        self.ws()
        if not self.s.startswith(tok, self.i):
            return False
        end = self.i + len(tok)
        if _WORD.match(tok) and end < len(self.s) and _WORD_END.match(self.s[end]):
            return False
        self.i = end
        return True

    def parse_all(self) -> Cond:
        c = self.or_()
        self.ws()
        if self.i < len(self.s):
            self.fail(f'Unexpected "{self.s[self.i]}"')
        return c

    def or_(self) -> Cond:
        c = self.and_()
        while self.eat("or") or self.eat("||"):
            c = Cond("logic", False, c, self.and_())
        return c

    def and_(self) -> Cond:
        c = self.not_()
        while self.eat("and") or self.eat("&&"):
            c = Cond("logic", True, c, self.not_())
        return c

    def not_(self) -> Cond:
        self.ws()
        if self.eat("not") or (self.i < len(self.s) and self.s[self.i] == "!" and not self.s.startswith("!=", self.i)
                               and self.eat("!")):
            return Cond("not", self.not_())
        return self.cmp()

    def cmp(self) -> Cond:
        a = self.atom()
        for op in ("==", "!=", "<=", ">=", "<", ">", "contains"):
            if self.eat(op):
                return Cond("cmp", op, a, self.atom())
        return a

    def atom(self) -> Cond:
        self.ws()
        if self.i >= len(self.s):
            self.fail("A condition ends too soon")
        if self.eat("("):
            c = self.or_()
            if not self.eat(")"):
                self.fail("Missing )")
            return c
        ch = self.s[self.i]
        if ch in "\"'":
            end = self.s.find(ch, self.i + 1)
            if end < 0:
                self.fail("Text with no closing quote")
            t = self.s[self.i + 1:end]
            self.i = end + 1
            return Cond("lit", t)
        m = _NUM_LIT.match(self.s, self.i)
        if m:
            self.i = m.end()
            return Cond("lit", float(m.group(0)) if m.group(1) else int(m.group(0)))
        m = _NAME.match(self.s, self.i)
        if not m:
            self.fail(f'Unexpected "{ch}"')
        self.i = m.end()
        w = m.group(0)
        if w in ("true", "false"):
            return Cond("lit", w == "true")
        if w == "null":
            return Cond("lit", None)
        return Cond("name", w)


def condition_error(s: Any) -> str | None:
    try:
        Cond.parse(f"{s}")
        return None
    except StoryError as e:
        return str(e)


# ------------------------------------------------------------------------------------------ actions
def check_transition(j: Any) -> dict:
    if not isinstance(j, dict):
        raise StoryError("A transition is an object")
    effect = j.get("effect", "cut")
    if effect not in TRANSITION_EFFECTS:
        raise StoryError(f'Unknown transition "{effect}"')
    s = j.get("s", 0)
    if isinstance(s, bool) or not isinstance(s, (int, float)) or s < 0 or s > TRANSITION_MAX_S:
        raise StoryError("A transition's \"s\" is seconds, 0 to 60")
    out = {"effect": effect, "s": float(s)}
    for key in ("sound_s", "toys_s"):
        v = j.get(key, 0)
        if isinstance(v, bool) or not isinstance(v, (int, float)) or v < 0 or v > TRANSITION_MAX_S:
            raise StoryError(f'A transition\'s "{key}" is seconds, 0 to 60')
        if v > 0:
            out[key] = float(v)
    return out


def _is_num(x) -> bool:
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def check_ask(ask: Any, options: list) -> list[str]:
    """What is wrong with a choice's `ask` block and its options' labels, icons and places (empty: nothing)."""
    if not isinstance(ask, dict):
        return ['"ask" is an object']
    out = [f'"ask" has no field "{k}"' for k in sorted(set(ask) - {"window", "dwell", "layout", "yaw", "pitch", "size", "question"})]
    q = ask.get("question")
    if q is not None and (not isinstance(q, str) or len(q) > ASK_MAX_QUESTION):
        out.append(f"The question is text of up to {ASK_MAX_QUESTION} letters")
    w, d, lay = ask.get("window"), ask.get("dwell"), ask.get("layout")
    if w is not None and (not _is_num(w) or w <= 0 or w > 600):
        out.append("The window is a number of seconds, up to 600")
    if d is not None and (not _is_num(d) or d < 0.5 or d > 10):
        out.append("The dwell is a number of seconds, 0.5 to 10")
    if lay is not None and lay not in ASK_LAYOUTS:
        out.append(f"The layout is {' or '.join(ASK_LAYOUTS)}")
    for k, lim in (("yaw", ASK_GROUP_YAW_MAX), ("pitch", ASK_GROUP_PITCH_MAX)):
        x = ask.get(k)
        if x is not None and (not _is_num(x) or abs(x) > lim):
            out.append(f"The group's {k} is degrees, up to {lim} either way")
    sz = ask.get("size")
    if sz is not None and (not _is_num(sz) or sz < ASK_SIZE_MIN or sz > ASK_SIZE_MAX):
        out.append(f"The size is a number from {ASK_SIZE_MIN} to {ASK_SIZE_MAX}")
    if not options:
        out.append("A choice put to the viewer needs options")
    if len(options) > ASK_MAX_OPTIONS:
        out.append(f"A choice put to the viewer has at most {ASK_MAX_OPTIONS} options")
    for o in options:
        label, icon = o.get("label"), o.get("icon")
        if label is not None and (not isinstance(label, str) or len(label) > ASK_MAX_LABEL):
            out.append(f"A label is text of up to {ASK_MAX_LABEL} letters")
        if icon is not None and icon not in STORY_ICONS:
            out.append(f'Unknown icon "{icon}" ({", ".join(STORY_ICONS)})')
        if (not isinstance(label, str) or not label.strip()) and icon is None:
            out.append("Each option needs a label or an icon")
        for k, lim in (("yaw", 60), ("pitch", 40)):
            x = o.get(k)
            if x is not None and (not _is_num(x) or abs(x) > lim):
                out.append(f"An option's {k} is degrees, up to {lim} either way")
    return out


def check_action(j: Any) -> dict:
    """The action as graph.json holds it (unknown keys are refused), or a StoryError saying what is wrong."""
    if not isinstance(j, dict):
        raise StoryError("An action is an object")
    kind = j.get("do")
    if kind not in ACTION_KINDS:
        raise StoryError(f'Unknown action "{kind}" (actions are {", ".join(ACTION_KINDS)})')
    extra = sorted(set(j) - {"do", "scene", "at", "cut", "transition", "name", "count", "then"})
    if extra:
        raise StoryError(f'An action has no field "{extra[0]}"')
    out: dict[str, Any] = {"do": kind}
    at = j.get("at")
    if at is not None and (isinstance(at, bool) or not isinstance(at, (int, float, str))):
        raise StoryError('"at" is seconds or a marker name')
    count = j.get("count")
    if count is not None and (isinstance(count, bool) or not isinstance(count, int) or count < 1):
        raise StoryError('"count" is a whole number from 1')
    if kind in ("goto", "gosub") and not isinstance(j.get("scene"), str):
        raise StoryError(f"{kind} needs a scene")
    if j.get("scene") is not None and not isinstance(j["scene"], str):
        raise StoryError("a scene is its name")
    if j.get("transition") is not None and kind not in ("goto", "gosub", "loop"):
        raise StoryError(f"{kind} has no transition: only a jump to a scene has one")
    if j.get("name") is not None and not isinstance(j["name"], str):
        raise StoryError("an End's name is text")
    if j.get("cut") is not None and not isinstance(j["cut"], bool):
        raise StoryError("cut is true or false")
    if j.get("scene") is not None:
        out["scene"] = j["scene"]
    if at is not None:
        out["at"] = at
    if j.get("cut"):
        out["cut"] = True
    if j.get("transition") is not None:
        out["transition"] = check_transition(j["transition"])
    if j.get("name") is not None:
        out["name"] = j["name"]
    if count is not None:
        out["count"] = count
    if j.get("then") is not None:
        out["then"] = check_action(j["then"])
    return out


def action_targets(a: dict, own: str):
    if a.get("scene") is not None:
        yield a["scene"]
    if a["do"] == "loop" and a.get("scene") is None:
        yield own
    if a.get("then"):
        yield from action_targets(a["then"], own)


def walk(a: dict):
    yield a
    if a.get("then"):
        yield from walk(a["then"])


def cue_actions(e: dict):
    """The actions a `jump` or `choice` cue holds (checked)."""
    if e.get("type") == "jump" and e.get("do") is not None:
        yield check_action(e["do"])
    if e.get("type") == "choice":
        for o in e.get("options") or []:
            yield check_action(o.get("do"))
        if e.get("default") is not None:
            yield check_action(e["default"])


# ------------------------------------------------------------------------------------------ the graph
@dataclass
class Issue:
    error: bool
    scene: str | None
    message: str

    def __str__(self):
        return f"{'Error' if self.error else 'Warning'}{'' if self.scene is None else ' in ' + self.scene}: {self.message}"


@dataclass
class Scene:
    id: str
    events: list[dict]
    next: dict | None = None
    start: dict = field(default_factory=dict)

    @property
    def markers(self) -> dict[str, float]:
        return {e["name"]: float(e.get("t", 0)) for e in self.events
                if e.get("type") == "marker" and isinstance(e.get("name"), str)}

    @property
    def length(self) -> float:
        end = 0.0
        for e in self.events:
            t = float(e.get("t", 0) or 0) + (float(e.get("s", 0) or 0) if e.get("type") == "ramp" else 0)
            end = max(end, t)
        return end

    def actions(self):
        if self.next:
            yield self.next
        for e in self.events:
            yield from cue_actions(e)


@dataclass
class Graph:
    entry: str
    vars: dict
    scenes: dict[str, Scene]

    @staticmethod
    def from_json(g: dict, timelines: dict[str, dict]) -> "Graph":
        """[g] is graph.json's content, [timelines] each scene's id to its timeline."""
        if not isinstance(g, dict) or not isinstance(g.get("scenes"), dict):
            raise StoryError("Not a story")
        scenes = {}
        for sid, s in g["scenes"].items():
            tl = timelines.get(sid)
            if tl is None:
                raise StoryError(f"Scene {sid} needs a timeline")
            scenes[sid] = Scene(sid, list(tl.get("events", [])), check_action(s["next"]) if s.get("next") else None,
                                dict(tl.get("start") or {}))
        if not isinstance(g.get("entry"), str):
            raise StoryError("A story needs an entry scene")
        return Graph(g["entry"], dict(g.get("vars") or {}), scenes)

    def ends(self) -> set[str]:
        return {a.get("name") or "end" for s in self.scenes.values() for top in s.actions() for a in walk(top)
                if a["do"] == "end"}

    def has_endless_loop(self) -> bool:
        return any(a["do"] == "loop" and a.get("count") is None
                   for s in self.scenes.values() for top in s.actions() for a in walk(top))

    def reach(self, frm: str) -> set[str]:
        seen: set[str] = set()
        todo = [frm]
        while todo:
            sid = todo.pop()
            s = self.scenes.get(sid)
            if s is None or sid in seen:
                continue
            seen.add(sid)
            for top in s.actions():
                for a in walk(top):
                    todo.extend(t for t in action_targets(a, sid) if t in self.scenes)
        return seen

    def validate(self) -> list[Issue]:
        """What is wrong with the graph (hivesight_story.dart's StoryGraph.validate), errors first. The scenes'
        timelines are checked separately (Draft.problems); this is the story's own rules."""
        out: list[Issue] = []
        err = lambda s, m: out.append(Issue(True, s, m))
        warn = lambda s, m: out.append(Issue(False, s, m))
        if self.entry not in self.scenes:
            err(None, f'The entry scene "{self.entry}" doesn\'t exist')
        for v in self.vars:
            if v in FACT_NAMES or v.startswith("visits"):
                err(None, f'"{v}" is a value the player knows; name the variable something else')
            elif not VAR_NAME.match(v):
                err(None, f'A variable\'s name is letters, digits and _ ("{v}")')
        known = set(self.vars)
        for s in self.scenes.values():
            known |= {e["name"] for e in s.events if e.get("type") == "set_var" and isinstance(e.get("name"), str)}
            known |= {o["set"]["name"] for e in s.events if e.get("type") == "choice" for o in e.get("options") or []
                      if isinstance(o.get("set"), dict) and isinstance(o["set"].get("name"), str)}

        def check_action_in(s: Scene, a: dict, from_exit: bool):
            def target(x: dict):
                if x.get("scene") is not None:
                    t = self.scenes.get(x["scene"])
                    at = x.get("at")
                    if t is None:
                        err(s.id, f'Goes to scene "{x["scene"]}", which doesn\'t exist')
                    elif isinstance(at, str) and at not in t.markers:
                        err(s.id, f'Goes to marker "{at}", which "{t.id}" doesn\'t have')
                    elif isinstance(at, (int, float)) and at > t.length + 0.001:
                        warn(s.id, f'Goes to {at} s in "{t.id}", which is only {t.length:.1f} s long')
                if x["do"] == "gosub" and from_exit and not x.get("then"):
                    err(s.id, 'A scene that calls another at its end needs a "then" to say where it goes after')
                if x["do"] == "loop" and x.get("count") is None and x.get("then"):
                    warn(s.id, 'A loop with no count goes on for ever; its "then" is never reached')
                if x["do"] == "loop" and not from_exit and x.get("scene") is None:
                    err(s.id, "A loop in a cue needs the scene it goes back to")
                if x["do"] == "continue" and from_exit:
                    err(s.id, '"Keep playing" is for a choice or a jump in a scene; at the scene\'s end there is nothing left to play')
                if x.get("then"):
                    if x["then"]["do"] == "continue":
                        err(s.id, '"Keep playing" can\'t come after a loop or a call, only in a choice or a jump')
                    target(x["then"])

            target(a)

        used: set[str] = set()
        for s in self.scenes.values():
            if s.next:
                check_action_in(s, s.next, True)
            seen: set[str] = set()
            for e in s.events:
                ty = e.get("type")
                try:
                    if ty == "marker":
                        n = e.get("name")
                        if not isinstance(n, str) or not n:
                            err(s.id, "A marker needs a name")
                        elif n in seen:
                            err(s.id, f'Two markers are called "{n}"')
                        else:
                            seen.add(n)
                    elif ty == "set_var":
                        n = e.get("name")
                        if not isinstance(n, str) or not VAR_NAME.match(n):
                            err(s.id, "A variable's name is letters, digits and _")
                        elif n in FACT_NAMES or n == "visits":
                            err(s.id, f'"{n}" is a value the player knows; name the variable something else')
                        if ("value" in e) == ("add" in e):
                            err(s.id, "set_var has either a value or an add")
                    elif ty == "jump":
                        if e.get("do") is None:
                            raise StoryError("a jump needs a `do`")
                        check_action_in(s, check_action(e["do"]), False)
                    elif ty == "choice":
                        if e.get("default") is None:
                            err(s.id, f'A choice at {e.get("t")} s has no default, so silence would stall it')
                        else:
                            check_action_in(s, check_action(e["default"]), False)
                        for o in e.get("options") or []:
                            try:
                                used |= Cond.parse(f'{o.get("when")}').names
                            except StoryError as x:
                                err(s.id, f'Choice at {e.get("t")} s: {x}')
                            check_action_in(s, check_action(o.get("do")), False)
                            w = o.get("set")
                            if w is not None:
                                n = w.get("name") if isinstance(w, dict) else None
                                if not isinstance(n, str) or not VAR_NAME.match(n):
                                    err(s.id, f'Choice at {e.get("t")} s: an option\'s variable name is letters, digits and _')
                                elif n in FACT_NAMES or n == "visits":
                                    err(s.id, f'Choice at {e.get("t")} s: "{n}" is a value the player knows; name the variable something else')
                                if isinstance(w, dict) and ("value" in w) == ("add" in w):
                                    err(s.id, f'Choice at {e.get("t")} s: an option\'s set has either a value or an add')
                        if e.get("ask") is not None:
                            for m in check_ask(e["ask"], e.get("options") or []):
                                err(s.id, f'Choice at {e.get("t")} s: {m}')
                except StoryError as x:
                    err(s.id, f'{"Choice" if ty == "choice" else "Cue"} at {e.get("t")} s: {x}')
        for n in sorted(used):
            if n in FACT_NAMES:
                continue
            if n.startswith("visits."):
                if n[7:] not in self.scenes:
                    err(None, f'"{n}" counts visits to a scene that doesn\'t exist')
                continue
            if n not in known:
                warn(None, f'A condition uses "{n}", which nothing sets')
        if self.entry in self.scenes:
            reach = self.reach(self.entry)
            for sid in self.scenes:
                if sid not in reach:
                    warn(sid, "Nothing leads here")
            for s in self.scenes.values():
                for top in s.actions():
                    for x in walk(top):
                        if x["do"] == "gosub" and x.get("scene") in self.scenes and s.id in self.reach(x["scene"]):
                            warn(s.id, f'May call "{x["scene"]}" from inside itself, and go on calling')
                        if x["do"] == "loop" and x.get("count") is None and s.length < 0.5:
                            warn(s.id, "Loops for ever but is under half a second long")
        out.sort(key=lambda i: 0 if i.error else 1)
        return out


# ------------------------------------------------------------------------------------------ the runner
@dataclass(frozen=True)
class Go:
    scene: str
    at: float
    cut: bool
    transition: dict | None = None

    def __str__(self):
        return (f"go {self.scene} {_g(self.at)}{' cut' if self.cut else ''}"
                f"{'' if not self.transition else ' tr=' + self.transition['effect'] + ':' + _g(self.transition['s'])}"
                f"{'' if not self.transition or not self.transition.get('sound_s') else ' snd:' + _g(self.transition['sound_s'])}"
                f"{'' if not self.transition or not self.transition.get('toys_s') else ' toys:' + _g(self.transition['toys_s'])}")


@dataclass(frozen=True)
class Ended:
    name: str

    def __str__(self):
        return f"end {self.name}"


@dataclass(frozen=True)
class AskedOption:
    index: int
    label: str
    icon: str | None = None
    yaw: float | None = None
    pitch: float | None = None

    def __str__(self):
        return f"{self.index}:{self.label or '-'}{':' + self.icon if self.icon else ''}"


@dataclass(frozen=True)
class Asking:
    """A choice put to the viewer: the options are on offer from `t` until `closes` (scene seconds: the window's end,
    or the scene's if that comes first). Runner.answer picks one; Runner.timeout takes the default."""
    t: float
    closes: float
    dwell: float
    layout: str
    options: tuple
    cue: dict
    # The whole group moved yaw degrees right and pitch up from where the layout puts it, drawn size times as big
    yaw: float = 0.0
    pitch: float = 0.0
    size: float = 1.0

    def __str__(self):
        return f"ask {_g(self.closes)} dwell={_g(self.dwell)} {self.layout} {' '.join(str(o) for o in self.options)}"


class _Fixed:
    def __init__(self, s):
        self.s = s

    def __str__(self):
        return self.s


Stay = _Fixed("stay")
Stopped = _Fixed("stop")


def _g(x: float) -> str:
    return str(int(x)) if x == int(x) else repr(float(x))


class Runner:
    """Follows a story: the scene playing, the calls waiting to return, the variables, the visits and the loops."""

    def __init__(self, graph: Graph, facts: dict | None = None):
        self.graph = graph
        self.facts = dict(facts or {})
        self.vars = dict(graph.vars)
        self.visits: dict[str, int] = {}
        self.loop_passes: dict[str, int] = {}
        self._stack: list[tuple[str, float, dict | None]] = []
        self.scene = graph.entry

    def values(self) -> dict:
        return {**self.vars, **self.facts, **{f"visits.{i}": self.visits.get(i, 0) for i in self.graph.scenes}}

    def begin(self) -> Go:
        return self._enter(self.graph.entry, 0.0, True, None)

    def _enter(self, sid: str, at: float, cut: bool, tr: dict | None) -> Go:
        self.scene = sid
        self.visits[sid] = self.visits.get(sid, 0) + 1
        return Go(sid, at, cut, tr)

    def scene_ended(self):
        s = self.graph.scenes[self.scene]
        if s.next is None:
            return self.act({"do": "return"}, 0.0) if self._stack else Stopped
        return self._over(self.act(s.next, s.length, True))

    @staticmethod
    def _over(step):
        return Stopped if step is Stay else step

    def set_var(self, cue: dict) -> None:
        n = cue["name"]
        if isinstance(cue.get("add"), (int, float)) and not isinstance(cue.get("add"), bool):
            cur = self.vars.get(n)
            self.vars[n] = (cur if isinstance(cur, (int, float)) and not isinstance(cur, bool) else 0) + cue["add"]
        else:
            self.vars[n] = cue.get("value")

    def _pick(self, cue: dict) -> dict:
        if cue["type"] == "jump":
            return check_action(cue["do"])
        v = self.values()
        # An asked choice can't know what the viewer will pick: the guess is what silence does
        for o in ([] if cue.get("ask") is not None else cue.get("options") or []):
            if Cond.parse(f'{o.get("when")}').holds(v):
                return check_action(o["do"])
        return check_action(cue["default"])

    def _chosen(self, cue: dict):
        """The option a classic choice takes now, or None for its default."""
        v = self.values()
        for o in cue.get("options") or []:
            if Cond.parse(f'{o.get("when")}').holds(v):
                return o
        return None

    def cue(self, cue: dict):
        t = float(cue.get("t", 0))
        ask = cue.get("ask")
        if cue["type"] == "choice" and isinstance(ask, dict):
            v = self.values()
            shown = tuple(AskedOption(i, o.get("label") or "", o.get("icon"), o.get("yaw"), o.get("pitch"))
                          for i, o in enumerate(cue.get("options") or []) if Cond.parse(f'{o.get("when")}').holds(v))
            if not shown:
                return self.act(check_action(cue["default"]), t)
            window = float(ask.get("window", ASK_WINDOW_DEFAULT))
            end = self.graph.scenes[self.scene].length
            closes = t + window if t + window < end else max(end, t)
            return Asking(t, closes, float(ask.get("dwell", ASK_DWELL_DEFAULT)), ask.get("layout") or ASK_LAYOUTS[0],
                          shown, cue, float(ask.get("yaw", 0)), float(ask.get("pitch", 0)), float(ask.get("size", 1)))
        if cue["type"] == "choice":
            o = self._chosen(cue)
            if o is not None and isinstance(o.get("set"), dict):
                self.set_var(o["set"])
        return self.act(self._pick(cue), t)

    def answer(self, asking: Asking, option: int, t: float | None = None):
        """The viewer picked `option` (its index in the cue's options)."""
        if not any(o.index == option for o in asking.options):
            raise StoryError(f"Option {option} was not on offer")
        o = asking.cue["options"][option]
        if isinstance(o.get("set"), dict):
            self.set_var(o["set"])
        return self.act(check_action(o["do"]), asking.t if t is None else t)

    def timeout(self, asking: Asking, t: float | None = None, at_end: bool = False):
        """Nothing was picked by `closes`, or the scene ended first (`at_end`): the default is taken. A default that
        keeps playing, with the scene over, lets the scene's exit go after all."""
        at = t if t is not None else (self.graph.scenes[self.scene].length if at_end else asking.t)
        step = self.act(check_action(asking.cue["default"]), at, at_end)
        return self.scene_ended() if at_end and step is Stay else step

    def act(self, a: dict, t: float, from_exit: bool = False):
        k = a["do"]
        if k == "stop":
            return Stopped
        if k == "continue":
            return Stay
        if k == "end":
            self._stack.clear()
            return Ended(a.get("name") or "end")
        if k == "goto":
            return self._enter(a["scene"], self._at(a), bool(a.get("cut")), a.get("transition"))
        if k == "gosub":
            if len(self._stack) >= MAX_DEPTH:
                return Stopped
            self._stack.append((self.scene, t, a.get("then")))
            return self._enter(a["scene"], self._at(a), bool(a.get("cut")), a.get("transition"))
        if k == "return":
            if not self._stack:
                return Stopped
            sid, at, then = self._stack.pop()
            self.scene = sid
            if then:
                return self._over(self.act(then, at, True))
            return Go(sid, at, False)
        if k == "loop":
            passes = self.loop_passes.get(self.scene, 0) + 1
            if a.get("count") is None or passes < a["count"]:
                self.loop_passes[self.scene] = passes
                return self._enter(a.get("scene") or self.scene, self._at(a), bool(a.get("cut")), a.get("transition"))
            self.loop_passes.pop(self.scene, None)
            return Stopped if not a.get("then") else self._over(self.act(a["then"], t, from_exit))
        return Stopped

    def peek_end(self) -> Go | None:
        s = self.graph.scenes[self.scene]
        if s.next is None:
            return self._peek({"do": "return"}, 0.0) if self._stack else None
        return self._peek(s.next, s.length)

    def peek_cue(self, cue: dict) -> Go | None:
        return self._peek(self._pick(cue), float(cue.get("t", 0)))

    def _peek(self, a: dict, t: float) -> Go | None:
        k = a["do"]
        if k == "goto":
            return Go(a["scene"], self._at(a), bool(a.get("cut")), a.get("transition"))
        if k == "gosub":
            return None if len(self._stack) >= MAX_DEPTH else Go(a["scene"], self._at(a), bool(a.get("cut")), a.get("transition"))
        if k == "return":
            if not self._stack:
                return None
            sid, at, then = self._stack[-1]
            return self._peek(then, at) if then else Go(sid, at, False)
        if k == "loop":
            passes = self.loop_passes.get(self.scene, 0) + 1
            if a.get("count") is None or passes < a["count"]:
                return Go(a.get("scene") or self.scene, self._at(a), bool(a.get("cut")), a.get("transition"))
            return None if not a.get("then") else self._peek(a["then"], t)
        return None

    def _at(self, a: dict) -> float:
        s = self.graph.scenes[a.get("scene") or self.scene]
        at = a.get("at")
        if isinstance(at, (int, float)) and not isinstance(at, bool):
            return float(at)
        if isinstance(at, str):
            return s.markers.get(at, 0.0)
        return 0.0


# ------------------------------------------------------------------------------------------ simulate
class Playback:
    """Plays a story on a clock (StoryPlayback in the app). `log` lists each scene change, `notes` what cues did."""

    def __init__(self, graph: Graph, facts: dict | None = None, vars: dict | None = None, visits: dict | None = None,
                 viewer=None):
        """`viewer(asking, scene)` says what the viewer does at a choice put to them: the option's index, or None for
        no answer (the window runs out and the default is taken). With none given, the first option on offer is picked."""
        self.graph = graph
        self.viewer = viewer
        self.runner = Runner(graph, facts)
        self.runner.vars.update(vars or {})
        self.runner.visits.update(visits or {})
        self.t = 0.0
        self.clock = 0.0
        self.over = False
        self.end_name: str | None = None
        self.log: list[tuple[float, Any]] = []
        self.notes: list[tuple[float, str, str]] = []
        self._next = 0
        self._enter(self.runner.begin())

    @property
    def scene(self) -> str:
        return self.runner.scene

    def _events(self) -> list[dict]:
        return self.graph.scenes[self.runner.scene].events

    def _enter(self, g: Go):
        self.log.append((self.clock, g))
        self.t = g.at
        self._next = 0
        if g.at > 0:
            ev = self._events()
            while self._next < len(ev) and float(ev[self._next].get("t", 0)) <= g.at:
                self._next += 1

    def _finish(self, s):
        self.log.append((self.clock, s))
        self.over = True
        if isinstance(s, Ended):
            self.end_name = s.name

    def _take(self, s):
        if isinstance(s, Go):
            self._enter(s)
        elif s is not Stay:
            self._finish(s)

    def advance(self, seconds: float, max_steps: int = 1000):
        left, steps = seconds, 0
        while left > 0 and not self.over:
            steps += 1
            if steps > max_steps + 1:
                self._finish(Stopped)
                return
            ev = self._events()
            end = self.graph.scenes[self.runner.scene].length
            if self._next < len(ev):
                at = float(ev[self._next].get("t", 0))
                if at <= self.t + left:
                    d = at - self.t if at > self.t else 0.0
                    left -= d
                    self.clock += d
                    self.t = max(at, self.t)
                    e = ev[self._next]
                    self._next += 1
                    self._run(e)
                    continue
            elif end <= self.t + left:
                d = end - self.t if end > self.t else 0.0
                left -= d
                self.clock += d
                self.t = max(end, self.t)
                self._take(self.runner.scene_ended())
                continue
            self.t += left
            self.clock += left
            left = 0

    def _run(self, e: dict):
        ty = e.get("type")
        if ty == "set_var":
            self.runner.set_var(e)
            self.notes.append((self.clock, self.scene, f'{e["name"]} is now {text(self.runner.vars.get(e["name"]))}'))
        elif ty in ("jump", "choice"):
            frm, took = self.scene, ""
            if ty == "choice" and not isinstance(e.get("ask"), dict):
                v = self.runner.values()
                opts = e.get("options") or []
                i = next((n for n, o in enumerate(opts) if Cond.parse(f'{o.get("when")}').holds(v)), -1)
                took = "choice: nothing held, took the default" if i < 0 else f'choice: took "{opts[i].get("when")}"'
            step = self.runner.cue(e)
            if isinstance(step, Asking):
                pick = step.options[0].index if self.viewer is None else self.viewer(step, frm)
                if pick is None:
                    took = "choice put to the viewer: no answer, took the default"
                    step = self.runner.timeout(step)
                else:
                    o = e["options"][pick]
                    took = f'choice put to the viewer: picked "{o.get("label") or o.get("icon")}"'
                    step = self.runner.answer(step, pick)
            elif ty == "choice" and isinstance(e.get("ask"), dict):
                took = "choice put to the viewer: no option held, took the default"
            if took:
                self.notes.append((self.clock, frm, took + (", kept playing" if step is Stay else "")))
            elif step is Stay:
                self.notes.append((self.clock, frm, "jump: kept playing"))
            self._take(step)

    def run(self, seconds: float = 3600, step: float = 0.5):
        spent = 0.0
        while not self.over and spent < seconds:
            self.advance(step)
            spent += step
        return self.log


def load_graph_json(text_: str) -> dict:
    return json.loads(text_)
