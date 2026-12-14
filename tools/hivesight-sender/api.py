"""The Guide API: scripts, programs and AIs driving a session.

A client sends the same cues the Guide page does, through the dispatcher
(dispatcher.py), as an `Origin("api", ...)` that carries its token's scopes.
Everything the page can do that a script may do has a scope; the rest (the
session itself, the camera, recording to files, the Vessels' list) is the
Guide page's alone.

    off          nothing listens
    local        this computer only: 127.0.0.1, token'd, no TLS needed
    network      also the local network: TLS (the sender's certificate; clients
                 pin its fingerprint), token'd

Tokens are made in the Guide page, shown once, and kept here as a hash. A
client talks over a WebSocket (`/api/ws`: cues in, results and a status out) or
plain HTTP (`POST /api/cue`, `GET /api/state`, `GET /api/describe`).

A client that has been driving over a WebSocket and drops without saying `bye`
leaves the session faded out and its toys stopped; the same token is offered
`resume` when it comes back, and the Guide page can resume or leave it.
See docs/development/hivesight-api.md.
"""
from __future__ import annotations

import asyncio
import base64
import collections
import hashlib
import json
import logging
import os
import secrets
import ssl
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from aiohttp import WSMsgType, web

from dispatcher import Command, CueError, Dispatcher, Origin

log = logging.getLogger("hivesight.api")

MODES = ("off", "local", "network")

# What a token may be given. `camera`, `light_pulse` and `preview` aren't given to a new token.
SCOPES = {
    "settings": "change settings (sound mix, effects, spiral, beats...)",
    "words": "show and clear words",
    "picture": "choose and play pictures and films, seek",
    "music": "play and queue music",
    "toys": "send toy commands to Vessels (their own Permissions still apply)",
    "camera": "put the Guide’s camera on air (Vessels see what it sees)",
    "light_pulse": "colour pulsing of the picture (never faster than the limit)",
    "preview": "look at the picture being sent (a camera only if it also has camera)",
}
DEFAULT_SCOPES = ("settings", "words", "picture", "music", "toys")

LIMITS = {
    "rate_per_s": 20.0,         # cues a client may run a second, on average
    "burst": 50,                # ... and in a burst
    "visual_per_s": 6,          # changes to the look of the picture a second (a script can't strobe)
    "photic_max_hz": 3.0,       # the fastest light pulse a script may make
    "pending_per_client": 2000,  # cues one client may have waiting (`at`, `in`)
    "max_body": 262144,         # bytes of a request
    "preview_per_s": 2.0,       # looks at the picture a second, on average
    "preview_burst": 4,         # ... and in a burst
    "preview_max_bytes": 150000,  # the biggest picture sent back (1280x360 JPEG)
}

# What a script can't change: the Vessel's calibration, what it mirrors back, the encoder
DENIED_PATHS = ("view.", "preview.", "video.", "stream.", "media.file", "media.source")
VISUAL_PATHS = ("fx.", "spiral.", "color.", "image.", "photic.")
PHOTIC_KEYS = ("photic.on", "photic.sync", "photic.hz", "beats.beat_hz")
TOY_RAMP_STEP_S = 0.3        # the Guide's own sliders send every 300 ms
STOP_TOYS = base64.b64encode(bytes([0x40])).decode()   # others.h vibeStop
AUTH_FAILS = 10          # wrong tokens from one address in a minute before it is turned away a minute
TOKEN_NAME_MAX = 40


def paths_of(fields: dict) -> list[str]:
    """The settings a `set` or `set_many` cue names."""
    if fields.get("type") in ("set", "ramp"):
        return [str(fields.get("path", ""))]
    if fields.get("type") == "set_many" and isinstance(fields.get("values"), dict):
        return [str(k) for k in fields["values"]]
    return []


