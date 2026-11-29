#!/usr/bin/python3
"""A client for the HiveSight Guide API, and the `hivesight` command line.

In the Guide, turn Scripts on (this computer, or the network), make a token
under Scripts, and give it to your script:

    from hivesight_client import Guide

    with Guide("127.0.0.1", token="hs_...") as g:
        g.set("fx.fade", 1.0)                       # any command the Guide has, as a method
        g.words(layer=0, text="Breathe in", size=60)
        g.toys(to=g.vessels[0]["id"], v="QQEF")
        g.wait(4)                                   # sleep, while its status keeps coming in

Commands are the Guide's own (`g.describe()` lists them with their fields;
positional arguments go in the order of the fields listed). A refused cue
raises CueRefused with the reason. A cue can carry `at` (seconds on the
session's clock) or `in` (seconds from now), so a whole timeline can be sent
ahead. Leaving the `with` says goodbye. A script that dies without it has
dropped: the session fades out and its toys stop until the Guide (or the same
token, with `g.resume()`) brings it back.

`g.preview("now.jpg")` returns (and saves) a JPEG of the picture being sent, for a token with
the `preview` scope.

Over the network use the address and the certificate's fingerprint the Guide
shows: Guide("https://192.168.1.5:8766", token=..., fingerprint="ab12...").

Command line (HIVESIGHT_URL, HIVESIGHT_TOKEN and HIVESIGHT_FINGERPRINT can stand in
for the options):

    hivesight describe
    hivesight state
    hivesight preview now.jpg          # the picture being sent (needs the preview scope)
    hivesight set fx.fade 0.5
    hivesight cue words layer=0 text="Hello" size=60
    hivesight run timeline.json        # a list of cues, each with at/in
    hivesight watch
"""
from __future__ import annotations

import argparse
import asyncio
import itertools
import json
import os
import sys
import threading
from pathlib import Path
from typing import Any

import aiohttp

DEFAULT_PORT = 8765


class CueRefused(Exception):
    """The Guide didn't run a cue; the message says why."""


