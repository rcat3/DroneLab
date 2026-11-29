"""The sender's cue dispatcher: every command the Guide gives goes through
`Dispatcher.apply(cue, origin)`, whether it comes from the Guide page, a
script or a recording being played.

A command is a name, a handler and a schema (what its fields are). Those that
the recording format can hold are *cues* (set, words...); a cue can carry
`at` (seconds on the session clock) or `in` (seconds from now) and the
dispatcher runs it then. Everything that happens passes the same points:

    validate -> scope and guards -> (scheduled for later?) -> handler -> taps

so the recorder is a tap, the activity log is a tap, and an API client's
limits are guards and scopes, in one place. The commands' schemas are
`describe()`, which the docs, the client library and the MCP server are made
from. See docs/development/hivesight-dispatcher.md.
"""
from __future__ import annotations

import asyncio
import collections
import contextvars
import itertools
import logging
import time
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable

log = logging.getLogger("hivesight.dispatch")

TYPES = {
    "string": lambda v: isinstance(v, str),
    "int": lambda v: isinstance(v, int) and not isinstance(v, bool),
    "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    "bool": lambda v: isinstance(v, bool),
    "object": lambda v: isinstance(v, dict),
    "array": lambda v: isinstance(v, list),
    "any": lambda v: True,
}

MAX_SCHEDULED = 10000
MAX_HORIZON_S = 24 * 3600
LOG_SIZE = 200


class CueError(Exception):
    """A cue that can't be applied, in words an API client can read."""


@dataclass(frozen=True)
class Origin:
    """Who a cue is from. [scopes] limits what it may do (None: anything,
    as the Guide page may)."""
    kind: str                       # "gui", "api", "script", "recording"
    name: str = ""
    scopes: frozenset | None = None

    def label(self) -> str:
        return f"{self.kind}:{self.name}" if self.name else self.kind


GUI = Origin("gui")

_ORIGIN: contextvars.ContextVar[Origin] = contextvars.ContextVar("hivesight_origin", default=GUI)


def current_origin() -> Origin:
    """Who the cue a handler is running for is from."""
    return _ORIGIN.get()


@dataclass
class Command:
    name: str
    handler: Callable[[dict], Awaitable[Any]]
    params: dict[str, dict] = field(default_factory=dict)
    doc: str = ""
    cue: bool = False               # part of the recorded vocabulary: can be scheduled and recorded
    scope: str | Callable[[dict], str | None] | None = None
    extra: bool = False             # fields beyond [params] are passed on (words carry many)
    scopes: tuple = ()              # every scope a callable [scope] can give, for describe()


def param(type_: str, doc: str = "", *, required: bool = False, min: float | None = None,
          max: float | None = None, enum: list | None = None, max_len: int | None = None,
          nullable: bool = False) -> dict:
    p: dict[str, Any] = {"type": type_, "required": required}
    if nullable:
        p["nullable"] = True
    if doc:
        p["doc"] = doc
    for k, v in (("min", min), ("max", max), ("enum", enum), ("max_len", max_len)):
        if v is not None:
            p[k] = v
    return p