# ----------------------------------------------------------------------- tokens
class TokenStore:
    """The tokens, as names, scopes and a hash of each (the token itself is shown once)."""

    def __init__(self, path: str | Path | None, clock=time.time):
        self.path = Path(path) if path else None
        self._now = clock
        self.tokens: dict[str, dict] = {}       # id -> record
        self._by_hash: dict[str, str] = {}
        self._saved_use = 0.0
        if self.path and self.path.exists():
            try:
                for rec in json.loads(self.path.read_text()).get("tokens", []):
                    self.tokens[rec["id"]] = rec
                    self._by_hash[rec["hash"]] = rec["id"]
            except (OSError, ValueError, KeyError, TypeError):
                log.error("can't read %s: no tokens", self.path)

    def create(self, name: str, scopes, days: float | None = None) -> tuple[str, dict]:
        name = str(name).strip()[:TOKEN_NAME_MAX]
        if not name:
            raise ValueError("a token needs a name")
        if any(t["name"].lower() == name.lower() for t in self.tokens.values()):
            raise ValueError(f"there is a token called {name} already")
        scopes = sorted({s for s in scopes if s in SCOPES})
        token = "hs_" + secrets.token_urlsafe(32)
        digest = hashlib.sha256(token.encode()).hexdigest()
        rec = {"id": secrets.token_hex(4), "name": name, "hash": digest, "scopes": scopes,
               "created": self._now(), "last_used": 0.0,
               "expires": self._now() + days * 86400 if days else None}
        self.tokens[rec["id"]] = rec
        self._by_hash[digest] = rec["id"]
        self._save()
        return token, rec

    def revoke(self, token_id: str) -> bool:
        rec = self.tokens.pop(token_id, None)
        if rec is None:
            return False
        self._by_hash.pop(rec["hash"], None)
        self._save()
        return True

    def find(self, token: str) -> dict | None:
        """The record for [token] if it's one and hasn't expired."""
        rec = self.tokens.get(self._by_hash.get(hashlib.sha256(token.encode()).hexdigest(), ""))
        if rec is None or (rec["expires"] and rec["expires"] < self._now()):
            return None
        return rec

    def used(self, rec: dict) -> None:
        rec["last_used"] = self._now()
        if rec["last_used"] - self._saved_use > 60:     # not a write for every request
            self._saved_use = rec["last_used"]
            self._save()

    def listing(self) -> list[dict]:
        return [{k: v for k, v in r.items() if k != "hash"}
                for r in sorted(self.tokens.values(), key=lambda r: r["created"])]

    def _save(self) -> None:
        if self.path is None:
            return
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            part = self.path.with_name(self.path.name + ".part")
            fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                json.dump({"version": 1, "tokens": list(self.tokens.values())}, f, indent=1)
            part.replace(self.path)
        except OSError:
            log.exception("can't keep the tokens")


# ---------------------------------------------------------------------- service
@dataclass
class Conn:
    """A client on a WebSocket."""
    token_id: str
    name: str
    addr: str
    ws: Any
    since: float
    cues: int = 0
    last_type: str = ""
    last_t: float = 0.0
    acted: bool = False         # it has run a cue: dropping then leaves the session faded out
    bye: bool = False           # it left on purpose, or the Guide sent it away
    times: collections.deque = field(default_factory=lambda: collections.deque(maxlen=200))