class Guide:
    def __init__(self, url: str = "127.0.0.1", token: str | None = None, fingerprint: str | None = None,
                 strict: bool = True, timeout: float = 10.0):
        token = token or os.environ.get("HIVESIGHT_TOKEN")
        if not token:
            raise ValueError("a token is needed (see Scripts in the Guide)")
        fingerprint = fingerprint or os.environ.get("HIVESIGHT_FINGERPRINT")
        if "://" not in url:
            url = "http://" + url
        scheme, rest = url.split("://", 1)
        rest = rest.split("/")[0]
        if ":" not in rest:
            rest += f":{DEFAULT_PORT}"
        self.http = f"{scheme}://{rest}"
        self.ws_url = self.http.replace("http", "ws", 1) + "/api/ws"
        self.token, self.strict, self.timeout = token, strict, timeout
        self._ssl: Any = None
        if scheme == "https":
            if not fingerprint:
                raise ValueError("over the network a fingerprint is needed: the Guide shows it under Scripts")
            self._ssl = aiohttp.Fingerprint(bytes.fromhex(fingerprint.replace(":", "")))
        self.status: dict = {}              # what the Guide last said: clock, session, vessels, on_air, held
        self.hello: dict = {}
        self.last_preview: dict = {}        # what the last preview showed: {"on_air": spec, "to": spec}
        self.held = False                   # you dropped before: `resume()` or send a new state
        self.on_status = None               # called with each status
        self._commands: dict[str, dict] = {}
        self._loop = asyncio.new_event_loop()
        self._thread = threading.Thread(target=self._loop.run_forever, daemon=True, name="hivesight")
        self._thread.start()
        self._refs = itertools.count(1)
        self._waiting: dict[int, asyncio.Future] = {}
        self._ws: aiohttp.ClientWebSocketResponse | None = None
        self._session: aiohttp.ClientSession | None = None
        self._reader: asyncio.Task | None = None

    # ------------------------------------------------------------ connection
    def _run(self, coro):
        return asyncio.run_coroutine_threadsafe(coro, self._loop).result(self.timeout + 5)

    def connect(self) -> "Guide":
        self._run(self._connect())
        self._commands = {c["name"]: c for c in self.describe()["commands"]}
        return self

    async def _connect(self):
        self._session = aiohttp.ClientSession()
        try:
            self._ws = await self._session.ws_connect(
                self.ws_url, headers={"Authorization": f"Bearer {self.token}"}, ssl=self._ssl, heartbeat=5.0)
        except aiohttp.WSServerHandshakeError as e:
            await self._session.close()
            raise ConnectionError("the Guide refused the token (or scripts are off)" if e.status == 401
                                  else f"the Guide said {e.status}") from None
        except aiohttp.ClientError as e:
            await self._session.close()
            raise ConnectionError(f"can't reach the Guide at {self.http}: {e}") from None
        self.hello = await self._ws.receive_json(timeout=self.timeout)
        self.status = self.hello
        self._reader = asyncio.create_task(self._read())

    async def _read(self):
        try:
            async for m in self._ws:
                if m.type != aiohttp.WSMsgType.TEXT:
                    continue
                msg = json.loads(m.data)
                kind = msg.get("type")
                if kind in ("status", "hello"):
                    self.status = msg
                    self.held = bool(msg.get("held"))
                    if self.on_status:
                        self.on_status(msg)
                elif kind == "held":
                    self.held = True
                if msg.get("ref") in self._waiting:
                    fut = self._waiting.pop(msg["ref"])
                    if not fut.done():
                        fut.set_result(msg)
        finally:
            for fut in self._waiting.values():
                if not fut.done():
                    fut.set_exception(ConnectionError("the Guide has gone"))

    def close(self) -> None:
        """Say goodbye (the session stays as it is) and disconnect."""
        if self._ws is not None and not self._ws.closed:
            try:
                self._run(self._ws.send_json({"type": "bye"}))
                self._run(self._ws.close())
            except Exception:
                pass
        if self._session is not None:
            try:
                self._run(self._session.close())
            except Exception:
                pass
        self._loop.call_soon_threadsafe(self._loop.stop)

    def __enter__(self):
        return self.connect()

    def __exit__(self, *exc):
        self.close()

    # ----------------------------------------------------------------- calls
    async def _ask(self, msg: dict) -> dict:
        ref = next(self._refs)
        fut = asyncio.get_running_loop().create_future()
        self._waiting[ref] = fut
        await self._ws.send_json({**msg, "ref": ref})
        return await asyncio.wait_for(fut, self.timeout)

    def ask(self, msg: dict) -> dict:
        return self._run(self._ask(msg))

    def cue(self, cue: dict | str, **fields) -> dict:
        """Runs a cue: {"type": "set", ...}, or cue("set", path=..., value=...)."""
        if isinstance(cue, str):
            cue = {"type": cue, **fields}
        res = self.ask(cue)
        if not res.get("ok") and self.strict:
            raise CueRefused(res.get("error", "refused"))
        return res

    def describe(self) -> dict:
        return self.ask({"type": "describe"})

    def state(self) -> dict:
        """The Guide's settings, as a tree."""
        return self.ask({"type": "state"})["state"]

    def resume(self) -> bool:
        """After a drop: fade the session back up, toys back as they were."""
        ok = bool(self.ask({"type": "resume"}).get("ok"))
        self.held = self.held and not ok
        return ok

    async def _preview(self) -> tuple[bytes, dict]:
        async with self._session.get(self.http + "/api/preview", ssl=self._ssl,
                                     headers={"Authorization": f"Bearer {self.token}"}) as r:
            if r.status != 200:
                try:
                    why = (await r.json()).get("error", "")
                except Exception:
                    why = ""
                raise CueRefused(why or f"the Guide said {r.status}")
            return await r.read(), json.loads(r.headers.get("X-HiveSight-Shows", "{}"))

    def preview(self, path: str | None = None) -> bytes:
        """A JPEG of the picture being sent to the Vessels (the picture only: their spiral, words and
        light pulse are drawn on it later). Needs the `preview` scope; raises CueRefused with the
        Guide's reason otherwise (no session, camera on air without `camera`, too many looks).
        Saved to [path] if given. `last_preview` says what it shows."""
        jpeg, self.last_preview = self._run(self._preview())
        if path:
            Path(path).write_bytes(jpeg)
        return jpeg

    @property
    def vessels(self) -> list[dict]:
        return self.status.get("vessels", [])

    def wait(self, seconds: float) -> None:
        import time
        time.sleep(seconds)

    def __getattr__(self, name: str):
        if name.startswith("_") or name not in self.__dict__.get("_commands", {}):
            raise AttributeError(name)
        fields = list(self._commands[name]["params"])

        def call(*args, **kw):
            if len(args) > len(fields):
                raise TypeError(f"{name} takes {', '.join(fields) or 'no arguments'}")
            kw.update(zip(fields, args))
            return self.cue({"type": name, **kw})
        call.__name__, call.__doc__ = name, self._commands[name].get("doc", "")
        return call