class Dispatcher:
    def __init__(self, clock: Callable[[], float] = time.monotonic):
        self.commands: dict[str, Command] = {}
        self.taps: list[Callable[[dict], None]] = []
        # Checks of what a cue is, when it is sent; and of when it runs (rates, budgets: a cue
        # scheduled ahead is held to them when its time comes). Each gives a reason or None.
        self.guards: list[Callable[[Command, dict, Origin], str | None]] = []
        self.run_guards: list[Callable[[Command, dict, Origin], str | None]] = []
        self.log: collections.deque = collections.deque(maxlen=LOG_SIZE)
        self._now = clock
        self._t0 = clock()
        self._ids = itertools.count(1)
        self._pending: dict[int, tuple[float, dict, Origin, asyncio.TimerHandle]] = {}

    # ------------------------------------------------------------- registry
    def register(self, name: str, handler, params: dict | None = None, doc: str = "", *, cue: bool = False,
                 scope=None, extra: bool = False, scopes: tuple = ()) -> None:
        self.commands[name] = Command(name, handler, params or {}, doc, cue, scope, extra, scopes)

    def describe(self) -> list[dict]:
        """The commands and their fields, for clients to be made from."""
        out = []
        for c in sorted(self.commands.values(), key=lambda c: c.name):
            scopes = [c.scope] if isinstance(c.scope, str) else list(c.scopes)
            out.append({"name": c.name, "doc": c.doc, "cue": c.cue, "params": c.params,
                        "extra": c.extra, "scopes": scopes})
        return out

    # ---------------------------------------------------------------- clock
    def clock(self) -> float:
        """Seconds on the session clock (what `at` means)."""
        return self._now() - self._t0

    def reset_clock(self) -> None:
        """A session begins: its clock is 0 now. Cues scheduled by the last one are dropped."""
        self._t0 = self._now()
        self.cancel_all()

    # ------------------------------------------------------------ validation
    def validate(self, cue: dict) -> tuple[Command, dict, float | None]:
        """Checks [cue] against its command's schema. Returns the command, the
        fields without `at`/`in`, and when it is due (session clock) or None."""
        name = cue.get("type")
        cmd = self.commands.get(name) if isinstance(name, str) else None
        if cmd is None:
            raise CueError(f"unknown command {name!r}")
        fields = {k: v for k, v in cue.items() if k not in ("at", "in")}
        due = None
        if "at" in cue or "in" in cue:
            if not cmd.cue:
                raise CueError(f"{name} can't be scheduled")
            if "at" in cue and "in" in cue:
                raise CueError("give at or in, not both")
            when = cue.get("at", cue.get("in"))
            if not TYPES["number"](when) or when < 0 or when > MAX_HORIZON_S:
                raise CueError("at/in must be a number of seconds, up to 24 hours")
            due = float(when) if "at" in cue else self.clock() + float(when)
        for key, p in cmd.params.items():
            if key not in fields:
                if p.get("required"):
                    raise CueError(f"{name}: {key} is missing")
                continue
            v = fields[key]
            if v is None and p.get("nullable"):
                continue
            if not TYPES[p["type"]](v):
                raise CueError(f"{name}: {key} must be a {p['type']}")
            if "min" in p and v < p["min"] or "max" in p and v > p["max"]:
                raise CueError(f"{name}: {key} must be between {p.get('min', '-')} and {p.get('max', '-')}")
            if "enum" in p and v not in p["enum"]:
                raise CueError(f"{name}: {key} must be one of {p['enum']}")
            if "max_len" in p and len(v) > p["max_len"]:
                raise CueError(f"{name}: {key} is too long (over {p['max_len']})")
        if not cmd.extra:
            unknown = sorted(set(fields) - set(cmd.params) - {"type"})
            if unknown:
                raise CueError(f"{name}: unknown field {unknown[0]}")
        return cmd, fields, due

    def _denied(self, cmd: Command, fields: dict, origin: Origin) -> str | None:
        scope = cmd.scope(fields) if callable(cmd.scope) else cmd.scope
        if scope and origin.scopes is not None and scope not in origin.scopes:
            return f"{cmd.name}: this client may not use {scope}"
        for g in self.guards:
            why = g(cmd, fields, origin)
            if why:
                return why
        return None

    # ----------------------------------------------------------------- apply
    async def apply(self, cue: dict, origin: Origin = GUI) -> dict:
        """Runs [cue] now, or at its `at`/`in`. Returns {"ok": True} (with the
        id and time of a scheduled one) or {"ok": False, "error": ...};
        `unknown` is set when no command has that name."""
        try:
            cmd, fields, due = self.validate(cue)
            why = self._denied(cmd, fields, origin)
            if why:
                raise CueError(why)
        except CueError as e:
            unknown = str(e).startswith("unknown command")
            self._note(origin, cue, False, str(e))
            return {"ok": False, "error": str(e), "unknown": unknown}
        if due is not None and due > self.clock():
            if len(self._pending) >= MAX_SCHEDULED:
                return {"ok": False, "error": "too many cues are waiting", "unknown": False}
            n = next(self._ids)
            handle = asyncio.get_running_loop().call_later(
                due - self.clock(), lambda: asyncio.ensure_future(self._due(n)))
            self._pending[n] = (due, fields, origin, handle)
            return {"ok": True, "id": n, "at": due}
        return await self._run(cmd, fields, origin)

    async def _due(self, n: int) -> None:
        entry = self._pending.pop(n, None)
        if entry is None:
            return
        _, fields, origin, _ = entry
        cmd = self.commands.get(fields["type"])
        if cmd is not None:
            await self._run(cmd, fields, origin)

    async def _run(self, cmd: Command, fields: dict, origin: Origin) -> dict:
        t = self.clock()
        for g in self.run_guards:
            why = g(cmd, fields, origin)
            if why:
                self._note(origin, fields, False, why, t)
                return {"ok": False, "error": why, "unknown": False}
        token = _ORIGIN.set(origin)
        try:
            await cmd.handler(fields)
        except CueError as e:       # the handler says why, in words the client can read
            self._note(origin, fields, False, str(e), t)
            return {"ok": False, "error": str(e), "unknown": False}
        except Exception as e:      # a handler's failure is the cue's, not the dispatcher's
            log.exception("%s failed", cmd.name)
            self._note(origin, fields, False, f"{type(e).__name__}: {e}", t)
            return {"ok": False, "error": f"{cmd.name} failed", "unknown": False}
        finally:
            _ORIGIN.reset(token)
        self._note(origin, fields, True, "", t)
        if cmd.cue:
            event = {"t": t, "cue": fields, "origin": origin}
            for tap in list(self.taps):
                try:
                    tap(event)
                except Exception:
                    log.exception("tap failed")
        return {"ok": True}

    def _note(self, origin: Origin, cue: dict, ok: bool, error: str, t: float | None = None) -> None:
        self.log.append({"t": round(self.clock() if t is None else t, 3), "origin": origin.label(),
                         "type": cue.get("type"), "ok": ok, "error": error})
        if not ok and origin.kind != "gui":
            log.info("%s: %s refused: %s", origin.label(), cue.get("type"), error)

    # ------------------------------------------------------------- scheduler
    def pending(self) -> list[dict]:
        """The cues waiting, soonest first."""
        return [{"id": n, "at": round(due, 3), "cue": fields, "origin": origin.label()}
                for n, (due, fields, origin, _) in sorted(self._pending.items(), key=lambda i: i[1][0])]

    def cancel(self, n: int) -> bool:
        entry = self._pending.pop(n, None)
        if entry is None:
            return False
        entry[3].cancel()
        return True

    def pending_count(self, origin_label: str) -> int:
        return sum(1 for e in self._pending.values() if e[2].label() == origin_label)

    def cancel_origin(self, origin_label: str) -> int:
        """Drops the cues one origin has waiting."""
        gone = [n for n, e in self._pending.items() if e[2].label() == origin_label]
        for n in gone:
            self.cancel(n)
        return len(gone)

    def cancel_all(self, origin_kind: str | None = None) -> int:
        """Drops every waiting cue (or just those from one kind of origin)."""
        gone = [n for n, e in self._pending.items() if origin_kind is None or e[2].kind == origin_kind]
        for n in gone:
            self.cancel(n)
        return len(gone)