class ApiService:
    """The listeners, tokens, limits and drop handling of the Guide API. [host] is
    the sender: `state`, `on_air`, `session_on()`, `vessels()`, `async set_state(path, value)`,
    `async send_toys(vessel_id, base64)`, `async changed()`."""

    def __init__(self, host, dispatcher: Dispatcher, tokens: TokenStore, *, cert: str = "", key: str = "",
                 port: int = 8765, tls_port: int = 8766, clock=time.monotonic, wall=time.time):
        self.host, self.dispatcher, self.tokens = host, dispatcher, tokens
        self.cert, self.key, self.port, self.tls_port = cert, key, port, tls_port
        self._now, self._wall = clock, wall
        self.mode = "off"
        self.error = ""
        self.conns: dict[str, Conn] = {}
        self.held: dict[str, dict] = {}
        self.toys_last: dict[str, dict[str, str]] = {}      # token id -> vessel id -> last toy command
        self._toy_ramps: dict[tuple[str, str], asyncio.Task] = {}   # (token id, vessel id) -> resume ramp
        self._buckets: dict[str, tuple[float, float]] = {}
        self._looks: dict[str, tuple[float, float]] = {}    # token id -> (look budget, when)
        self._visual: collections.deque = collections.deque()
        self._fails: dict[str, list[float]] = {}
        self._runner: web.AppRunner | None = None
        self._ports: dict[str, int] = {}
        self._tick: asyncio.Task | None = None
        dispatcher.guards.append(self._static_guard)
        dispatcher.run_guards.append(self._run_guard)
        dispatcher.taps.append(self._tap)

    # ------------------------------------------------------------- listeners
    def fingerprint(self) -> str:
        """SHA-256 of the certificate clients pin, as hex."""
        try:
            pem = Path(self.cert).read_text()
            return hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem[pem.index("-----BEGIN CERT"):])).hexdigest()
        except (OSError, ValueError):
            return ""

    async def set_mode(self, mode: str) -> None:
        if mode not in MODES:
            return
        await self._stop()
        self.error = ""
        if mode != "off":
            try:
                await self._start(mode)
            except (OSError, ssl.SSLError) as e:
                self.error = f"Can't listen: {e.strerror or e}"
                log.error("scripts %s: %s", mode, e)
                await self._stop()
                mode = "off"
        self.mode = mode
        log.info("scripts: %s", mode)
        await self.host.changed()

    async def _start(self, mode: str) -> None:
        app = web.Application(middlewares=[self._auth], client_max_size=LIMITS["max_body"])
        app.router.add_get("/api/ws", self._ws)
        app.router.add_post("/api/cue", self._post_cue)
        app.router.add_get("/api/state", self._get_state)
        app.router.add_get("/api/describe", self._get_describe)
        app.router.add_get("/api/preview", self._get_preview)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        self._runner = runner
        await web.TCPSite(runner, "127.0.0.1", self.port).start()
        self._ports["local"] = runner.addresses[0][1]
        if mode == "network":
            ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            ctx.load_cert_chain(self.cert, self.key)
            site = web.TCPSite(runner, "0.0.0.0", self.tls_port, ssl_context=ctx)
            await site.start()
            self._ports["tls"] = site._server.sockets[0].getsockname()[1]      # noqa: SLF001
        self._tick = asyncio.create_task(self._ticker())

    async def _stop(self) -> None:
        """Nothing listens, every client is sent away (no fade: the Guide chose), and what they
        had waiting is dropped."""
        if self._tick:
            self._tick.cancel()
            self._tick = None
        for c in list(self.conns.values()):
            c.bye = True
            await c.ws.close(code=4004, message=b"scripts are off")
        self.conns.clear()
        self.held.clear()
        self._stop_toy_ramps()
        self.dispatcher.cancel_all("api")
        self.host.cancel_ramps("api")
        self._ports.clear()
        if self._runner:
            await self._runner.cleanup()
            self._runner = None

    async def _ticker(self) -> None:
        """Once a second: tell each client the status, send away those whose token ran out."""
        last: dict[str, str] = {}
        while True:
            await asyncio.sleep(1.0)
            for tid, c in list(self.conns.items()):
                rec = self.tokens.tokens.get(tid)
                if rec is None or (rec["expires"] and rec["expires"] < self._wall()):
                    await self.disconnect(tid)
                    continue
                msg = json.dumps({"type": "status", **self.status(tid)}, sort_keys=True)
                if last.get(tid) != msg:
                    last[tid] = msg
                    try:
                        await c.ws.send_str(msg)
                    except ConnectionError:
                        pass

    # ------------------------------------------------------------------ auth
    @web.middleware
    async def _auth(self, request, handler):
        peer = request.transport.get_extra_info("peername") if request.transport else None
        addr = peer[0] if peer else "?"
        now = self._now()
        fails = [t for t in self._fails.get(addr, []) if now - t < 60]
        self._fails[addr] = fails
        if len(fails) >= AUTH_FAILS:
            return web.json_response({"ok": False, "error": "too many wrong tokens; wait a minute"}, status=429)
        if "Origin" in request.headers:     # a web page, not a script
            return web.json_response({"ok": False, "error": "not for web pages"}, status=403)
        head = request.headers.get("Authorization", "")
        rec = self.tokens.find(head[7:].strip()) if head[:7].lower() == "bearer " else None
        if rec is None:
            fails.append(now)
            return web.json_response({"ok": False, "error": "a valid token is needed"}, status=401)
        self.tokens.used(rec)
        request["token"], request["addr"] = rec, addr
        return await handler(request)

    @staticmethod
    def origin_of(rec: dict) -> Origin:
        return Origin("api", rec["name"], frozenset(rec["scopes"]))

    # ---------------------------------------------------------------- guards
    def _static_guard(self, cmd: Command, fields: dict, origin: Origin) -> str | None:
        if origin.kind != "api":
            return None
        if cmd.scope is None:
            return f"{cmd.name}: only the Guide page can do that"
        spec = fields.get("spec")
        names = [fields.get("file")]
        if isinstance(spec, dict):
            if spec.get("kind") == "camera" and "camera" not in (origin.scopes or ()):
                return "this client may not use camera"
            if spec.get("trusted"):
                return "trusted isn't a field for scripts"
            names.append(spec.get("file"))
        for n in names:
            if isinstance(n, str) and (n.startswith(("/", "~")) or ".." in Path(n).parts or "\\" in n):
                return "files are named by their place in the media or music folder"
        for p in paths_of(fields):
            if p.startswith(DENIED_PATHS):
                return f"{p} isn't a setting scripts can change"
        return None

    def _run_guard(self, cmd: Command, fields: dict, origin: Origin) -> str | None:
        if origin.kind != "api":
            return None
        now = self._now()
        level, t = self._buckets.get(origin.name, (float(LIMITS["burst"]), now))
        level = min(float(LIMITS["burst"]), level + (now - t) * LIMITS["rate_per_s"])
        if level < 1:
            self._buckets[origin.name] = (level, now)
            return f"too many cues (over {LIMITS['rate_per_s']:g} a second)"
        paths = paths_of(fields)
        if any(p.startswith(VISUAL_PATHS) for p in paths):
            while self._visual and now - self._visual[0] > 1.0:
                self._visual.popleft()
            if len(self._visual) >= LIMITS["visual_per_s"]:
                self._buckets[origin.name] = (level, now)
                return f"the picture can change {LIMITS['visual_per_s']} times a second at most"
        why = self._photic_refusal(fields, paths)
        if why:
            self._buckets[origin.name] = (level, now)
            return why
        if any(p.startswith(VISUAL_PATHS) for p in paths):
            self._visual.append(now)
        self._buckets[origin.name] = (level - 1, now)
        return None

    def _photic_refusal(self, fields: dict, paths: list[str]) -> str | None:
        """No pulse faster than the limit: whatever the cue changes of the pulse (or the beat it
        follows) must leave it at or under."""
        if not any(p in PHOTIC_KEYS for p in paths):
            return None
        new = {}
        if fields.get("type") == "set":
            new[fields["path"]] = fields.get("value")
        elif fields.get("type") == "ramp":
            new[fields["path"]] = fields.get("to")
        elif isinstance(fields.get("values"), dict):
            new = fields["values"]
        st = self.host.state

        def get(path: str):
            if path in new:
                return new[path]
            sec, key = path.split(".")
            return st[sec][key]
        try:
            on, sync = bool(get("photic.on")), bool(get("photic.sync"))
            hz = float(get("beats.beat_hz" if sync else "photic.hz"))
        except (KeyError, TypeError, ValueError):
            return "that isn't a value for the light pulse"
        if on and hz > LIMITS["photic_max_hz"]:
            what = "the beat it follows (beats.beat_hz, as photic.sync is on)" if sync else "photic.hz"
            return (f"light pulses are limited to {LIMITS['photic_max_hz']:g} Hz for scripts, and {what} "
                    f"is {hz:g}")
        return None

    def _tap(self, event: dict) -> None:
        """What each token's toys were last told, to give them back on resume."""
        origin, cue = event["origin"], event["cue"]
        if origin.kind != "api" or cue.get("type") != "toys":
            return
        rec = next((r for r in self.tokens.tokens.values() if r["name"] == origin.name), None)
        if rec is None:
            return
        mine = self.toys_last.setdefault(rec["id"], {})
        to, v = str(cue.get("to", "")), cue.get("v", "")
        self._stop_toy_ramp(rec["id"], to)      # the script's own command takes over
        try:
            op = base64.b64decode(v)[:1]
        except ValueError:
            return
        # A STOP of either kind (0x40 toys, 0x50 E-stim) clears what it had. E-stim is never given back on resume:
        # it only plays while its Guide keeps saying it, and nothing should start a person's box by itself
        if op in (bytes([0x40]), bytes([0x50])):
            mine.pop(to, None)
        elif not op or not 0x50 <= op[0] <= 0x5F:
            mine[to] = v

    # ------------------------------------------------------------------ cues
    async def cue(self, cue: dict, rec: dict, conn: Conn | None = None) -> dict:
        """Runs one cue as the token's client. A cue from a client with a held session discards it."""
        origin = self.origin_of(rec)
        if ("at" in cue or "in" in cue) and self.dispatcher.pending_count(origin.label()) >= \
                LIMITS["pending_per_client"]:
            return {"ok": False, "error": "too many cues are waiting", "unknown": False}
        res = await self.dispatcher.apply(cue, origin)
        if res.get("ok"):
            if conn:
                conn.acted = True
                conn.cues += 1
                conn.last_type, conn.last_t = str(cue.get("type")), self._wall()
                conn.times.append(self._now())
            if self.held.pop(rec["id"], None):
                await self.host.changed()
        return res

    # ------------------------------------------------------------ drop/resume
    async def _hold(self, conn: Conn) -> None:
        """A client that was driving has gone: fade out, stop its toys, keep what it had."""
        rec = self.tokens.tokens.get(conn.token_id)
        if rec is None or self.mode == "off" or conn.token_id in self.held:
            return
        st = self.host.state
        saved = {"fx.fade": st["fx"]["fade"], "mix.master": st["mix"]["master"]}
        toys = dict(self.toys_last.get(conn.token_id, {}))
        self._stop_toy_ramps(conn.token_id)
        self.dispatcher.cancel_origin(self.origin_of(rec).label())
        self.host.cancel_ramps(self.origin_of(rec).label())
        await self.host.set_state("fx.fade", 0.0)
        await self.host.set_state("mix.master", 0.0)
        for to in toys:
            await self.host.send_toys(to, STOP_TOYS)
            asyncio.get_running_loop().call_later(
                1.5, lambda to=to: asyncio.ensure_future(self.host.send_toys(to, STOP_TOYS)))
        self.held[conn.token_id] = {"name": conn.name, "since": self._wall(), "saved": saved, "toys": toys}
        log.info("%s dropped: session faded out", conn.name)
        await self.host.changed()

    async def resume(self, token_id: str) -> bool:
        """Fade back up and give the toys what they had."""
        h = self.held.pop(token_id, None)
        if h is None:
            return False
        rec = self.tokens.tokens.get(token_id)
        for path, value in h["saved"].items():
            await self.host.set_state(path, value)
        if rec and "toys" in rec["scopes"]:
            secs = max(float(self.host.state.get("fx", {}).get("fade_s", 1.5)), 0.5)
            for to, v in h["toys"].items():
                self._stop_toy_ramp(token_id, to)
                self._toy_ramps[(token_id, to)] = asyncio.ensure_future(self._toy_ramp(token_id, to, v, secs))
        await self.host.changed()
        return True

    # A resumed Vibe command comes back over the picture's fade rather than all at once: the sender
    # sends it with every level scaled up from 0, a step only when a rounded level changes, never
    # faster than TOY_RAMP_STEP_S. The command's other bytes (speed, pattern, a custom pattern's
    # hash) stay as they were, so patterns are scaled the same way (a level is how high one goes).
    # What it can't read goes out whole at the end. The script's own toy command to that Vessel,
    # a new drop, discard, revoke and Scripts off end it.
    def _stop_toy_ramp(self, token_id: str, to: str) -> None:
        t = self._toy_ramps.pop((token_id, to), None)
        if t:
            t.cancel()

    def _stop_toy_ramps(self, token_id: str | None = None) -> None:
        for key in [k for k in self._toy_ramps if token_id is None or k[0] == token_id]:
            self._toy_ramps.pop(key).cancel()

    @staticmethod
    def scaled_vibe(v: str, k: float) -> str | None:
        """A Vibe set command (base64) with its levels times [k], or None if it isn't one we can read."""
        try:
            b = bytearray(base64.b64decode(v))
        except ValueError:
            return None
        if len(b) < 2 or b[0] != 0x41:
            return None
        n = bin(b[1] & 0x3F).count("1")
        if len(b) < 2 + n + 3:
            return None
        for i in range(2, 2 + n):
            b[i] = min(b[i], int(b[i] * k + 0.5))
        return base64.b64encode(bytes(b)).decode()

    async def _toy_ramp(self, token_id: str, to: str, v: str, secs: float) -> None:
        me = asyncio.current_task()
        try:
            if self.scaled_vibe(v, 1.0) is not None:
                t0, last = self._now(), None
                while True:
                    k = min(1.0, (self._now() - t0) / secs)
                    step = self.scaled_vibe(v, k)
                    if step != last and k < 1.0:
                        await self.host.send_toys(to, step)
                        last = step
                    if k >= 1.0:
                        break
                    await asyncio.sleep(TOY_RAMP_STEP_S)
            await self.host.send_toys(to, v)
        finally:
            if self._toy_ramps.get((token_id, to)) is me:
                del self._toy_ramps[(token_id, to)]

    async def discard(self, token_id: str) -> bool:
        """Leave it as it is: faded out, with nothing to resume."""
        ok = self.held.pop(token_id, None) is not None
        self._stop_toy_ramps(token_id)
        if ok:
            self.toys_last.pop(token_id, None)
            await self.host.changed()
        return ok

    async def disconnect(self, token_id: str) -> None:
        """The Guide sends a client away: no fade, nothing to resume."""
        c = self.conns.get(token_id)
        if c:
            c.bye = True
            await c.ws.close(code=4004, message=b"disconnected by the Guide")
        if c:
            label = Origin("api", c.name).label()
            self.dispatcher.cancel_origin(label)
            self.host.cancel_ramps(label)

    async def revoke(self, token_id: str) -> bool:
        rec = self.tokens.tokens.get(token_id)
        await self.disconnect(token_id)
        self.held.pop(token_id, None)
        self.toys_last.pop(token_id, None)
        self._stop_toy_ramps(token_id)
        if rec:
            self.dispatcher.cancel_origin(self.origin_of(rec).label())
            self.host.cancel_ramps(self.origin_of(rec).label())
        ok = self.tokens.revoke(token_id)
        await self.host.changed()
        return ok

    # ----------------------------------------------------------------- status
    def status(self, token_id: str | None = None) -> dict:
        h = self.held.get(token_id) if token_id else None
        return {"clock": round(self.dispatcher.clock(), 2), "session": self.host.session_on(),
                "vessels": self.host.vessels(), "on_air": self.host.on_air,
                "held": ({"since": h["since"]} if h else None)}

    def describe(self) -> dict:
        cmds = [c for c in self.dispatcher.describe() if self.dispatcher.commands[c["name"]].scope is not None]
        return {"commands": cmds, "scopes": SCOPES, "limits": LIMITS, "denied_settings": list(DENIED_PATHS)}

    def summary(self) -> dict:
        now = self._now()
        return {
            "mode": self.mode, "error": self.error, "port": self._ports.get("local", 0),
            "tls_port": self._ports.get("tls", 0), "fingerprint": self.fingerprint(),
            "scopes": SCOPES, "default_scopes": list(DEFAULT_SCOPES), "limits": LIMITS,
            "tokens": self.tokens.listing(),
            "clients": [{"id": c.token_id, "name": c.name, "addr": c.addr, "since": c.since, "cues": c.cues,
                         "last": c.last_type, "last_t": c.last_t,
                         "rate": sum(1 for t in c.times if now - t < 1.0)} for c in self.conns.values()],
            "held": [{"id": i, "name": h["name"], "since": h["since"]} for i, h in self.held.items()],
            "log": [e for e in list(self.dispatcher.log)[-60:] if e["origin"].startswith("api")],
        }

    # ------------------------------------------------------------------- HTTP
    async def _get_state(self, request):
        return web.json_response({"state": self.host.state,
                                  "status": self.status(request["token"]["id"])})

    async def _get_describe(self, request):
        return web.json_response(self.describe())

    def _look_allowed(self, token_id: str) -> bool:
        """A budget of looks per token, apart from the cues'."""
        now = self._now()
        level, t = self._looks.get(token_id, (float(LIMITS["preview_burst"]), now))
        level = min(float(LIMITS["preview_burst"]), level + (now - t) * LIMITS["preview_per_s"])
        self._looks[token_id] = (level if level < 1 else level - 1, now)
        return level >= 1

    async def _get_preview(self, request):
        """A JPEG of the picture being sent to the Vessels: the picture only, before their
        spiral, words and light pulse are drawn on it. Read only, and it shows nothing the
        token couldn't have put on air itself (the camera needs its own scope too)."""
        rec = request["token"]

        def no(status: int, error: str):
            return web.json_response({"ok": False, "error": error}, status=status)

        if "preview" not in rec["scopes"]:
            return no(403, "this client may not use preview")
        if not self._look_allowed(rec["id"]):
            return no(429, f"too many looks (over {LIMITS['preview_per_s']:g} a second)")
        facts = self.host.preview_facts()
        if not facts["session"]:
            return no(409, "no session is on, so no picture is being sent")
        if facts["camera"] and "camera" not in rec["scopes"]:
            return no(403, "the camera is on air, and this client may not use camera")
        if facts["private"]:
            return no(403, "a file the Guide chose from outside the media folder is on air; scripts can't see it")
        jpeg = await self.host.preview_jpeg(LIMITS["preview_max_bytes"])
        if jpeg is None:
            return no(409, "no picture yet (the stream is starting)")
        note = json.dumps({"on_air": facts["on_air"], "to": facts["to"]})
        return web.Response(body=jpeg, content_type="image/jpeg", headers={
            "X-HiveSight-Shows": note,
            "Cache-Control": "no-store"})

    async def _post_cue(self, request):
        rec = request["token"]
        try:
            body = await request.json()
        except ValueError:
            return web.json_response({"ok": False, "error": "the body must be JSON"}, status=400)
        many = isinstance(body, dict) and isinstance(body.get("cues"), list)
        cues = body["cues"] if many else [body]
        if not all(isinstance(c, dict) for c in cues) or len(cues) > 500:
            return web.json_response({"ok": False, "error": "send a cue, or {\"cues\": [up to 500]}"}, status=400)
        results = [await self.cue(c, rec) for c in cues]
        return web.json_response({"results": results} if many else results[0],
                                 status=200 if all(r["ok"] for r in results) else 422)

    # -------------------------------------------------------------- WebSocket
    async def _ws(self, request):
        rec = request["token"]
        ws = web.WebSocketResponse(heartbeat=5.0, max_msg_size=LIMITS["max_body"])
        await ws.prepare(request)
        old = self.conns.get(rec["id"])
        if old:     # the same client coming back before its old connection has timed out
            old.bye = True
            await old.ws.close(code=4003, message=b"replaced by a new connection")
        conn = Conn(rec["id"], rec["name"], request["addr"], ws, self._wall())
        self.conns[rec["id"]] = conn
        log.info("%s connected from %s", conn.name, conn.addr)
        held = self.held.get(rec["id"])
        await ws.send_str(json.dumps({"type": "hello", "name": rec["name"], "scopes": rec["scopes"],
                                      "limits": LIMITS, **self.status(rec["id"])}))
        if held:
            await ws.send_str(json.dumps({"type": "held", "since": held["since"], "can_resume": True}))
        await self.host.changed()
        try:
            async for m in ws:
                if m.type == WSMsgType.TEXT:
                    await self._ws_message(conn, rec, m.data)
                elif m.type == WSMsgType.ERROR:
                    break
        finally:
            if self.conns.get(rec["id"]) is conn:
                del self.conns[rec["id"]]
                if not conn.bye and conn.acted:
                    await self._hold(conn)
                else:
                    await self.host.changed()
            log.info("%s disconnected", conn.name)
        return ws

    async def _ws_message(self, conn: Conn, rec: dict, data: str) -> None:
        try:
            msg = json.loads(data)
            if not isinstance(msg, dict):
                raise ValueError
        except ValueError:
            await conn.ws.send_str(json.dumps({"type": "result", "ok": False, "error": "not a JSON object"}))
            return
        ref = msg.pop("ref", None)
        kind = msg.get("type")

        async def reply(**kw):
            await conn.ws.send_str(json.dumps({"type": "result", "ref": ref, **kw}))
        if kind == "bye":
            conn.bye = True
            await conn.ws.close()
        elif kind == "resume":
            ok = await self.resume(rec["id"])
            await reply(ok=ok, **({} if ok else {"error": "nothing to resume"}))
        elif kind == "describe":
            await conn.ws.send_str(json.dumps({"type": "describe", "ref": ref, **self.describe()}))
        elif kind == "state":
            await conn.ws.send_str(json.dumps({"type": "state", "ref": ref, "state": self.host.state,
                                               **self.status(rec["id"])}))
        elif kind == "ping":
            await conn.ws.send_str(json.dumps({"type": "pong", "ref": ref}))
        else:
            res = await self.cue(msg, rec, conn)
            await reply(**res)


__all__ = ["ApiService", "TokenStore", "LIMITS", "SCOPES", "DEFAULT_SCOPES", "MODES", "CueError"]