# ------------------------------------------------------------------- command line
def _value(text: str):
    try:
        return json.loads(text)
    except ValueError:
        return text


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="hivesight", description="Drive a HiveSight session through the Guide.")
    ap.add_argument("--url", default=os.environ.get("HIVESIGHT_URL", "127.0.0.1"),
                    help="the Guide: host[:port] or https://host:port")
    ap.add_argument("--token", default=None, help="from Scripts in the Guide (or HIVESIGHT_TOKEN)")
    ap.add_argument("--fingerprint", default=None, help="the certificate's, for https (or HIVESIGHT_FINGERPRINT)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("describe", help="the commands and their fields")
    sub.add_parser("state", help="the settings tree and status")
    p = sub.add_parser("preview", help="save a JPEG of the picture being sent (needs the preview scope)")
    p.add_argument("file")
    p = sub.add_parser("set", help="set one setting")
    p.add_argument("path")
    p.add_argument("value")
    p = sub.add_parser("cue", help="run any command: cue TYPE field=value ...")
    p.add_argument("type")
    p.add_argument("fields", nargs="*")
    p = sub.add_parser("run", help="send the cues in a JSON file (a list; each may have at/in)")
    p.add_argument("file")
    p = sub.add_parser("watch", help="print the status as it changes")
    p.add_argument("--seconds", type=float, default=0, help="stop after this long (default: until Ctrl-C)")
    a = ap.parse_args(argv)
    try:
        with Guide(a.url, a.token, a.fingerprint) as g:
            if a.cmd == "describe":
                print(json.dumps(g.describe()["commands"], indent=1))
            elif a.cmd == "state":
                print(json.dumps({"state": g.state(), "status": g.status}, indent=1))
            elif a.cmd == "preview":
                n = len(g.preview(a.file))
                print(f"{a.file}: {n} bytes, {json.dumps(g.last_preview)}")
            elif a.cmd == "set":
                g.set(a.path, _value(a.value))
            elif a.cmd == "cue":
                fields = dict(f.split("=", 1) for f in a.fields)
                print(json.dumps(g.cue(a.type, **{k: _value(v) for k, v in fields.items()})))
            elif a.cmd == "run":
                cues = json.load(open(a.file))
                for c in cues:
                    g.cue(c)
                print(f"{len(cues)} cues sent")
                last = max((c.get("at", c.get("in", 0)) for c in cues), default=0)
                if last:
                    print(f"waiting {last:g} s for them to run (Ctrl-C to leave them)")
                    g.wait(last + 0.5)
            elif a.cmd == "watch":
                g.on_status = lambda s: print(json.dumps({k: s[k] for k in s if k != "type"}), flush=True)
                g.wait(a.seconds) if a.seconds else threading.Event().wait()
    except (CueRefused, ConnectionError, ValueError) as e:
        print(f"hivesight: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
